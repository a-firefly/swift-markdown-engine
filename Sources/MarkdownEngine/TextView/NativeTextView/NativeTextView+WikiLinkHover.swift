//
//  NativeTextView+WikiLinkHover.swift
//  MarkdownEngine
//

import AppKit

extension NativeTextView {
    func updateWikiLinkHover(with event: NSEvent) {
        guard dragStartMouseScreenLoc == nil,
              selectedRange().length == 0,
              let coordinator = delegate as? NativeTextViewCoordinator,
              !coordinator.isWikiLinkActive,
              let layoutBridge,
              let textContainer,
              enclosingScrollView != nil else {
            clearWikiLinkHover(allowsDelayedDismissal: true)
            return
        }

        let viewPoint = convert(event.locationInWindow, from: nil)
        let containerPoint = CGPoint(
            x: viewPoint.x - textContainerOrigin.x,
            y: viewPoint.y - textContainerOrigin.y
        )
        var fraction: CGFloat = 0
        let characterIndex = layoutBridge.characterIndex(
            for: containerPoint,
            in: textContainer,
            fractionOfDistanceBetweenInsertionPoints: &fraction
        )
        guard characterIndex != NSNotFound,
              let candidate = coordinator.wikiLinkHoverCandidate(
                in: self,
                at: characterIndex
              ),
              let anchorRect = wikiLinkAnchorRect(
                for: candidate.displayRange
              ) else {
            clearWikiLinkHover(allowsDelayedDismissal: true)
            return
        }
        let localAnchorRect = layoutBridge.boundingRect(
            forCharacterRange: candidate.displayRange,
            in: textContainer
        ).offsetBy(
            dx: textContainerOrigin.x,
            dy: textContainerOrigin.y
        )
        guard localAnchorRect.insetBy(dx: -2, dy: -2).contains(viewPoint) else {
            clearWikiLinkHover(allowsDelayedDismissal: true)
            return
        }

        let description =
            NativeTextViewCoordinator.wikiLinkAccessibilityDescription(
                state: candidate.state,
                displayName: candidate.displayName
            )
        let previous = activeWikiLinkHover
        let phase: WikiLinkHoverPhase =
            previous?.displayRange == candidate.displayRange
            && previous?.state == candidate.state
                ? .move
                : .enter
        if phase == .enter {
            clearWikiLinkHover(allowsDelayedDismissal: true)
        }
        let hover = WikiLinkHover(
            phase: phase,
            state: candidate.state,
            displayName: candidate.displayName,
            displayRange: candidate.displayRange,
            anchorRect: anchorRect,
            accessibilityDescription: description
        )
        activeWikiLinkHover = hover
        coordinator.onWikiLinkHover?(hover)
    }

    func clearWikiLinkHover(allowsDelayedDismissal: Bool = false) {
        guard let hover = activeWikiLinkHover else { return }
        activeWikiLinkHover = nil
        (delegate as? NativeTextViewCoordinator)?.onWikiLinkHover?(
            WikiLinkHover(
                phase: .exit,
                state: hover.state,
                displayName: hover.displayName,
                displayRange: hover.displayRange,
                anchorRect: hover.anchorRect,
                accessibilityDescription: hover.accessibilityDescription,
                allowsDelayedDismissal: allowsDelayedDismissal
            )
        )
    }

    private func wikiLinkAnchorRect(
        for range: NSRange
    ) -> CGRect? {
        return viewRect(forCharacterRange: range, using: layoutBridge)
    }
}
