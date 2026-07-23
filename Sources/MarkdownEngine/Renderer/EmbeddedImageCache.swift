//
//  EmbeddedImageCache.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 16.03.26.
//

import AppKit
import CoreGraphics

/// Parsed `![[name|optional-id|optional-width]]` reference.
public struct ImageEmbedReference: Sendable {
    public let name: String
    public let nodeID: UUID?
    public let requestedWidth: CGFloat?

    public init(name: String, nodeID: UUID? = nil, requestedWidth: CGFloat? = nil) {
        self.name = name
        self.nodeID = nodeID
        self.requestedWidth = requestedWidth
    }

    public init?(content: String) {
        let parts = content
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        guard let name = parts.first, !name.isEmpty else { return nil }

        var parsedID: UUID?
        var parsedWidth: CGFloat?

        for part in parts.dropFirst() where !part.isEmpty {
            if parsedID == nil, let id = UUID(uuidString: part) {
                parsedID = id
                continue
            }
            if parsedWidth == nil, let value = Double(part), value > 0 {
                parsedWidth = CGFloat(value)
            }
        }

        self.init(name: name, nodeID: parsedID, requestedWidth: parsedWidth)
    }

    public static func parse(markdown: String) -> ImageEmbedReference? {
        guard markdown.hasPrefix("![["), markdown.hasSuffix("]]") else { return nil }
        return ImageEmbedReference(content: String(markdown.dropFirst(3).dropLast(2)))
    }

    public var markdown: String {
        var parts = [name]
        if let nodeID {
            parts.append(nodeID.uuidString)
        }
        if let requestedWidth, requestedWidth > 0 {
            let widthValue = Double(requestedWidth)
            parts.append(widthValue.rounded() == widthValue ? String(Int(widthValue)) : String(widthValue))
        }
        return "![[\(parts.joined(separator: "|"))]]"
    }

    /// Convert to the engine-side request shape consumed by `EmbeddedImageProvider`.
    public var providerRequest: EmbeddedImageRequest {
        EmbeddedImageRequest(
            name: name,
            id: nodeID?.uuidString,
            requestedWidth: requestedWidth
        )
    }
}

/// Caches images returned by an ``EmbeddedImageProvider``. The cache
/// invalidates when the provider's fingerprint changes, so the engine
/// stays correct even when the embedder swaps out its data source.
final class EmbeddedImageCache {
    static let shared = EmbeddedImageCache()
    private init() {}

    private var cache: [String: NSImage] = [:]
    private var lastFingerprint: AnyHashable?

    func image(
        for reference: ImageEmbedReference,
        services: MarkdownEditorServices,
        requestIfIdle: Bool = true
    ) -> NSImage? {
        let currentFingerprint = services.images.fingerprint()
        if currentFingerprint != lastFingerprint {
            cache.removeAll()
            lastFingerprint = currentFingerprint
        }

        let cacheKey = reference.nodeID?.uuidString ?? reference.name
        if let cached = cache[cacheKey] {
            return cached
        }

        let request = reference.providerRequest
        let image: NSImage
        switch services.images.state(for: request) {
        case .ready(let resolved, _):
            image = resolved
        case .idle:
            if requestIfIdle {
                services.images.request(request, priority: .normal)
            }
            return nil
        case .loading, .failed, .blocked:
            return nil
        }

        cache[cacheKey] = image
        return image
    }
}
