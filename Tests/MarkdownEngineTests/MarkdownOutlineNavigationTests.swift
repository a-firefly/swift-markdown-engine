import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("Markdown outline navigation")
struct MarkdownOutlineNavigationTests {
    @Test("A valid request scrolls once without changing editor state")
    func validRequestPreservesSelectionFocusAndUndo() async {
        let fixture = OutlineNavigationFixture()
        let target = fixture.snapshot.items[1]
        let selectedRange = NSRange(location: 3, length: 2)
        fixture.textView.setSelectedRange(selectedRange)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let root = NSView(frame: window.contentView?.bounds ?? .zero)
        let focusProbe = OutlineFocusProbe(frame: .zero)
        fixture.scrollView.frame = root.bounds
        root.addSubview(fixture.scrollView)
        root.addSubview(focusProbe)
        window.contentView = root
        #expect(window.makeFirstResponder(focusProbe))

        let undoManager = UndoManager()
        fixture.coordinator.undoManagers[fixture.documentID] = undoManager
        undoManager.registerUndo(withTarget: focusProbe) { _ in }
        let hadUndoAction = undoManager.canUndo
        let request = MarkdownEditorScrollRequest(
            anchor: target.id,
            topPadding: 12,
            animated: false
        )

        fixture.coordinator.scheduleOutlineScrollRequest(
            request,
            in: fixture.textView
        )
        await drainMainQueue()
        let firstY = fixture.scrollView.contentView.bounds.origin.y

        #expect(firstY > 0)
        #expect(fixture.coordinator.lastHandledScrollRequestID == request.id)
        #expect(fixture.textView.selectedRange() == selectedRange)
        #expect(window.firstResponder === focusProbe)
        #expect(undoManager.canUndo == hadUndoAction)

        fixture.coordinator.scheduleOutlineScrollRequest(
            request,
            in: fixture.textView
        )
        await drainMainQueue()
        #expect(fixture.scrollView.contentView.bounds.origin.y == firstY)
    }

    @Test("Stale, foreign, and manufactured anchors are rejected")
    func rejectsInvalidAnchors() async {
        let fixture = OutlineNavigationFixture()
        let valid = fixture.snapshot.items[1].id
        let invalidAnchors = [
            MarkdownOutlineAnchor(
                documentID: "other-document",
                revision: valid.revision,
                utf16Location: valid.utf16Location
            ),
            MarkdownOutlineAnchor(
                documentID: valid.documentID,
                revision: valid.revision + 1,
                utf16Location: valid.utf16Location
            ),
            MarkdownOutlineAnchor(
                documentID: valid.documentID,
                revision: valid.revision,
                utf16Location: valid.utf16Location + 1
            ),
            MarkdownOutlineAnchor(
                documentID: valid.documentID,
                revision: valid.revision,
                utf16Location: Int.max
            ),
        ]
        let initialY = fixture.scrollView.contentView.bounds.origin.y

        for anchor in invalidAnchors {
            let request = MarkdownEditorScrollRequest(
                anchor: anchor,
                animated: false
            )
            fixture.coordinator.scheduleOutlineScrollRequest(
                request,
                in: fixture.textView
            )
            await drainMainQueue()
            #expect(
                fixture.coordinator.lastHandledScrollRequestID == request.id
            )
            #expect(fixture.scrollView.contentView.bounds.origin.y == initialY)
        }
    }

    @Test("Top padding and document bounds clamp the destination")
    func paddingAndBounds() async {
        let fixture = OutlineNavigationFixture()
        let middle = fixture.snapshot.items[1]
        let unpadded = MarkdownEditorScrollRequest(
            anchor: middle.id,
            animated: false
        )
        fixture.coordinator.scheduleOutlineScrollRequest(
            unpadded,
            in: fixture.textView
        )
        await drainMainQueue()
        let unpaddedY = fixture.scrollView.contentView.bounds.origin.y

        fixture.scrollView.contentView.scroll(to: .zero)
        let padded = MarkdownEditorScrollRequest(
            anchor: middle.id,
            topPadding: 36,
            animated: false
        )
        fixture.coordinator.scheduleOutlineScrollRequest(
            padded,
            in: fixture.textView
        )
        await drainMainQueue()
        let paddedY = fixture.scrollView.contentView.bounds.origin.y
        #expect(abs((unpaddedY - paddedY) - 36) < 1)

        let last = fixture.snapshot.items.last!
        fixture.coordinator.scheduleOutlineScrollRequest(
            MarkdownEditorScrollRequest(
                anchor: last.id,
                animated: false
            ),
            in: fixture.textView
        )
        await drainMainQueue()
        let maximumY = fixture.scrollView.clampedVerticalOrigin(
            for: .greatestFiniteMagnitude
        )
        let lastHeadingY = fixture.scrollView.contentView.bounds.origin.y
        #expect(lastHeadingY <= maximumY + 0.5)
        #expect(lastHeadingY > paddedY)
    }

    @Test("Document switching cancels a queued request")
    func documentSwitchCancelsPendingRequest() async {
        let fixture = OutlineNavigationFixture()
        let request = MarkdownEditorScrollRequest(
            anchor: fixture.snapshot.items[1].id,
            animated: false
        )
        fixture.coordinator.scheduleOutlineScrollRequest(
            request,
            in: fixture.textView
        )
        fixture.coordinator.prepareForOutlineDocumentSwitch(
            to: "next-document"
        )
        fixture.coordinator.documentId = "next-document"
        await drainMainQueue()

        #expect(fixture.scrollView.contentView.bounds.origin.y == 0)
        #expect(fixture.coordinator.pendingOutlineScrollRequest == nil)
        #expect(fixture.coordinator.lastHandledScrollRequestID != request.id)
    }

    @Test("Initial request waits for the first outline snapshot")
    func initialRequestWaitsForSnapshot() async {
        _ = NSApplication.shared
        let source = "# 初始标题"
        let stack = HeightBehaviorStack(
            viewport: NSSize(width: 400, height: 120)
        )
        let coordinator = NativeTextViewCoordinator(
            text: .constant(source),
            fontName: NSFont.systemFont(ofSize: 16).fontName,
            fontSize: 16,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.documentId = "initial-document"
        coordinator.textView = stack.textView
        let request = MarkdownEditorScrollRequest(
            anchor: MarkdownOutlineAnchor(
                documentID: "initial-document",
                revision: 1,
                utf16Location: 0
            ),
            animated: false
        )

        coordinator.scheduleOutlineScrollRequest(
            request,
            in: stack.textView
        )
        #expect(coordinator.lastHandledScrollRequestID == nil)

        _ = coordinator.rebuildTextStorageAndStyle(
            stack.textView,
            from: source,
            invalidateLayout: true
        )
        stack.textView.recalcOverscroll(for: stack.scrollView)
        coordinator.scheduleOutlineScrollRequest(
            request,
            in: stack.textView
        )
        await drainMainQueue()
        #expect(coordinator.lastHandledScrollRequestID == request.id)
    }

    @Test("Fits-content editors reject internal scroll requests")
    func fitsContentRejectsInternalScroll() async {
        let fixture = OutlineNavigationFixture()
        fixture.scrollView.fitsContent = true
        let request = MarkdownEditorScrollRequest(
            anchor: fixture.snapshot.items[1].id,
            animated: false
        )
        fixture.coordinator.scheduleOutlineScrollRequest(
            request,
            in: fixture.textView
        )
        await drainMainQueue()

        #expect(fixture.coordinator.lastHandledScrollRequestID == request.id)
        #expect(fixture.scrollView.contentView.bounds.origin.y == 0)
    }

    @Test("Active section follows viewport and deduplicates repeated events")
    func activeSectionTracking() async {
        let fixture = OutlineNavigationFixture()
        var received: [MarkdownOutlineAnchor?] = []
        fixture.coordinator.updateActiveOutlineHandler {
            received.append($0)
        }
        await drainMainQueue()
        #expect(received == [nil])

        let middle = fixture.snapshot.items[1]
        fixture.coordinator.scheduleOutlineScrollRequest(
            MarkdownEditorScrollRequest(
                anchor: middle.id,
                animated: false
            ),
            in: fixture.textView
        )
        await drainMainQueue(iterations: 3)
        #expect(received.last! == middle.id)

        let countAfterNavigation = received.count
        fixture.coordinator.scheduleActiveOutlineUpdate()
        fixture.coordinator.scheduleActiveOutlineUpdate()
        fixture.coordinator.scheduleActiveOutlineUpdate()
        await drainMainQueue()
        #expect(received.count == countAfterNavigation)

        fixture.scrollView.contentView.scroll(to: .zero)
        fixture.scrollView.reflectScrolledClipView(
            fixture.scrollView.contentView
        )
        fixture.coordinator.scheduleActiveOutlineUpdate()
        await drainMainQueue()
        #expect(received.last! == nil)

        let bottomY = fixture.scrollView.clampedVerticalOrigin(
            for: .greatestFiniteMagnitude
        )
        fixture.scrollView.contentView.scroll(
            to: NSPoint(x: 0, y: bottomY)
        )
        fixture.scrollView.reflectScrolledClipView(
            fixture.scrollView.contentView
        )
        fixture.coordinator.scheduleActiveOutlineUpdate()
        await drainMainQueue()
        #expect(received.last! == fixture.snapshot.items.last!.id)
    }
}

@MainActor
private struct OutlineNavigationFixture {
    let documentID = "outline-navigation"
    let source: String
    let scrollView: ClampedScrollView
    let textView: NativeTextView
    let coordinator: NativeTextViewCoordinator
    let snapshot: MarkdownOutlineSnapshot

    init() {
        _ = NSApplication.shared
        let intro = (0..<8).map { "开场第\($0)行" }
        let firstBody = (0..<24).map { "第一节正文第\($0)行" }
        let secondBody = (0..<24).map { "第二节正文第\($0)行" }
        source = (intro
            + ["# 第一节"]
            + firstBody
            + ["## 第二节"]
            + secondBody
            + ["# 最后一节", "结尾"]
        ).joined(separator: "\n")

        let stack = HeightBehaviorStack(
            viewport: NSSize(width: 500, height: 180)
        )
        scrollView = stack.scrollView
        textView = stack.textView
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = NSSize(width: 20, height: 20)
        let font = NSFont.systemFont(ofSize: 16)
        textView.font = font
        textView.baseFont = font

        coordinator = NativeTextViewCoordinator(
            text: .constant(source),
            fontName: font.fontName,
            fontSize: 16,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.documentId = documentID
        coordinator.textView = textView
        textView.delegate = coordinator
        _ = coordinator.rebuildTextStorageAndStyle(
            textView,
            from: source,
            invalidateLayout: true
        )
        textView.recalcOverscroll(for: scrollView)
        if let layoutManager = textView.textLayoutManager {
            layoutManager.ensureLayout(for: layoutManager.documentRange)
        }
        scrollView.clampToInsets()
        snapshot = coordinator.outlinePublisher.snapshot!
    }
}

@MainActor
private func drainMainQueue(iterations: Int = 2) async {
    for _ in 0..<iterations {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }
}

private final class OutlineFocusProbe: NSView {
    override var acceptsFirstResponder: Bool { true }
}
