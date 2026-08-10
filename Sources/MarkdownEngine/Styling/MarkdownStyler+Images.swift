//
//  MarkdownStyler+Images.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 16.03.26.
//
//  Image embed (`![[...]]`) styling and layout.
//

import AppKit
import Foundation

extension MarkdownStyler {

    // MARK: Markdown Image Links ![alt](url)

    /// Style standalone `![alt](url)` paragraphs by routing the URL through
    /// the embedder's `EmbeddedImageProvider` (URL goes into the request's
    /// `name` field — providers that don't speak URLs simply return `nil`,
    /// at which point we fall back to dimming the markdown source).
    static func styleImageLinks(_ ctx: StylingContext) -> [StyledRange] {
        var attrs: [StyledRange] = []
        for (idx, token) in ctx.scoped(ctx.imageLinkIndexed) {
            if MarkdownDetection.isInsideCodeBlock(range: token.range, codeTokens: ctx.codeTokens) { continue }

            // The URL lives between markerRanges[2] ('(') and markerRanges[3] (')').
            guard token.markerRanges.count >= 4 else {
                appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
                continue
            }
            let openParen = token.markerRanges[2]
            let closeParen = token.markerRanges[3]
            let urlStart = NSMaxRange(openParen)
            let urlLength = closeParen.location - urlStart
            guard urlLength > 0 else {
                appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
                continue
            }
            let urlRange = NSRange(location: urlStart, length: urlLength)
            let url = ctx.nsText.substring(with: urlRange)
            let isActive = ctx.activeTokenIndices.contains(idx)

            let imageEmbedConfig = ctx.configuration.imageEmbed
            let maxWidth: CGFloat = {
                if let tc = ctx.layoutBridge?.firstTextContainer {
                    let w = tc.containerSize.width - tc.lineFragmentPadding * 2
                    if w > 0 && w < imageEmbedConfig.unreasonableMaxWidth { return w }
                }
                return imageEmbedConfig.fallbackMaxWidth
            }()

            let request = EmbeddedImageRequest(name: url)
            let image: NSImage
            let loadDestination: String?
            switch ctx.services.images.state(for: request) {
            case .ready(let resolved, _):
                image = resolved
                loadDestination = nil
            case .idle:
                if ctx.shouldRequestImage(in: token.range) {
                    ctx.services.images.request(request, priority: .normal)
                }
                image = imagePlaceholder(
                    symbol: "↻",
                    message: ctx.services.images.loadingMessage(for: request)
                        ?? "正在加载图片…",
                    maxWidth: maxWidth,
                    theme: ctx.configuration.theme
                )
                loadDestination = nil
            case .loading:
                image = imagePlaceholder(
                    symbol: "↻",
                    message: ctx.services.images.loadingMessage(for: request)
                        ?? "正在加载图片…",
                    maxWidth: maxWidth,
                    theme: ctx.configuration.theme
                )
                loadDestination = nil
            case .failed(let failure):
                image = imagePlaceholder(
                    symbol: "!",
                    message: failure.message,
                    maxWidth: maxWidth,
                    theme: ctx.configuration.theme
                )
                loadDestination = nil
            case .blocked(.unsupportedSource):
                appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
                continue
            case .blocked(let reason):
                image = imagePlaceholder(
                    symbol: "!",
                    message: blockedImageMessage(reason),
                    maxWidth: maxWidth,
                    theme: ctx.configuration.theme
                )
                switch reason {
                case .automaticLoadingDisabled, .insecureTransport:
                    loadDestination = url
                case .userConsentRequired, .unsupportedSource:
                    loadDestination = nil
                }
            }

            let minWidth = imageEmbedConfig.minimumWidth
            let imageSize = image.size
            let targetWidth = min(max(imageSize.width, minWidth), maxWidth)
            let scale = imageSize.width > 0 ? targetWidth / imageSize.width : 1
            let displayWidth = imageSize.width * scale
            let displayHeight = imageSize.height * scale
            let imageBounds = CGRect(x: 0, y: 0, width: displayWidth, height: displayHeight)

            // 空 alt (`![](url)`) 没有可承载折叠锚点的字符，改用 URL
            // 范围作为视觉锚点，完整 sourceRange 仍保持不变。
            let renderToken = token.contentRange.length > 0 ? token : MarkdownToken(
                kind: token.kind,
                range: token.range,
                contentRange: urlRange,
                markerRanges: token.markerRanges
            )
            let rawContent = ctx.nsText.substring(with: renderToken.contentRange)
            let rendered: Bool
            if isActive {
                rendered = appendRenderedStandaloneBlock(
                    for: renderToken,
                    rawContent: rawContent,
                    image: image,
                    imageBounds: imageBounds,
                    paragraphSpacingBefore: imageEmbedConfig.paragraphSpacing,
                    paragraphSpacing: imageEmbedConfig.paragraphSpacing,
                    alignment: .left,
                    mode: .visibleSource(imageGap: imageEmbedConfig.imageGap),
                    ctx: ctx,
                    attrs: &attrs
                )
            } else {
                rendered = appendRenderedStandaloneBlock(
                    for: renderToken,
                    rawContent: rawContent,
                    image: image,
                    imageBounds: imageBounds,
                    paragraphSpacingBefore: imageEmbedConfig.paragraphSpacing,
                    paragraphSpacing: imageEmbedConfig.paragraphSpacing,
                    alignment: .left,
                    mode: .collapsedSource(markerTexts: ["![", "]", "(", ")"]),
                    ctx: ctx,
                    attrs: &attrs
                )
                if rendered, token.contentRange.length > 0 {
                    // The standalone helper hides the alt text + the four
                    // markers, but the URL between '(' and ')' is its own
                    // range and stays visible unless we collapse it too.
                    let urlText = ctx.nsText.substring(with: urlRange)
                    attrs.append((urlRange, [
                        .foregroundColor: NSColor.clear,
                        .font: ctx.latexMarkerFont,
                        .kern: -HeadingHelpers.textWidth(urlText, font: ctx.latexMarkerFont)
                    ]))
                }
            }
            if rendered {
                // 绘制锚点会随折叠/展开模式变化；交互始终绑定完整图片 token。
                var interactionAttributes: [NSAttributedString.Key: Any] = [
                    .blockImageSourceRange: NSValue(range: token.range)
                ]
                if !isActive, let loadDestination {
                    interactionAttributes[.blockImageLoadDestination] = loadDestination
                }
                attrs.append((token.range, interactionAttributes))
            } else {
                appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
            }
        }
        return attrs
    }

    private static let imagePlaceholderCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    private static func imagePlaceholder(
        symbol: String,
        message: String,
        maxWidth: CGFloat,
        theme: MarkdownEditorTheme
    ) -> NSImage {
        let width = max(220, min(maxWidth, 520))
        let height: CGFloat = 88
        let key = "\(symbol)|\(message)|\(Int(width.rounded()))|\(theme.mutedText.description)" as NSString
        if let cached = imagePlaceholderCache.object(forKey: key) {
            return cached
        }

        let size = NSSize(width: width, height: height)
        let image = NSImage(size: size, flipped: true) { rect in
            let background = NSColor.quaternaryLabelColor.withAlphaComponent(0.35)
            let border = NSColor.separatorColor
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            background.setFill()
            path.fill()
            border.setStroke()
            path.lineWidth = 1
            path.stroke()

            let symbolAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 24, weight: .semibold),
                .foregroundColor: theme.mutedText
            ]
            (symbol as NSString).draw(
                in: NSRect(x: 20, y: 27, width: 28, height: 34),
                withAttributes: symbolAttributes
            )

            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let messageAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 14),
                .foregroundColor: theme.mutedText,
                .paragraphStyle: paragraph
            ]
            (message as NSString).draw(
                with: NSRect(x: 58, y: 32, width: max(0, rect.width - 78), height: 24),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: messageAttributes
            )
            return true
        }
        imagePlaceholderCache.setObject(image, forKey: key)
        return image
    }

    private static func blockedImageMessage(_ reason: MarkdownImageBlockReason) -> String {
        switch reason {
        case .userConsentRequired:
            "等待允许加载网络图片"
        case .automaticLoadingDisabled:
            "自动加载已关闭，点击加载此图片"
        case .insecureTransport:
            "HTTP 图片，点击确认后加载"
        case .unsupportedSource:
            "不支持的图片来源"
        }
    }

    // MARK: Image Embeds ![[Name]]

    static func styleImageEmbeds(_ ctx: StylingContext) -> [StyledRange] {
        var attrs: [StyledRange] = []
        for (idx, token) in ctx.scoped(ctx.imageEmbedIndexed) {
            if MarkdownDetection.isInsideCodeBlock(range: token.range, codeTokens: ctx.codeTokens) { continue }

            let isActive = ctx.activeTokenIndices.contains(idx)
            let rawContent = ctx.nsText.substring(with: token.contentRange)  // = display name (no suffix)
            // The uuid|width suffix lives in the `.wikiLinkID` side-channel (same as node links).
            let suffix = ctx.wikiLinkIDProvider(token.range)
            // Re-apply the attribute every restyle so makeStorageState can recover the suffix on
            // save — even on the image-not-found path (mirrors styleWikiLink). Load-bearing.
            if let suffix, !suffix.isEmpty {
                attrs.append((token.contentRange, [.wikiLinkID: suffix]))
            }
            let referenceContent = (suffix?.isEmpty == false) ? "\(rawContent)|\(suffix!)" : rawContent
            guard let reference = ImageEmbedReference(content: referenceContent) else {
                appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
                continue
            }

            if let image = EmbeddedImageCache.shared.image(
                for: reference,
                services: ctx.services,
                requestIfIdle: ctx.shouldRequestImage(in: token.range)
            ) {
                let imageEmbedConfig = ctx.configuration.imageEmbed
                // Determine max width from text container
                let maxWidth: CGFloat = {
                    if let tc = ctx.layoutBridge?.firstTextContainer {
                        let w = tc.containerSize.width - tc.lineFragmentPadding * 2
                        if w > 0 && w < imageEmbedConfig.unreasonableMaxWidth { return w }
                    }
                    return imageEmbedConfig.fallbackMaxWidth
                }()

                let minWidth = imageEmbedConfig.minimumWidth
                let imageSize = image.size
                let targetWidth: CGFloat
                if let rw = reference.requestedWidth, rw > 0 {
                    targetWidth = min(max(rw, minWidth), maxWidth)
                } else {
                    targetWidth = min(imageSize.width, maxWidth)
                }
                let scale = targetWidth / imageSize.width
                let displayWidth = imageSize.width * scale
                let displayHeight = imageSize.height * scale
                let imageBounds = CGRect(x: 0, y: 0, width: displayWidth, height: displayHeight)
                let rendered: Bool
                if isActive {
                    rendered = appendRenderedStandaloneBlock(
                        for: token,
                        rawContent: rawContent,
                        image: image,
                        imageBounds: imageBounds,
                        paragraphSpacingBefore: imageEmbedConfig.paragraphSpacing,
                        paragraphSpacing: imageEmbedConfig.paragraphSpacing,
                        alignment: .left,
                        mode: .visibleSource(imageGap: imageEmbedConfig.imageGap),
                        ctx: ctx,
                        attrs: &attrs
                    )
                } else {
                    rendered = appendRenderedStandaloneBlock(
                        for: token,
                        rawContent: rawContent,
                        image: image,
                        imageBounds: imageBounds,
                        paragraphSpacingBefore: imageEmbedConfig.paragraphSpacing,
                        paragraphSpacing: imageEmbedConfig.paragraphSpacing,
                        alignment: .left,
                        mode: .collapsedSource(markerTexts: ["![[", "]]"]),
                        ctx: ctx,
                        attrs: &attrs
                    )
                }
                if rendered {
                    attrs.append((token.range, [
                        .blockImageSourceRange: NSValue(range: token.range)
                    ]))
                } else {
                    appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
                }
            } else {
                // Image not found — show syntax with marker coloring (like broken link)
                appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
            }
        }
        return attrs
    }
}
