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
        restyleTextView(tv, paragraphCandidates: [fullRange])
        scheduleImageStateLayoutRefresh(for: tv)
    }

    /// Attribute edits are coalesced by TextKit 2. If an async image changes
    /// dimensions without a mouse/scroll event, the current viewport can keep
    /// displaying its old fragment until another interaction triggers layout.
    /// Refresh on the next main-loop turn, after text storage has committed the
    /// new image attributes, and remeasure the managed document frame as well.
    private func scheduleImageStateLayoutRefresh(for textView: NSTextView) {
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
            layoutManager.textViewportLayoutController.layoutViewport()
            nativeTextView.needsLayout = true
            nativeTextView.needsDisplay = true
            nativeTextView.superview?.needsDisplay = true
            nativeTextView.layoutSubtreeIfNeeded()
            nativeTextView.displayIfNeeded()
        }
    }
}
