import AppKit
import Testing
@testable import MarkdownEngine

@Suite("Asynchronous embedded image provider")
struct AsyncImageProviderTests {
    @Test("Legacy synchronous providers bridge to a ready state")
    func bridgesLegacyProvider() {
        let provider = LegacyImageProvider()

        guard case .ready(let image, let revision) = provider.state(
            for: EmbeddedImageRequest(name: "image.png")
        ) else {
            Issue.record("Expected the legacy image to bridge to ready")
            return
        }
        #expect(image.size == NSSize(width: 20, height: 10))
        #expect(revision == AnyHashable(7))
        #expect(provider.imageStateDidChangeNotification == nil)
    }

    @Test("An idle Markdown image asks its provider to start loading")
    func idleImageStartsRequest() {
        let provider = RecordingAsyncImageProvider()
        let destination = "https://img.example.com/image.img?w=768&h=432&m=6"
        let source = "![remote](\(destination))"
        let configuration = MdnoteStyleSheet.default.editorConfiguration(
            services: MarkdownEditorServices(images: provider)
        )
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: source)

        _ = MarkdownStyler.styleAttributes(
            text: source,
            fontName: NSFont.systemFont(ofSize: 15).fontName,
            fontSize: 15,
            caretLocation: -1,
            activeTokenIndices: [],
            precomputedTokens: tokens,
            configuration: configuration
        )

        #expect(provider.requestedNames == [destination])
    }

    @Test("失败的空 alt 图片仍渲染可交互占位块")
    func failedEmptyAltImageRendersPlaceholder() throws {
        let destination = "https://img.example.com/missing.png"
        let source = "![](\(destination))"
        let provider = FailedAsyncImageProvider()
        let configuration = MdnoteStyleSheet.default.editorConfiguration(
            services: MarkdownEditorServices(images: provider)
        )
        let attributes = MarkdownStyler.styleAttributes(
            text: source,
            fontName: NSFont.systemFont(ofSize: 15).fontName,
            fontSize: 15,
            caretLocation: -1,
            activeTokenIndices: [],
            precomputedTokens: MarkdownTokenizer.parseTokensViaAST(in: source),
            configuration: configuration
        )
        let expected = NSRange(location: 0, length: (source as NSString).length)
        let metadata = try #require(attributes.last { range, values in
            range == expected && values[.blockImageSourceRange] != nil
        }?.1[.blockImageSourceRange] as? NSValue)

        #expect(metadata.rangeValue == expected)
    }

    @Test("策略阻止的网络图片携带单次加载目的地址")
    func blockedImageCarriesLoadDestination() throws {
        let destination = "http://img.example.com/image.png"
        let source = "![remote](\(destination))"
        let configuration = MdnoteStyleSheet.default.editorConfiguration(
            services: MarkdownEditorServices(images: BlockedAsyncImageProvider())
        )
        let attributes = MarkdownStyler.styleAttributes(
            text: source,
            fontName: NSFont.systemFont(ofSize: 15).fontName,
            fontSize: 15,
            caretLocation: -1,
            activeTokenIndices: [],
            precomputedTokens: MarkdownTokenizer.parseTokensViaAST(in: source),
            configuration: configuration
        )
        let expected = NSRange(location: 0, length: (source as NSString).length)
        let loadDestination = try #require(attributes.last { range, values in
            range == expected && values[.blockImageLoadDestination] != nil
        }?.1[.blockImageLoadDestination] as? String)

        #expect(loadDestination == destination)
    }
}

private struct LegacyImageProvider: EmbeddedImageProvider, @unchecked Sendable {
    func image(for reference: EmbeddedImageRequest) -> NSImage? {
        NSImage(size: NSSize(width: 20, height: 10))
    }

    func fingerprint() -> AnyHashable { 7 }
}

private final class RecordingAsyncImageProvider: EmbeddedImageProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []

    var requestedNames: [String] {
        lock.withLock { names }
    }

    func image(for reference: EmbeddedImageRequest) -> NSImage? { nil }

    func state(for reference: EmbeddedImageRequest) -> MarkdownImageState {
        .idle
    }

    func request(_ reference: EmbeddedImageRequest, priority: ImageLoadPriority) {
        lock.withLock { names.append(reference.name) }
    }

    func fingerprint() -> AnyHashable { 0 }
}

private struct FailedAsyncImageProvider: EmbeddedImageProvider {
    func image(for reference: EmbeddedImageRequest) -> NSImage? { nil }

    func state(for reference: EmbeddedImageRequest) -> MarkdownImageState {
        .failed(MarkdownImageFailure(
            code: "notFound",
            message: "网络图片加载失败"
        ))
    }

    func fingerprint() -> AnyHashable { 0 }
}

private struct BlockedAsyncImageProvider: EmbeddedImageProvider {
    func image(for reference: EmbeddedImageRequest) -> NSImage? { nil }

    func state(for reference: EmbeddedImageRequest) -> MarkdownImageState {
        .blocked(.insecureTransport)
    }

    func fingerprint() -> AnyHashable { 0 }
}

@MainActor
@Suite("Asynchronous image layout refresh")
struct AsyncImageLayoutRefreshTests {
    @Test("下载完成通知无需滚动或点击即可提交视口刷新")
    func notificationRefreshesViewportAndHeight() async throws {
        _ = NSApplication.shared
        let provider = MutableImageStateProvider()
        let source = "![remote](https://example.com/image.png)\nafter"
        let configuration = MdnoteStyleSheet.default.editorConfiguration(
            services: MarkdownEditorServices(images: provider)
        )
        let stack = HeightBehaviorStack(
            viewport: NSSize(width: 700, height: 500),
            heightBehavior: .scrolls
        )
        stack.textView.configuration = configuration
        let layoutManager = try #require(stack.textView.textLayoutManager)
        let bridge = LayoutBridge(layoutManager)
        stack.textView.layoutBridge = bridge

        let coordinator = NativeTextViewCoordinator(
            text: .constant(source),
            fontName: NSFont.systemFont(ofSize: 15).fontName,
            fontSize: 15,
            isWikiLinkActive: .constant(false),
            onLinkClick: nil,
            onInlineSelectionChange: nil
        )
        coordinator.configuration = configuration
        coordinator.layoutBridge = bridge
        coordinator.textView = stack.textView
        stack.textView.delegate = coordinator
        stack.textView.string = source
        stack.textView.setSelectedRange(NSRange(
            location: (source as NSString).length,
            length: 0
        ))
        coordinator.rebuildTextStorageAndStyle(
            stack.textView,
            from: source,
            invalidateLayout: true
        )
        stack.textView.recalcOverscroll(
            for: stack.scrollView,
            debugTag: "imageStateTestInitial"
        )
        let placeholderHeight = stack.textView.baseContentHeight

        provider.setReady(
            NSImage(size: NSSize(width: 640, height: 400))
        )
        NotificationCenter.default.post(
            name: provider.imageStateDidChangeNotification!,
            object: provider
        )
        #expect(coordinator.isImageLayoutRefreshScheduled)

        for _ in 0..<100 {
            if renderedImage(in: stack.textView)?.size.height == 400,
               !coordinator.isImageLayoutRefreshScheduled {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(renderedImage(in: stack.textView)?.size.height == 400)
        #expect(!coordinator.isImageLayoutRefreshScheduled)
        #expect(stack.textView.baseContentHeight >= placeholderHeight)
    }

    private func renderedImage(in textView: NativeTextView) -> NSImage? {
        guard let storage = textView.textStorage, storage.length > 0 else {
            return nil
        }
        var result: NSImage?
        storage.enumerateAttribute(
            .latexImage,
            in: NSRange(location: 0, length: storage.length)
        ) { value, _, stop in
            if let image = value as? NSImage {
                result = image
                stop.pointee = true
            }
        }
        return result
    }
}

private final class MutableImageStateProvider: EmbeddedImageProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var image: NSImage?
    let notificationName = Notification.Name(
        "MarkdownEngineTests.mutable-image-state.\(UUID().uuidString)"
    )

    func image(for reference: EmbeddedImageRequest) -> NSImage? {
        lock.withLock { image }
    }

    func state(for reference: EmbeddedImageRequest) -> MarkdownImageState {
        lock.withLock {
            guard let image else { return .loading }
            return .ready(image: image, revision: 1)
        }
    }

    func setReady(_ image: NSImage) {
        lock.withLock {
            self.image = image
        }
    }

    var imageStateDidChangeNotification: Notification.Name? {
        notificationName
    }

    func fingerprint() -> AnyHashable {
        lock.withLock { image == nil ? 0 : 1 }
    }
}
