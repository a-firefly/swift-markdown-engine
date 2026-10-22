import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("文档选区恢复", .serialized)
struct DocumentSelectionRestorationTests {
    private static var retainedWindows: [NSWindow] = []

    @Test("真实包装视图切换后恢复各自的 UTF-16 选区", arguments: [false, true])
    func restoresSelection(viewFirst: Bool) async throws {
        let sourceA = "第一篇 **加粗** 🧪\n\n继续编辑。"
        let sourceB = "second document"
        let (host, textView) = try await makeHost(sourceA, id: "A", viewFirst: viewFirst)
        let coordinator = try #require(textView.delegate as? NativeTextViewCoordinator)
        let selectionA = (sourceA as NSString).range(of: "加粗")
        textView.setSelectedRange(selectionA)
        try await show(sourceB, id: "B", in: host, viewFirst: viewFirst)
        #expect(textView.delegate === coordinator)
        let selectionB = NSRange(location: 2, length: 3)
        textView.setSelectedRange(selectionB)
        try await show(sourceA, id: "A", in: host, viewFirst: viewFirst)
        #expect(textView.selectedRange() == selectionA)
        try await show(sourceB, id: "B", in: host, viewFirst: viewFirst)
        #expect(textView.selectedRange() == selectionB)
    }

    @Test("相同正文的不同文档仍分别记忆光标")
    func identicalBodiesKeepDistinctCarets() async throws {
        let source = "identical source"
        let (host, textView) = try await makeHost(source, id: "A")
        textView.setSelectedRange(NSRange(location: 3, length: 0))
        try await show(source, id: "B", in: host)
        textView.setSelectedRange(NSRange(location: 8, length: 0))
        try await show(source, id: "A", in: host)
        #expect(textView.selectedRange() == NSRange(location: 3, length: 0))
        try await show(source, id: "B", in: host)
        #expect(textView.selectedRange() == NSRange(location: 8, length: 0))
    }

    @Test("长文渐进样式完成后仍保留切回时的深层选区")
    func progressiveDocumentKeepsSelection() async throws {
        let source = String(repeating: "中文 **加粗** 与 🧪 检查长文选区恢复。\n\n", count: 1_800)
        #expect(source.utf16.count >= 32_768)
        let (host, textView) = try await makeHost(source, id: "long", viewFirst: true)
        let selection = (source as NSString).range(of: "加粗", options: .backwards)
        textView.setSelectedRange(selection)
        try await show("short", id: "short", in: host, viewFirst: true)
        try await show(source, id: "long", in: host, viewFirst: true)
        let coordinator = try #require(textView.delegate as? NativeTextViewCoordinator)
        for _ in 0..<500 {
            if coordinator.progressiveStyleSession == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.progressiveStyleSession == nil)
        #expect(textView.selectedRange() == selection)
    }

    @Test("后台展示正文变化后不重放旧选区")
    func changedDisplayDropsSelection() async throws {
        let source = "caf\u{00E9} contents"
        let (host, textView) = try await makeHost(source, id: "A")
        textView.setSelectedRange(NSRange(location: 5, length: 4))
        try await show("B", id: "B", in: host)
        // Swift 规范等价比较相等，但 UTF-16 坐标已变化。
        let rewritten = "cafe\u{0301} contents"
        #expect(source == rewritten)
        try await show(rewritten, id: "A", in: host)
        #expect(textView.selectedRange() == NSRange(location: 0, length: 0))
    }

    @Test("退出保留集合的文档不再保存选区正文")
    func prunesUnretainedSelections() async throws {
        let (host, textView) = try await makeHost("source A", id: "A")
        textView.setSelectedRange(NSRange(location: 2, length: 2))
        host.rootView = NativeTextViewWrapper(
            text: .constant("source B"), documentId: "B", retainedScrollDocumentIds: ["B"]
        )
        try await waitForDocument("source B", id: "B", in: host)
        let coordinator = try #require(textView.delegate as? NativeTextViewCoordinator)
        #expect(coordinator.documentSelections["A"] == nil)
        try await show("source A", id: "A", in: host)
        #expect(textView.selectedRange() == NSRange(location: 0, length: 0))
    }

    private func makeHost(
        _ source: String, id: String, viewFirst: Bool = false
    ) async throws -> (NSHostingView<NativeTextViewWrapper>, NSTextView) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: NativeTextViewWrapper(
            text: .constant(source), documentId: id, viewFirst: viewFirst
        ))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = host
        window.layoutIfNeeded()
        Self.retainedWindows.append(window)
        try await waitForDocument(source, id: id, in: host)
        return (host, try #require(findTextView(host)))
    }

    private func show(
        _ source: String, id: String, in host: NSHostingView<NativeTextViewWrapper>,
        viewFirst: Bool = false
    ) async throws {
        host.rootView = NativeTextViewWrapper(
            text: .constant(source), documentId: id, viewFirst: viewFirst
        )
        try await waitForDocument(source, id: id, in: host)
    }

    private func waitForDocument(
        _ source: String, id: String, in host: NSHostingView<NativeTextViewWrapper>
    ) async throws {
        for _ in 0..<200 {
            if let textView = findTextView(host), textView.string == source,
               (textView.delegate as? NativeTextViewCoordinator)?.documentId == id {
                // 等待当前 SwiftUI 更新及其异步选区回调完成。
                try await Task.sleep(for: .milliseconds(20))
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("文档切换未在期限内完成")
    }

    private func findTextView(_ view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        return view.subviews.lazy.compactMap { findTextView($0) }.first
    }
}
