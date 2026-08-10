import AppKit
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("宽表格视口覆盖层")
struct WideTableOverlayViewportTests {
    @Test("视口位于高表格中段时仍能找到表格锚点")
    func findsAnchorWhenViewportIntersectsTableTail() {
        let text = NSMutableAttributedString(
            string: String(repeating: "x", count: 1_200)
        )
        let anchorRange = NSRange(location: 100, length: 1)
        let tableRange = NSRange(location: 100, length: 900)
        text.addAttributes([
            .scrollableBlockSourceID: 42,
            .scrollableBlockFullRange: NSValue(range: tableRange)
        ], range: anchorRange)

        let candidates = WideTableOverlayIndex.candidates(
            in: text,
            intersecting: NSRange(location: 760, length: 80)
        )

        #expect(candidates == [WideTableOverlayCandidate(
            sourceID: 42,
            anchorRange: anchorRange,
            fullRange: tableRange
        )])
    }

    @Test("连续滚动通知复用同一个逐帧更新任务")
    func repeatedUpdatesAreThrottledInsteadOfDebounced() {
        let textView = NativeTextView(frame: .zero)

        textView.updateWideTableOverlays()
        let first = textView.wideTableOverlayUpdateWorkItem
        textView.updateWideTableOverlays()
        let second = textView.wideTableOverlayUpdateWorkItem

        #expect(first != nil)
        #expect(first === second)
        textView.removeAllWideTableOverlays()
    }
}
