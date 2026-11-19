//
//  NativeTextViewCoordinator+Notifications.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 16.03.26.
//
//  Bus-notification handlers wired up by `subscribeToBusNotifications`.
//  These translate embedder-posted requests (apply bold / italic / heading
//  level) into the corresponding ContextMenu actions, and refresh styling
//  when the syntax highlighter signals an appearance change.
//

import AppKit

extension NativeTextViewCoordinator {
    @objc func handleBoldNotification(_ notification: Notification) {
        didMarkdownBold(nil)
    }

    @objc func handleItalicNotification(_ notification: Notification) {
        didMarkdownItalic(nil)
    }

    @objc func handleHighlightNotification(_ notification: Notification) {
        didMarkdownHighlight(nil)
    }

    @objc func handleHeadingNotification(_ notification: Notification) {
        guard let level = notification.userInfo?["level"] as? Int else { return }
        let item = NSMenuItem()
        item.tag = level
        didMarkdownHeading(item)
    }

    @objc func handleStrikethroughNotification(_ notification: Notification) {
        didMarkdownStrikethrough(nil)
    }

    @objc func handleInlineCodeNotification(_ notification: Notification) {
        didMarkdownInlineCode(nil)
    }

    @objc func handleBlockquoteNotification(_ notification: Notification) {
        didMarkdownBlockquote(nil)
    }

    @objc func handleUnorderedListNotification(_ notification: Notification) {
        didMarkdownUnorderedList(nil)
    }

    @objc func handleOrderedListNotification(_ notification: Notification) {
        didMarkdownOrderedList(nil)
    }

    @objc func handleLinkNotification(_ notification: Notification) {
        didMarkdownLink(notification)
    }

    @objc func handleCodeBlockNotification(_ notification: Notification) {
        didMarkdownCodeBlock(nil)
    }

    @objc func handleHorizontalRuleNotification(_ notification: Notification) {
        didMarkdownHorizontalRule(nil)
    }

    @objc func handleImageNotification(_ notification: Notification) {
        didMarkdownImage(notification)
    }

    @objc func handleAppearanceChange(_ notification: Notification) {
        guard let tv = textView else { return }
        // Only react if the notification came from our own text view or from nil (system-wide)
        if let sender = notification.object as? NSTextView, sender !== tv {
            return
        }
        let fullRange = NSRange(location: 0, length: (tv.string as NSString).length)
        restyleTextView(tv, paragraphCandidates: [fullRange])
    }

    @objc func handleImageStateChange(_ notification: Notification) {
        guard let tv = textView else { return }
        lastImageFingerprint = configuration.services.images.fingerprint()
        let fullRange = NSRange(location: 0, length: (tv.string as NSString).length)
        guard fullRange.length > 0 else { return }
        if let destination = notification.userInfo?["destination"] as? String {
            let nsText = tv.string as NSString
            let imageRanges = imageDestinationRanges(
                destination,
                in: nsText
            )
            // A shared image store broadcasts to every editor. Ignore events
            // that do not belong to this document; in particular, an
            // outgoing document may finish loading after a document switch.
            guard !imageRanges.isEmpty else { return }
            restyleParagraphs(imageRanges, in: tv)
        } else {
            // Providers that do not identify the changed resource (for
            // example, local attachment stores) still need a full refresh.
            restyleTextView(tv, paragraphCandidates: [fullRange])
        }
        scheduleImageStateLayoutRefresh(for: tv)
    }

    private func imageDestinationRanges(
        _ destination: String,
        in text: NSString
    ) -> [NSRange] {
        guard !destination.isEmpty else { return [] }
        var ranges: [NSRange] = []
        var searchLocation = 0
        while searchLocation < text.length {
            let searchRange = NSRange(
                location: searchLocation,
                length: text.length - searchLocation
            )
            let match = text.range(
                of: destination,
                options: [],
                range: searchRange
            )
            guard match.location != NSNotFound else { break }
            ranges.append(text.paragraphRange(for: match))
            let nextLocation = NSMaxRange(match)
            searchLocation = nextLocation > searchLocation
                ? nextLocation
                : searchLocation + 1
        }

        // A URL can occur more than once in one paragraph. Restyling the
        // paragraph once is sufficient and avoids duplicate work.
        var uniqueRanges: [NSRange] = []
        for range in ranges where !uniqueRanges.contains(where: { $0 == range }) {
            uniqueRanges.append(range)
        }
        return uniqueRanges
    }

    /// Attribute edits are coalesced by TextKit 2. If an async image changes
    /// dimensions without a mouse/scroll event, the current viewport can keep
    /// displaying its old fragment until another interaction triggers layout.
    /// Refresh on the next main-loop turn, after text storage has committed the
    /// new image attributes, and remeasure the managed document frame as well.
    func scheduleImageStateLayoutRefresh(
        for textView: NSTextView, viewportAnchor: ProgressiveViewportAnchor? = nil
    ) {
        guard !isImageLayoutRefreshScheduled else { return }
        isImageLayoutRefreshScheduled = true
        DispatchQueue.main.async { [weak self, weak textView] in
            guard let self else { return }
            self.isImageLayoutRefreshScheduled = false
            guard
                self.textView === textView,
                let nativeTextView = textView as? NativeTextView,
                let layoutManager = nativeTextView.textLayoutManager
            else {
                return
            }

            layoutManager.invalidateLayout(for: layoutManager.documentRange)
            nativeTextView.pendingFullLayoutMeasure = true
            if let scrollView = nativeTextView.enclosingScrollView {
                nativeTextView.recalcOverscroll(
                    for: scrollView,
                    debugTag: "imageStateChange"
                )
                (scrollView as? ClampedScrollView)?.clampToInsets()
            } else {
                layoutManager.ensureLayout(for: layoutManager.documentRange)
            }
            if let viewportAnchor {
                self.restoreProgressiveViewportAnchor(viewportAnchor, in: nativeTextView)
            }
            layoutManager.textViewportLayoutController.layoutViewport()
            if viewportAnchor != nil || self.configuration.services.fencedCode != nil {
                self.updateCodeBlockSelection(textView: nativeTextView)
            }
            nativeTextView.needsLayout = true
            nativeTextView.needsDisplay = true
            nativeTextView.superview?.needsDisplay = true
            nativeTextView.layoutSubtreeIfNeeded()
            nativeTextView.displayIfNeeded()
        }
    }
}
