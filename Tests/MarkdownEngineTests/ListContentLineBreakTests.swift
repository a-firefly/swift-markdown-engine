import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("List content line breaks")
struct ListContentLineBreakTests {
    @Test("Shift-Enter recognizes both macOS command routes")
    func recognizesAppKitCommandRoutes() {
        #expect(MarkdownLists.isContentLineBreakCommand(
            #selector(NSResponder.insertLineBreak(_:)),
            modifierFlags: []
        ))
        #expect(MarkdownLists.isContentLineBreakCommand(
            #selector(NSResponder.insertNewline(_:)),
            modifierFlags: [.shift]
        ))
        #expect(MarkdownLists.isContentLineBreakCommand(
            #selector(NSResponder.insertNewline(_:)),
            modifierFlags: [.shift, .capsLock, .numericPad]
        ))
        #expect(!MarkdownLists.isContentLineBreakCommand(
            #selector(NSResponder.insertNewline(_:)),
            modifierFlags: []
        ))
        #expect(!MarkdownLists.isContentLineBreakCommand(
            #selector(NSResponder.insertNewline(_:)),
            modifierFlags: [.command, .shift]
        ))
    }

    @Test("A real Shift-Enter key event inserts a content line")
    func handlesShiftEnterKeyEvent() throws {
        let source = "- item"
        let expected = "- item\n  "
        let (textView, _) = makeEditor(text: source)
        textView.setSelectedRange(NSRange(
            location: (source as NSString).length,
            length: 0
        ))
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.shift],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36
        ))

        textView.keyDown(with: event)

        #expect(textView.string == expected)
        #expect(textView.selectedRange().location == (expected as NSString).length)
    }

    @Test("Shift-Enter aligns unordered, ordered, and task continuations")
    func insertsAlignedContinuation() {
        let cases = [
            ("- item", "- item\n  "),
            ("12. item", "12. item\n    "),
            ("- [ ] task", "- [ ] task\n      "),
            ("  * nested", "  * nested\n    "),
        ]

        for (source, expected) in cases {
            let (textView, coordinator) = makeEditor(text: source)
            let end = (source as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))

            let handled = coordinator.textView(
                textView,
                doCommandBy: #selector(NSResponder.insertLineBreak(_:))
            )

            #expect(handled)
            #expect(textView.string == expected)
            #expect(textView.selectedRange().location == (expected as NSString).length)
        }
    }

    @Test("Continuation text shares the list item's visual content column")
    func alignsContinuationPresentation() throws {
        let cases = [
            ("- 支持无序列表\n  列表内换行", "列表内换行"),
            ("1. hello\n   world", "world"),
            ("- [ ] 测试列表内\n      全面覆盖", "全面覆盖"),
        ]
        let styleSheet = MdnoteStyleSheet.default
        let font = NSFont(
            name: NSFont.systemFont(ofSize: 15).fontName,
            size: styleSheet.metrics.bodyFontSize
        ) ?? .systemFont(ofSize: styleSheet.metrics.bodyFontSize)

        for (source, continuationContent) in cases {
            let continuationContentLocation = (source as NSString)
                .range(of: continuationContent)
                .location
            let presentation = MarkdownPresentationResolver.resolve(
                text: source,
                fontName: font.fontName,
                fontSize: styleSheet.metrics.bodyFontSize,
                caretLocation: -1,
                wikiLinkIDProvider: { _ in nil },
                scopedRanges: nil,
                precomputedBlocks: nil,
                configuration: styleSheet.editorConfiguration()
            )
            let itemParagraph = try #require(effectiveParagraph(
                in: presentation.styledRanges,
                at: 0
            ))
            let continuationParagraph = try #require(effectiveParagraph(
                in: presentation.styledRanges,
                at: continuationContentLocation
            ))
            let continuationLine = (source as NSString).lineRange(
                for: NSRange(location: continuationContentLocation, length: 0)
            )
            let prefixLength = continuationContentLocation
                - continuationLine.location
            let prefix = (source as NSString).substring(with: NSRange(
                location: continuationLine.location,
                length: prefixLength
            ))
            let prefixWidth = (prefix as NSString).size(
                withAttributes: [.font: font]
            ).width

            #expect(abs(
                continuationParagraph.firstLineHeadIndent
                    + prefixWidth
                    - itemParagraph.headIndent
            ) < 0.01)
            #expect(abs(
                continuationParagraph.headIndent
                    - itemParagraph.headIndent
            ) < 0.01)

            let scopedPresentation = MarkdownPresentationResolver.resolve(
                text: source,
                fontName: font.fontName,
                fontSize: styleSheet.metrics.bodyFontSize,
                caretLocation: continuationContentLocation,
                wikiLinkIDProvider: { _ in nil },
                scopedRanges: [continuationLine],
                precomputedBlocks: nil,
                configuration: styleSheet.editorConfiguration()
            )
            let scopedParagraph = try #require(effectiveParagraph(
                in: scopedPresentation.styledRanges,
                at: continuationContentLocation
            ))
            #expect(abs(
                scopedParagraph.firstLineHeadIndent
                    + prefixWidth
                    - itemParagraph.headIndent
            ) < 0.01)
        }
    }

    @Test("Enter on a continuation creates the next sibling item")
    func enterAfterContinuationCreatesSibling() {
        let cases = [
            ("- item\n  detail", "- item\n  detail\n- "),
            ("3. item\n   detail", "3. item\n   detail\n4. "),
            ("- [x] done\n      detail", "- [x] done\n      detail\n- [ ] "),
        ]

        for (source, expected) in cases {
            let (textView, _) = makeEditor(text: source)
            let end = (source as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))

            textView.insertText(
                "\n",
                replacementRange: NSRange(location: end, length: 0)
            )

            #expect(textView.string == expected)
            #expect(textView.selectedRange().location == (expected as NSString).length)
        }
    }

    @Test("Shift-Enter splits text and replaces a selection in one edit")
    func splitsAndReplacesSelection() {
        let (splitView, splitCoordinator) = makeEditor(text: "- beforeafter")
        splitView.setSelectedRange(NSRange(location: 8, length: 0))

        #expect(splitCoordinator.textView(
            splitView,
            doCommandBy: #selector(NSResponder.insertLineBreak(_:))
        ))
        #expect(splitView.string == "- before\n  after")
        #expect(splitView.selectedRange() == NSRange(location: 11, length: 0))

        let (selectionView, selectionCoordinator) = makeEditor(text: "- before after")
        selectionView.setSelectedRange(NSRange(location: 2, length: 6))

        #expect(selectionCoordinator.textView(
            selectionView,
            doCommandBy: #selector(NSResponder.insertLineBreak(_:))
        ))
        #expect(selectionView.string == "- \n   after")
        #expect(selectionView.selectedRange() == NSRange(location: 5, length: 0))
    }

    @Test("Shift-Enter outside lists preserves AppKit default handling")
    func ignoresOrdinaryText() {
        let (textView, coordinator) = makeEditor(text: "plain")
        textView.setSelectedRange(NSRange(location: 5, length: 0))

        let handled = coordinator.textView(
            textView,
            doCommandBy: #selector(NSResponder.insertLineBreak(_:))
        )

        #expect(!handled)
        #expect(textView.string == "plain")
    }

    @Test("Tab on continuation remains an ordinary text edit")
    func tabDoesNotIndentOwningItem() {
        let source = "- item\n  detail"
        let (textView, _) = makeEditor(text: source)
        let end = (source as NSString).length
        textView.setSelectedRange(NSRange(location: end, length: 0))

        textView.insertText(
            "\t",
            replacementRange: NSRange(location: end, length: 0)
        )

        #expect(textView.string == source + "\t")
    }

    private func makeEditor(
        text: String
    ) -> (NativeTextView, NativeTextViewCoordinator) {
        _ = NSApplication.shared
        let configuration = MdnoteStyleSheet.default.editorConfiguration()
        let textView = NativeTextView(
            frame: NSRect(x: 0, y: 0, width: 800, height: 600)
        )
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

    private func effectiveParagraph(
        in ranges: [StyledRange],
        at location: Int
    ) -> NSParagraphStyle? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let paragraph = styledRange.attributes[.paragraphStyle]
                    as? NSParagraphStyle else {
                return result
            }
            return paragraph
        }
    }
}
