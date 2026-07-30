import AppKit
import Accessibility
import Foundation
import SwiftUI
import Testing
@testable import MarkdownEngine

@Suite("Wiki-link hover 与状态")
@MainActor
struct WikiLinkHoverTests {
    @Test("resolver 区分已解析、待解析与失效标识")
    func resolutionStates() {
        let resolver = HoverResolver()

        #expect(
            resolver.state(
                displayName: "Known",
                storedID: nil,
                range: NSRange(location: 0, length: 5)
            ) == .resolved(id: "known-id")
        )
        #expect(
            resolver.state(
                displayName: "Draft",
                storedID: nil,
                range: NSRange(location: 0, length: 5)
            ) == .pending
        )
        #expect(
            resolver.state(
                displayName: "Gone",
                storedID: "gone-id",
                range: NSRange(location: 0, length: 4)
            ) == .unavailable(id: "gone-id")
        )
    }

    @Test("hover 候选只暴露语义状态与显示名称")
    func hoverCandidate() throws {
        let coordinator = makeCoordinator()
        coordinator.configuration.services = MarkdownEditorServices(
            wikiLinks: HoverResolver()
        )
        let textView = NativeTextView()
        textView.string = "[[Known]] [[Draft]] [[Gone]]"
        coordinator.wikiLinkMetadata = [
            WikiLinkService.RangeKey(NSRange(location: 20, length: 8)):
                .init(
                    id: "gone-id",
                    storageRange: NSRange(location: 20, length: 16)
                )
        ]

        let known = try #require(
            coordinator.wikiLinkHoverCandidate(in: textView, at: 3)
        )
        #expect(known.state == .resolved(id: "known-id"))
        #expect(known.displayName == "Known")

        let pending = try #require(
            coordinator.wikiLinkHoverCandidate(in: textView, at: 13)
        )
        #expect(pending.state == .pending)

        let gone = try #require(
            coordinator.wikiLinkHoverCandidate(in: textView, at: 23)
        )
        #expect(gone.state == .unavailable(id: "gone-id"))
        #expect(gone.displayName == "Gone")
    }

    @Test("退出事件保留锚点并区分延迟与立即关闭")
    func exitLifecycle() {
        let coordinator = makeCoordinator()
        let textView = NativeTextView()
        textView.delegate = coordinator
        var events: [WikiLinkHover] = []
        coordinator.onWikiLinkHover = { events.append($0) }
        textView.activeWikiLinkHover = WikiLinkHover(
            phase: .enter,
            state: .resolved(id: "known-id"),
            displayName: "Known",
            displayRange: NSRange(location: 0, length: 9),
            anchorRect: CGRect(x: 1, y: 2, width: 30, height: 14),
            accessibilityDescription: "笔记链接，Known"
        )

        textView.clearWikiLinkHover(allowsDelayedDismissal: true)

        #expect(events.count == 1)
        #expect(events.first?.phase == .exit)
        #expect(events.first?.allowsDelayedDismissal == true)
        #expect(events.first?.anchorRect.width == 30)
        #expect(textView.activeWikiLinkHover == nil)
    }

    @Test("状态样式不只依赖颜色并提供安全提示")
    func stateStyles() {
        var configuration = MarkdownEditorConfiguration.default
        configuration.services.wikiLinks = HoverResolver()

        let resolved = attributes(
            for: "[[Known]]",
            configuration: configuration
        )
        #expect(resolved[.toolTip] == nil)

        let pending = attributes(
            for: "[[Draft]]",
            configuration: configuration
        )
        let pendingUnderline = pending[.underlineStyle] as? Int
        #expect(
            pendingUnderline.map {
                $0 & NSUnderlineStyle.patternDot.rawValue != 0
            } == true
        )
        #expect(pending[.toolTip] as? String == "待解析的笔记链接，Draft")
        let accessibilityKey = NSAttributedString.Key(
            AttributeScopes.AccessibilityAttributes.TextCustomAttribute.name
        )
        #expect(
            pending[accessibilityKey] as? [String]
                == ["待解析的笔记链接，Draft"]
        )

        let unavailable = attributes(
            for: "[[Gone]]",
            id: "gone-id",
            configuration: configuration
        )
        #expect(
            unavailable[.underlineStyle] as? Int
                == NSUnderlineStyle.single.rawValue
        )
        #expect(
            unavailable[.toolTip] as? String
                == "目标不存在的笔记链接，Gone"
        )
    }

    @Test("长文档大量链接 restyle 保持编辑会话状态")
    func largeDocumentRestylePreservesSessionState() throws {
        _ = NSApplication.shared
        let text = (0..<2_000)
            .map { "第 \($0) 行 [[目标 \($0)]]" }
            .joined(separator: "\n")
        let coordinator = makeCoordinator()
        coordinator.documentId = "wiki-link-scale"
        coordinator.configuration.services = MarkdownEditorServices(
            wikiLinks: ScaleResolver()
        )
        let textView = NativeTextView(
            frame: NSRect(x: 0, y: 0, width: 900, height: 700)
        )
        textView.string = text
        let selection = NSRange(location: 120, length: 0)
        textView.setSelectedRange(selection)
        textView.bounds.origin.y = 240
        let undoManager = try #require(
            coordinator.undoManager(for: textView)
        )
        undoManager.groupsByEvent = false
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: textView) { _ in }
        undoManager.endUndoGrouping()
        let clock = ContinuousClock()
        let startedAt = clock.now

        coordinator.restyleParagraphs(
            [NSRange(location: 0, length: (text as NSString).length)],
            in: textView
        )
        let elapsed = startedAt.duration(to: clock.now)

        #expect(coordinator.documentId == "wiki-link-scale")
        #expect(textView.selectedRange() == selection)
        #expect(textView.bounds.origin.y == 240)
        #expect(coordinator.undoManager(for: textView) === undoManager)
        #expect(undoManager.canUndo)
        #expect(elapsed < .seconds(10))
    }

    private func attributes(
        for text: String,
        id: String? = nil,
        configuration: MarkdownEditorConfiguration
    ) -> [NSAttributedString.Key: Any] {
        let attrs = MarkdownASTStyler.styleAttributes(
            text: text,
            fontName: NSFont.systemFont(ofSize: 14).fontName,
            fontSize: 14,
            wikiLinkIDProvider: { _ in id },
            configuration: configuration
        )
        var result: [NSAttributedString.Key: Any] = [:]
        for entry in attrs where NSLocationInRange(3, entry.range) {
            result.merge(entry.attributes) { _, new in new }
        }
        return result
    }

    private func makeCoordinator() -> NativeTextViewCoordinator {
        NativeTextViewCoordinator(
            text: .constant(""),
            fontName: "SF Pro",
            fontSize: 16,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
    }

    private struct HoverResolver: WikiLinkResolver {
        func resolve(
            displayName: String,
            range _: NSRange
        ) -> WikiLinkResolution? {
            guard displayName == "Known" else { return nil }
            return WikiLinkResolution(id: "known-id", exists: true)
        }

        func name(forID id: String) -> String? {
            id == "known-id" ? "Known" : nil
        }
    }

    private struct ScaleResolver: WikiLinkResolver {
        func resolve(
            displayName: String,
            range _: NSRange
        ) -> WikiLinkResolution? {
            WikiLinkResolution(id: displayName, exists: true)
        }
    }
}
