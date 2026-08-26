import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MarkdownEngine

@Suite("Markdown outline projection")
struct MarkdownOutlineProjectionTests {
    @Test("ATX H1-H6 preserve order, levels, and UTF-16 ranges")
    func levelsAndRanges() {
        let source = "# 一级\n## Two 😀\r\n###### 末"
        let entries = project(source)

        #expect(entries.map(\.level) == [1, 2, 6])
        #expect(entries.map(\.title) == ["一级", "Two 😀", "末"])
        let string = source as NSString
        #expect(
            string.substring(with: entries[1].contentRange)
                == "Two 😀"
        )
        #expect(
            entries[2].fullRange.location
                == string.range(of: "###### 末").location
        )
    }

    @Test("Only parser-recognized headings enter the outline")
    func respectsBlockParser() {
        let source = """
            # 可见
            #无空格
            ####### 七级
            ```
            ## 代码内
            ```
            > ## 引用内
            - ## 列表内
            """

        #expect(project(source).map(\.title) == ["可见"])
    }

    @Test("Inline Markdown projects to visible heading text")
    func visibleInlineText() {
        let source = """
            ## **安装** *指南* ~~删除~~ [接口](https://example.com) `swift build` [[项目|550E8400-E29B-41D4-A716-446655440000]] ![架构图](image.png) \\# $x$
            """
        let registry = ExtensionRegistry(
            extensions: [StrikethroughExtension()]
        )
        let entries = project(source, registry: registry)

        #expect(entries.count == 1)
        #expect(
            entries[0].title
                == "安装 指南 删除 接口 swift build 项目 架构图 # x"
        )
    }

    @Test("Empty visible heading uses the stable fallback")
    func emptyTitleFallback() {
        #expect(project("# \n## ![](image.png)").map(\.title) == [
            "无标题",
            "无标题",
        ])
    }

    @Test("Duplicate and skipped-level headings remain distinct")
    func duplicatesAndSkippedLevels() {
        let entries = project("## 重复\n#### 重复")

        #expect(entries.map(\.level) == [2, 4])
        #expect(entries.map(\.title) == ["重复", "重复"])
        #expect(entries[0].fullRange != entries[1].fullRange)
    }

    @Test("Incremental body edit rebases later heading anchors")
    func incrementalRebase() {
        let old = "# A\nbody\n## B"
        let insertion = " more"
        let location = (old as NSString).range(of: "\n## B").location
        let new = (old as NSString).replacingCharacters(
            in: NSRange(location: location, length: 0),
            with: insertion
        )
        let state = DocumentParseState()
        _ = state.tokens(for: old, edit: nil)
        let tokens = state.tokens(
            for: new,
            edit: ParseEditDescriptor(
                editedRange: NSRange(
                    location: location,
                    length: (insertion as NSString).length
                ),
                delta: (insertion as NSString).length
            )
        )
        let entries = MarkdownOutlineProjection.entries(
            in: new,
            tokens: tokens
        )

        #expect(entries.map(\.title) == ["A", "B"])
        #expect(
            entries[1].fullRange.location
                == (old as NSString).range(of: "## B").location
                    + (insertion as NSString).length
        )
    }

    private func project(
        _ source: String,
        registry: ExtensionRegistry = .empty
    ) -> [MarkdownOutlineEntry] {
        MarkdownOutlineProjection.entries(
            in: source,
            tokens: MarkdownTokenizer.parseTokensViaAST(
                in: source,
                registry: registry
            )
        )
    }
}

@Suite("Markdown outline snapshots")
struct MarkdownOutlinePublisherTests {
    @Test("Revision changes only when projected outline changes")
    func revisionDedupe() throws {
        var publisher = MarkdownOutlinePublisher()
        let firstEntry = MarkdownOutlineEntry(
            level: 1,
            title: "标题",
            fullRange: NSRange(location: 0, length: 4),
            contentRange: NSRange(location: 2, length: 2)
        )

        let firstResult = publisher.update(
            documentID: "A",
            entries: [firstEntry]
        )
        let first = try #require(firstResult)
        #expect(first.revision == 1)
        let identical = publisher.update(
            documentID: "A",
            entries: [firstEntry]
        )
        #expect(identical == nil)

        let changedResult = publisher.update(
            documentID: "A",
            entries: [MarkdownOutlineEntry(
                level: 2,
                title: "标题",
                fullRange: firstEntry.fullRange,
                contentRange: firstEntry.contentRange
            )]
        )
        let changed = try #require(changedResult)
        #expect(changed.revision == 2)

        let switchedResult = publisher.update(
            documentID: "B",
            entries: [firstEntry]
        )
        let switched = try #require(switchedResult)
        #expect(switched.revision == 1)
        #expect(switched.items[0].id.documentID == "B")
    }
}

@MainActor
@Suite("Native editor outline callback")
struct NativeEditorOutlineCallbackTests {
    @Test("Wrapper publishes snapshots and deduplicates cached parses")
    func wrapperCallback() async {
        let source = "# 标题\n正文"
        var received: [MarkdownOutlineSnapshot] = []
        let wrapper = NativeTextViewWrapper(
            text: .constant(source),
            documentId: "document-A",
            onOutlineChange: { received.append($0) }
        )
        let coordinator = wrapper.makeCoordinator()

        _ = coordinator.parsedDocument(for: source)
        await drainMainQueue()
        #expect(received.count == 1)
        #expect(received[0].documentID == "document-A")
        #expect(received[0].items.map(\.title) == ["标题"])

        _ = coordinator.parsedDocument(for: source)
        await drainMainQueue()
        #expect(received.count == 1)

        let changed = "# 新标题\n正文"
        coordinator.parseGeneration &+= 1
        _ = coordinator.parsedDocument(for: changed)
        await drainMainQueue()
        #expect(received.count == 2)
        #expect(received[1].revision == 2)
        #expect(received[1].items.map(\.title) == ["新标题"])
    }

    @Test("Same parsed text republishes under a switched document ID")
    func documentSwitchWithIdenticalText() async {
        let source = "# 相同"
        var received: [MarkdownOutlineSnapshot] = []
        let wrapper = NativeTextViewWrapper(
            text: .constant(source),
            documentId: "A",
            onOutlineChange: { received.append($0) }
        )
        let coordinator = wrapper.makeCoordinator()
        _ = coordinator.parsedDocument(for: source)
        await drainMainQueue()

        coordinator.documentId = "B"
        _ = coordinator.parsedDocument(for: source)
        await drainMainQueue()

        #expect(received.map(\.documentID) == ["A", "B"])
        #expect(received.map(\.revision) == [1, 1])
    }

    @Test("Marked text is held until input method composition commits")
    func markedTextDeferral() async {
        let source = "# pin"
        var received: [MarkdownOutlineSnapshot] = []
        let wrapper = NativeTextViewWrapper(
            text: .constant(source),
            documentId: "composition",
            onOutlineChange: { received.append($0) }
        )
        let coordinator = wrapper.makeCoordinator()
        let textView = MarkedTextReportingTextView()
        coordinator.textView = textView

        _ = coordinator.parsedDocument(for: source)
        await drainMainQueue()
        #expect(received.isEmpty)

        textView.reportsMarkedText = false
        _ = coordinator.parsedDocument(for: source)
        await drainMainQueue()
        #expect(received.count == 1)
        #expect(received[0].items.map(\.title) == ["pin"])
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }
}

private final class MarkedTextReportingTextView: NSTextView {
    var reportsMarkedText = true

    override func hasMarkedText() -> Bool {
        reportsMarkedText
    }
}
