import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("mdnote AST blockquotes")
struct MdnoteBlockquoteTests {
    private var styleSheet: MdnoteStyleSheet { .default }
    private var fontName: String { NSFont.systemFont(ofSize: 15).fontName }

    @Test("AST preserves indentation marker prefix content and nesting ranges")
    func semanticLineRanges() throws {
        let source = "> quote\n  > > nested\n>>>deep"
        let block = try #require(DocumentAST.parse(source).first)
        guard case .blockquote(_, let lines, _) = block else {
            Issue.record("expected blockquote AST")
            return
        }

        #expect(lines == [
            BlockquoteLine(
                range: NSRange(location: 0, length: 8),
                indentationRange: NSRange(location: 0, length: 0),
                markerRange: NSRange(location: 0, length: 1),
                prefixRange: NSRange(location: 0, length: 2),
                contentRange: NSRange(location: 2, length: 5),
                level: 1
            ),
            BlockquoteLine(
                range: NSRange(location: 8, length: 13),
                indentationRange: NSRange(location: 8, length: 2),
                markerRange: NSRange(location: 10, length: 3),
                prefixRange: NSRange(location: 8, length: 6),
                contentRange: NSRange(location: 14, length: 6),
                level: 2
            ),
            BlockquoteLine(
                range: NSRange(location: 21, length: 7),
                indentationRange: NSRange(location: 21, length: 0),
                markerRange: NSRange(location: 21, length: 3),
                prefixRange: NSRange(location: 21, length: 3),
                contentRange: NSRange(location: 24, length: 4),
                level: 3
            ),
        ])
    }

    @Test("mdnote quote presentation uses fixed metrics italic text and AST decoration")
    func presentation() throws {
        let source = "> quoted"
        let presentation = resolve(source, caret: -1)
        let paragraph: NSParagraphStyle = try #require(
            effectiveAttribute(.paragraphStyle, at: 0, in: presentation)
        )
        let font: NSFont = try #require(
            effectiveAttribute(.font, at: 2, in: presentation)
        )
        let color: NSColor = try #require(
            effectiveAttribute(.foregroundColor, at: 2, in: presentation)
        )
        let hiddenFont: NSFont = try #require(
            effectiveAttribute(.font, at: 0, in: presentation)
        )

        #expect(paragraph.minimumLineHeight == 27)
        #expect(paragraph.maximumLineHeight == 27)
        #expect(paragraph.firstLineHeadIndent == 27)
        #expect(paragraph.headIndent == 27)
        #expect(font.fontDescriptor.symbolicTraits.contains(.italic))
        #expect(color == styleSheet.theme.blockquoteText)
        #expect(hiddenFont.pointSize == styleSheet.behavior.hiddenMarkerFontSize)
        #expect(styleSheet.editorConfiguration().blockquote.barWidth == 3)
        #expect(styleSheet.editorConfiguration().blockquote.barColor == styleSheet.theme.blockquoteBar)
        #expect(presentation.decorations.contains {
            $0.kind == .blockquote(level: 1)
                && $0.range == NSRange(location: 0, length: 8)
        })
    }

    @Test("active quote marker reveals without losing its semantic bar")
    func activeMarker() throws {
        let presentation = resolve("> quote", caret: 0)
        let color: NSColor = try #require(
            effectiveAttribute(.foregroundColor, at: 0, in: presentation)
        )
        #expect(color == styleSheet.theme.syntaxMarker)
        #expect(presentation.decorations.contains {
            $0.kind == .blockquote(level: 1)
        })
    }

    @Test("mdnote disables AppKit spelling callbacks during rapid quote typing")
    func spellingDisabled() {
        let policy = styleSheet.editorConfiguration().spellChecking

        #expect(!policy.continuousSpellChecking)
        #expect(!policy.grammarChecking)
        #expect(!policy.automaticSpellingCorrection)
    }

    @Test("rapid quote typing keeps the text view as first responder")
    func rapidTypingKeepsFocus() throws {
        let (textView, _) = makeEditor(text: "")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = textView
        #expect(window.makeFirstResponder(textView))

        for character in "> asdas" {
            textView.insertText(
                String(character),
                replacementRange: textView.selectedRange()
            )
            #expect(window.firstResponder === textView)
        }

        #expect(textView.string == "> asdas")
    }

    @Test("Enter continues semantic quote prefixes and preserves nested source form")
    func enterContinuesQuote() {
        let cases = [
            ("> quote", "> quote\n> "),
            ("> hello `s`", "> hello `s`\n> "),
            ("  > > quote", "  > > quote\n  > > "),
            (">>>quote", ">>>quote\n>>> "),
        ]

        for (source, expected) in cases {
            let (textView, coordinator) = makeEditor(text: source)
            let end = (source as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))

            #expect(!coordinator.textView(
                textView,
                shouldChangeTextIn: NSRange(location: end, length: 0),
                replacementString: "\n"
            ), "source: \(source)")
            #expect(textView.string == expected, "source: \(source)")
            #expect(textView.selectedRange().location == (expected as NSString).length)
        }
    }

    @Test("Enter on an empty quote exits once through the semantic prefix")
    func emptyQuoteExit() {
        for source in ["> ", "  > > ", ">>>"] {
            let (textView, coordinator) = makeEditor(text: source)
            let end = (source as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))

            #expect(!coordinator.textView(
                textView,
                shouldChangeTextIn: NSRange(location: end, length: 0),
                replacementString: "\n"
            ), "source: \(source)")
            #expect(textView.string == "", "source: \(source)")
        }
    }

    @Test("blockquote helpers can be disabled without disabling presentation")
    func helpersDisabled() {
        var configuration = styleSheet.editorConfiguration()
        configuration.blockquote.helpersEnabled = false
        let (textView, coordinator) = makeEditor(
            text: "> quote",
            configuration: configuration
        )
        coordinator.rebuildTextStorageAndStyle(textView, from: textView.string)
        let end = (textView.string as NSString).length

        #expect(coordinator.textView(
            textView,
            shouldChangeTextIn: NSRange(location: end, length: 0),
            replacementString: "\n"
        ))
        #expect(textView.string == "> quote")
        #expect(textView.presentationInteractionRegions.isEmpty)
        #expect(textView.textStorage?.attribute(
            .blockquoteLevel,
            at: 0,
            effectiveRange: nil
        ) as? Int == 1)
    }

    @Test("blockquote formatting removes the complete AST prefix")
    func formattingRemovesSemanticPrefix() {
        let source = "  > > quote"
        let (textView, coordinator) = makeEditor(text: source)
        textView.setSelectedRange(NSRange(location: 8, length: 0))

        coordinator.didMarkdownBlockquote(nil)

        #expect(textView.string == "quote")
        #expect(textView.selectedRange().location == 2)
    }

    private func resolve(_ source: String, caret: Int) -> MarkdownPresentation {
        MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: caret,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )
    }

    private func effectiveAttribute<T>(
        _ key: NSAttributedString.Key,
        at location: Int,
        in presentation: MarkdownPresentation
    ) -> T? {
        var result: T?
        for (range, attributes) in presentation.styledRanges
            where NSLocationInRange(location, range) {
            if let value = attributes[key] as? T {
                result = value
            }
        }
        return result
    }

    private func makeEditor(
        text: String,
        configuration: MarkdownEditorConfiguration = MdnoteStyleSheet.default.editorConfiguration()
    ) -> (NativeTextView, NativeTextViewCoordinator) {
        _ = NSApplication.shared
        let textView = NativeTextView(
            frame: NSRect(x: 0, y: 0, width: 800, height: 600)
        )
        textView.isEditable = true
        textView.configuration = configuration
        textView.string = text
        let coordinator = NativeTextViewCoordinator(
            text: .constant(text),
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.configuration = configuration
        coordinator.textView = textView
        textView.delegate = coordinator
        coordinator.lastSyncedText = text
        coordinator.lastComputedStorage = text
        coordinator.previousDisplayLength = (text as NSString).length
        return (textView, coordinator)
    }
}
