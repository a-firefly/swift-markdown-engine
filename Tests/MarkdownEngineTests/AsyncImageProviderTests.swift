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
