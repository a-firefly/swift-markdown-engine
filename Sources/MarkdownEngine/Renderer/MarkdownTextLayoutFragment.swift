//
//  MarkdownTextLayoutFragment.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 12.04.26.
//
//  TextKit 2 replacement for CodeBlockLayoutManager.
//  Draws code-block backgrounds, LaTeX images, and task checkboxes
//  via NSTextLayoutFragment instead of NSLayoutManager glyph overrides.

import AppKit
import CoreText

// MARK: - Custom attribute keys for rendering overlays

extension NSAttributedString.Key {
    static let inlineCodeBackground = NSAttributedString.Key("InlineCodeBackground")
    static let codeBlockSourceRange = NSAttributedString.Key("CodeBlockSourceRange")
    static let latexImage = NSAttributedString.Key("LatexRenderedImage")
    static let latexBounds = NSAttributedString.Key("LatexImageBounds")
    static let latexIsBlock = NSAttributedString.Key("LatexIsBlock")
    static let latexBlockOffsetY = NSAttributedString.Key("LatexBlockOffsetY")
    /// NSValue(range:) — rendered image block's complete Markdown source range.
    /// Kept across collapsed and source-visible modes for hit testing and
    /// atomic keyboard interaction.
    static let blockImageSourceRange = NSAttributedString.Key("BlockImageSourceRange")
    /// String — destination of a blocked remote image that may be loaded by
    /// an explicit user click without changing the host's global policy.
    static let blockImageLoadDestination = NSAttributedString.Key(
        "BlockImageLoadDestination"
    )
    static let thematicBreak = NSAttributedString.Key("ThematicBreak")
    /// String — the mark to draw CENTERED in place of the full-width rule on a
    /// line that already carries `.thematicBreak`. Absent means the rule. The
    /// styler resolves it from `configuration.thematicBreak`, so the fragment
    /// draws what it is told and never re-reads the marker character.
    static let thematicBreakMark = NSAttributedString.Key("ThematicBreakMark")
    /// CGFloat — the mark's size as a multiple of the body font. Absent = 1.
    static let thematicBreakMarkScale = NSAttributedString.Key("ThematicBreakMarkScale")
    /// Int nesting level (1-based) of a blockquote line; the fragment
    /// paints that many vertical bars in the left gutter.
    static let blockquoteLevel = NSAttributedString.Key("BlockquoteLevel")
    /// Marks a bullet-list marker char (`-`/`*`/`+`) whose glyph is hidden so
    /// the fragment can paint a `•` in its place. Set to `true`.
    static let bulletMarker = NSAttributedString.Key("BulletListMarker")
    static let orderedMarker = NSAttributedString.Key("OrderedListMarker")
    /// CGFloat — natural image width; presence flags block as overlay-rendered.
    static let scrollableBlockNaturalWidth = NSAttributedString.Key("ScrollableBlockNaturalWidth")
    /// Int — hash of source text; key for overlay reconcile + offset persistence.
    static let scrollableBlockSourceID = NSAttributedString.Key("ScrollableBlockSourceID")
    /// CGFloat — total reserved height (image + scroller strip) for overlay sizing.
    static let scrollableBlockTotalHeight = NSAttributedString.Key("ScrollableBlockTotalHeight")
    /// NSValue(range:) — full multi-line range of a rendered table, used to scope width-change restyles.
    static let scrollableBlockFullRange = NSAttributedString.Key("ScrollableBlockFullRange")
}

enum HorizontalRuleGeometry {
    static func bandRect(
        leftEdge: CGFloat,
        centerY: CGFloat,
        containerWidth: CGFloat,
        style: HorizontalRuleStyle
    ) -> CGRect {
        let thickness = max(0, style.thickness)
        let horizontalInset = max(0, style.horizontalInset)
        return CGRect(
            x: leftEdge + horizontalInset,
            y: centerY - thickness / 2,
            width: max(0, containerWidth - horizontalInset * 2),
            height: thickness
        )
    }
}

enum CodeBlockGeometry {
    static func backgroundRect(
        leftEdge: CGFloat,
        minY: CGFloat,
        maxY: CGFloat,
        containerWidth: CGFloat
    ) -> CGRect {
        CGRect(
            x: leftEdge,
            y: minY,
            width: max(0, containerWidth),
            height: max(0, maxY - minY)
        )
    }
}

enum BlockImageSelectionAppearance {
    static let borderWidth: CGFloat = 1

    static func borderRect(for imageRect: CGRect) -> CGRect {
        imageRect.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
    }

    static func isSelected(
        sourceRange: NSRange,
        selectedBlockImageRange: NSRange?,
        textSelection: NSRange
    ) -> Bool {
        selectedBlockImageRange == sourceRange && textSelection == sourceRange
    }
}

public extension NSAttributedString.Key {
    /// NSColor — a background painted across the whole LINE BOX (the line
    /// fragment's typographic bounds) instead of the glyph box AppKit's
    /// `.backgroundColor` covers. Use it for marker-style fills: a span that
    /// wraps over several lines then reads as one solid block, at any font
    /// size and with any `paragraph.lineHeightExtraSpacing`, where
    /// `.backgroundColor` leaves a gap between every pair of lines.
    ///
    /// Painted by `MarkdownTextLayoutFragment`, so it renders in the editor
    /// only — table cells rasterize their own text and fall back to
    /// `.backgroundColor` (see `MarkdownStyler+Tables`).
    static let markdownBlockBackground = NSAttributedString.Key("MarkdownBlockBackground")
}

final class MarkdownTextLayoutFragment: NSTextLayoutFragment {

    /// Strip below an overlay block for AppKit's compact scroller (~11pt) plus buffer.
    static let scrollableBlockScrollerStrip: CGFloat = 14

    // MARK: - FB15131180

    /// Maps to TextKit-2's private `extraLineFragmentAttributes` selector so we can pin the trailing extra-line metrics to body font; otherwise a trailing heading paragraph inflates `usageBoundsForTextContainer` by ~30pt when the caret enters it. Pattern from STTextView.
    @objc(extraLineFragmentAttributes)
    dynamic var stExtraLineFragmentAttributes: NSDictionary?

    // MARK: - Rendering surface

    /// Extend rendering bounds for code-block backgrounds (full container width)
    /// and block images drawn below text via paragraphSpacing.
    override var renderingSurfaceBounds: CGRect {
        var bounds = super.renderingSurfaceBounds
        // Task checkboxes and enlarged bullets may draw left of their source
        // glyph slots, outside the default text surface — TextKit would clip them.
        if hasCodeBlockBackground || hasThematicBreak || hasBlockquote || hasTaskCheckbox || hasBulletMarker {
            let containerWidth = textLayoutManager?.textContainer?.size.width ?? bounds.width
            // Extend left to container edge
            bounds.origin.x = -layoutFragmentFrame.origin.x
            bounds.size.width = containerWidth
        }
        // Extend bounds to cover block images that render below the text line
        // (visibleSource mode uses paragraphSpacing to create space for the image).
        for rect in blockImageRects(at: .zero) {
            bounds = bounds.union(rect)
        }
        // Line-box fills are taller than the glyphs they sit behind.
        for fill in blockBackgroundFills(at: .zero) {
            bounds = bounds.union(fill.rect)
        }
        return bounds
    }

    // MARK: - Drawing

    override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        if let clip = codeBlockClipPath(at: point) {
            context.addPath(clip)
            context.clip()
        }
        // 1. Code-block backgrounds (behind text)
        drawCodeBlockBackground(at: point, in: context)

        // 1b. Line-box fills (`==highlight==` and friends), behind text
        drawBlockBackgrounds(at: point, in: context)
        drawInlineCodeBackgrounds(at: point, in: context)

        // 2. LaTeX images (behind text — hidden markers are invisible anyway)
        drawLatexImages(at: point, in: context)

        // 3. Normal text
        super.draw(at: point, in: context)

        // 4. Task checkboxes (on top of hidden [ ]/[x] markers)
        drawTaskCheckboxes(at: point, in: context)

        // 4b. Bullet glyphs (on top of hidden -/*/+ markers)
        drawBulletMarkers(at: point, in: context)
        drawOrderedMarkers(at: point, in: context)

        // 5. Thematic breaks (full-width line, painted last so it doesn't
        //    fight with anything that already drew at the line's center)
        drawThematicBreaks(at: point, in: context)

        // 6. Blockquote bars (left gutter, behind nothing — text is indented)
        drawBlockquoteBars(at: point, in: context)
    }

    // MARK: - Helpers

    /// NSRange in the document for this fragment's content.
    private var fragmentNSRange: NSRange? {
        guard let tcs = textLayoutManager?.textContentManager as? NSTextContentStorage else { return nil }
        let start = tcs.offset(from: tcs.documentRange.location, to: rangeInElement.location)
        let end = tcs.offset(from: tcs.documentRange.location, to: rangeInElement.endLocation)
        guard start != NSNotFound, end != NSNotFound, end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    private var textStorage: NSTextStorage? {
        (textLayoutManager?.textContentManager as? NSTextContentStorage)?.textStorage
    }

    /// Returns the drawing position for a character at `docIndex` (document-level NSRange location).
    /// `point` is the draw origin passed to `draw(at:in:)`.
    private func drawPosition(forDocumentCharAt docIndex: Int, point: CGPoint) -> (x: CGFloat, baselineY: CGFloat, lineHeight: CGFloat)? {
        guard let fragRange = fragmentNSRange else { return nil }
        let localIndex = docIndex - fragRange.location
        guard localIndex >= 0 else { return nil }

        // NSTextLineFragment.typographicBounds.origin.y is already relative to the
        // parent layout fragment, so we use it directly — accumulating per-line
        // heights would double-count the inter-line offset on wrapped lines.
        for lineFragment in textLineFragments {
            let lr = lineFragment.characterRange
            if localIndex >= lr.location && localIndex < lr.location + lr.length {
                let charPos = lineFragment.locationForCharacter(at: localIndex)
                let tb = lineFragment.typographicBounds
                return (
                    x: point.x + tb.origin.x + charPos.x,
                    baselineY: point.y + tb.origin.y + charPos.y,
                    lineHeight: tb.height
                )
            }
        }
        return nil
    }

    /// Typographic bounds of the line fragment containing `localIndex`
    /// (index relative to the fragment, not the document).
    private func lineBounds(forLocalIndex localIndex: Int, point: CGPoint) -> CGRect? {
        for lineFragment in textLineFragments {
            let lr = lineFragment.characterRange
            if localIndex >= lr.location && localIndex < lr.location + lr.length {
                let tb = lineFragment.typographicBounds
                return CGRect(x: point.x + lineFragment.glyphOrigin.x + tb.origin.x,
                              y: point.y + tb.origin.y,
                              width: tb.width,
                              height: tb.height)
            }
        }
        return nil
    }

    // MARK: - Code Block Background

    private var hasCodeBlockBackground: Bool {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return false }
        let bgColor = ts.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NSColor
        guard let bgColor else { return false }
        return isCodeBlockBackgroundColor(bgColor)
    }

    private var hasThematicBreak: Bool {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return false }
        var found = false
        ts.enumerateAttribute(.thematicBreak, in: range, options: []) { value, _, stop in
            if value as? Bool == true {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    private var hasBlockquote: Bool {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return false }
        var found = false
        ts.enumerateAttribute(.blockquoteLevel, in: range, options: []) { value, _, stop in
            if value is Int {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    private var hasTaskCheckbox: Bool {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return false }
        var found = false
        ts.enumerateAttribute(.taskCheckbox, in: range, options: []) { value, _, stop in
            if value is Bool {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    private var hasBulletMarker: Bool {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return false }
        var found = false
        ts.enumerateAttribute(.bulletMarker, in: range, options: []) { value, _, stop in
            if value as? Bool == true {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// 每段只裁剪整个代码块的首尾，避免多段代码出现逐行圆角。
    private func codeBlockClipPath(at point: CGPoint) -> CGPath? {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0,
              let view = textLayoutManager?.textContainer?.textView as? NativeTextView else { return nil }
        // 从当前属性跨度读取边界；前文编辑后属性值中的旧偏移不再可靠。
        var sourceRange = NSRange()
        guard ts.attribute(.codeBlockSourceRange, at: range.location, longestEffectiveRange: &sourceRange, in: NSRange(location: 0, length: ts.length)) != nil else { return nil }
        let radius = view.configuration.codeBlock.cornerRadius
        guard radius > 0 else { return nil }
        var height = layoutFragmentFrame.height
        if let last = textLineFragments.last, textLineFragments.count > 1, last.characterRange.length == 0 {
            height -= last.typographicBounds.height
        }
        var rect = CodeBlockGeometry.backgroundRect(
            leftEdge: point.x - layoutFragmentFrame.origin.x,
            minY: point.y,
            maxY: point.y + height,
            containerWidth: textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
        )
        if range.location > sourceRange.location {
            rect.origin.y -= radius
            rect.size.height += radius
        }
        if NSMaxRange(range) < NSMaxRange(sourceRange) {
            rect.size.height += radius
        }
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private func drawCodeBlockBackground(at point: CGPoint, in context: CGContext) {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return }

        // Only fenced code-block fragments get the full-width fill (first char must carry the code background).
        guard let color = ts.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NSColor,
              isCodeBlockBackgroundColor(color) else { return }

        let containerWidth = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width

        var effectiveHeight = layoutFragmentFrame.height
        if textLineFragments.count > 1,
           let lastLF = textLineFragments.last,
           lastLF.characterRange.length == 0 {
            effectiveHeight -= lastLF.typographicBounds.height
        }

        let scale = textLayoutManager?.textContainer?.textView?.window?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let rawY = point.y
        let rawMaxY = point.y + effectiveHeight
        let snappedY = floor(rawY * scale) / scale
        let snappedMaxY = ceil(rawMaxY * scale) / scale

        // Draw full-width background, clipping out any active selection rects
        // so the system's blue selection highlight remains visible inside code blocks.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let nsContext = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.current = nsContext

        let bgRect = CodeBlockGeometry.backgroundRect(
            leftEdge: point.x - layoutFragmentFrame.origin.x,
            minY: snappedY,
            maxY: snappedMaxY,
            containerWidth: containerWidth
        )

        let selectionRects = selectionRectsInDrawCoordinates(drawPoint: point, snappedY: snappedY, snappedMaxY: snappedMaxY)
        color.setFill()
        if selectionRects.isEmpty {
            NSBezierPath(rect: bgRect).fill()
        } else {
            let path = NSBezierPath()
            path.windingRule = .evenOdd
            path.appendRect(bgRect)
            for r in selectionRects {
                path.appendRect(r.intersection(bgRect))
            }
            path.fill()
        }
    }

    /// Returns active text-selection rectangles intersecting this fragment, in
    /// the same draw-relative coordinate system used by `drawCodeBlockBackground`.
    private func selectionRectsInDrawCoordinates(drawPoint: CGPoint, snappedY: CGFloat, snappedMaxY: CGFloat) -> [CGRect] {
        guard let tlm = textLayoutManager else { return [] }
        var rects: [CGRect] = []

        let dx = drawPoint.x - layoutFragmentFrame.origin.x
        let myRange = self.rangeInElement

        for selection in tlm.textSelections {
            for textRange in selection.textRanges {
                let interStart = textRange.location.compare(myRange.location) == .orderedAscending
                    ? myRange.location : textRange.location
                let interEnd = textRange.endLocation.compare(myRange.endLocation) == .orderedDescending
                    ? myRange.endLocation : textRange.endLocation
                guard interStart.compare(interEnd) == .orderedAscending,
                      let intersection = NSTextRange(location: interStart, end: interEnd) else { continue }

                tlm.enumerateTextSegments(in: intersection, type: .selection, options: []) { _, segFrame, _, _ in
                    // Expand vertically to match the bgRect's snapped span so the
                    // even-odd cut-out is geometrically congruent with the fill.
                    let drawRect = CGRect(
                        x: segFrame.origin.x + dx,
                        y: snappedY,
                        width: segFrame.width,
                        height: snappedMaxY - snappedY
                    )
                    rects.append(drawRect)
                    return true
                }
            }
        }
        return rects
    }

    private func isCodeBlockBackgroundColor(_ color: NSColor) -> Bool {
        let configuration = (textLayoutManager?.textContainer?.textView as? NativeTextView)?
            .configuration ?? .default
        let currentBg = configuration.codeBlock.backgroundColor
            ?? configuration.services.syntaxHighlighter.backgroundColor()
        guard let colorRGB = color.usingColorSpace(.deviceRGB),
              let currentBgRGB = currentBg.usingColorSpace(.deviceRGB) else { return false }
        let tolerance: CGFloat = 0.03
        return abs(colorRGB.redComponent - currentBgRGB.redComponent) < tolerance &&
               abs(colorRGB.greenComponent - currentBgRGB.greenComponent) < tolerance &&
               abs(colorRGB.blueComponent - currentBgRGB.blueComponent) < tolerance
    }

    // MARK: - Line-Box Backgrounds

    /// Fill rects for every `.markdownBlockBackground` run in this fragment,
    /// one per line the run touches, relative to `point`.
    ///
    /// Each rect spans the line fragment's full typographic bounds — the same
    /// box the blockquote bars use, which is why a run of them reads as one
    /// continuous shape. AppKit's own `.backgroundColor` fill is the glyph box
    /// instead (ascent + descent), so it falls short of the line height by the
    /// leading plus `paragraph.lineHeightExtraSpacing` and a wrapped highlight
    /// comes out as stacked bands.
    func blockBackgroundFills(at point: CGPoint) -> [(rect: CGRect, color: NSColor)] {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return [] }
        var fills: [(rect: CGRect, color: NSColor)] = []
        ts.enumerateAttribute(.markdownBlockBackground, in: range, options: []) { value, attrRange, _ in
            guard let color = value as? NSColor else { return }
            let local = NSRange(location: attrRange.location - range.location, length: attrRange.length)
            for lineFragment in textLineFragments {
                let lineRange = lineFragment.characterRange
                let hit = NSIntersectionRange(lineRange, local)
                guard hit.length > 0 else { continue }
                let tb = lineFragment.typographicBounds
                let startX = lineFragment.locationForCharacter(at: hit.location).x
                // A run reaching the line's end fills to the line's own width:
                // the index one past the line belongs to the next fragment, and
                // asking this one for it is undefined.
                let reachesEnd = hit.location + hit.length >= lineRange.location + lineRange.length
                let endX = reachesEnd
                    ? tb.width
                    : lineFragment.locationForCharacter(at: hit.location + hit.length).x
                guard endX > startX else { continue }
                fills.append((
                    rect: CGRect(x: point.x + tb.origin.x + startX,
                                 y: point.y + tb.origin.y,
                                 width: endX - startX,
                                 height: tb.height),
                    color: color
                ))
            }
        }
        return fills
    }

    private func drawBlockBackgrounds(at point: CGPoint, in context: CGContext) {
        let fills = blockBackgroundFills(at: point)
        guard !fills.isEmpty else { return }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)

        for fill in fills {
            fill.color.setFill()
            NSBezierPath(rect: fill.rect).fill()
        }
    }

    /// 按可视行绘制完整行内代码背景，覆盖反引号所占的显示留白。
    func inlineCodeBackgroundFills(at point: CGPoint) -> [(rect: CGRect, color: NSColor)] {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return [] }
        var fills: [(rect: CGRect, color: NSColor)] = []
        ts.enumerateAttribute(.inlineCodeBackground, in: range) { value, span, _ in
            guard let color = value as? NSColor else { return }
            let local = NSRange(location: span.location - range.location, length: span.length)
            var font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
            var largestFont: NSFont?
            ts.enumerateAttribute(.font, in: span) { value, _, _ in
                if let candidate = value as? NSFont,
                   candidate.pointSize > (largestFont?.pointSize ?? 0) {
                    largestFont = candidate
                }
            }
            if let largestFont { font = largestFont }
            let height = ceil(font.ascender - font.descender)
            for line in textLineFragments {
                let hit = NSIntersectionRange(line.characterRange, local)
                guard hit.length > 0 else { continue }
                let start = line.locationForCharacter(at: hit.location)
                let end = NSMaxRange(hit) >= NSMaxRange(line.characterRange)
                    ? line.typographicBounds.width
                    : line.locationForCharacter(at: NSMaxRange(hit)).x
                let bounds = line.typographicBounds
                // 正值 baselineOffset 会把文字向上移动，背景必须使用相同补偿。
                let documentIndex = range.location + hit.location
                let baselineOffset = (ts.attribute(.baselineOffset, at: documentIndex,
                                                   effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
                let rect = CGRect(x: point.x + bounds.minX + start.x,
                                  y: point.y + bounds.minY + start.y - font.ascender - CGFloat(baselineOffset),
                                  width: max(0, end - start.x), height: height)
                if !rect.isEmpty { fills.append((rect, color)) }
            }
        }
        return fills
    }

    func drawInlineCodeBackgrounds(at point: CGPoint, in context: CGContext) {
        let radius = (textLayoutManager?.textContainer?.textView as? NativeTextView)?
            .configuration.inlineCode.cornerRadius ?? 0
        context.saveGState()
        defer { context.restoreGState() }
        let fills = inlineCodeBackgroundFills(at: point)
        guard !fills.isEmpty else { return }
        let selections = inlineCodeSelectionRects(at: point)
        for fill in fills {
            context.saveGState()
            context.addPath(CGPath(roundedRect: fill.rect, cornerWidth: radius,
                                   cornerHeight: radius, transform: nil))
            context.clip()
            // 系统选区先于片段背景绘制；逐个扣除选区，保留底层选中色。
            for selection in selections {
                let intersection = selection.intersection(fill.rect)
                guard !intersection.isNull, !intersection.isEmpty else { continue }
                context.addRect(fill.rect)
                context.addRect(intersection)
                context.clip(using: .evenOdd)
            }
            context.setFillColor(fill.color.cgColor)
            context.fill(fill.rect)
            context.restoreGState()
        }
    }

    private func inlineCodeSelectionRects(at point: CGPoint) -> [CGRect] {
        guard let manager = textLayoutManager else { return [] }
        let dx = point.x - layoutFragmentFrame.minX
        let dy = point.y - layoutFragmentFrame.minY
        let fragmentRange = rangeInElement
        var rects: [CGRect] = []
        for selection in manager.textSelections {
            for range in selection.textRanges {
                let start = range.location.compare(fragmentRange.location) == .orderedAscending
                    ? fragmentRange.location : range.location
                let end = range.endLocation.compare(fragmentRange.endLocation) == .orderedDescending
                    ? fragmentRange.endLocation : range.endLocation
                guard start.compare(end) == .orderedAscending,
                      let intersection = NSTextRange(location: start, end: end) else { continue }
                manager.enumerateTextSegments(in: intersection, type: .selection, options: []) { _, frame, _, _ in
                    rects.append(frame.offsetBy(dx: dx, dy: dy))
                    return true
                }
            }
        }
        return rects
    }

    // MARK: - LaTeX / Block Image Helpers

    /// Compute the draw rect for a block image at `attrRange` using `point` as
    /// the draw origin.  Shared by `drawLatexImages` and `blockImageRects` so
    /// bounds and rendering stay in sync.
    private func blockImageDrawRect(
        attrRange: NSRange,
        imageBounds: CGRect,
        blockOffsetY: CGFloat?,
        point: CGPoint
    ) -> CGRect? {
        guard let pos = drawPosition(forDocumentCharAt: attrRange.location, point: point) else { return nil }
        let fragLocation = fragmentNSRange?.location ?? 0
        let localStart = attrRange.location - fragLocation
        let localLast = max(localStart, localStart + attrRange.length - 1)
        let firstLb = lineBounds(forLocalIndex: localStart, point: point)
        // For a wrapped source span (e.g. a long `![alt](url)` that wraps in
        // a narrow window), anchor to the LAST line's maxY so the image
        // doesn't paint over subsequent wrapped lines of its own source.
        let lastLb = lineBounds(forLocalIndex: localLast, point: point) ?? firstLb
        let lineHeight = firstLb?.height ?? pos.lineHeight
        let firstLineMinY = firstLb?.origin.y ?? (pos.baselineY - lineHeight)
        let lastLineMaxY = (lastLb?.origin.y ?? firstLineMinY) + (lastLb?.height ?? lineHeight)

        let yPosition: CGFloat
        if let blockOffsetY {
            // `blockOffsetY` is measured from the first line's top to the
            // image's top. Re-anchor to the last wrapped line while keeping
            // single-line geometry unchanged.
            yPosition = lastLineMaxY + blockOffsetY - lineHeight
        } else {
            yPosition = firstLineMinY + (lineHeight - imageBounds.height) / 2
        }
        return CGRect(x: pos.x, y: yPosition,
                       width: imageBounds.width, height: imageBounds.height)
    }

    /// Returns the rects of all block images in this fragment, relative to
    /// `point`.  Used by `renderingSurfaceBounds` (with `.zero`) to extend
    /// the surface so images drawn in paragraphSpacing aren't clipped.
    private func blockImageRects(at point: CGPoint) -> [CGRect] {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return [] }
        var rects: [CGRect] = []
        ts.enumerateAttribute(.latexImage, in: range, options: []) { value, attrRange, _ in
            guard value is NSImage else { return }
            let isBlock = ts.attribute(.latexIsBlock, at: attrRange.location, effectiveRange: nil) as? Bool ?? false
            guard isBlock else { return }
            // Skip overlay blocks; surface bounds must stay within container.
            if ts.attribute(.scrollableBlockNaturalWidth, at: attrRange.location, effectiveRange: nil) != nil {
                return
            }
            let boundsVal = ts.attribute(.latexBounds, at: attrRange.location, effectiveRange: nil) as? NSValue
            let imageBounds = boundsVal?.rectValue ?? .zero
            let blockOffsetY = ts.attribute(.latexBlockOffsetY, at: attrRange.location, effectiveRange: nil) as? CGFloat
            if let rect = blockImageDrawRect(attrRange: attrRange, imageBounds: imageBounds, blockOffsetY: blockOffsetY, point: point) {
                rects.append(rect)
            }
        }
        return rects
    }

    // MARK: - LaTeX Images

    private func drawLatexImages(at point: CGPoint, in context: CGContext) {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let nsContext = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.current = nsContext

        ts.enumerateAttribute(.latexImage, in: range, options: []) { [weak self] value, attrRange, _ in
            guard let self, let image = value as? NSImage else { return }

            // Skip overlay-rendered blocks; WideTableOverlay owns the visual.
            if ts.attribute(.scrollableBlockNaturalWidth, at: attrRange.location, effectiveRange: nil) != nil {
                return
            }

            let boundsVal = ts.attribute(.latexBounds, at: attrRange.location, effectiveRange: nil) as? NSValue
            let imageBounds = boundsVal?.rectValue ?? CGRect(origin: .zero, size: image.size)
            let isBlock = ts.attribute(.latexIsBlock, at: attrRange.location, effectiveRange: nil) as? Bool ?? false
            let blockOffsetY = ts.attribute(.latexBlockOffsetY, at: attrRange.location, effectiveRange: nil) as? CGFloat

            guard let pos = drawPosition(forDocumentCharAt: attrRange.location, point: point) else { return }

            let drawRect: CGRect
            if isBlock {
                guard let rect = blockImageDrawRect(attrRange: attrRange, imageBounds: imageBounds, blockOffsetY: blockOffsetY, point: point) else { return }
                drawRect = rect
            } else {
                let descent = imageBounds.origin.y
                drawRect = CGRect(x: pos.x,
                                  y: pos.baselineY + descent - imageBounds.height,
                                  width: imageBounds.width, height: imageBounds.height)
            }
            image.draw(in: drawRect)
            if isBlock {
                drawBlockImageSelectionBorder(
                    sourceAttributeRange: attrRange,
                    imageRect: drawRect
                )
            }
        }
    }

    private func drawBlockImageSelectionBorder(
        sourceAttributeRange: NSRange,
        imageRect: CGRect
    ) {
        guard
            imageRect.width >= BlockImageSelectionAppearance.borderWidth,
            imageRect.height >= BlockImageSelectionAppearance.borderWidth,
            let textView = textLayoutManager?.textContainer?.textView as? NativeTextView,
            let sourceRangeValue = textStorage?.attribute(
                .blockImageSourceRange,
                at: sourceAttributeRange.location,
                effectiveRange: nil
            ) as? NSValue,
            BlockImageSelectionAppearance.isSelected(
                sourceRange: sourceRangeValue.rangeValue,
                selectedBlockImageRange: textView.selectedBlockImageRange,
                textSelection: textView.selectedRange()
            )
        else {
            return
        }

        let border = NSBezierPath(
            rect: BlockImageSelectionAppearance.borderRect(for: imageRect)
        )
        border.lineWidth = BlockImageSelectionAppearance.borderWidth
        NSColor.systemBlue.setStroke()
        border.stroke()
    }

    // MARK: - Thematic Breaks (---, ***, ___)

    /// One thematic-break line's decoration. `mark == nil` is the default
    /// rule and `rect` is the band to fill; otherwise `rect` is the box the
    /// mark string draws into, already centered in the text container.
    /// `rect` is what the reader sees: the rule's band, or the mark's INK box
    /// (not its layout box — see `ThematicBreakStyle.Mark`). `drawOrigin` is
    /// where the string is actually drawn to land that ink there.
    struct ThematicBreakDecoration {
        let rect: CGRect
        let mark: String?
        let font: NSFont
        let drawOrigin: CGPoint
    }

    /// Geometry for every thematic break in this fragment, in the same
    /// fragment-local space `draw(at:)` works in. Split out from the drawing so
    /// centering is assertable headlessly, the way `blockBackgroundFills(at:)`
    /// is — nothing here touches a graphics context.
    ///
    /// The rule spans the full container width regardless of how many source
    /// characters produced it, so a 3-char `---` matches an 80-char one. A mark
    /// is measured in the view's BASE font, not the run's: the run carries the
    /// hidden-marker styling that makes the source characters invisible.
    func thematicBreakDecorations(at point: CGPoint) -> [ThematicBreakDecoration] {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return [] }
        var hasThematic = false
        ts.enumerateAttribute(.thematicBreak, in: range, options: []) { value, _, stop in
            if value as? Bool == true {
                hasThematic = true
                stop.pointee = true
            }
        }
        guard hasThematic else { return [] }

        let containerWidth = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
        let textView = textLayoutManager?.textContainer?.textView
        let font = (textView as? NativeTextView)?.baseFont
            ?? textView?.font
            ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let containerX = point.x - layoutFragmentFrame.origin.x

        // Walk each line fragment in this layout fragment and decorate those
        // whose first character carries the marker. (HR tokens are always
        // single-line, but the loop is robust if a future caller ever stacks
        // several rules in one paragraph.)
        var out: [ThematicBreakDecoration] = []
        let fragLocation = range.location
        for lineFragment in textLineFragments {
            let lr = lineFragment.characterRange
            let docStart = fragLocation + lr.location
            // TextKit 2 appends a synthetic trailing empty line fragment whose
            // characterRange lands at exactly `tsLen` — `attribute(at:)` needs
            // a strictly in-bounds index, so skip the sentinel.
            guard docStart < ts.length else { continue }
            guard ts.attribute(.thematicBreak, at: docStart, effectiveRange: nil) as? Bool == true else { continue }
            let tb = lineFragment.typographicBounds

            if let mark = ts.attribute(.thematicBreakMark, at: docStart, effectiveRange: nil) as? String,
               !mark.isEmpty {
                let scale = (ts.attribute(.thematicBreakMarkScale, at: docStart, effectiveRange: nil) as? CGFloat) ?? 1
                let markFont = scale == 1
                    ? font
                    : NSFont(descriptor: font.fontDescriptor, size: font.pointSize * scale) ?? font
                let attrs: [NSAttributedString.Key: Any] = [.font: markFont]
                let layoutSize = (mark as NSString).size(withAttributes: attrs)
                let lineCenterY = point.y + tb.origin.y + tb.height / 2

                // Ink bounds relative to the baseline, y up. Centering on this
                // rather than on the layout box is what keeps a high-drawn
                // glyph like `*` optically centered as the scale grows.
                let line = CTLineCreateWithAttributedString(
                    NSAttributedString(string: mark, attributes: attrs)
                )
                let ink = CTLineGetImageBounds(line, nil)
                let inkIsUsable = !ink.isNull && ink.height > 0

                // Flipped context: y grows downward, so ink that sits ABOVE the
                // baseline lands at `baseline - ink.maxY`.
                let baselineY = inkIsUsable
                    ? lineCenterY + ink.midY
                    : lineCenterY - layoutSize.height / 2 + markFont.ascender
                // Centered on ink horizontally too: a mark's advance width
                // includes side bearings that need not be symmetric, so
                // centering the layout box can leave the ink visibly off-axis.
                let layoutX = inkIsUsable
                    ? containerX + containerWidth / 2 - ink.midX
                    : containerX + (containerWidth - layoutSize.width) / 2
                let inkRect = CGRect(
                    x: inkIsUsable ? layoutX + ink.minX : layoutX,
                    y: inkIsUsable ? baselineY - ink.maxY : lineCenterY - layoutSize.height / 2,
                    width: inkIsUsable ? ink.width : layoutSize.width,
                    height: inkIsUsable ? ink.height : layoutSize.height
                )
                out.append(ThematicBreakDecoration(
                    rect: inkRect,
                    mark: mark,
                    font: markFont,
                    drawOrigin: CGPoint(x: layoutX, y: baselineY - markFont.ascender)
                ))
            } else {
                // tb.origin.y is already relative to this layout fragment.
                let centerY = point.y + tb.origin.y + tb.height / 2
                out.append(ThematicBreakDecoration(
                    rect: HorizontalRuleGeometry.bandRect(
                        leftEdge: containerX,
                        centerY: centerY,
                        containerWidth: containerWidth,
                        style: (textView as? NativeTextView)?.configuration.horizontalRule ?? .default
                    ),
                    mark: nil,
                    font: font,
                    drawOrigin: CGPoint(x: containerX, y: centerY - 0.5)
                ))
            }
        }
        return out
    }

    /// Paint what `thematicBreakDecorations(at:)` worked out: a full-width rule,
    /// or the configured mark centered in the container.
    private func drawThematicBreaks(at point: CGPoint, in context: CGContext) {
        let decorations = thematicBreakDecorations(at: point)
        guard !decorations.isEmpty else { return }

        let theme = (textLayoutManager?.textContainer?.textView as? NativeTextView)?
            .configuration.theme ?? .default

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let nsContext = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.current = nsContext

        let ruleColor = (textLayoutManager?.textContainer?.textView as? NativeTextView)?
            .configuration.horizontalRule.color ?? theme.strikethroughColor.withAlphaComponent(0.4)
        for decoration in decorations {
            guard let mark = decoration.mark else {
                ruleColor.setFill()
                NSBezierPath(rect: decoration.rect).fill()
                continue
            }
            // Ink, not a hairline: the rule colour is deliberately faint and
            // reads as a smudge on glyphs, so a mark takes the muted text
            // colour the blockquote bars and hidden markers already use.
            (mark as NSString).draw(
                at: decoration.drawOrigin,
                withAttributes: [.font: decoration.font, .foregroundColor: theme.mutedText]
            )
        }
    }

    // MARK: - Blockquote Bars

    /// Paint `level` vertical bars in the left gutter of every line that
    /// carries `.blockquoteLevel`. Each line paints its own segment, so a
    /// run of quote lines reads as one continuous bar.
    private func drawBlockquoteBars(at point: CGPoint, in context: CGContext) {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return }
        var anyLevel = false
        ts.enumerateAttribute(.blockquoteLevel, in: range, options: []) { value, _, stop in
            if value is Int { anyLevel = true; stop.pointee = true }
        }
        guard anyLevel else { return }

        let configuration = (textLayoutManager?.textContainer?.textView as? NativeTextView)?
            .configuration ?? .default
        let style = configuration.blockquote
        let indentPerLevel = style.indentPerLevel
        let barWidth = style.barWidth

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let nsContext = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.current = nsContext
        (style.barColor ?? configuration.theme.mutedText.withAlphaComponent(0.5))
            .setFill()

        let fragLocation = fragmentNSRange?.location ?? 0
        let leftEdge = point.x - layoutFragmentFrame.origin.x
        for lineFragment in textLineFragments {
            let lr = lineFragment.characterRange
            let docStart = fragLocation + lr.location
            // TextKit 2 appends a synthetic trailing empty line fragment whose
            // characterRange lands at exactly `tsLen` — `attribute(at:)` needs
            // a strictly in-bounds index, so skip the sentinel.
            guard docStart < ts.length else { continue }
            let tb = lineFragment.typographicBounds
            if let level = ts.attribute(.blockquoteLevel, at: docStart, effectiveRange: nil) as? Int {
                // tb.origin.y is already relative to this layout fragment.
                let barY = point.y + tb.origin.y
                for i in 0..<level {
                    let barX = leftEdge + CGFloat(i) * indentPerLevel + indentPerLevel * 0.25
                    NSBezierPath(rect: CGRect(
                        x: barX, y: barY, width: barWidth, height: tb.height
                    )).fill()
                }
            }
        }
    }

    // MARK: - Bullet Markers

    /// Paint a `•` over every hidden bullet marker (`.bulletMarker`). The
    /// glyph may use a configured size, follows the source text's baseline
    /// offset, and stays centered within the original marker char's advance.
    private func drawBulletMarkers(at point: CGPoint, in context: CGContext) {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return }
        let selectionRanges: [NSRange] = {
            guard let tv = textLayoutManager?.textContainer?.textView else { return [] }
            return tv.selectedRanges.map { $0.rangeValue }.filter { $0.length > 0 }
        }()

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let nsContext = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.current = nsContext

        let nativeTextView = textLayoutManager?.textContainer?.textView as? NativeTextView
        let configuration = nativeTextView?.configuration ?? .default
        let theme = configuration.theme
        let storageString = ts.string as NSString

        ts.enumerateAttribute(.bulletMarker, in: range, options: []) { [weak self] value, attrRange, _ in
            guard let self, (value as? Bool) == true else { return }
            guard let pos = self.drawPosition(forDocumentCharAt: attrRange.location, point: point) else { return }

            let sourceFont = (ts.attribute(.font, at: attrRange.location, effectiveRange: nil) as? NSFont)
                ?? (self.textLayoutManager?.textContainer?.textView?.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize))
            let bulletFont = BulletMarkerGeometry.font(
                sourceFont: sourceFont,
                pointSize: configuration.lists.bulletFontSize
            )
            let bulletAttrs: [NSAttributedString.Key: Any] = [
                .font: bulletFont,
                .foregroundColor: theme.bodyText,
            ]
            let bullet = "•" as NSString

            let markerWidth = storageString.substring(with: attrRange)
                .size(withAttributes: [.font: sourceFont]).width
            let bulletWidth = bullet.size(withAttributes: bulletAttrs).width
            let baselineOffset = (ts.attribute(
                .baselineOffset,
                at: attrRange.location,
                effectiveRange: nil
            ) as? CGFloat) ?? 0
            let origin = BulletMarkerGeometry.origin(
                markerX: pos.x,
                markerWidth: markerWidth,
                bulletWidth: bulletWidth,
                baselineY: pos.baselineY,
                baselineOffset: baselineOffset,
                sourceFont: sourceFont,
                bulletFont: bulletFont
            )
            bullet.draw(at: origin, withAttributes: bulletAttrs)
        }
    }

    // MARK: - Ordered List Markers

    /// Paint the whole display marker "N." (`.orderedMarker` value) over the
    /// hidden source marker (digits + dot, cleared by the styler as one unit and
    /// kerned to the display width so any digit count aligns and content/wrapped
    /// lines hang at that width). A selection does not switch this back to the
    /// source digits: the number is positional, and swapping it under ⌘A made
    /// every item below an insertion read one lower than it renders.
    private func drawOrderedMarkers(at point: CGPoint, in context: CGContext) {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)

        let theme = (textLayoutManager?.textContainer?.textView as? NativeTextView)?
            .configuration.theme ?? .default

        ts.enumerateAttribute(.orderedMarker, in: range, options: []) { [weak self] value, attrRange, _ in
            guard let self, let number = value as? String else { return }
            guard let pos = self.drawPosition(forDocumentCharAt: attrRange.location, point: point) else { return }
            // The view's base font, NOT the run's: the source marker carries the
            // near-zero hidden-marker font that keeps it invisible under a
            // selection, and drawing the number at 0.1pt would hide it too.
            let textView = self.textLayoutManager?.textContainer?.textView
            let font = (textView as? NativeTextView)?.baseFont
                ?? textView?.font
                ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
            let glyph = number as NSString
            let glyphAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: theme.bodyText]
            let topY = pos.baselineY - font.ascender
            glyph.draw(at: CGPoint(x: pos.x, y: topY), withAttributes: glyphAttrs)
        }
    }

    // MARK: - Task List Checkboxes

    private func drawTaskCheckboxes(at point: CGPoint, in context: CGContext) {
        guard let ts = textStorage, let range = fragmentNSRange, range.length > 0 else { return }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let nsContext = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.current = nsContext

        ts.enumerateAttribute(.taskCheckbox, in: range, options: []) { [weak self] value, attrRange, _ in
            guard let self, value != nil else { return }
            // A `.taskCheckbox` range means the styler cleared the raw `- [ ]`
            // (and collapsed the box's advance), so the box must ALWAYS be
            // drawn — including while the range sits inside a selection. An
            // earlier selection-skip here left an empty marker-width gap (the
            // bullet-marker blank-slot bug's twin). Unlike bullets, the raw
            // source can't be painted here instead: the hidden `[ ]` advance
            // is collapsed, so raw glyphs would overlap the content — raw
            // reveal stays caret-based (taskRevealed in the styler).
            let isChecked = (value as? Bool) ?? false
            guard let pos = drawPosition(forDocumentCharAt: attrRange.location, point: point) else { return }

            // Box collapsed to 0.1pt, so pos.x sits at the content edge; the
            // square is right-aligned to it (shared with the click hit-test).
            // Use baseFont, NOT NSTextView.font — its getter returns the first
            // char's font (0.1pt in a heading-first doc → 1px boxes).
            let font = (textLayoutManager?.textContainer?.textView as? NativeTextView)?.baseFont
                ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
            let taskStyle = (textLayoutManager?.textContainer?.textView as? NativeTextView)?
                .configuration.lists.taskList ?? .default
            let size = TaskCheckboxGeometry.size(
                for: font,
                preferredSize: taskStyle.checkboxSize
            )
            let baselineOffset = (ts.attribute(
                .baselineOffset,
                at: attrRange.location,
                effectiveRange: nil
            ) as? NSNumber)?.doubleValue ?? 0
            let boxX = TaskCheckboxGeometry.boxX(
                contentX: pos.x,
                size: size,
                contentGap: taskStyle.checkboxContentGap
            )
            let boxY = TaskCheckboxGeometry.boxY(
                baselineY: pos.baselineY,
                baselineOffset: CGFloat(baselineOffset),
                font: font,
                size: size
            )

            let scale = textLayoutManager?.textContainer?.textView?.window?.backingScaleFactor
                ?? NSScreen.main?.backingScaleFactor ?? 2.0
            func alignToPixel(_ value: CGFloat) -> CGFloat {
                (value * scale).rounded(.toNearestOrAwayFromZero) / scale
            }
            let boxRect = CGRect(x: alignToPixel(boxX), y: alignToPixel(boxY), width: size, height: size)
            guard !boxRect.isEmpty, !boxRect.isNull else { return }

            if let palette = taskStyle.checkboxPalette {
                drawTaskCheckbox(
                    isChecked: isChecked,
                    in: boxRect,
                    palette: palette
                )
            } else {
                let iconInset = max(0.0, size * 0.01)
                let iconRect = boxRect.insetBy(dx: iconInset, dy: iconInset)
                let checkboxStyle = (textLayoutManager?.textContainer?.textView as? NativeTextView)?.configuration.taskCheckbox ?? .default
                let symbolName = isChecked ? checkboxStyle.checkedSymbolName : checkboxStyle.uncheckedSymbolName
                if let baseSymbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
                    let sizeConfig = NSImage.SymbolConfiguration(pointSize: iconRect.height, weight: .regular)
                    let theme = (textLayoutManager?.textContainer?.textView as? NativeTextView)?.configuration.theme ?? .default
                    let tint = isChecked ? theme.bodyText : theme.mutedText
                    let colorConfig = NSImage.SymbolConfiguration(hierarchicalColor: tint)
                    let symbolConfig = sizeConfig.applying(colorConfig)
                    let symbol = baseSymbol.withSymbolConfiguration(symbolConfig) ?? baseSymbol
                    symbol.draw(in: iconRect)
                }
            }
        }
    }

    private func drawTaskCheckbox(
        isChecked: Bool,
        in rect: CGRect,
        palette: TaskCheckboxPalette
    ) {
        let lineWidth = max(1, rect.width * 0.09)
        let outlineRect = rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        let outline = NSBezierPath(
            roundedRect: outlineRect,
            xRadius: rect.width * 0.18,
            yRadius: rect.height * 0.18
        )
        outline.lineWidth = lineWidth

        guard isChecked else {
            palette.uncheckedBorder.setStroke()
            outline.stroke()
            return
        }

        palette.checkedFill.setFill()
        outline.fill()

        let check = NSBezierPath()
        check.lineWidth = max(1.4, rect.width * 0.13)
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        check.move(to: CGPoint(x: rect.minX + rect.width * 0.23, y: rect.minY + rect.height * 0.52))
        check.line(to: CGPoint(x: rect.minX + rect.width * 0.43, y: rect.minY + rect.height * 0.70))
        check.line(to: CGPoint(x: rect.minX + rect.width * 0.78, y: rect.minY + rect.height * 0.30))
        palette.checkedMark.setStroke()
        check.stroke()
    }
}

// MARK: - Layout Manager Delegate

final class MarkdownLayoutManagerDelegate: NSObject, NSTextLayoutManagerDelegate {
    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        PerfTrace.accumulate("fragProv") {
            makeFragment(textLayoutManager: textLayoutManager, textElement: textElement)
        }
    }

    private func makeFragment(
        textLayoutManager: NSTextLayoutManager,
        textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        let fragment = MarkdownTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
        // Seed body font + paragraphStyle so the trailing fragment doesn't inherit heading metrics (FB15131180).
        if let textView = textLayoutManager.textContainer?.textView as? NativeTextView {
            let baseFont = textView.baseFont
            let para = NSMutableParagraphStyle()
            let lineHeight = layoutBridgeDefaultLineHeight(for: baseFont, using: textView.layoutBridge)
            para.minimumLineHeight = ceil(lineHeight) + textView.configuration.paragraph.lineHeightExtraSpacing
            para.paragraphSpacing = ceil(lineHeight * textView.configuration.paragraph.spacingFactor)
            para.paragraphSpacingBefore = 0
            fragment.stExtraLineFragmentAttributes = NSDictionary(dictionary: [
                NSAttributedString.Key.font: baseFont,
                NSAttributedString.Key.foregroundColor: textView.configuration.theme.bodyText,
                NSAttributedString.Key.paragraphStyle: para
            ])
        }
        return fragment
    }
}
