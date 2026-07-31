import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("Wiki-link activation")
struct WikiLinkActivationTests {
    @Test("单击等待双击间隔后只发送一次")
    func delayedSingleClick() async throws {
        let dispatcher = WikiLinkActivationDispatcher(doubleClickInterval: 0.02)
        var events: [WikiLinkActivation] = []
        var deliveredOnMainThread = false
        dispatcher.onActivate = {
            deliveredOnMainThread = Thread.isMainThread
            events.append($0)
        }

        dispatcher.receiveClick(
            target: .resolvedID("a"),
            clickCount: 1,
            modifiers: [],
            displayRange: NSRange(location: 2, length: 5)
        )
        #expect(events.isEmpty)
        try await Task.sleep(for: .milliseconds(50))
        #expect(events.map(\.method) == [.singleClick])
        #expect(deliveredOnMainThread)
    }

    @Test("双击取消同一链接的待执行单击")
    func doubleClickCancelsSingle() async throws {
        let dispatcher = WikiLinkActivationDispatcher(doubleClickInterval: 0.04)
        var events: [WikiLinkActivation] = []
        dispatcher.onActivate = { events.append($0) }
        let range = NSRange(location: 0, length: 9)

        dispatcher.receiveClick(
            target: .resolvedID("a"),
            clickCount: 1,
            modifiers: [],
            displayRange: range
        )
        dispatcher.receiveClick(
            target: .resolvedID("a"),
            clickCount: 2,
            modifiers: [],
            displayRange: range
        )
        try await Task.sleep(for: .milliseconds(70))
        #expect(events.map(\.method) == [.doubleClick])
    }

    @Test("快速点击不同链接不会合并")
    func differentLinksStayIndependent() async throws {
        let dispatcher = WikiLinkActivationDispatcher(doubleClickInterval: 0.02)
        var events: [WikiLinkActivation] = []
        dispatcher.onActivate = { events.append($0) }

        dispatcher.receiveClick(
            target: .resolvedID("a"),
            clickCount: 1,
            modifiers: [],
            displayRange: NSRange(location: 0, length: 5)
        )
        dispatcher.receiveClick(
            target: .resolvedID("b"),
            clickCount: 1,
            modifiers: [],
            displayRange: NSRange(location: 10, length: 5)
        )
        try await Task.sleep(for: .milliseconds(50))
        #expect(events.map(\.target) == [.resolvedID("a"), .resolvedID("b")])
    }

    @Test("取消后待执行单击不再发送")
    func cancellationIsSafe() async throws {
        let dispatcher = WikiLinkActivationDispatcher(doubleClickInterval: 0.02)
        var events: [WikiLinkActivation] = []
        dispatcher.onActivate = { events.append($0) }
        dispatcher.receiveClick(
            target: .resolvedID("a"),
            clickCount: 1,
            modifiers: [],
            displayRange: NSRange(location: 0, length: 5)
        )

        dispatcher.cancelPending()
        try await Task.sleep(for: .milliseconds(50))
        #expect(events.isEmpty)
    }

    @Test("拖选、选择修饰键和非单双击不激活")
    func mouseActivationPolicy() {
        #expect(
            WikiLinkActivationDispatcher.permitsMouseActivation(
                travel: 0,
                modifierFlags: [],
                clickCount: 1
            )
        )
        #expect(
            !WikiLinkActivationDispatcher.permitsMouseActivation(
                travel: 3,
                modifierFlags: [],
                clickCount: 1
            )
        )
        #expect(
            !WikiLinkActivationDispatcher.permitsMouseActivation(
                travel: 0,
                modifierFlags: .shift,
                clickCount: 1
            )
        )
        #expect(
            !WikiLinkActivationDispatcher.permitsMouseActivation(
                travel: 0,
                modifierFlags: [],
                clickCount: 3
            )
        )
    }

    @Test("可编辑视图保留链接边缘编辑热区，只读视图保持可激活")
    func editZoneDependsOnEditableState() {
        let coordinator = makeCoordinator()
        coordinator.configuration.services = MarkdownEditorServices(
            wikiLinks: ActivationResolver()
        )
        let textView = NativeTextView()
        textView.string = "[[Known]]"
        textView.textStorage?.addAttribute(
            .link,
            value: "Known",
            range: NSRange(location: 2, length: 5)
        )

        textView.isEditable = true
        #expect(coordinator.textView(textView, clickedOnLink: "Known", at: 2))
        #expect(textView.pendingWikiLinkMouseActivation == nil)
        #expect(textView.selectedRange() == NSRange(location: 0, length: 0))

        textView.isEditable = false
        #expect(coordinator.textView(textView, clickedOnLink: "Known", at: 2))
        #expect(textView.pendingWikiLinkMouseActivation != nil)
    }

    @Test("英文链接第二击不进入边缘编辑热区")
    func englishDoubleClickBypassesEditZone() {
        let coordinator = makeCoordinator()
        coordinator.configuration.services = MarkdownEditorServices(
            wikiLinks: ActivationResolver()
        )
        let textView = NativeTextView()
        textView.string = "[[Known]]"
        textView.textStorage?.addAttribute(
            .link,
            value: "Known",
            range: NSRange(location: 2, length: 5)
        )
        textView.isEditable = true
        textView.activeMouseDownClickCount = 2

        #expect(
            coordinator.textView(
                textView,
                clickedOnLink: "Known",
                at: 2
            )
        )
        #expect(
            textView.pendingWikiLinkMouseActivation?.clickCount == 2
        )
    }

    @Test("解析结果区分稳定标识、未解析名称和失效标识")
    func targetClassification() {
        let coordinator = makeCoordinator()
        let textView = NativeTextView()
        textView.string = "[[Known]] [[Missing]] [[Gone]]"
        coordinator.configuration.services = MarkdownEditorServices(
            wikiLinks: ActivationResolver()
        )
        coordinator.wikiLinkMetadata = [
            WikiLinkService.RangeKey(NSRange(location: 0, length: 9)):
                .init(id: "known|opaque", storageRange: NSRange(location: 0, length: 22)),
            WikiLinkService.RangeKey(NSRange(location: 21, length: 8)):
                .init(id: "gone-id", storageRange: NSRange(location: 21, length: 16))
        ]

        #expect(
            coordinator.wikiLinkActivationCandidate(in: textView, at: 3)?.target
                == .resolvedID("known|opaque")
        )
        #expect(
            coordinator.wikiLinkActivationCandidate(in: textView, at: 13)?.target
                == .unresolvedName("Missing")
        )
        #expect(
            coordinator.wikiLinkActivationCandidate(in: textView, at: 25)?.target
                == .unresolvedName("Gone")
        )
    }

    @Test("Command-Return 只激活已解析 wiki link 并保留修饰键")
    func keyboardActivation() {
        var events: [WikiLinkActivation] = []
        let coordinator = makeCoordinator { events.append($0) }
        coordinator.configuration.services = MarkdownEditorServices(
            wikiLinks: ActivationResolver()
        )
        let textView = NativeTextView()
        textView.string = "[[Known]] [[Missing]]"
        textView.delegate = coordinator

        textView.setSelectedRange(NSRange(location: 3, length: 0))
        #expect(coordinator.activateWikiLinkAtSelection(in: textView, modifiers: .command))
        #expect(events.count == 1)
        #expect(events.first?.method == .keyboard)
        #expect(events.first?.modifiers == .command)

        textView.setSelectedRange(NSRange(location: 13, length: 0))
        #expect(!coordinator.activateWikiLinkAtSelection(in: textView, modifiers: .command))
        #expect(events.count == 1)
    }

    @Test("真实 Command-Return 事件优先激活已解析链接")
    func commandReturnKeyEquivalent() throws {
        var events: [WikiLinkActivation] = []
        let coordinator = makeCoordinator { events.append($0) }
        coordinator.configuration.services = MarkdownEditorServices(
            wikiLinks: ActivationResolver()
        )
        let textView = NativeTextView()
        textView.string = "[[Known]]"
        textView.delegate = coordinator
        textView.setSelectedRange(NSRange(location: 3, length: 0))
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36
        ))

        #expect(textView.performKeyEquivalent(with: event))
        #expect(events.map(\.method) == [.keyboard])
    }

    @Test("普通网页链接仍交由 AppKit")
    func webLinkFallsThrough() {
        let coordinator = makeCoordinator()
        let textView = NativeTextView()
        textView.string = "OpenAI"
        textView.textStorage?.addAttribute(
            .link,
            value: URL(string: "https://openai.com")!,
            range: NSRange(location: 0, length: 6)
        )

        #expect(
            !coordinator.textView(
                textView,
                clickedOnLink: URL(string: "https://openai.com")!,
                at: 2
            )
        )
        #expect(textView.pendingWikiLinkMouseActivation == nil)
    }

    @Test("wiki link 不把 opaque ID 暴露为系统 tooltip")
    func wikiLinkTooltipIsSuppressed() {
        let coordinator = makeCoordinator()
        let textView = NativeTextView()
        textView.string = "[[Known]] [OpenAI](https://openai.com)"

        #expect(
            coordinator.textView(
                textView,
                willDisplayToolTip: "private-opaque-id",
                forCharacterAt: 3
            ) == nil
        )
        #expect(
            coordinator.textView(
                textView,
                willDisplayToolTip: "https://openai.com",
                forCharacterAt: 12
            ) == "https://openai.com"
        )
    }

    private func makeCoordinator(
        onActivate: ((WikiLinkActivation) -> Void)? = nil
    ) -> NativeTextViewCoordinator {
        NativeTextViewCoordinator(
            text: .constant(""),
            fontName: "SF Pro",
            fontSize: 16,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: onActivate,
            onInlineSelectionChange: nil
        )
    }

    private struct ActivationResolver: WikiLinkResolver {
        func resolve(displayName: String, range _: NSRange) -> WikiLinkResolution? {
            guard displayName == "Known" else { return nil }
            return WikiLinkResolution(id: "known-id", exists: true)
        }

        func name(forID id: String) -> String? {
            id == "known-id" || id == "known|opaque" ? "Known" : nil
        }
    }
}
