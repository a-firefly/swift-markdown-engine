//
//  NativeTextViewCoordinator+OutlineNavigation.swift
//  MarkdownEngine
//

import AppKit

enum MarkdownOutlineScrollAttempt: Equatable {
    case performed
    case rejected
    case needsLayout
}

extension NativeTextViewCoordinator {
    func updateActiveOutlineHandler(
        _ handler: ((MarkdownOutlineAnchor?) -> Void)?
    ) {
        let shouldReplay = onActiveOutlineAnchorChange == nil
            && handler != nil
        onActiveOutlineAnchorChange = handler
        if handler == nil {
            activeOutlineUpdateWorkItem?.cancel()
            activeOutlineUpdateWorkItem = nil
            activeOutlineUpdateGeneration &+= 1
            return
        }
        if shouldReplay {
            hasReportedActiveOutlineAnchor = false
            scheduleActiveOutlineUpdate()
        }
    }

    /// Clears transient navigation owned by the outgoing editor document.
    /// The reset is delivered before the next viewport-derived anchor so a
    /// host never displays the previous document's active section.
    func prepareForOutlineDocumentSwitch(to newDocumentID: String) {
        outlineScrollWorkItem?.cancel()
        outlineScrollWorkItem = nil
        pendingOutlineScrollRequest = nil
        outlineScrollAttemptCount = 0
        activeOutlineUpdateWorkItem?.cancel()
        activeOutlineUpdateWorkItem = nil
        activeOutlineUpdateGeneration &+= 1
        hasReportedActiveOutlineAnchor = false
        lastReportedActiveOutlineAnchor = nil

        guard onActiveOutlineAnchorChange != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.documentId == newDocumentID else { return }
            self.reportActiveOutlineAnchor(nil)
            self.scheduleActiveOutlineUpdate()
        }
    }

    func cancelOutlineNavigation() {
        outlineScrollWorkItem?.cancel()
        outlineScrollWorkItem = nil
        pendingOutlineScrollRequest = nil
        outlineScrollAttemptCount = 0
        activeOutlineUpdateWorkItem?.cancel()
        activeOutlineUpdateWorkItem = nil
        activeOutlineUpdateGeneration &+= 1
    }

    /// Queues one request after SwiftUI's update pass and the synchronous
    /// document rebuild. Invalid document/revision anchors are consumed
    /// immediately so they cannot execute after a later document switch.
    func scheduleOutlineScrollRequest(
        _ request: MarkdownEditorScrollRequest?,
        in textView: NSTextView
    ) {
        guard let request,
              request.id != lastHandledScrollRequestID,
              request.id != pendingOutlineScrollRequest?.id else {
            return
        }
        guard request.anchor.documentID == documentId else {
            lastHandledScrollRequestID = request.id
            return
        }
        // `makeNSView` may receive the request before the first parse. Leave it
        // unconsumed so the following `updateNSView` can validate and execute
        // it against the initial snapshot.
        guard outlinePublisher.snapshot != nil else { return }
        guard currentOutlineItem(for: request.anchor) != nil else {
            lastHandledScrollRequestID = request.id
            return
        }

        outlineScrollWorkItem?.cancel()
        pendingOutlineScrollRequest = request
        outlineScrollAttemptCount = 0
        enqueuePendingOutlineScroll(in: textView)
    }

    private func enqueuePendingOutlineScroll(in textView: NSTextView) {
        let workItem = DispatchWorkItem { [weak self, weak textView] in
            guard let self, let textView else { return }
            self.outlineScrollWorkItem = nil
            self.performPendingOutlineScroll(in: textView)
        }
        outlineScrollWorkItem = workItem
        DispatchQueue.main.async(execute: workItem)
    }

    private func performPendingOutlineScroll(in textView: NSTextView) {
        guard let request = pendingOutlineScrollRequest else { return }
        outlineScrollAttemptCount += 1
        switch attemptOutlineScroll(request, in: textView) {
        case .performed, .rejected:
            lastHandledScrollRequestID = request.id
            pendingOutlineScrollRequest = nil
            outlineScrollAttemptCount = 0
        case .needsLayout:
            if outlineScrollAttemptCount < 2 {
                enqueuePendingOutlineScroll(in: textView)
            } else {
                lastHandledScrollRequestID = request.id
                pendingOutlineScrollRequest = nil
                outlineScrollAttemptCount = 0
            }
        }
    }

    @discardableResult
    func attemptOutlineScroll(
        _ request: MarkdownEditorScrollRequest,
        in textView: NSTextView
    ) -> MarkdownOutlineScrollAttempt {
        guard request.id != lastHandledScrollRequestID,
              let item = currentOutlineItem(for: request.anchor) else {
            return .rejected
        }
        let documentLength = (textView.string as NSString).length
        guard item.fullRange.location >= 0,
              item.fullRange.location < documentLength,
              NSMaxRange(item.fullRange) <= documentLength,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let scrollView = textView.enclosingScrollView,
              let clampedScrollView = scrollView as? ClampedScrollView,
              !clampedScrollView.fitsContent else {
            return .rejected
        }
        guard let headingLocation = contentManager.location(
            layoutManager.documentRange.location,
            offsetBy: item.fullRange.location
        ) else {
            return .rejected
        }

        // Settle all preceding layout before trusting the heading's Y. Tables,
        // images and wrapped paragraphs above it may otherwise still use
        // estimated heights and produce a visibly wrong destination.
        if let settledEnd = contentManager.location(
            layoutManager.documentRange.location,
            offsetBy: min(NSMaxRange(item.contentRange), documentLength)
        ), let settledRange = NSTextRange(
            location: layoutManager.documentRange.location,
            end: settledEnd
        ) {
            layoutManager.ensureLayout(for: settledRange)
        }

        var headingFrame: CGRect?
        layoutManager.enumerateTextLayoutFragments(
            from: headingLocation,
            options: [.ensuresLayout]
        ) { fragment in
            headingFrame = fragment.layoutFragmentFrame
            return false
        }
        guard let headingFrame else { return .needsLayout }

        let clipView = scrollView.contentView
        let proposedY = headingFrame.minY
            + textView.frame.origin.y
            - scrollView.contentInsets.top
            - max(0, request.topPadding)
        let targetY = clampedScrollView.clampedVerticalOrigin(
            for: proposedY
        )
        let target = NSPoint(x: clipView.bounds.origin.x, y: targetY)
        let shouldAnimate = request.animated
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if shouldAnimate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(
                    name: .easeInEaseOut
                )
                clipView.animator().setBoundsOrigin(target)
            } completionHandler: { [weak self, weak scrollView] in
                guard let self, let scrollView else { return }
                scrollView.reflectScrolledClipView(scrollView.contentView)
                (scrollView as? ClampedScrollView)?.clampToInsets()
                self.scheduleActiveOutlineUpdate()
            }
        } else {
            clipView.scroll(to: target)
            scrollView.reflectScrolledClipView(clipView)
            clampedScrollView.clampToInsets()
            scheduleActiveOutlineUpdate()
        }
        return .performed
    }

    func scheduleActiveOutlineUpdate() {
        guard onActiveOutlineAnchorChange != nil,
              activeOutlineUpdateWorkItem == nil else {
            return
        }
        activeOutlineUpdateGeneration &+= 1
        let generation = activeOutlineUpdateGeneration
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.activeOutlineUpdateGeneration == generation else {
                return
            }
            self.activeOutlineUpdateWorkItem = nil
            self.updateActiveOutlineAnchorNow()
        }
        activeOutlineUpdateWorkItem = workItem
        DispatchQueue.main.async(execute: workItem)
    }

    func updateActiveOutlineAnchorNow() {
        guard onActiveOutlineAnchorChange != nil,
              let snapshot = outlinePublisher.snapshot,
              snapshot.documentID == documentId,
              !snapshot.items.isEmpty,
              let textView,
              let nativeTextView = textView as? NativeTextView,
              let scrollView = textView.enclosingScrollView else {
            reportActiveOutlineAnchor(nil)
            return
        }

        let referenceDocumentY = scrollView.contentView.bounds.origin.y
            + scrollView.contentInsets.top
            + 24
        let referenceTextY = referenceDocumentY - textView.frame.origin.y
        guard referenceTextY >= 0 else {
            reportActiveOutlineAnchor(nil)
            return
        }
        let probe = NSPoint(
            x: nativeTextView.textContainerInset.width + 1,
            y: referenceTextY
        )
        let documentLength = (textView.string as NSString).length
        var location = nativeTextView.characterIndexForInsertion(at: probe)
        if location == NSNotFound {
            location = referenceTextY >= textView.bounds.maxY
                ? documentLength
                : 0
        }
        location = min(max(location, 0), documentLength)

        var lower = 0
        var upper = snapshot.items.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if snapshot.items[middle].id.utf16Location <= location {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        var candidateIndex = lower - 1
        guard candidateIndex >= 0 else {
            reportActiveOutlineAnchor(nil)
            return
        }

        // `characterIndexForInsertion` may snap forward across paragraph
        // spacing. Keep the previous section until the reference line reaches
        // the actual heading fragment.
        if let frame = outlineFrame(
            for: snapshot.items[candidateIndex],
            in: textView
        ), referenceTextY + 0.5 < frame.minY {
            candidateIndex -= 1
        }
        let anchor = candidateIndex >= 0
            ? snapshot.items[candidateIndex].id
            : nil
        reportActiveOutlineAnchor(anchor)
    }

    private func currentOutlineItem(
        for anchor: MarkdownOutlineAnchor
    ) -> MarkdownOutlineItem? {
        guard anchor.documentID == documentId,
              let snapshot = outlinePublisher.snapshot,
              snapshot.documentID == anchor.documentID,
              snapshot.revision == anchor.revision,
              let item = snapshot.items.first(where: { $0.id == anchor }),
              cachedParsedDocument?.tokens.contains(where: {
                  $0.kind == .heading
                      && $0.range.location == anchor.utf16Location
              }) == true else {
            return nil
        }
        return item
    }

    private func outlineFrame(
        for item: MarkdownOutlineItem,
        in textView: NSTextView
    ) -> CGRect? {
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let location = contentManager.location(
                  layoutManager.documentRange.location,
                  offsetBy: item.fullRange.location
              ) else {
            return nil
        }
        var result: CGRect?
        layoutManager.enumerateTextLayoutFragments(
            from: location,
            options: [.ensuresLayout]
        ) { fragment in
            result = fragment.layoutFragmentFrame
            return false
        }
        return result
    }

    private func reportActiveOutlineAnchor(
        _ anchor: MarkdownOutlineAnchor?
    ) {
        guard !hasReportedActiveOutlineAnchor
                || lastReportedActiveOutlineAnchor != anchor else {
            return
        }
        hasReportedActiveOutlineAnchor = true
        lastReportedActiveOutlineAnchor = anchor
        onActiveOutlineAnchorChange?(anchor)
    }
}
