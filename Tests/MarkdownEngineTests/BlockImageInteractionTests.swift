import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("Rendered image block interaction")
struct BlockImageInteractionTests {
    @Test("选中边框位于图片显示矩形内侧且宽度为 1 pt")
    func selectionBorderGeometry() {
        let imageRect = CGRect(x: 10, y: 20, width: 120, height: 80)
        let borderRect = BlockImageSelectionAppearance.borderRect(for: imageRect)

        #expect(BlockImageSelectionAppearance.borderWidth == 1)
        #expect(borderRect == CGRect(x: 10.5, y: 20.5, width: 119, height: 79))
    }

    @Test("仅原子图片状态与文本选区同时匹配时显示选中边框")
    func selectionBorderState() {
        let imageRange = NSRange(location: 4, length: 12)

        #expect(BlockImageSelectionAppearance.isSelected(
            sourceRange: imageRange,
            selectedBlockImageRange: imageRange,
            textSelection: imageRange
        ))
        #expect(!BlockImageSelectionAppearance.isSelected(
            sourceRange: imageRange,
            selectedBlockImageRange: nil,
            textSelection: imageRange
        ))
        #expect(!BlockImageSelectionAppearance.isSelected(
            sourceRange: imageRange,
            selectedBlockImageRange: imageRange,
            textSelection: NSRange(location: imageRange.location, length: 0)
        ))
    }

    @Test("standalone image presentation carries its complete interaction range")
    func presentationSourceRangeMetadata() throws {
        let source = "![photo](attachments/photo.png)"
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: source)
        let configuration = MdnoteStyleSheet.default.editorConfiguration(
            services: MarkdownEditorServices(images: BlockInteractionImageProvider())
        )
        let attributes = MarkdownStyler.styleAttributes(
            text: source,
            fontName: NSFont.systemFont(ofSize: 15).fontName,
            fontSize: 15,
            caretLocation: -1,
            activeTokenIndices: [],
            precomputedTokens: tokens,
            configuration: configuration
        )
        let expected = NSRange(location: 0, length: (source as NSString).length)
        let metadata = try #require(attributes.last { range, values in
            range == expected && values[.blockImageSourceRange] != nil
        }?.1[.blockImageSourceRange] as? NSValue)

        #expect(metadata.rangeValue == expected)
    }

    @Test("hit testing resolves the complete source range from every token position")
    func sourceRangeHitTesting() {
        let source = "![photo](attachments/photo.png)"
        let imageRange = NSRange(location: 0, length: (source as NSString).length)
        let textView = makeTextView(source: source, imageRange: imageRange)

        for location in 0...imageRange.length {
            #expect(textView.blockImageSourceRange(atInsertionIndex: location) == imageRange)
        }
    }

    @Test("single-block selection keeps image token inactive")
    func atomicSelectionDoesNotRevealSource() throws {
        let source = "![photo](attachments/photo.png)"
        let imageRange = NSRange(location: 0, length: (source as NSString).length)
        let (textView, coordinator) = makeEditor(source: source, imageRange: imageRange)
        let parsed = coordinator.parsedDocument(for: source)
        let imageIndex = try #require(parsed.tokens.firstIndex { $0.kind == .imageLink })

        textView.selectedBlockImageRange = imageRange
        textView.setSelectedRange(imageRange)
        let inactive = coordinator.activeTokenIndices(
            parsed: parsed,
            selection: imageRange,
            in: source as NSString,
            suppressed: false
        )
        #expect(!inactive.contains(imageIndex))

        textView.selectedBlockImageRange = nil
        let active = coordinator.activeTokenIndices(
            parsed: parsed,
            selection: imageRange,
            in: source as NSString,
            suppressed: false
        )
        #expect(active.contains(imageIndex))
    }

    @Test("left and right cross a collapsed image as one unit")
    func atomicHorizontalNavigation() {
        let source = "![photo](attachments/photo.png)"
        let imageRange = NSRange(location: 0, length: (source as NSString).length)
        let textView = makeTextView(source: source, imageRange: imageRange)

        textView.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(textView.handleBlockImageCommand(#selector(NSResponder.moveRight(_:))))
        #expect(textView.selectedRange() == imageRange)
        #expect(textView.handleBlockImageCommand(#selector(NSResponder.moveRight(_:))))
        #expect(textView.selectedRange() == NSRange(location: imageRange.length, length: 0))

        #expect(textView.handleBlockImageCommand(#selector(NSResponder.moveLeft(_:))))
        #expect(textView.selectedRange() == imageRange)
        #expect(textView.handleBlockImageCommand(#selector(NSResponder.moveLeft(_:))))
        #expect(textView.selectedRange() == NSRange(location: 0, length: 0))
    }

    @Test("Return at either image boundary creates an adjacent empty paragraph")
    func adjacentParagraphInsertion() {
        let source = "![photo](attachments/photo.png)"
        let imageRange = NSRange(location: 0, length: (source as NSString).length)

        let before = makeTextView(source: source, imageRange: imageRange)
        before.setSelectedRange(NSRange(location: imageRange.location, length: 0))
        #expect(before.handleBlockImageCommand(#selector(NSResponder.insertNewline(_:))))
        #expect(before.string == "\n" + source)
        #expect(before.selectedRange() == NSRange(location: 0, length: 0))

        let after = makeTextView(source: source, imageRange: imageRange)
        after.setSelectedRange(NSRange(location: NSMaxRange(imageRange), length: 0))
        #expect(after.handleBlockImageCommand(#selector(NSResponder.insertNewline(_:))))
        #expect(after.string == source + "\n")
        #expect(after.selectedRange() == NSRange(location: imageRange.length + 1, length: 0))
    }

    @Test("deleting a selected image removes its line in one undo step")
    func atomicDeletionAndUndo() throws {
        let source = "before\n![photo](attachments/photo.png)\nafter"
        let marker = "![photo](attachments/photo.png)"
        let imageRange = (source as NSString).range(of: marker)
        let (textView, coordinator) = makeEditor(source: source, imageRange: imageRange)
        textView.selectedBlockImageRange = imageRange
        textView.setSelectedRange(imageRange)

        #expect(textView.handleBlockImageCommand(#selector(NSResponder.deleteBackward(_:))))
        #expect(textView.string == "before\nafter")

        let undoManager = try #require(coordinator.undoManager(for: textView))
        undoManager.undo()
        #expect(textView.string == source)
    }

    @Test("单击被阻止的图片占位请求单次加载")
    func blockedPlaceholderClickLoadsOnce() {
        let source = "![remote](https://example.com/image.png)"
        let imageRange = NSRange(location: 0, length: (source as NSString).length)
        let (textView, coordinator) = makeEditor(
            source: source,
            imageRange: imageRange
        )
        let destination = "https://example.com/image.png"
        textView.textStorage?.addAttribute(
            .blockImageLoadDestination,
            value: destination,
            range: imageRange
        )
        var loadedDestination: String?
        coordinator.onLoadImage = { loadedDestination = $0 }

        #expect(textView.loadBlockedImageIfNeeded(atInsertionIndex: 3))
        #expect(loadedDestination == destination)
    }

    private func makeTextView(source: String, imageRange: NSRange) -> NativeTextView {
        _ = NSApplication.shared
        let textView = NativeTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        textView.isEditable = true
        textView.allowsUndo = true
        textView.string = source
        textView.textStorage?.addAttribute(
            .blockImageSourceRange,
            value: NSValue(range: imageRange),
            range: imageRange
        )
        let anchor = NSRange(location: imageRange.location + min(3, imageRange.length - 1), length: 1)
        textView.textStorage?.addAttribute(.latexIsBlock, value: true, range: anchor)
        return textView
    }

    private func makeEditor(
        source: String,
        imageRange: NSRange
    ) -> (NativeTextView, NativeTextViewCoordinator) {
        let textView = makeTextView(source: source, imageRange: imageRange)
        let configuration = MdnoteStyleSheet.default.editorConfiguration()
        textView.configuration = configuration
        let coordinator = NativeTextViewCoordinator(
            text: .constant(source),
            fontName: "SF Pro Text",
            fontSize: 15,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.configuration = configuration
        coordinator.textView = textView
        textView.delegate = coordinator
        coordinator.lastSyncedText = source
        coordinator.lastComputedStorage = source
        coordinator.previousDisplayLength = (source as NSString).length
        return (textView, coordinator)
    }
}

private struct BlockInteractionImageProvider: EmbeddedImageProvider, @unchecked Sendable {
    func state(for request: EmbeddedImageRequest) -> MarkdownImageState {
        .ready(
            image: NSImage(size: NSSize(width: 640, height: 400)),
            revision: "block-interaction-image"
        )
    }

    func fingerprint() -> AnyHashable { "block-interaction-image" }
}
