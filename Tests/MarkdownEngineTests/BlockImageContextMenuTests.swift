import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("Rendered image context menu")
struct BlockImageContextMenuTests {
    @Test("image menu exposes open edit copy and delete actions")
    func menuItemsAndOpenCallback() throws {
        let (textView, coordinator, source) = makeEditor()
        var openedDestination: String?
        coordinator.onOpenImage = { openedDestination = $0 }

        let defaultMenu = NSMenu()
        defaultMenu.addItem(withTitle: "系统操作", action: nil, keyEquivalent: "")
        let menu = try #require(coordinator.textView(
            textView,
            menu: defaultMenu,
            for: rightMouseEvent(),
            at: 3
        ))

        #expect(menu.items.prefix(5).map(\.title) == [
            "查看原图", "编辑 Markdown", "复制 Markdown", "删除图片", ""
        ])
        perform(menu.items[0])
        #expect(openedDestination == "attachments/example.png")
        #expect(textView.selectedRange() == NSRange(
            location: 0,
            length: (source as NSString).length
        ))
    }

    @Test("copy and edit actions use the complete image source")
    func copyAndEditActions() throws {
        let (textView, coordinator, source) = makeEditor()
        let menu = try #require(coordinator.textView(
            textView,
            menu: NSMenu(),
            for: rightMouseEvent(),
            at: 3
        ))

        perform(menu.items.first { $0.title == "复制 Markdown" }!)
        #expect(NSPasteboard.general.string(forType: .string) == source)

        perform(menu.items.first { $0.title == "编辑 Markdown" }!)
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
        #expect(textView.selectedBlockImageRange == nil)
    }

    @Test("delete action removes the image line and remains undoable")
    func deleteAction() throws {
        let (textView, coordinator, _) = makeEditor(
            source: "before\n![photo](attachments/example.png)\nafter"
        )
        let imageLocation = (textView.string as NSString).range(of: "![photo]").location
        let menu = try #require(coordinator.textView(
            textView,
            menu: NSMenu(),
            for: rightMouseEvent(),
            at: imageLocation + 3
        ))

        perform(menu.items.first { $0.title == "删除图片" }!)
        #expect(textView.string == "before\nafter")

        let undoManager = try #require(coordinator.undoManager(for: textView))
        undoManager.undo()
        #expect(textView.string == "before\n![photo](attachments/example.png)\nafter")
    }

    @Test("read-only image menu omits mutating actions")
    func readOnlyMenu() throws {
        let (textView, coordinator, _) = makeEditor()
        textView.isEditable = false

        let menu = try #require(coordinator.textView(
            textView,
            menu: NSMenu(),
            for: rightMouseEvent(),
            at: 3
        ))

        #expect(menu.items.map(\.title) == ["复制 Markdown"])
    }

    @Test("远程图片失败菜单支持重试、打开来源与复制地址")
    func failedRemoteImageMenuActions() throws {
        let destination = "https://example.com/missing.png"
        let source = "![remote](\(destination))"
        let (textView, coordinator, _) = makeEditor(
            source: source,
            imageProvider: FailedContextMenuImageProvider()
        )
        var openedDestination: String?
        var retriedDestination: String?
        coordinator.onOpenImage = { openedDestination = $0 }
        coordinator.onRetryImage = { retriedDestination = $0 }

        let menu = try #require(coordinator.textView(
            textView,
            menu: NSMenu(),
            for: rightMouseEvent(),
            at: 3
        ))

        #expect(menu.items.map(\.title) == [
            "重试加载",
            "打开来源",
            "复制地址",
            "编辑 Markdown",
            "复制 Markdown",
            "删除图片"
        ])
        perform(try #require(menu.items.first { $0.title == "重试加载" }))
        perform(try #require(menu.items.first { $0.title == "打开来源" }))
        perform(try #require(menu.items.first { $0.title == "复制地址" }))

        #expect(retriedDestination == destination)
        #expect(openedDestination == destination)
        #expect(NSPasteboard.general.string(forType: .string) == destination)
    }

    @Test("被策略阻止的远程图片菜单支持单次加载")
    func blockedRemoteImageLoadAction() throws {
        let destination = "http://example.com/image.png"
        let source = "![remote](\(destination))"
        let (textView, coordinator, _) = makeEditor(
            source: source,
            imageProvider: BlockedContextMenuImageProvider()
        )
        var loadedDestination: String?
        coordinator.onLoadImage = { loadedDestination = $0 }

        let menu = try #require(coordinator.textView(
            textView,
            menu: NSMenu(),
            for: rightMouseEvent(),
            at: 3
        ))

        #expect(menu.items.map(\.title) == [
            "加载此图片",
            "复制地址",
            "编辑 Markdown",
            "复制 Markdown",
            "删除图片"
        ])
        perform(try #require(menu.items.first { $0.title == "加载此图片" }))
        #expect(loadedDestination == destination)
    }

    private func makeEditor(
        source: String = "![photo](attachments/example.png)",
        imageProvider: any EmbeddedImageProvider = NoOpEmbeddedImageProvider()
    ) -> (NativeTextView, NativeTextViewCoordinator, String) {
        _ = NSApplication.shared
        let textView = NativeTextView(
            frame: NSRect(x: 0, y: 0, width: 800, height: 600)
        )
        textView.isEditable = true
        textView.allowsUndo = true
        textView.string = source
        let imageRange = MarkdownTokenizer.parseTokensViaAST(in: source)
            .first { $0.kind == .imageLink }!
            .range
        textView.textStorage?.addAttribute(
            .blockImageSourceRange,
            value: NSValue(range: imageRange),
            range: imageRange
        )
        textView.textStorage?.addAttribute(
            .latexIsBlock,
            value: true,
            range: NSRange(location: imageRange.location + 3, length: 1)
        )

        let coordinator = NativeTextViewCoordinator(
            text: .constant(source),
            fontName: "SF Pro Text",
            fontSize: 15,
            isWikiLinkActive: .constant(false),
            onLinkClick: nil,
            onInlineSelectionChange: nil
        )
        coordinator.configuration = MdnoteStyleSheet.default.editorConfiguration(
            services: MarkdownEditorServices(images: imageProvider)
        )
        coordinator.textView = textView
        textView.delegate = coordinator
        coordinator.lastSyncedText = source
        coordinator.lastComputedStorage = source
        coordinator.previousDisplayLength = (source as NSString).length
        return (textView, coordinator, source)
    }

    private func rightMouseEvent() -> NSEvent {
        NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 0
        )!
    }

    private func perform(_ item: NSMenuItem) {
        guard let action = item.action else { return }
        NSApp.sendAction(action, to: item.target, from: item)
    }
}

private struct FailedContextMenuImageProvider: EmbeddedImageProvider {
    func image(for reference: EmbeddedImageRequest) -> NSImage? { nil }

    func state(for reference: EmbeddedImageRequest) -> MarkdownImageState {
        .failed(MarkdownImageFailure(code: "notFound", message: "加载失败"))
    }

    func fingerprint() -> AnyHashable { 0 }
}

private struct BlockedContextMenuImageProvider: EmbeddedImageProvider {
    func image(for reference: EmbeddedImageRequest) -> NSImage? { nil }

    func state(for reference: EmbeddedImageRequest) -> MarkdownImageState {
        .blocked(.insecureTransport)
    }

    func fingerprint() -> AnyHashable { 0 }
}
