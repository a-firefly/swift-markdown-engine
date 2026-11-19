import AppKit

extension NativeTextViewCoordinator {
    /// Scroll notifications can arrive many times per frame. Delay request
    /// reconciliation slightly so a fast scroll cancels only after its final
    /// prefetch range is known.
    func scheduleImageViewportUpdate(
        in textView: NSTextView,
        delay: TimeInterval = 0.12
    ) {
        imageViewportUpdateWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self, weak textView] in
            guard let self, let textView, self.textView === textView else {
                return
            }
            self.refreshImageRequests(in: textView)
        }
        imageViewportUpdateWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + max(0, delay),
            execute: workItem
        )
    }

    /// Reconciles the provider work owned by the current visible area plus one
    /// viewport of character-range prefetch on either side.
    func refreshImageRequests(
        in textView: NSTextView,
        prefetchRange explicitRange: NSRange? = nil
    ) {
        imageViewportUpdateWorkItem = nil
        guard !configuration.rawSourceMode else {
            cancelActiveImageRequests()
            return
        }

        let text = textView.string
        let nsText = text as NSString
        guard nsText.length > 0 else {
            cancelActiveImageRequests()
            return
        }
        let prefetchRange = explicitRange
            ?? imagePrefetchRange(in: textView, documentLength: nsText.length)
        let parsed = parsedDocument(for: text)
        if configuration.services.fencedCode != nil {
            MainActor.assumeIsolated {
                refreshFencedCodeRequests(in: textView, parsed: parsed, text: nsText, viewport: prefetchRange)
            }
        }
        let candidates = imageRequests(
            in: parsed,
            text: nsText,
            intersecting: prefetchRange
        )
        let provider = configuration.services.images
        var nextActive: [String: EmbeddedImageRequest] = [:]
        nextActive.reserveCapacity(candidates.count)

        for (key, request) in candidates {
            switch provider.state(for: request) {
            case .idle:
                provider.request(request, priority: .normal)
                nextActive[key] = request
            case .loading:
                // Providers must coalesce this idempotent call. Scoped providers
                // can use it to register this editor as an additional owner of a
                // request already started by another window or a manual action.
                provider.request(request, priority: .normal)
                nextActive[key] = request
            case .ready, .failed, .blocked:
                break
            }
        }

        for (key, request) in activeImageRequests
        where nextActive[key] == nil {
            provider.cancel(request)
        }
        activeImageRequests = nextActive
    }

    func cancelActiveImageRequests() {
        imageViewportUpdateWorkItem?.cancel()
        imageViewportUpdateWorkItem = nil
        fencedCodeTasks.values.forEach { $0.cancel() }
        fencedCodeTasks.removeAll()
        guard !activeImageRequests.isEmpty else { return }
        let provider = configuration.services.images
        activeImageRequests.values.forEach(provider.cancel(_:))
        activeImageRequests.removeAll(keepingCapacity: true)
    }

    private func imagePrefetchRange(
        in textView: NSTextView,
        documentLength: Int
    ) -> NSRange {
        guard
            let layoutManager = textView.textLayoutManager,
            let viewportRange = layoutManager
                .textViewportLayoutController
                .viewportRange,
            let contentManager = layoutManager.textContentManager
        else {
            return NSRange(location: 0, length: min(documentLength, 4_096))
        }

        let documentRange = contentManager.documentRange
        let location = contentManager.offset(
            from: documentRange.location,
            to: viewportRange.location
        )
        let visibleLength = contentManager.offset(
            from: viewportRange.location,
            to: viewportRange.endLocation
        )
        let overscan = max(visibleLength, 1)
        let lowerBound = max(0, location - overscan)
        let upperBound = min(
            documentLength,
            location + visibleLength + overscan
        )
        return NSRange(
            location: lowerBound,
            length: max(0, upperBound - lowerBound)
        )
    }

    private func imageRequests(
        in parsed: ParsedDocument,
        text: NSString,
        intersecting prefetchRange: NSRange
    ) -> [String: EmbeddedImageRequest] {
        var requests: [String: EmbeddedImageRequest] = [:]
        let imageTokens = parsed.classified.imageLink
            + parsed.classified.imageEmbed
        for (_, token) in imageTokens {
            guard
                NSIntersectionRange(token.range, prefetchRange).length > 0,
                token.standaloneParagraphRange(in: text) != nil,
                !MarkdownDetection.isInsideCodeBlock(
                    range: token.range,
                    codeTokens: parsed.codeTokens
                ),
                let request = imageRequest(for: token, text: text)
            else {
                continue
            }
            requests[imageRequestKey(request)] = request
        }
        return requests
    }

    private func imageRequest(
        for token: MarkdownToken,
        text: NSString
    ) -> EmbeddedImageRequest? {
        switch token.kind {
        case .imageLink:
            guard token.markerRanges.count >= 4 else { return nil }
            let start = NSMaxRange(token.markerRanges[2])
            let length = token.markerRanges[3].location - start
            guard length > 0 else { return nil }
            return EmbeddedImageRequest(
                name: text.substring(
                    with: NSRange(location: start, length: length)
                )
            )
        case .imageEmbed:
            let name = text.substring(with: token.contentRange)
            let suffix = wikiLinkID(for: token.range)
            let content = suffix?.isEmpty == false
                ? "\(name)|\(suffix!)"
                : name
            return ImageEmbedReference(content: content)?.providerRequest
        default:
            return nil
        }
    }

    private func imageRequestKey(_ request: EmbeddedImageRequest) -> String {
        [
            request.name,
            request.id ?? "",
            request.requestedWidth.map(String.init(describing:)) ?? ""
        ].joined(separator: "\u{0}")
    }
}
