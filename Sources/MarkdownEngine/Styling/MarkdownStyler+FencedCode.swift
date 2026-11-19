import AppKit

extension MarkdownTokenizer {
    @MainActor
    static func fencedCodeRequest(
        for token: MarkdownToken,
        in text: NSString,
        renderer: any FencedCodeRenderer
    ) -> FencedCodeRenderRequest? {
        guard let opening = token.markerRanges.first else { return nil }
        let info = text.substring(with: opening).drop(while: { $0 == "`" })
        let language = info.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !language.isEmpty, renderer.supports(language: language) else { return nil }
        return FencedCodeRenderRequest(
            language: language, source: text.substring(with: token.contentRange)
        )
    }
}

extension MarkdownStyler {
    static func styleFencedCode(_ ctx: StylingContext) -> [StyledRange] {
        guard let renderer = ctx.services.fencedCode else { return [] }
        // This opt-in path is driven by AppKit's main-thread text storage.
        return MainActor.assumeIsolated {
            let tokens = ctx.classified?.fencedCode ?? StylingContext.indexed(ctx.tokens, .codeBlock)
            var attrs: [StyledRange] = []
            for (index, token) in ctx.scoped(tokens) {
                guard !ctx.activeTokenIndices.contains(index),
                      token.contentRange.length > 0,
                      let request = MarkdownTokenizer.fencedCodeRequest(
                          for: token, in: ctx.nsText, renderer: renderer
                      ),
                      case let .image(image, maximumHeight) = renderer.cachedPresentation(for: request),
                      image.size.width > 0, image.size.height > 0 else { continue }

                let availableWidth = max(1, effectiveContainerWidth(for: ctx) - 12)
                let preferredWidth = renderer.preferredImageWidth(
                    for: request, naturalWidth: image.size.width, availableWidth: availableWidth
                )
                let scale = min(
                    min(availableWidth, preferredWidth) / image.size.width,
                    maximumHeight / image.size.height
                )
                guard scale.isFinite, scale > 0 else { continue }
                let bounds = CGRect(
                    x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale
                )
                if appendRenderedStandaloneBlock(
                    for: token, rawContent: request.source, image: image, imageBounds: bounds,
                    paragraphSpacingBefore: 4, paragraphSpacing: 8, alignment: .center,
                    mode: .collapsedSource(markerTexts: []), ctx: ctx, attrs: &attrs
                ) {
                    attrs.append((token.range, [
                        .renderedFencedCode: true, .backgroundColor: NSColor.clear,
                        .blockImageSourceRange: NSValue(range: token.range),
                    ]))
                }
            }
            return attrs
        }
    }
}
