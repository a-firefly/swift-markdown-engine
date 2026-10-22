import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("文档切换补全隔离", .serialized)
struct DocumentSwitchCompletionTests {
    private static var retainedWindows: [NSWindow] = []

    @Test("切换时的指令补全只修改目标文档")
    func completionWaitsForIncomingDocument() async throws {
        _ = NSApplication.shared
        var outgoing = "source-original"
        var incoming = "target @fo"
        let original = NativeTextViewWrapper(
            text: Binding(get: { outgoing }, set: { outgoing = $0 }),
            documentId: "outgoing"
        )
        let host = NSHostingView(rootView: original)
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = host
        window.layoutIfNeeded()
        Self.retainedWindows.append(window)
        for _ in 0..<200 {
            if findTextView(host)?.string == outgoing { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(findTextView(host)?.string == outgoing)
        let request = DirectiveCompletionRequest(
            documentId: "incoming", replacementRange: NSRange(location: 7, length: 3),
            insertion: "@font(size: 18)"
        )
        host.rootView = NativeTextViewWrapper(
            text: Binding(get: { incoming }, set: { incoming = $0 }),
            documentId: "incoming", pendingDirectiveCompletion: .constant(request)
        )
        let expected = "target @font(size: 18)"
        for _ in 0..<200 {
            if incoming == expected { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(outgoing == "source-original")
        #expect(incoming == expected)
        #expect(findTextView(host)?.string == expected)
    }

    private func findTextView(_ view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        return view.subviews.lazy.compactMap { findTextView($0) }.first
    }
}
