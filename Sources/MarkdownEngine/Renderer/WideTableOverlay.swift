//
//  WideTableOverlay.swift
//  MarkdownEngine
//
//  NSScrollView subview of NativeTextView hosting a wide-table image with
//  native horizontal scrolling. Sidesteps TextKit 2's fragment surface
//  cache that defeats in-fragment custom scrolling.
//

import AppKit

struct WideTableOverlayCandidate: Equatable {
    let sourceID: Int
    let anchorRange: NSRange
    let fullRange: NSRange
}

enum WideTableOverlayIndex {
    /// 宽表格的可见区域可能已经滚过仅一个字符长的锚点，因此必须扫描锚点索引，
    /// 再用完整表格范围和视口字符范围求交，不能只在视口范围内找锚点属性。
    static func candidates(
        in attributedString: NSAttributedString,
        intersecting scanRange: NSRange,
        knownAnchorRanges: [NSRange]? = nil
    ) -> [WideTableOverlayCandidate] {
        guard attributedString.length > 0,
              scanRange.location != NSNotFound,
              scanRange.length > 0 else { return [] }
        let documentRange = NSRange(
            location: 0,
            length: attributedString.length
        )
        var anchors: [NSRange] = knownAnchorRanges ?? []
        if knownAnchorRanges == nil {
            attributedString.enumerateAttribute(
                .scrollableBlockSourceID,
                in: documentRange,
                options: []
            ) { value, range, _ in
                if value is Int { anchors.append(range) }
            }
        }
        return anchors.compactMap { anchorRange in
            guard anchorRange.location != NSNotFound,
                  anchorRange.location >= 0,
                  anchorRange.length > 0,
                  anchorRange.length <= attributedString.length,
                  anchorRange.location <= attributedString.length - anchorRange.length,
                  let sourceID = attributedString.attribute(
                    .scrollableBlockSourceID,
                    at: anchorRange.location,
                    effectiveRange: nil
                  ) as? Int else { return nil }
            let fullRange = (
                attributedString.attribute(
                    .scrollableBlockFullRange,
                    at: anchorRange.location,
                    effectiveRange: nil
                ) as? NSValue
            )?.rangeValue ?? anchorRange
            guard NSIntersectionRange(fullRange, scanRange).length > 0 else { return nil }
            return WideTableOverlayCandidate(
                sourceID: sourceID, anchorRange: anchorRange, fullRange: fullRange
            )
        }
    }
}

// MARK: - Faint scroller

/// AppKit legacy-style scroller with a fainter knob.
final class SubtleScroller: NSScroller {
    override func drawKnobSlot(in slot: NSRect, highlight: Bool) {
        // Transparent track — only the knob is drawn.
    }

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard knob.width > 1, knob.height > 1 else { return }
        let thickness: CGFloat = 5
        let pill = knob.insetBy(dx: 2, dy: max(0, (knob.height - thickness) / 2))
        NSColor.secondaryLabelColor.withAlphaComponent(0.3).setFill()   // ← faintness; tweak here
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
    }
}

// MARK: - Overlay view

final class WideTableOverlay: NSScrollView {

    /// Hash of table source; key for offset persistence + reconcile lookup.
    let sourceID: Int

    /// Document index of the table anchor; click on image moves caret here.
    var anchorTextLocation: Int

    /// Weak parent ref for offset persistence + caret forwarding.
    weak var ownerTextView: NativeTextView?

    /// Table's left-edge offset (breakout: text-column left); scrollable space.
    var leftContentInset: CGFloat = 0 {
        didSet {
            guard abs(contentInsets.left - leftContentInset) > 0.5 else { return }
            contentInsets = NSEdgeInsets(top: 0, left: leftContentInset, bottom: 0, right: 0)
        }
    }

    private let tableImageView: WideTableImageView

    init(sourceID: Int, image: NSImage, ownerTextView: NativeTextView, anchorLocation: Int) {
        self.sourceID = sourceID
        self.anchorTextLocation = anchorLocation
        self.ownerTextView = ownerTextView
        self.tableImageView = WideTableImageView(frame: CGRect(origin: .zero, size: image.size))
        tableImageView.image = image
        tableImageView.imageScaling = .scaleNone
        tableImageView.imageAlignment = .alignTopLeft

        super.init(frame: .zero)

        hasHorizontalScroller = true
        hasVerticalScroller = false
        // Auto-hide: only show the scroller when the table actually overflows.
        autohidesScrollers = true
        borderType = .noBorder
        drawsBackground = false
        // AppKit legacy style keeps the compact track used by SubtleScroller.
        scrollerStyle = .legacy
        let subtleScroller = SubtleScroller()
        subtleScroller.scrollerStyle = .legacy
        horizontalScroller = subtleScroller
        horizontalScrollElasticity = .allowed
        verticalScrollElasticity = .none
        usesPredominantAxisScrolling = true
        horizontalScroller?.controlSize = .small
        automaticallyAdjustsContentInsets = false

        documentView = tableImageView
        tableImageView.ownerOverlay = self

        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollOffsetDidChange),
            name: NSScrollView.didLiveScrollNotification, object: self
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollOffsetDidChange),
            name: NSScrollView.didEndLiveScrollNotification, object: self
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// Clamp vertical scroll to 0 on every layout — kills sub-pixel wobble.
    override func tile() {
        super.tile()
        let origin = contentView.bounds.origin
        if origin.y != 0 {
            contentView.scroll(to: NSPoint(x: origin.x, y: 0))
            reflectScrolledClipView(contentView)
        }
    }

    /// Forward everything except clearly-horizontal events to the outer
    /// document scroll. Zero-delta phase/momentum lifecycle events count
    /// as "not horizontal" so the outer scroll view still receives the
    /// gesture-ended notifications it needs to stop cleanly.
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }


    /// Swap the rendered image after a restyle regenerated it.
    func updateImage(_ image: NSImage) {
        if tableImageView.image !== image {
            tableImageView.image = image
            tableImageView.frame = CGRect(origin: .zero, size: image.size)
        }
    }

    var horizontalOffset: CGFloat {
        get { contentView.bounds.origin.x }
        set {
            contentView.scroll(to: NSPoint(x: max(0, newValue), y: 0))
            reflectScrolledClipView(contentView)
        }
    }

    @objc private func scrollOffsetDidChange() {
        ownerTextView?.tableHorizontalScrollOffsets[sourceID] = horizontalOffset
    }
}

// MARK: - Document view inside the overlay

/// Forwards mouseDown to caret-into-table (so clicking switches to edit mode).
final class WideTableImageView: NSImageView {

    weak var ownerOverlay: WideTableOverlay?

    override func mouseDown(with event: NSEvent) {
        guard let overlay = ownerOverlay,
              let textView = overlay.ownerTextView else {
            super.mouseDown(with: event)
            return
        }
        let location = overlay.anchorTextLocation
        let docLen = (textView.string as NSString).length
        guard location >= 0, location <= docLen else {
            super.mouseDown(with: event)
            return
        }
        textView.allowEditingFocus()
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: location, length: 0))
    }
}

// MARK: - NativeTextView reconcile extension

extension NativeTextView {

    /// 普通滚动复用同一更新任务；宽度事务可立即更新，避免覆盖层落后一帧。
    func updateWideTableOverlays(
        immediately: Bool = false,
        layoutAlreadySettled: Bool = false,
        knownWideTableAnchorRanges: [NSRange]? = nil
    ) {
        if immediately {
            wideTableOverlayUpdateWorkItem?.cancel()
            wideTableOverlayUpdateWorkItem = nil
            performWideTableOverlayUpdate(
                layoutAlreadySettled: layoutAlreadySettled,
                knownWideTableAnchorRanges: knownWideTableAnchorRanges
            )
            return
        }
        guard wideTableOverlayUpdateWorkItem == nil else { return }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.wideTableOverlayUpdateWorkItem = nil
            self.performWideTableOverlayUpdate()
        }
        wideTableOverlayUpdateWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: workItem)
    }

    /// Cheap per-frame overlay shift when the container moves the text view
    /// vertically (header band growing/collapsing). Breakout overlays are
    /// SIBLINGS in the container whose frames bake in the text view's offset
    /// at update time; non-breakout overlays are text-view subviews and move
    /// with it automatically.
    func shiftWideTableOverlays(byY deltaY: CGFloat) {
        guard configuration.readingWidth != nil, !wideTableOverlays.isEmpty else { return }
        for (_, overlay) in wideTableOverlays {
            var f = overlay.frame
            f.origin.y += deltaY
            overlay.frame = f
        }
    }

    /// Cheap per-frame overlay reposition on width change (no layout) — keeps tables glued to the text during resize.
    func repositionWideTableOverlaysForWidthChange(insetDelta: CGFloat) {
        guard configuration.readingWidth != nil, !wideTableOverlays.isEmpty else { return }
        // Overlays live in the full-width reading-column container; use its width.
        let viewWidth = (superview ?? self).bounds.width
        for (_, overlay) in wideTableOverlays {
            var f = overlay.frame
            f.origin.x = 0
            f.size.width = viewWidth
            overlay.frame = f
            overlay.leftContentInset = max(0, overlay.leftContentInset + insetDelta)
        }
    }

    /// Walk storage; create / position / destroy overlays to match attrs.
    func performWideTableOverlayUpdate(
        layoutAlreadySettled: Bool = false,
        knownWideTableAnchorRanges: [NSRange]? = nil
    ) {
        guard let storage = textStorage,
              let bridge = layoutBridge,
              let container = bridge.firstTextContainer,
              let tlm = textLayoutManager,
              let tcs = tlm.textContentManager as? NSTextContentStorage else {
            removeAllWideTableOverlays()
            return
        }

        if let knownWideTableAnchorRanges, knownWideTableAnchorRanges.isEmpty {
            removeAllWideTableOverlays()
            return
        }
        let containerWidth = container.size.width
        guard containerWidth.isFinite, containerWidth > 0 else { return }
        // Breakout: tables span full width, flush with the text column's left.
        let breakout = configuration.readingWidth != nil
        // Breakout host: the full-width reading-column container, else the text view itself.
        let host: NSView = breakout ? (superview ?? self) : self
        let viewWidth = host.bounds.width

        // 这条路径会在滚动期间逐帧执行；段落几何由样式/编辑路径负责稳定，
        // 此处只需让视口范围跟上祖先 NSClipView，不能从文档头部重复遍历。
        refreshViewportRenderingSurfaces()
        let scanRange = wideTableOverlayScanRange(
            layoutManager: tlm,
            contentStorage: tcs,
            documentLength: storage.length
        )
        var seenSourceIDs: Set<Int> = []
        let candidates = WideTableOverlayIndex.candidates(
            in: storage,
            intersecting: scanRange,
            knownAnchorRanges: knownWideTableAnchorRanges
        )
        for candidate in candidates {
            let sourceID = candidate.sourceID
            let attrRange = candidate.fullRange
            guard
                  let image = storage.attribute(
                    .latexImage,
                    at: candidate.anchorRange.location,
                    effectiveRange: nil
                  ) as? NSImage
            else { continue }
            seenSourceIDs.insert(sourceID)

            let anchorRect = bridge.boundingRect(forCharacterRange: attrRange, in: container)
            guard !anchorRect.isEmpty else { continue }

            let totalHeight = (storage.attribute(.scrollableBlockTotalHeight, at: attrRange.location, effectiveRange: nil) as? CGFloat) ?? image.size.height
            // In breakout the overlay lives in the container, so add the column's X
            // offset and the text view's Y offset (the scroll-away header band).
            let columnLeft = (breakout ? frame.origin.x : 0) + textContainerOrigin.x + anchorRect.minX
            let breakoutTop = frame.origin.y + textContainerOrigin.y + anchorRect.minY
            let overlayFrame: NSRect = breakout
                ? NSRect(x: 0, y: breakoutTop, width: viewWidth, height: totalHeight)
                : NSRect(x: columnLeft, y: textContainerOrigin.y + anchorRect.minY, width: containerWidth, height: totalHeight)
            // Breakout: table starts at the text column's left edge; the left margin is scrollable space.
            let leftContentInset: CGFloat = breakout ? max(0, columnLeft) : 0

            if let existing = wideTableOverlays[sourceID] {
                if !existing.frame.equalTo(overlayFrame) {
                    // Invalidate both old + new region so the vacated area redraws.
                    host.setNeedsDisplay(existing.frame)
                    existing.frame = overlayFrame
                    host.setNeedsDisplay(overlayFrame)
                }
                existing.leftContentInset = leftContentInset
                existing.updateImage(image)
                existing.anchorTextLocation = attrRange.location
            } else {
                let overlay = WideTableOverlay(
                    sourceID: sourceID, image: image,
                    ownerTextView: self, anchorLocation: attrRange.location
                )
                overlay.frame = overlayFrame
                overlay.leftContentInset = leftContentInset
                host.addSubview(overlay)
                wideTableOverlays[sourceID] = overlay
                let savedOffset = tableHorizontalScrollOffsets[sourceID] ?? 0
                if savedOffset > 0 { overlay.horizontalOffset = savedOffset }
            }
        }

        let visibleRect = host.visibleRect
        let retentionRect = visibleRect.insetBy(
            dx: 0,
            dy: -visibleRect.height
        )
        for (sourceID, overlay) in wideTableOverlays where !seenSourceIDs.contains(sourceID) {
            // Keep a tall overlay while any part of it is still near the visual
            // viewport. This also covers transiently stale TextKit viewport ranges
            // during momentum scrolling, preventing remove/recreate flicker.
            if knownWideTableAnchorRanges == nil,
               !retentionRect.isEmpty,
               overlay.frame.intersects(retentionRect) {
                continue
            }
            host.setNeedsDisplay(overlay.frame)
            overlay.removeFromSuperview()
            wideTableOverlays.removeValue(forKey: sourceID)
        }
    }

    /// Drop all overlays synchronously (file switch path).
    func removeAllWideTableOverlays() {
        wideTableOverlayUpdateWorkItem?.cancel()
        wideTableOverlayUpdateWorkItem = nil
        for (_, overlay) in wideTableOverlays { overlay.removeFromSuperview() }
        wideTableOverlays.removeAll()
    }

    /// Current viewport plus one viewport of character-range prefetch on each
    /// side. Offscreen tables do not need NSScrollView overlays until scrolling
    /// brings them near the viewport.
    private func wideTableOverlayScanRange(
        layoutManager: NSTextLayoutManager,
        contentStorage: NSTextContentStorage,
        documentLength: Int
    ) -> NSRange {
        guard documentLength > 0,
              let viewportRange = layoutManager
                .textViewportLayoutController
                .viewportRange else {
            return NSRange(location: 0, length: min(documentLength, 8_192))
        }
        let documentRange = contentStorage.documentRange
        let location = min(
            max(
                0,
                contentStorage.offset(
                    from: documentRange.location,
                    to: viewportRange.location
                )
            ),
            documentLength
        )
        let visibleLength = contentStorage.offset(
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
}
