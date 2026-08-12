import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("Editor focus requests")
struct FocusRequestTests {
    @Test("新请求聚焦编辑器且保留非空文档选区")
    func focusesAndPreservesSelection() {
        let coordinator = makeCoordinator()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: window.contentView?.bounds ?? .zero)
        let editor = NativeTextView(frame: container.bounds)
        let other = FocusProbeView(frame: .zero)
        editor.string = "正文"
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        container.addSubview(editor)
        container.addSubview(other)
        window.contentView = container
        window.makeFirstResponder(other)

        let requestID = UUID()
        #expect(coordinator.applyFocusRequest(requestID, to: editor))
        #expect(window.firstResponder === editor)
        #expect(editor.selectedRange() == NSRange(location: 1, length: 0))
    }

    @Test("同一请求只处理一次，新请求可以再次聚焦")
    func requestIsIdempotent() {
        let coordinator = makeCoordinator()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: window.contentView?.bounds ?? .zero)
        let editor = NativeTextView(frame: container.bounds)
        let other = FocusProbeView(frame: .zero)
        container.addSubview(editor)
        container.addSubview(other)
        window.contentView = container

        let firstRequest = UUID()
        #expect(coordinator.applyFocusRequest(firstRequest, to: editor))
        #expect(editor.selectedRange() == NSRange(location: 0, length: 0))

        window.makeFirstResponder(other)
        #expect(!coordinator.applyFocusRequest(firstRequest, to: editor))
        #expect(window.firstResponder === other)

        #expect(coordinator.applyFocusRequest(UUID(), to: editor))
        #expect(window.firstResponder === editor)
    }

    @Test("切换文档后退出编辑，点击仍可重新进入编辑")
    func documentSwitchResignsEditorFocusUntilClick() {
        let coordinator = makeCoordinator()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let editor = NativeTextView(frame: window.contentView?.bounds ?? .zero)
        editor.requiresUserInteractionForFocus = true
        editor.string = "正文"
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        window.contentView = editor
        editor.allowEditingFocus()
        #expect(window.makeFirstResponder(editor))

        coordinator.enterViewingStateForDocumentSwitch(from: editor)
        #expect(window.firstResponder !== editor)
        #expect(editor.selectedRange() == NSRange(location: 1, length: 0))
        window.makeFirstResponder(editor)
        #expect(window.firstResponder !== editor)

        // NSTextView remains editable/selectable; a body click follows this
        // same AppKit responder transition.
        #expect(editor.isEditable)
        editor.allowEditingFocus()
        #expect(window.makeFirstResponder(editor))
        #expect(window.firstResponder === editor)
    }

    @Test("首次展示文档时不会被窗口自动聚焦")
    func initialDocumentRequiresBodyInteraction() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let editor = NativeTextView(frame: window.contentView?.bounds ?? .zero)
        editor.requiresUserInteractionForFocus = true
        editor.allowsEditingFocus = false
        window.contentView = editor

        window.makeFirstResponder(editor)
        #expect(window.firstResponder !== editor)

        editor.allowEditingFocus()
        #expect(window.makeFirstResponder(editor))
        #expect(window.firstResponder === editor)
    }

    @Test("查看状态停止插入光标闪烁，点击后恢复")
    func viewingStateControlsInsertionIndicatorDisplayMode() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let editor = NativeTextView(frame: window.contentView?.bounds ?? .zero)
        let indicator = InsertionIndicatorProbe(
            frame: NSRect(x: 8, y: 20, width: 1, height: 16)
        )
        editor.addSubview(indicator)
        editor.requiresUserInteractionForFocus = true
        editor.string = "正文"
        window.contentView = editor

        editor.allowEditingFocus()
        #expect(window.makeFirstResponder(editor))
        editor.applyBlockImageCaretPolicy()
        #expect(indicator.displayMode == .automatic)
        #expect(!indicator.isHidden)

        editor.requireUserInteractionBeforeEditing()
        #expect(indicator.displayMode == .hidden)
        #expect(indicator.isHidden)

        editor.allowEditingFocus()
        editor.applyBlockImageCaretPolicy()
        #expect(indicator.displayMode == .automatic)
        #expect(!indicator.isHidden)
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
}

private final class FocusProbeView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

private final class InsertionIndicatorProbe: NSTextInsertionIndicator {
    private var storedDisplayMode: DisplayMode = .automatic

    override var displayMode: DisplayMode {
        get { storedDisplayMode }
        set { storedDisplayMode = newValue }
    }
}
