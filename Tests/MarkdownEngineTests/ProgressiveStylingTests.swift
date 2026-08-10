import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("长文档渐进样式")
struct ProgressiveStylingTests {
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
}
