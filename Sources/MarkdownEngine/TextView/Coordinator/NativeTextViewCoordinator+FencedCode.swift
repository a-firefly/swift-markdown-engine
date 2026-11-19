import AppKit

extension NativeTextViewCoordinator {
    @MainActor
    func refreshFencedCodeRequests(
        in textView: NSTextView, parsed: ParsedDocument, text: NSString, viewport: NSRange
    ) {
        guard let renderer = configuration.services.fencedCode else { return }
        let candidates = MarkdownStyler.scopedSlice(
            parsed.codeBlockTokensWithIndices, lo: viewport.location, hi: NSMaxRange(viewport)
        )
        let canApplyPresentation = !textView.hasMarkedText()
        var wanted = Set<FencedCodeRenderRequest>()
        var readyRanges: [NSRange] = []
        var hasDiagnostic = false
        for (index, token) in candidates {
            guard !activeTokenIndices.contains(index),
                  textView.textStorage?.attribute(
                      .renderedFencedCode, at: token.range.location, effectiveRange: nil
                  ) == nil,
                  let request = MarkdownTokenizer.fencedCodeRequest(for: token, in: text, renderer: renderer)
            else { continue }

            switch renderer.cachedPresentation(for: request) {
            case .image:
                if canApplyPresentation, token.contentRange.length > 0 {
                    readyRanges.append(token.range)
                }
            case .diagnostic:
                hasDiagnostic = true
            case .source:
                break
            case nil:
                if wanted.count < 4 { wanted.insert(request) }
            }
        }

        for request in Array(fencedCodeTasks.keys) where !wanted.contains(request) {
            fencedCodeTasks.removeValue(forKey: request)?.cancel()
        }
        for request in wanted where fencedCodeTasks[request] == nil {
            fencedCodeTasks[request] = Task { @MainActor [weak self, weak textView] in
                await renderer.preparePresentation(for: request)
                guard !Task.isCancelled, let self, let textView, self.textView === textView else { return }
                self.fencedCodeTasks.removeValue(forKey: request)
                self.scheduleImageViewportUpdate(in: textView, delay: 0)
            }
        }

        if !readyRanges.isEmpty {
            let anchor = captureProgressiveViewportAnchor(in: textView)
            restyleParagraphs(readyRanges, in: textView)
            scheduleImageStateLayoutRefresh(for: textView, viewportAnchor: anchor)
        } else if hasDiagnostic {
            updateCodeBlockSelection(textView: textView)
        }
    }
}
