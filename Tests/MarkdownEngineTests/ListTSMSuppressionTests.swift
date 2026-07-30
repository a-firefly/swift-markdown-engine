import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("Empty-list TSM reinsertion suppression")
struct ListTSMSuppressionTests {
    private func makeEditor(text: String) -> (NativeTextView, NativeTextViewCoordinator) {
        _ = NSApplication.shared
        let textView = NativeTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        textView.isEditable = true
        textView.configuration = .default
        let coordinator = NativeTextViewCoordinator(
            text: .constant(text),
            fontName: "SF Pro Text",
            fontSize: 14,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.textView = textView
        textView.delegate = coordinator
        textView.string = text
        coordinator.lastSyncedText = text
        coordinator.lastComputedStorage = text
        coordinator.previousDisplayLength = (text as NSString).length
        return (textView, coordinator)
    }

    @Test("empty unordered-list exit blocks the matching TSM prefix reinsertion")
    func emptyListExitBlocksTSMReinsertion() {
        let (textView, coordinator) = makeEditor(text: "- ")
        textView.setSelectedRange(NSRange(location: 2, length: 0))

        textView.insertText("\n", replacementRange: NSRange(location: 2, length: 0))

        #expect(textView.string == "")
        #expect(coordinator.pendingTSMBlockExitSuppression != nil)

        // Simulates NSTextInputContext's independent insertFixLenText channel.
        textView.insertText("- ", replacementRange: NSRange(location: 0, length: 0))

        #expect(textView.string == "")
        #expect(coordinator.pendingTSMBlockExitSuppression == nil)
    }

    @Test("nested list exit matches the complete removed prefix")
    func nestedListExitBlocksCompletePrefix() {
        let (textView, coordinator) = makeEditor(text: "  - ")
        textView.setSelectedRange(NSRange(location: 4, length: 0))

        textView.insertText("\n", replacementRange: NSRange(location: 4, length: 0))
        textView.insertText("  - ", replacementRange: NSRange(location: 0, length: 0))

        #expect(textView.string == "")
        #expect(coordinator.pendingTSMBlockExitSuppression == nil)
    }

    @Test("a nonmatching next edit is not swallowed")
    func ordinaryTypingIsNotBlocked() {
        let (textView, coordinator) = makeEditor(text: "- ")
        textView.setSelectedRange(NSRange(location: 2, length: 0))

        textView.insertText("\n", replacementRange: NSRange(location: 2, length: 0))
        textView.insertText("a", replacementRange: NSRange(location: 0, length: 0))

        #expect(textView.string == "a")
        #expect(coordinator.pendingTSMBlockExitSuppression == nil)
    }
}
