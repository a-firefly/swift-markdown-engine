import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("长文档渐进样式")
struct ProgressiveStylingTests {
    private let wideTable = """
    | 模块 | 类型 | 职责 | 备注 | 状态 | 输入 | 输出 | 测试 |
    | --- | --- | --- | --- | --- | --- | --- | --- |
    | MarkdownEngine | NativeTextView | 文档编辑与布局 | 长文档表格样例 | 完成 | Markdown | TextKit | 通过 |
    | MarkdownStyler | Renderer | 样式生成 | 渐进样式样例 | 完成 | AST | Attributes | 通过 |
    | WideTableOverlay | AppKit | 宽表格展示 | 横向滚动样例 | 完成 | Image | Overlay | 通过 |
    | BottomOverscroll | Policy | 尾部留白 | 滚动锚点样例 | 完成 | Height | Offset | 通过 |
    """

    private func makeEditor(
        text: String,
        documentID: String
    ) -> (NativeTextView, NativeTextViewCoordinator) {
        let textView = NativeTextView(frame: .zero)
        let coordinator = NativeTextViewCoordinator(
            text: .constant(text),
            fontName: NSFont.systemFont(ofSize: 15).fontName,
            fontSize: 15,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.documentId = documentID
        coordinator.textView = textView
        return (textView, coordinator)
    }

    @Test("首屏先返回，随后分段补齐尾部自动链接")
    func progressivelyStylesTheTail() async throws {
        let source = (0..<1_200).map {
            "第\($0)段正文 https://example.com/\($0)"
        }.joined(separator: "\n")
        let documentID = "progressive-document"
        let (textView, coordinator) = makeEditor(
            text: source,
            documentID: documentID
        )
        let tailURL = "https://example.com/1199"
        let tailRange = (source as NSString).range(of: tailURL)

        let progressive = coordinator.rebuildTextStorageAndStyle(
            textView,
            from: source,
            invalidateLayout: true,
            performanceDocumentID: documentID
        )

        #expect(progressive)
        #expect(textView.textStorage?.attribute(
            .link,
            at: tailRange.location,
            effectiveRange: nil
        ) == nil)

        for _ in 0..<300 where coordinator.progressiveStyleSession != nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(coordinator.progressiveStyleSession == nil)
        #expect(textView.textStorage?.attribute(
            .link,
            at: tailRange.location,
            effectiveRange: nil
        ) != nil)
    }

    @MainActor
    private final class CharacterEditRecorder {
        var count = 0
    }

    @Test("相同正文的渐进首屏只更新属性，不重复替换整篇字符")
    func progressiveRebuildDoesNotReplaceUnchangedCharacters() throws {
        let source = String(repeating: "长文档段落 https://example.com\n", count: 1_500)
        let (textView, coordinator) = makeEditor(text: source, documentID: "attribute-only-rebuild")
        textView.string = source
        let storage = try #require(textView.textStorage)
        let recorder = CharacterEditRecorder()
        let observation = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: .main
        ) { notification in
            MainActor.assumeIsolated {
                if let storage = notification.object as? NSTextStorage,
                   storage.editedMask.contains(.editedCharacters) {
                    recorder.count += 1
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(observation) }
        #expect(coordinator.rebuildTextStorageAndStyle(
            textView, from: source, performanceDocumentID: "attribute-only-rebuild"
        ))
        coordinator.cancelProgressiveStyling()
        #expect(textView.string == source)
        #expect(recorder.count == 0)
    }

    @Test("渐进加载时宽度更新只重绘已加载表格，尾部随后按新宽度完成", arguments: [0, 4])
    func widthChangeKeepsUnstyledTailDeferred(completedChunks: Int) async throws {
        _ = NSApplication.shared
        let source = "开头正文\n\n" + wideTable + "\n\n"
            + String(repeating: "尚未加载的中文正文段落。\n", count: 1_000)
            + "\n" + wideTable + "\n\n"
            + String(repeating: "尚未加载的中文正文段落。\n", count: 2_000)
            + "\n" + wideTable
        let stack = HeightBehaviorStack(viewport: NSSize(width: 900, height: 650))
        let (_, coordinator) = makeEditor(text: source, documentID: "progressive-width")
        let textView = stack.textView
        coordinator.textView = textView
        let bridge = LayoutBridge(try #require(textView.textLayoutManager))
        coordinator.layoutBridge = bridge
        textView.layoutBridge = bridge
        textView.string = source
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.delegate = coordinator
        #expect(coordinator.rebuildTextStorageAndStyle(
            textView, from: source, performanceDocumentID: "progressive-width"
        ))
        defer { coordinator.cancelProgressiveStyling() }
        try #require(coordinator.cachedParsedDocument?.tableParagraphRanges.count == 3)
        for _ in 0..<300 where (coordinator.progressiveStyleSession?.nextIndex ?? Int.max) < completedChunks {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(coordinator.progressiveStyleSession != nil)
        let head = (source as NSString).range(of: wideTable)
        let tail = (source as NSString).range(of: wideTable, options: .backwards)
        let storage = try #require(textView.textStorage)
        func imageCount(in range: NSRange) -> Int {
            var count = 0
            storage.enumerateAttribute(.latexImage, in: range, options: []) { value, _, _ in
                if value != nil { count += 1 }
            }
            return count
        }
        #expect(imageCount(in: tail) == 0)
        // 走真实宽度事务，不能把尚未样式化的尾部提前转成图片。
        textView.setFrameSize(NSSize(width: 600, height: textView.frame.height))
        #expect(textView.pendingTableWidthChangeUpdate)
        textView.flushPendingTableWidthChangeUpdate()
        #expect(imageCount(in: head) == 1)
        #expect(imageCount(in: tail) == 0)
        #expect(coordinator.progressiveStyleSession != nil)
        for _ in 0..<300 where coordinator.progressiveStyleSession != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.progressiveStyleSession == nil)
        #expect(imageCount(in: tail) == 1)
        #expect(textView.string == source)
    }

    @Test("文档切换会取消旧文档的分段任务")
    func documentSwitchCancelsPendingWork() {
        let longSource = String(
            repeating: "长文档段落 https://example.com\n",
            count: 1_500
        )
        let (textView, coordinator) = makeEditor(
            text: longSource,
            documentID: "old-document"
        )
        #expect(coordinator.rebuildTextStorageAndStyle(
            textView,
            from: longSource,
            performanceDocumentID: "old-document"
        ))

        coordinator.documentId = "new-document"
        let progressive = coordinator.rebuildTextStorageAndStyle(
            textView,
            from: "# 新文档",
            performanceDocumentID: "new-document"
        )

        #expect(!progressive)
        #expect(coordinator.progressiveStyleSession == nil)
        #expect(textView.string == "# 新文档")
    }

    @Test("加载期间滚动后不再被旧位置拉回")
    func userScrollWinsOverSavedOffset() async throws {
        let source = String(
            repeating: "长文档段落 https://example.com\n",
            count: 1_500
        )
        let documentID = "scroll-during-progressive-style"
        let stack = HeightBehaviorStack(
            viewport: NSSize(width: 600, height: 800)
        )
        let coordinator = NativeTextViewCoordinator(
            text: .constant(source),
            fontName: NSFont.systemFont(ofSize: 15).fontName,
            fontSize: 15,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.documentId = documentID
        coordinator.textView = stack.textView
        coordinator.scrollOffsets[documentID] = 120

        #expect(coordinator.rebuildTextStorageAndStyle(
            stack.textView,
            from: source,
            invalidateLayout: true,
            performanceDocumentID: documentID
        ))

        stack.textView.pendingFullLayoutMeasure = true
        stack.textView.recalcOverscroll(for: stack.scrollView)
        stack.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 360))
        stack.scrollView.reflectScrolledClipView(stack.scrollView.contentView)

        for _ in 0..<300 where coordinator.progressiveStyleSession != nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(coordinator.progressiveStyleSession == nil)
        #expect(abs(stack.scrollView.contentView.bounds.origin.y - 360) <= 0.5)
    }

    @Test("渐进加载完成后恢复宿主滚动位置并释放恢复状态", arguments: [false, true])
    func completesEmbedderScrollRestore(hasSavedOffset: Bool) async throws {
        let source = String(repeating: "长文档段落 https://example.com\n", count: 1_500)
        let documentID = "embedder-progressive-restore"
        let stack = HeightBehaviorStack(viewport: NSSize(width: 600, height: 800))
        let coordinator = NativeTextViewCoordinator(
            text: .constant(source), fontName: NSFont.systemFont(ofSize: 15).fontName,
            fontSize: 15, isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil, onInlineSelectionChange: nil
        )
        coordinator.documentId = documentID
        coordinator.textView = stack.textView
        coordinator.restoreScrollOffset = { $0 == documentID && hasSavedOffset ? 120 : nil }
        coordinator.armScrollRestore(for: documentID)
        #expect(coordinator.rebuildTextStorageAndStyle(
            stack.textView, from: source, invalidateLayout: true, performanceDocumentID: documentID
        ))
        for _ in 0..<300 where coordinator.progressiveStyleSession != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.progressiveStyleSession == nil)
        #expect(coordinator.pendingScrollRestoreDocumentId == nil)
        if hasSavedOffset {
            #expect(abs(stack.scrollView.contentView.bounds.origin.y - 120) <= 0.5)
        }
        var persistedDocument: String?
        coordinator.onPersistScrollOffset = { document, _ in persistedDocument = document }
        NativeTextViewWrapper.dismantleNSView(stack.scrollView, coordinator: coordinator)
        #expect(persistedDocument == documentID)
    }

    @Test("表格展开使文档增高后仍停在真正底部")
    func keepsBottomAnchorWhileTablesExpand() async throws {
        let source = (0..<90).map { index in
            "## 第 \(index) 节\n\n\(wideTable)"
        }.joined(separator: "\n\n")
        let documentID = "table-bottom-anchor"
        let stack = HeightBehaviorStack(viewport: NSSize(width: 1_000, height: 800))
        let configuration = MdnoteStyleSheet.default.editorConfiguration()
        stack.textView.configuration = configuration
        stack.textView.textContainerInset = NSSize(width: 72, height: 16)
        let coordinator = NativeTextViewCoordinator(
            text: .constant(source),
            fontName: NSFont.systemFont(
                ofSize: MdnoteStyleSheet.default.metrics.bodyFontSize
            ).fontName,
            fontSize: MdnoteStyleSheet.default.metrics.bodyFontSize,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.documentId = documentID
        coordinator.textView = stack.textView
        coordinator.configuration = configuration
        #expect(coordinator.rebuildTextStorageAndStyle(
            stack.textView,
            from: source,
            invalidateLayout: true,
            performanceDocumentID: documentID
        ))
        stack.textView.pendingFullLayoutMeasure = true
        stack.textView.recalcOverscroll(for: stack.scrollView)
        stack.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 1_000_000))
        stack.scrollView.reflectScrolledClipView(stack.scrollView.contentView)
        stack.scrollView.clampToInsets()
        let oldMaximumY = stack.container.scrollableContentHeight
            - stack.scrollView.contentView.bounds.height
        #expect(abs(stack.scrollView.contentView.bounds.origin.y - oldMaximumY) <= 0.5)

        for _ in 0..<500 where coordinator.progressiveStyleSession != nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        let newMaximumY = stack.container.scrollableContentHeight
            - stack.scrollView.contentView.bounds.height
        #expect(coordinator.progressiveStyleSession == nil)
        #expect(newMaximumY > oldMaximumY + 1)
        #expect(abs(stack.scrollView.contentView.bounds.origin.y - newMaximumY) <= 0.5)
    }

    @Test("视口位于文档中后段时分段表格布局不改变可见内容")
    func keepsVisibleAnchorAcrossProgressiveChunks() async throws {
        let tablePrefix = (0..<90).map { index in
            "## 表格 \(index)\n\n\(wideTable)"
        }.joined(separator: "\n\n")
        let targetHeading = "## 目标章节"
        let trailingText = (0..<800).map { "尾部正文 \($0)" }
            .joined(separator: "\n\n")
        let source = "\(tablePrefix)\n\n\(targetHeading)\n\n\(trailingText)"
        let targetOffset = (source as NSString).range(of: targetHeading).location
        let documentID = "progressive-visible-anchor"
        let stack = HeightBehaviorStack(viewport: NSSize(width: 1_000, height: 800))
        let configuration = MdnoteStyleSheet.default.editorConfiguration()
        stack.textView.configuration = configuration
        stack.textView.textContainerInset = NSSize(width: 72, height: 16)
        let coordinator = NativeTextViewCoordinator(
            text: .constant(source),
            fontName: NSFont.systemFont(
                ofSize: MdnoteStyleSheet.default.metrics.bodyFontSize
            ).fontName,
            fontSize: MdnoteStyleSheet.default.metrics.bodyFontSize,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.documentId = documentID
        coordinator.textView = stack.textView
        coordinator.configuration = configuration
        #expect(coordinator.rebuildTextStorageAndStyle(
            stack.textView,
            from: source,
            invalidateLayout: true,
            performanceDocumentID: documentID
        ))
        stack.textView.pendingFullLayoutMeasure = true
        stack.textView.recalcOverscroll(for: stack.scrollView)

        func fragmentOriginY(at offset: Int) -> CGFloat? {
            guard let layoutManager = stack.textView.textLayoutManager,
                  let contentManager = layoutManager.textContentManager,
                  let location = contentManager.location(
                    layoutManager.documentRange.location,
                    offsetBy: offset
                  ) else { return nil }
            var result: CGFloat?
            layoutManager.enumerateTextLayoutFragments(
                from: location,
                options: [.ensuresLayout]
            ) { fragment in
                result = fragment.layoutFragmentFrame.minY
                return false
            }
            return result
        }

        let initialTargetY = try #require(fragmentOriginY(at: targetOffset))
        let initialMaximumY = stack.container.scrollableContentHeight
            - stack.scrollView.contentView.bounds.height
        #expect(initialTargetY < initialMaximumY - 800)
        stack.scrollView.contentView.scroll(to: NSPoint(x: 0, y: initialTargetY))
        stack.scrollView.reflectScrolledClipView(stack.scrollView.contentView)

        for _ in 0..<700 where coordinator.progressiveStyleSession != nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        let resolvedTargetY = try #require(fragmentOriginY(at: targetOffset))
        #expect(coordinator.progressiveStyleSession == nil)
        #expect(abs(stack.scrollView.contentView.bounds.origin.y - resolvedTargetY) <= 1)
    }

}
