import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("mdnote ordered lists")
struct MdnoteOrderedListTests {
    private var styleSheet: MdnoteStyleSheet { .default }
    private var fontName: String { NSFont.systemFont(ofSize: 15).fontName }

    @Test("AST preserves ordered numbers, delimiters, and source ranges")
    func astRanges() throws {
        let source = "1. first\n12) second"
        let items = try #require(DocumentAST.parse(source).compactMap { block -> [ListItem]? in
            if case .list(_, let items) = block { return items }
            return nil
        }.first)

        #expect(items.map(\.ordered) == [true, true])
        #expect(items.map(\.number) == [1, 12])
        #expect(items.map(\.marker) == [
            NSRange(location: 0, length: 2),
            NSRange(location: 9, length: 3),
        ])
        #expect(items.map { (source as NSString).substring(with: $0.marker) } == ["1.", "12)"])
    }

    @Test("top-level ordered item uses mdnote line height and hanging indent")
    func topLevelPresentation() throws {
        let source = "1. first"
        let presentation = resolve(source)
        let paragraph = try #require(effectiveParagraph(in: presentation.styledRanges, at: 0))
        let font = NSFont(name: fontName, size: styleSheet.metrics.bodyFontSize)
            ?? .systemFont(ofSize: styleSheet.metrics.bodyFontSize)
        let expectedFirstLineIndent = ("  " as NSString).size(withAttributes: [.font: font]).width
        let expectedWrappedIndent = ("  1. " as NSString).size(withAttributes: [.font: font]).width

        #expect(paragraph.minimumLineHeight == 27)
        #expect(paragraph.maximumLineHeight == 27)
        #expect(abs(paragraph.firstLineHeadIndent - expectedFirstLineIndent) < 0.01)
        #expect(abs(paragraph.headIndent - expectedWrappedIndent) < 0.01)
        #expect(presentation.decorations.isEmpty)
        #expect(presentation.interactionRegions == [InteractionRegion(
            kind: .listPrefix,
            range: NSRange(location: 0, length: 3)
        )])
        #expect(!isHidden(NSRange(location: 0, length: 2), in: presentation.styledRanges))
    }

    @Test("source-indented ordered item keeps literal indent and aligns wrapped lines")
    func nestedPresentation() throws {
        let source = "  12) nested content"
        let presentation = resolve(source)
        let paragraph = try #require(effectiveParagraph(in: presentation.styledRanges, at: 0))
        let font = NSFont(name: fontName, size: styleSheet.metrics.bodyFontSize)
            ?? .systemFont(ofSize: styleSheet.metrics.bodyFontSize)
        let expectedWrappedIndent = ("  12) " as NSString).size(withAttributes: [.font: font]).width

        #expect(paragraph.minimumLineHeight == 27)
        #expect(paragraph.firstLineHeadIndent == 0)
        #expect(abs(paragraph.headIndent - expectedWrappedIndent) < 0.01)
        #expect(!isHidden(NSRange(location: 2, length: 3), in: presentation.styledRanges))
    }

    @Test("Enter increments the number and preserves delimiter and indentation")
    func enterContinuesOrderedItems() {
        let cases = [
            ("3. item", "3. item\n4. "),
            ("8) item", "8) item\n9) "),
            ("  9. item", "  9. item\n  10. "),
        ]

        for (source, expected) in cases {
            let (textView, _) = makeEditor(text: source)
            let end = (source as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))

            textView.insertText("\n", replacementRange: NSRange(location: end, length: 0))

            #expect(textView.string == expected)
            #expect(textView.selectedRange().location == (expected as NSString).length)
        }
    }

    @Test("empty ordered item exits and blocks matching TSM reinsertion")
    func emptyItemExit() {
        let source = "3. "
        let (textView, coordinator) = makeEditor(text: source)
        textView.setSelectedRange(NSRange(location: 3, length: 0))

        textView.insertText("\n", replacementRange: NSRange(location: 3, length: 0))

        #expect(textView.string == "")
        #expect(coordinator.pendingTSMBlockExitSuppression?.removedPrefix == source)

        textView.insertText(source, replacementRange: NSRange(location: 0, length: 0))

        #expect(textView.string == "")
        #expect(coordinator.pendingTSMBlockExitSuppression == nil)
    }

    @Test("Tab and Shift-Tab write one two-space mdnote level")
    func indentationCommands() {
        let (indentedView, _) = makeEditor(text: "1. item")
        indentedView.setSelectedRange(NSRange(location: 7, length: 0))
        indentedView.insertText("\t", replacementRange: NSRange(location: 7, length: 0))

        #expect(indentedView.string == "  1. item")
        #expect(indentedView.selectedRange().location == 9)

        let (outdentedView, coordinator) = makeEditor(text: "    1. item")
        outdentedView.setSelectedRange(NSRange(location: 11, length: 0))
        let handled = coordinator.textView(
            outdentedView,
            doCommandBy: #selector(NSResponder.insertBacktab(_:))
        )

        #expect(handled)
        #expect(outdentedView.string == "  1. item")
        #expect(outdentedView.selectedRange().location == 9)
    }

    private func makeEditor(
        text: String
    ) -> (NativeTextView, NativeTextViewCoordinator) {
        _ = NSApplication.shared
        let configuration = styleSheet.editorConfiguration()
        let textView = NativeTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        textView.isEditable = true
        textView.configuration = configuration
        let coordinator = NativeTextViewCoordinator(
            text: .constant(text),
            fontName: "SF Pro Text",
            fontSize: 14,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.configuration = configuration
        coordinator.textView = textView
        textView.delegate = coordinator
        textView.string = text
        coordinator.lastSyncedText = text
        coordinator.lastComputedStorage = text
        coordinator.previousDisplayLength = (text as NSString).length
        return (textView, coordinator)
    }

    private func resolve(_ source: String) -> MarkdownPresentation {
        MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: -1,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )
    }

    private func effectiveParagraph(
        in ranges: [StyledRange],
        at location: Int
    ) -> NSParagraphStyle? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let paragraph = styledRange.attributes[.paragraphStyle] as? NSParagraphStyle else {
                return result
            }
            return paragraph
        }
    }

    private func isHidden(_ range: NSRange, in styledRanges: [StyledRange]) -> Bool {
        styledRanges.contains { styledRange in
            guard NSIntersectionRange(range, styledRange.range).length > 0,
                  let color = styledRange.attributes[.foregroundColor] as? NSColor else {
                return false
            }
            return color.isEqual(NSColor.clear)
        }
    }
}
