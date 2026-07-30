import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("mdnote list boundary deletion")
struct MdnoteListDeletionTests {
    @Test("Backspace at top-level content start removes the complete semantic prefix")
    func topLevelBackspace() {
        let cases = [
            ("- item", 2, "item"),
            ("* item", 2, "item"),
            ("12) item", 4, "item"),
            ("- [ ] task", 6, "task"),
            ("- [x] done", 6, "done"),
        ]

        for (source, caret, expected) in cases {
            let (textView, coordinator) = makeEditor(text: source)
            textView.setSelectedRange(NSRange(location: caret, length: 0))

            #expect(coordinator.textView(
                textView,
                doCommandBy: #selector(NSResponder.deleteBackward(_:))
            ), "source: \(source)")
            #expect(textView.string == expected, "source: \(source)")
            #expect(textView.selectedRange().location == 0, "source: \(source)")
        }
    }

    @Test("Backspace at nested content start removes one configured indent level")
    func nestedBackspace() {
        let cases = [
            ("  - item", 4, "- item", 2),
            ("  9. item", 5, "9. item", 3),
            ("  - [x] task", 8, "- [x] task", 6),
        ]

        for (source, caret, expected, expectedCaret) in cases {
            let (textView, coordinator) = makeEditor(text: source)
            textView.setSelectedRange(NSRange(location: caret, length: 0))

            #expect(coordinator.textView(
                textView,
                doCommandBy: #selector(NSResponder.deleteBackward(_:))
            ), "source: \(source)")
            #expect(textView.string == expected, "source: \(source)")
            #expect(textView.selectedRange().location == expectedCaret, "source: \(source)")
        }
    }

    @Test("Backspace exits empty unordered ordered and task items")
    func emptyItemBackspace() {
        for source in ["- ", "3. ", "- [ ] "] {
            let (textView, coordinator) = makeEditor(text: source)
            let end = (source as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))

            #expect(coordinator.textView(
                textView,
                doCommandBy: #selector(NSResponder.deleteBackward(_:))
            ), "source: \(source)")
            #expect(textView.string == "", "source: \(source)")
        }
    }

    @Test("Forward Delete joins the next list body and removes its complete prefix")
    func forwardDeleteJoinsNextItem() {
        let cases = [
            ("abc\n- item", 3, "abcitem"),
            ("abc\n12) item", 3, "abcitem"),
            ("abc\n- [ ] task", 3, "abctask"),
            ("abc\r\n- item", 3, "abcitem"),
        ]

        for (source, caret, expected) in cases {
            let (textView, coordinator) = makeEditor(text: source)
            textView.setSelectedRange(NSRange(location: caret, length: 0))

            #expect(coordinator.textView(
                textView,
                doCommandBy: #selector(NSResponder.deleteForward(_:))
            ), "source: \(source)")
            #expect(textView.string == expected, "source: \(source)")
            #expect(textView.selectedRange().location == caret, "source: \(source)")
        }
    }

    @Test("Forward Delete inside non-empty content remains an AppKit edit")
    func forwardDeleteInContentFallsThrough() {
        let (textView, coordinator) = makeEditor(text: "- item")
        textView.setSelectedRange(NSRange(location: 2, length: 0))

        #expect(!coordinator.textView(
            textView,
            doCommandBy: #selector(NSResponder.deleteForward(_:))
        ))
        #expect(textView.string == "- item")
    }

    @Test("Forward Delete at an empty item EOF is consumed without mutation")
    func forwardDeleteAtEmptyEOF() {
        for source in ["- ", "2. ", "- [ ] "] {
            let (textView, coordinator) = makeEditor(text: source)
            let end = (source as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))

            #expect(coordinator.textView(
                textView,
                doCommandBy: #selector(NSResponder.deleteForward(_:))
            ), "source: \(source)")
            #expect(textView.string == source)
        }
    }

    @Test("plain text and selected ranges are not intercepted")
    func nonBoundaryDeletionFallsThrough() {
        let (plainView, plainCoordinator) = makeEditor(text: "-item")
        plainView.setSelectedRange(NSRange(location: 1, length: 0))
        #expect(!plainCoordinator.textView(
            plainView,
            doCommandBy: #selector(NSResponder.deleteBackward(_:))
        ))

        let (selectedView, selectedCoordinator) = makeEditor(text: "- item")
        selectedView.setSelectedRange(NSRange(location: 2, length: 2))
        #expect(!selectedCoordinator.textView(
            selectedView,
            doCommandBy: #selector(NSResponder.deleteBackward(_:))
        ))
        #expect(selectedView.string == "- item")
    }

    @Test("disabling list helpers preserves default deletion")
    func helpersDisabled() {
        var configuration = MdnoteStyleSheet.default.editorConfiguration()
        configuration.lists.helpersEnabled = false
        let (textView, coordinator) = makeEditor(
            text: "- item",
            configuration: configuration
        )
        textView.setSelectedRange(NSRange(location: 2, length: 0))

        #expect(!coordinator.textView(
            textView,
            doCommandBy: #selector(NSResponder.deleteBackward(_:))
        ))
        #expect(textView.string == "- item")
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
        textView.allowsUndo = true
        textView.configuration = configuration
        textView.string = text
        let coordinator = NativeTextViewCoordinator(
            text: .constant(text),
            fontName: "SF Pro Text",
            fontSize: 15,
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
