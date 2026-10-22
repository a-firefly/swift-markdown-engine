import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("Markdown find coordinator")
struct MarkdownFindCoordinatorTests {
    private static var retainedWindows: [NSWindow] = []
    @Test("a new query starts at the editor selection anchor")
    func initialMatchUsesSelectionAnchor() {
        let (coordinator, textView) = makeEditor(storageText: "one one one")
        textView.setSelectedRange(NSRange(location: 4, length: 3))

        coordinator.handleFindQuery(
            Notification(
                name: .init("find"),
                userInfo: [
                    "query": "one",
                    "usesEditorSelectionAnchor": true,
                ]
            )
        )

        #expect(coordinator.activeFindRequest?.currentIndex == 2)
        #expect(coordinator.activeFindRequest?.preferredLocation == 8)
    }

    @Test("find cleanup restores pre-existing background attributes")
    func highlightCleanupRestoresBackground() {
        let (coordinator, textView) = makeEditor(storageText: "code code")
        let originalColor = NSColor.systemPurple
        textView.textStorage?.addAttribute(
            .backgroundColor,
            value: originalColor,
            range: NSRange(location: 0, length: 4)
        )

        coordinator.handleFindQuery(
            Notification(name: .init("find"), userInfo: ["query": "code"])
        )
        #expect(
            textView.textStorage?.attribute(
                .backgroundColor,
                at: 0,
                effectiveRange: nil
            ) as? NSColor != originalColor
        )

        coordinator.handleFindClearHighlights(Notification(name: .init("clear")))
        #expect(
            textView.textStorage?.attribute(
                .backgroundColor,
                at: 0,
                effectiveRange: nil
            ) as? NSColor == originalColor
        )
        #expect(
            textView.textStorage?.attribute(
                .backgroundColor,
                at: 5,
                effectiveRange: nil
            ) == nil
        )
    }

    @Test("navigating results moves the current highlight and redraws the editor")
    func navigationMovesCurrentHighlightAndRedraws() {
        let trackingTextView = FindDisplayTrackingTextView()
        let (coordinator, textView) = makeEditor(
            storageText: "one one",
            textView: trackingTextView
        )
        var configuration = coordinator.configuration
        configuration.theme.findMatchHighlight = .systemBlue
        configuration.theme.findCurrentMatchHighlight = .systemRed
        configuration.markers.findMatchHighlightAlpha = 0.1
        coordinator.configuration = configuration

        coordinator.handleFindQuery(
            Notification(
                name: .init("find"),
                userInfo: ["query": "one", "currentIndex": 0]
            )
        )
        trackingTextView.displayInvalidationCount = 0

        coordinator.handleFindQuery(
            Notification(
                name: .init("find"),
                userInfo: ["query": "one", "currentIndex": 1]
            )
        )

        let firstColor = textView.textStorage?.attribute(
            .backgroundColor,
            at: 0,
            effectiveRange: nil
        ) as? NSColor
        let secondColor = textView.textStorage?.attribute(
            .backgroundColor,
            at: 4,
            effectiveRange: nil
        ) as? NSColor
        #expect(firstColor == NSColor.systemBlue.withAlphaComponent(0.1))
        #expect(secondColor == NSColor.systemRed)
        #expect(trackingTextView.displayInvalidationCount > 0)
    }

    @Test("navigating results moves the current-line highlight")
    func navigationMovesCurrentLineHighlight() {
        let (coordinator, textView) = makeEditor(storageText: "one tail\none end")
        var configuration = coordinator.configuration
        configuration.theme.findCurrentMatchLineHighlight = .systemTeal
        coordinator.configuration = configuration

        coordinator.handleFindQuery(
            Notification(
                name: .init("find"),
                userInfo: ["query": "one", "currentIndex": 0]
            )
        )
        #expect(backgroundColor(in: textView, at: 4) == .systemTeal)
        #expect(backgroundColor(in: textView, at: 13) != .systemTeal)

        coordinator.handleFindQuery(
            Notification(
                name: .init("find"),
                userInfo: ["query": "one", "currentIndex": 1]
            )
        )
        #expect(backgroundColor(in: textView, at: 4) != .systemTeal)
        #expect(backgroundColor(in: textView, at: 13) == .systemTeal)

        coordinator.handleFindClearHighlights(Notification(name: .init("clear")))
        #expect(backgroundColor(in: textView, at: 13) == nil)
    }

    @Test("自动折行的同一段落中，当前行背景随匹配项移动")
    func wrappedLineNavigation() throws {
        let source = "one " + String(repeating: "word ", count: 60) + "one tail"
        let view = NSTextView(usingTextLayoutManager: true)
        let (coordinator, textView) = makeEditor(storageText: source, textView: view)
        textView.textContainer?.containerSize = NSSize(width: 180, height: 10000)
        textView.textContainer?.widthTracksTextView = false
        textView.textStorage?.addAttribute(.font, value: NSFont.systemFont(ofSize: 14), range: NSRange(location: 0, length: (source as NSString).length))
        coordinator.configuration.theme.findCurrentMatchLineHighlight = .systemGreen
        let lastMatch = (source as NSString).range(of: "one", options: .backwards)
        let firstLine = coordinator.findVisualLineRange(containing: NSRange(location: 0, length: 3), in: textView)
        let lastLine = coordinator.findVisualLineRange(containing: lastMatch, in: textView)
        #expect(firstLine != lastLine)
        #expect(firstLine.length < (source as NSString).length)
        coordinator.handleFindQuery(Notification(name: .init("find"), userInfo: ["query": "one", "currentIndex": 0]))
        #expect(backgroundColor(in: textView, at: 3) == .systemGreen)
        coordinator.handleFindQuery(Notification(name: .init("find"), userInfo: ["query": "one", "currentIndex": 1]))
        #expect(backgroundColor(in: textView, at: 3) == nil)
        #expect(backgroundColor(in: textView, at: NSMaxRange(lastMatch)) == .systemGreen)
        coordinator.handleFindClearHighlights(Notification(name: .init("clear")))
        #expect(backgroundColor(in: textView, at: NSMaxRange(lastMatch)) == nil)
    }

    @Test("replace all preserves Markdown link destinations and match casing")
    func replaceAllPreservesLinkAndCase() {
        let (coordinator, textView) = makeEditor(
            storageText: "foo FOO Foo fOo [foo](https://foo.test)"
        )
        let version = coordinator.parsedDocument(for: textView.string).version

        coordinator.handleReplaceAll(
            Notification(
                name: .init("replace-all"),
                userInfo: [
                    "query": "foo",
                    "replacement": "bar",
                    "preservesCase": true,
                    "documentVersion": version,
                ]
            )
        )

        #expect(textView.string == "bar BAR Bar bar [bar](https://foo.test)")
    }

    @Test("replacing a wiki-link label retains its opaque identifier")
    func replaceWikiLinkLabelPreservesID() {
        let storage = "before [[Old Name|123e4567-e89b-12d3-a456-426614174000]] after"
        let (coordinator, textView) = makeEditor(storageText: storage)
        let version = coordinator.parsedDocument(for: textView.string).version

        coordinator.handleReplaceCurrent(
            Notification(
                name: .init("replace"),
                userInfo: [
                    "query": "Old Name",
                    "replacement": "New Name",
                    "documentVersion": version,
                ]
            )
        )

        let rebuilt = WikiLinkService.makeStorageState(
            from: textView.string,
            existingMetadata: coordinator.wikiLinkMetadata,
            textStorage: textView.textStorage
        )
        #expect(
            rebuilt.storage
                == "before [[New Name|123e4567-e89b-12d3-a456-426614174000]] after"
        )
    }

    @Test("stale document versions refresh without replacing")
    func staleVersionDoesNotReplace() {
        let (coordinator, textView) = makeEditor(storageText: "foo")
        let currentVersion = coordinator.parsedDocument(for: textView.string).version

        coordinator.handleReplaceCurrent(
            Notification(
                name: .init("replace"),
                userInfo: [
                    "query": "foo",
                    "replacement": "bar",
                    "documentVersion": currentVersion + 1,
                ]
            )
        )

        #expect(textView.string == "foo")
    }

    @Test("replacement waits until input method composition commits")
    func replacementWaitsForMarkedTextToCommit() {
        let markedTextView = MarkedTextReportingFindTextView()
        let (coordinator, textView) = makeEditor(
            storageText: "foo foo",
            textView: markedTextView
        )
        let version = coordinator.parsedDocument(for: textView.string).version
        let replaceAll = Notification(
            name: .init("replace-all"),
            userInfo: [
                "query": "foo",
                "replacement": "bar",
                "documentVersion": version,
            ]
        )

        coordinator.handleReplaceAll(replaceAll)

        #expect(textView.string == "foo foo")
        markedTextView.reportsMarkedText = false
        coordinator.handleReplaceAll(replaceAll)
        #expect(textView.string == "bar bar")
    }

    private func makeEditor(
        storageText: String,
        textView suppliedTextView: NSTextView? = nil
    ) -> (NativeTextViewCoordinator, NSTextView) {
        _ = NSApplication.shared
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let textView = suppliedTextView ?? NativeTextView(frame: scrollView.contentView.bounds)
        textView.frame = scrollView.contentView.bounds
        textView.minSize = .zero
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = true
        textView.isEditable = true
        textView.allowsUndo = true
        scrollView.documentView = textView
        let window = NSWindow(
            contentRect: scrollView.frame,
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = scrollView
        Self.retainedWindows.append(window)

        var storedBinding = storageText
        let coordinator = NativeTextViewCoordinator(
            text: Binding(
                get: { storedBinding },
                set: { storedBinding = $0 }
            ),
            fontName: "SF Pro Text",
            fontSize: 14,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        var configuration = MarkdownEditorConfiguration.default
        configuration.extensions = [HighlightExtension(), StrikethroughExtension()]
        coordinator.configuration = configuration
        coordinator.documentId = "note-a"
        coordinator.textView = textView
        (textView as? NativeTextView)?.configuration = configuration
        textView.delegate = coordinator

        let displayState = WikiLinkService.makeDisplayState(from: storageText)
        textView.string = displayState.display
        coordinator.wikiLinkMetadata = displayState.metadata
        coordinator.lastComputedStorage = storageText
        coordinator.previousDisplayLength = (displayState.display as NSString).length
        for (key, metadata) in displayState.metadata {
            guard let identifier = metadata.id else { continue }
            let displayRange = NSRange(location: key.location, length: key.length)
            let isImage = (displayState.display as NSString)
                .substring(with: displayRange)
                .hasPrefix("![[")
            let contentRange = NSRange(
                location: displayRange.location + (isImage ? 3 : 2),
                length: displayRange.length - (isImage ? 5 : 4)
            )
            textView.textStorage?.addAttribute(
                .wikiLinkID,
                value: identifier,
                range: contentRange
            )
        }

        return (coordinator, textView)
    }

    private func backgroundColor(in textView: NSTextView, at location: Int) -> NSColor? {
        textView.textStorage?.attribute(
            .backgroundColor,
            at: location,
            effectiveRange: nil
        ) as? NSColor
    }
}

private final class MarkedTextReportingFindTextView: NSTextView {
    var reportsMarkedText = true

    override func hasMarkedText() -> Bool {
        reportsMarkedText
    }
}

private final class FindDisplayTrackingTextView: NSTextView {
    var displayInvalidationCount = 0

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        displayInvalidationCount += 1
        super.setNeedsDisplay(invalidRect)
    }
}
