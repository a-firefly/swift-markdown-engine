import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@Suite("Markdown pasteboard public API")
struct MarkdownPasteboardPublicAPITests {
    @Test("宿主写入的 wiki link 同时保留原始 Markdown 和纯文本")
    @MainActor
    func rawMarkdownFlavors() {
        let pasteboard = NSPasteboard(
            name: .init(
                "MarkdownPasteboardPublicAPITests.\(UUID().uuidString)"
            )
        )
        defer { pasteboard.releaseGlobally() }
        let source =
            "[[项目|550E8400-E29B-41D4-A716-446655440000]]"

        MarkdownPasteboard.writeRawMarkdown(source, to: pasteboard)

        #expect(pasteboard.string(forType: .string) == source)
        #expect(
            pasteboard.string(
                forType: MarkdownPasteboardWriter.markdownType
            ) == source
        )
        #expect(pasteboard.data(forType: .html) == nil)
    }

    @Test("每次写入会替换旧剪贴板内容")
    @MainActor
    func replacesExistingContents() {
        let pasteboard = NSPasteboard(
            name: .init(
                "MarkdownPasteboardPublicAPITests.\(UUID().uuidString)"
            )
        )
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("<p>旧内容</p>", forType: .html)

        MarkdownPasteboard.writeRawMarkdown("新内容", to: pasteboard)

        #expect(pasteboard.string(forType: .string) == "新内容")
        #expect(pasteboard.data(forType: .html) == nil)
    }

    @Test("编辑器粘贴替换选区并形成独立的撤销操作")
    @MainActor
    func editorPasteSelectionAndUndo() async throws {
        let pasteboard = NSPasteboard(
            name: .init(
                "MarkdownPasteboardPublicAPITests.\(UUID().uuidString)"
            )
        )
        defer { pasteboard.releaseGlobally() }
        let source =
            "[[项目|550E8400-E29B-41D4-A716-446655440000]]"
        MarkdownPasteboard.writeRawMarkdown(source, to: pasteboard)
        let textView = NativeTextView(frame: .zero)
        textView.isEditable = true
        textView.allowsUndo = true
        textView.string = "前 target 后"
        textView.setSelectedRange(NSRange(location: 2, length: 6))
        let storage = StorageBox("前 target 后")
        let coordinator = NativeTextViewCoordinator(
            text: Binding(
                get: { storage.value },
                set: { storage.value = $0 }
            ),
            fontName: "SF Pro",
            fontSize: 16,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.documentId = "pasteboard-public-api"
        var configuration = MarkdownEditorConfiguration.default
        configuration.services.wikiLinks = ExistingWikiLinkResolver()
        coordinator.configuration = configuration
        coordinator.textView = textView
        textView.configuration = configuration
        textView.delegate = coordinator

        #expect(textView.handleRawMarkdownPaste(from: pasteboard))
        #expect(textView.string == "前 [[项目]] 后")
        coordinator.restyleParagraphs(
            [
                NSRange(
                    location: 0,
                    length: (textView.string as NSString).length
                ),
            ],
            in: textView
        )
        #expect(
            coordinator.wikiLinkID(
                for: NSRange(location: 2, length: 6)
            ) == "550E8400-E29B-41D4-A716-446655440000"
        )
        #expect(
            textView.textStorage?.attribute(
                .wikiLinkID,
                at: 4,
                effectiveRange: nil
            ) as? String == "550E8400-E29B-41D4-A716-446655440000"
        )
        #expect(
            textView.textStorage?.attribute(
                .link,
                at: 4,
                effectiveRange: nil
            ) == nil
        )
        #expect(
            textView.textStorage?.attribute(
                .foregroundColor,
                at: 4,
                effectiveRange: nil
            ) as? NSColor == configuration.theme.link
        )
        #expect(
            textView.textStorage?.attribute(
                .underlineStyle,
                at: 4,
                effectiveRange: nil
            ) as? Int == NSUnderlineStyle.single.rawValue
        )
        await drainMainQueue()
        #expect(storage.value == "前 \(source) 后")

        let undoManager = try #require(textView.undoManager)
        #expect(undoManager.canUndo)
        undoManager.undo()
        #expect(textView.string == "前 target 后")
        #expect(undoManager.canRedo)
        undoManager.redo()
        #expect(textView.string == "前 [[项目]] 后")
        #expect(
            textView.textStorage?.attribute(
                .wikiLinkID,
                at: 4,
                effectiveRange: nil
            ) as? String == "550E8400-E29B-41D4-A716-446655440000"
        )
        let redoneStorage = WikiLinkService.makeStorageState(
            from: textView.string,
            existingMetadata: [:],
            textStorage: textView.textStorage
        )
        #expect(redoneStorage.storage == "前 \(source) 后")
    }

    @MainActor
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    private final class StorageBox {
        var value: String

        init(_ value: String) {
            self.value = value
        }
    }

    private struct ExistingWikiLinkResolver: WikiLinkResolver {
        func resolve(
            displayName: String,
            range _: NSRange
        ) -> WikiLinkResolution? {
            guard displayName == "项目" else { return nil }
            return WikiLinkResolution(
                id: "550E8400-E29B-41D4-A716-446655440000",
                exists: true
            )
        }

        func name(forID id: String) -> String? {
            guard id == "550E8400-E29B-41D4-A716-446655440000" else {
                return nil
            }
            return "项目"
        }
    }
}
