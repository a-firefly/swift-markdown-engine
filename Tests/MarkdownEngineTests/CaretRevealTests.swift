import AppKit
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("Caret reveal after line-break edits")
struct CaretRevealTests {
    @Test("plain character edits do not schedule a second reveal")
    func ordinaryTypingSkipsPostLayoutReveal() {
        let stack = HeightBehaviorStack(viewport: NSSize(width: 320, height: 100))
        stack.textView.string = "ab"
        stack.textView.setSelectedRange(NSRange(location: 2, length: 0))

        #expect(!stack.textView.revealCaretAfterLineBreakEdit(
            in: NSRange(location: 1, length: 1)
        ))
    }

    @Test("a newline at the old scroll limit reveals the new caret line")
    func newlineAtViewportBottom() throws {
        let stack = HeightBehaviorStack(viewport: NSSize(width: 320, height: 100))
        let textView = stack.textView
        let font = NSFont.systemFont(ofSize: 15)
        textView.font = font
        textView.baseFont = font
        textView.string = (0..<20).map { "line \($0)" }.joined(separator: "\n")
        if let tlm = textView.textLayoutManager {
            tlm.ensureLayout(for: tlm.documentRange)
        }
        textView.recalcOverscroll(for: stack.scrollView)
        let oldEnd = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: oldEnd, length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
        let oldOriginY = stack.scrollView.contentView.bounds.origin.y

        textView.insertText("\n", replacementRange: textView.selectedRange())
        textView.recalcOverscroll(for: stack.scrollView, debugTag: "test-newline")
        stack.scrollView.clampToInsets()

        #expect(textView.revealCaretAfterLineBreakEdit(
            in: NSRange(location: oldEnd, length: 1)
        ))
        let caretRect = try #require(caretLineRect(in: textView))
        let visible = stack.scrollView.contentView.bounds
        let caretInDocument = caretRect.offsetBy(dx: 0, dy: textView.frame.origin.y)

        #expect(visible.origin.y >= oldOriginY)
        #expect(caretInDocument.maxY <= visible.maxY + 0.5)
        #expect(caretInDocument.minY >= visible.minY - 0.5)
    }

    private func caretLineRect(in textView: NativeTextView) -> CGRect? {
        guard let tlm = textView.textLayoutManager,
              let tcm = tlm.textContentManager else { return nil }
        let documentLength = (textView.string as NSString).length
        for offset in [textView.selectedRange().location, max(0, documentLength - 1)] {
            guard let location = tcm.location(
                tlm.documentRange.location,
                offsetBy: min(offset, documentLength)
            ) else { continue }
            let range = NSTextRange(location: location)
            tlm.ensureLayout(for: range)
            var rect: CGRect?
            tlm.enumerateTextSegments(
                in: range,
                type: .standard,
                options: .middleFragmentsExcluded
            ) { _, frame, _, _ in
                guard frame.height > 0 else { return true }
                rect = frame
                return false
            }
            if let rect { return rect }
        }
        return nil
    }
}
