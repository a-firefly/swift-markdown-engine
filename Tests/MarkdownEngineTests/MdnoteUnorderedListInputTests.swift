import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("mdnote unordered-list input")
struct MdnoteUnorderedListInputTests {
    private func makeEditor(
        text: String,
        configuration: MarkdownEditorConfiguration = MdnoteStyleSheet.default.editorConfiguration()
    ) -> (NativeTextView, NativeTextViewCoordinator) {
        _ = NSApplication.shared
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

    @Test("Enter inherits unordered marker and source indentation")
    func enterContinuesUnorderedItems() {
        for source in ["- item", "* item", "+ item", "  - item"] {
            let (textView, _) = makeEditor(text: source)
            let end = (source as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))

            textView.insertText("\n", replacementRange: NSRange(location: end, length: 0))

            let prefix = String(source.dropLast("item".count))
            #expect(textView.string == source + "\n" + prefix)
        }
    }

    @Test("Tab writes two spaces for the mdnote dialect")
    func tabUsesTwoSpaces() {
        let (textView, _) = makeEditor(text: "- item")
        textView.setSelectedRange(NSRange(location: 6, length: 0))

        textView.insertText("\t", replacementRange: NSRange(location: 6, length: 0))

        #expect(textView.string == "  - item")
        #expect(textView.selectedRange().location == 8)
    }

    @Test("a dash without marker whitespace remains ordinary text on Tab")
    func dashWithoutSpaceIsNotIndentedAsAList() {
        let (textView, _) = makeEditor(text: "-item")
        textView.setSelectedRange(NSRange(location: 5, length: 0))

        textView.insertText("\t", replacementRange: NSRange(location: 5, length: 0))

        #expect(textView.string == "-item\t")
    }

    @Test("empty asterisk and plus items exit through semantic list ranges")
    func otherEmptyMarkersExitList() {
        for source in ["* ", "+ "] {
            let (textView, coordinator) = makeEditor(text: source)
            textView.setSelectedRange(NSRange(location: 2, length: 0))

            textView.insertText("\n", replacementRange: NSRange(location: 2, length: 0))

            #expect(textView.string == "")
            #expect(coordinator.pendingTSMBlockExitSuppression?.removedPrefix == source)
        }
    }

    @Test("Shift-Tab removes one two-space mdnote level")
    func backtabUsesTwoSpaces() {
        let (textView, coordinator) = makeEditor(text: "    - item")
        textView.setSelectedRange(NSRange(location: 10, length: 0))

        let handled = coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertBacktab(_:)))

        #expect(handled)
        #expect(textView.string == "  - item")
        #expect(textView.selectedRange().location == 8)
    }

    @Test("Shift-Tab consumes the command at the top-level boundary")
    func backtabAtTopLevelDoesNotMutate() {
        let (textView, coordinator) = makeEditor(text: "- item")
        textView.setSelectedRange(NSRange(location: 6, length: 0))

        let handled = coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertBacktab(_:)))

        #expect(handled)
        #expect(textView.string == "- item")
    }

    @Test("the active maximum nesting level prevents a deeper Tab")
    func tabRespectsActiveMaximumNestingLevel() {
        var configuration = MdnoteStyleSheet.default.editorConfiguration()
        configuration.lists.maximumNestingLevel = 1
        let (textView, _) = makeEditor(text: "  - item", configuration: configuration)
        textView.setSelectedRange(NSRange(location: 8, length: 0))

        textView.insertText("\t", replacementRange: NSRange(location: 8, length: 0))

        #expect(textView.string == "  - item")
    }

    @Test("the upstream default keeps writing a tab")
    func upstreamDefaultKeepsTabIndentation() {
        let (textView, _) = makeEditor(text: "- item", configuration: .default)
        textView.setSelectedRange(NSRange(location: 6, length: 0))

        textView.insertText("\t", replacementRange: NSRange(location: 6, length: 0))

        #expect(textView.string == "\t- item")
    }
}
