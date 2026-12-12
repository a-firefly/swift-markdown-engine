import AppKit
import Darwin
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("升级长文性能基线", .serialized)
struct UpgradePerformanceTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MDE_UPGRADE_BENCHMARK"] == "1"))
    func standardMixedDocument() async throws {
        _ = NSApplication.shared
        let clock = ContinuousClock()
        let paragraphCount = max(1, Int(ProcessInfo.processInfo.environment["MDE_UPGRADE_PARAGRAPHS"] ?? "10000") ?? 10_000)
        let source = (0..<paragraphCount).map { index -> String in
            switch index % 6 {
            case 0:
                return "第 \(index) 段中文正文：确认负责人、完成时间和下一步安排。"
            case 1:
                return "第 \(index) 段 **加粗与 *嵌套斜体***、`inline code` 和 [链接](https://example.com/\(index))。"
            case 2:
                return "> 第 \(index) 段引用正文，保留原始 Markdown 和中文输入。"
            case 3:
                return "- 第 \(index) 段列表\n  - 嵌套项目\n- [ ] 待办事项\n- [x] 已完成"
            case 4:
                return "```swift\n" + (0..<20).map { "let value\($0) = \(index + $0)" }.joined(separator: "\n") + "\n```"
            default:
                return "| 编号 | 模块 | 类型 | 职责 | 备注 | 状态 | 输入 | 输出 |\n|---|---|---|---|---|---|---|---|\n| \(index) | 引擎 | AST | 布局 | 基线 | 完成 | 原文 | 视图 |"
            }
        }.joined(separator: "\n\n")
        var stored = source
        let started = clock.now
        let editor = NativeTextViewWrapper(
            text: Binding(get: { stored }, set: { stored = $0 }),
            configuration: MdnoteStyleSheet.default.editorConfiguration(),
            fontSize: 15,
            documentId: "upgrade-benchmark",
            isEditable: true
        )
        let host = NSHostingView(rootView: editor.frame(width: 1000, height: 800))
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = host
        window.layoutIfNeeded()
        Self.retainedWindows.append(window)
        let textView = try #require(findTextView(host))
        let coordinator = try #require(textView.delegate as? NativeTextViewCoordinator)
        let firstScreen = milliseconds(started.duration(to: clock.now))
        let deadline = clock.now + .seconds(120)
        while coordinator.progressiveStyleSession != nil, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.progressiveStyleSession == nil)
        #expect(textView.string == source)
        let complete = milliseconds(started.duration(to: clock.now))
        // 同机对照时显式设置门槛；普通单测不受机器速度影响。
        if let limit = ProcessInfo.processInfo.environment["MDE_UPGRADE_MAX_COMPLETE_MS"].flatMap(Double.init) {
            #expect(complete <= limit, "长文后台完成耗时超过同机回归门槛")
        }
        let scrollView = try #require(textView.enclosingScrollView)
        let maximumY = max(0, (scrollView.documentView?.bounds.height ?? 0) - scrollView.contentView.bounds.height)
        var scrollTimes: [Double] = []
        for fraction in stride(from: 0.05, through: 0.95, by: 0.05) {
            let scrollStart = clock.now
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: maximumY * fraction))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            scrollTimes.append(milliseconds(scrollStart.duration(to: clock.now)))
            try await Task.sleep(for: .milliseconds(10))
        }
        func insertSample(at location: Int) async -> [Double] {
            // 持有独立的 UTF-8 快照。TextKit 暴露的 NSString 可能仍指向编辑中的存储。
            let initial = String(decoding: Array(textView.string.utf8), as: UTF8.self) as NSString
            textView.setSelectedRange(NSRange(location: location, length: 0))
            var times: [Double] = []
            for _ in 0..<30 {
                let editStart = clock.now
                textView.insertText("字", replacementRange: textView.selectedRange())
                times.append(milliseconds(editStart.duration(to: clock.now)))
                await Task.yield()
            }
            let expected = initial.replacingCharacters(
                in: NSRange(location: location, length: 0),
                with: String(repeating: "字", count: 30)
            )
            let actual = textView.string
            let matches = actual == expected
            #expect(matches, "位置 \(location)，预期 UTF-16 长度 \(expected.utf16.count)，实际 \(actual.utf16.count)")
            return times
        }
        let edits = await insertSample(at: 5)
        for (label, index) in [("middle", paragraphCount / 2), ("end", paragraphCount - 1)] {
            let paragraph = index - index % 6
            let marker = "第 \(paragraph) 段中文正文"
            let range = (textView.string as NSString).range(of: marker)
            // 小于六段的冒烟样本可能已经在文首插字，找不到原标记。
            if range.location != NSNotFound {
                let times = await insertSample(at: NSMaxRange(range))
                print("UPGRADE_EDIT position=\(label) paragraphs=\(paragraphCount) p50_ms=\(percentile(times, 0.5)) p95_ms=\(percentile(times, 0.95))")
            }
        }
        let switchStart = clock.now
        coordinator.rebuildTextStorageAndStyle(textView, from: "短文档", invalidateLayout: true)
        let switchToShort = milliseconds(switchStart.duration(to: clock.now))
        let returnStart = clock.now
        coordinator.rebuildTextStorageAndStyle(
            textView, from: source, invalidateLayout: true, performanceDocumentID: "upgrade-benchmark"
        )
        let returnFirstScreen = milliseconds(returnStart.duration(to: clock.now))
        let returnDeadline = clock.now + .seconds(120)
        while coordinator.progressiveStyleSession != nil, clock.now < returnDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let initialRSS = residentBytes()
        let soak = Int(ProcessInfo.processInfo.environment["MDE_UPGRADE_SOAK_SECONDS"] ?? "0") ?? 0
        let soakEnd = clock.now + .seconds(soak)
        var memory: [UInt64] = [initialRSS]
        while clock.now < soakEnd {
            try await Task.sleep(for: .seconds(min(10, soak)))
            let offset = maximumY * (memory.count.isMultiple(of: 2) ? 0.2 : 0.8)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            memory.append(residentBytes())
        }
        print("UPGRADE_BENCHMARK bytes=\(source.utf8.count) paragraphs=\(paragraphCount) first_ms=\(firstScreen) complete_ms=\(complete) edit_p50_ms=\(percentile(edits, 0.5)) edit_p95_ms=\(percentile(edits, 0.95)) scroll_p95_ms=\(percentile(scrollTimes, 0.95)) switch_short_ms=\(switchToShort) return_first_ms=\(returnFirstScreen) rss_start=\(initialRSS) rss_end=\(memory.last ?? 0) rss_peak=\(memory.max() ?? 0) soak_seconds=\(soak)")
    }

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private func percentile(_ values: [Double], _ fraction: Double) -> Double {
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * fraction))]
    }

    private func residentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(info.resident_size) : 0
    }

    private func findTextView(_ view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        return view.subviews.lazy.compactMap { findTextView($0) }.first
    }
}
