//
//  ClampedScrollView.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 18.02.26.
//

// Scroll view that keeps vertical scrolling within a clean top and bottom range.
import AppKit

final class ClampedScrollView: NSScrollView {
    /// When true, the scroll view has no scrollable range — the editor reports its
    /// own height to SwiftUI and the enclosing scroll view owns paging.
    var fitsContent: Bool = false

    /// Saved at the start of every live-resize (including spurious one-click resizes triggered by edge-cursor clicks) so the position is restored when the resize ends. Without this, NSScrollView's default top-anchor-during-resize would jolt a bottom-anchored user back up by hundreds of points on a single edge click.
    private var scrollYBeforeLiveResize: CGFloat?

    override var intrinsicContentSize: NSSize {
        guard fitsContent, let container = documentView as? NativeTextViewContainer else {
            return super.intrinsicContentSize
        }
        return NSSize(width: NSView.noIntrinsicMetric, height: container.scrollableContentHeight)
    }

    override func scrollWheel(with event: NSEvent) {
        if fitsContent {
            // No scrollable range — forward to the responder chain so the
            // enclosing (SwiftUI) scroll view receives the event. In the
            // standard SwiftUI hosting layout nextResponder is the clip view's
            // superview; if the hosting hierarchy ever differs, AppKit's
            // default responder-chain traversal still routes the event up.
            nextResponder?.scrollWheel(with: event)
            return
        }
        super.scrollWheel(with: event)
        clampToInsets()
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        guard !fitsContent else { return }
        scrollYBeforeLiveResize = contentView.bounds.origin.y
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        guard !fitsContent else { return }
        if let y = scrollYBeforeLiveResize {
            contentView.scroll(to: NSPoint(x: contentView.bounds.origin.x, y: y))
            reflectScrolledClipView(contentView)
            clampToInsets()
        }
        scrollYBeforeLiveResize = nil
    }

    func clampToInsets() {
        guard !fitsContent else { return }
        guard documentView != nil else { return }
        let b = contentView.bounds
        let clampedY = clampedVerticalOrigin(for: b.origin.y)
        if clampedY != b.origin.y {
            contentView.scroll(to: NSPoint(x: b.origin.x, y: clampedY))
            reflectScrolledClipView(contentView)
        }
    }

    /// Resolves the legal vertical destination without changing the clip view.
    /// Outline navigation uses this before animation so it never overshoots and
    /// then visibly snaps back at the document edges.
    func clampedVerticalOrigin(for proposedY: CGFloat) -> CGFloat {
        guard !fitsContent, let doc = documentView else {
            return contentView.bounds.origin.y
        }
        let minY = -contentInsets.top
        // Use the real content height (not the inflated frame) so small
        // documents can't scroll past their actual content. The document view is
        // always a `NativeTextViewContainer` (header band + text column).
        let container = doc as? NativeTextViewContainer
        var realHeight = container?.scrollableContentHeight ?? doc.bounds.height

        // `scrollableContentHeight` comes from a cached TextKit-2 measurement that can
        // under-measure. Force one fresh measurement only when the requested target
        // would otherwise be clamped against a stale lower bound.
        if let textView = container?.textView,
           proposedY > realHeight - contentView.bounds.height {
            textView.pendingFullLayoutMeasure = true
            textView.recalcOverscroll(for: self)
            realHeight = container?.scrollableContentHeight ?? doc.bounds.height
        }

        let maxY = max(minY, realHeight - contentView.bounds.height)
        return min(max(proposedY, minY), maxY)
    }
}
