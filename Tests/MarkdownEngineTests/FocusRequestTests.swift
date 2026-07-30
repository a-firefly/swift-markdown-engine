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
