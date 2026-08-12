//
//  NativeTextView+CaretWorkarounds.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 16.03.26.
//
//  Caret-indicator workarounds: block-image hide/resize + trailing-`\n` Y-snap (FB22524198).
//

import AppKit

enum CaretGeometry {
    static func fontSizedFrame(
        indicatorFrame: CGRect,
        lineFrame: CGRect,
        fontSize: CGFloat
    ) -> CGRect {
        let height = max(1, fontSize.rounded())
        return CGRect(
            x: indicatorFrame.origin.x,
            y: lineFrame.midY - height / 2,
            width: indicatorFrame.width,
            height: height
        )
    }
}

extension NativeTextView {
    override func updateInsertionPointStateAndRestartTimer(_ restartFlag: Bool) {
        super.updateInsertionPointStateAndRestartTimer(restartFlag)
        applyBlockImageCaretPolicy()
        applyFontSizedCaretPolicy()
        DispatchQueue.main.async { [weak self] in
            self?.fixPhantomTrailingCaret()
            self?.applyFontSizedCaretPolicy()
        }
    }

    func applyBlockImageCaretPolicy() {
        let indicators = insertionIndicatorViews()
        guard !indicators.isEmpty else { return }

        // 查看状态或失去焦点后必须停止闪烁，不能让图片光标修正重新显示它。
        var hide = !presentsEditingCaret || window?.firstResponder !== self
        var resize = false
        if !hide, let ts = textStorage {
            let sel = selectedRange()
            if sel.length != 0 || sel.location > ts.length {
                hide = true
            } else if sel.location < ts.length {
                let paraRange = (ts.string as NSString).paragraphRange(
                    for: NSRange(location: sel.location, length: 0)
                )
                ts.enumerateAttribute(.latexIsBlock, in: paraRange, options: []) { value, range, stop in
                    guard value as? Bool == true else { return }
                    if ts.attribute(.latexBlockOffsetY, at: range.location, effectiveRange: nil) != nil {
                        resize = true
                    } else {
                        hide = true
                        stop.pointee = true
                    }
                }
            }
        }

        for indicator in indicators {
            // 只设置 isHidden 会被闪烁定时器覆盖，displayMode 才能稳定停掉光标。
            let displayMode: NSTextInsertionIndicator.DisplayMode = hide ? .hidden : .automatic
            if indicator.displayMode != displayMode {
                indicator.displayMode = displayMode
            }
            if !hide && resize { resizeIndicatorToLayoutCaret(indicator) }
            if indicator.isHidden != hide { indicator.isHidden = hide }
        }
    }

    func insertionIndicatorViews() -> [NSTextInsertionIndicator] {
        subviews.compactMap { $0 as? NSTextInsertionIndicator }
    }

    /// After collapsed→visible, the indicator frame stays at image height; snap it to the layout manager's actual caret rect.
    func resizeIndicatorToLayoutCaret(_ indicator: NSView) {
        let layoutRect = layoutCaretRect()
        guard let r = layoutRect, r.height > 0,
              indicator.frame.height > r.height + 1 else { return }
        isApplyingCaretShift = true
        indicator.frame = CGRect(x: indicator.frame.origin.x, y: r.origin.y,
                                 width: indicator.frame.width, height: r.height)
        isApplyingCaretShift = false
    }

    /// Keep mdnote's fixed line boxes while drawing a compact insertion point
    /// that follows the effective font size at the caret.
    func applyFontSizedCaretPolicy() {
        guard configuration.caret.heightPolicy == .fontSize,
              !isApplyingCaretShift,
              selectedRange().length == 0,
              !caretUsesCollapsedBlockImageLayout(),
              let font = effectiveCaretFont() else { return }

        for indicator in insertionIndicatorViews() where !indicator.isHidden {
            let lineFrame = layoutCaretRect() ?? indicator.frame
            let desired = CaretGeometry.fontSizedFrame(
                indicatorFrame: indicator.frame,
                lineFrame: lineFrame,
                fontSize: font.pointSize
            )
            guard abs(indicator.frame.height - desired.height) >= 0.5
                    || abs(indicator.frame.origin.y - desired.origin.y) >= 0.5 else { continue }
            isApplyingCaretShift = true
            indicator.frame = desired
            isApplyingCaretShift = false
        }
    }

    private func layoutCaretRect() -> CGRect? {
        guard let tlm = textLayoutManager,
              let tcs = tlm.textContentManager as? NSTextContentStorage,
              let docLoc = tcs.location(tcs.documentRange.location, offsetBy: selectedRange().location) else {
            return nil
        }
        var layoutRect: CGRect?
        tlm.enumerateTextSegments(
            in: NSTextRange(location: docLoc),
            type: .standard,
            options: [.rangeNotRequired]
        ) { _, frame, _, _ in
            layoutRect = frame
            return false
        }
        return layoutRect
    }

    private func effectiveCaretFont() -> NSFont? {
        guard let storage = textStorage else { return baseFont }
        let selection = selectedRange()
        guard selection.location <= storage.length else { return baseFont }
        if selection.location == storage.length,
           storage.length > 0,
           (storage.string as NSString).character(at: storage.length - 1) == 0x0A {
            return baseFont
        }

        let minimumVisibleSize = max(1, configuration.markers.hiddenMarkerFontSize * 2)
        func visibleFont(at index: Int) -> NSFont? {
            guard index >= 0, index < storage.length,
                  let font = storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont,
                  font.pointSize > minimumVisibleSize else { return nil }
            return font
        }

        if let font = visibleFont(at: selection.location) { return font }
        if let font = visibleFont(at: selection.location - 1) { return font }

        guard storage.length > 0 else { return baseFont }
        let anchor = min(selection.location, storage.length - 1)
        let paragraph = (storage.string as NSString).paragraphRange(
            for: NSRange(location: anchor, length: 0)
        )
        var paragraphFont: NSFont?
        storage.enumerateAttribute(.font, in: paragraph, options: []) { value, _, stop in
            guard let font = value as? NSFont, font.pointSize > minimumVisibleSize else { return }
            paragraphFont = font
            stop.pointee = true
        }
        return paragraphFont ?? baseFont
    }

    /// 折叠源码图片的光标由图片块策略隐藏；源码可见图片仍应使用正文的
    /// 字体高度光标，才能与固定行高中的 Markdown 文本垂直居中。
    func caretUsesCollapsedBlockImageLayout() -> Bool {
        guard let storage = textStorage, storage.length > 0 else { return false }
        let location = min(selectedRange().location, storage.length - 1)
        let paragraph = (storage.string as NSString).paragraphRange(
            for: NSRange(location: location, length: 0)
        )
        var usesBlockImage = false
        storage.enumerateAttribute(.latexIsBlock, in: paragraph, options: []) { value, range, stop in
            guard value as? Bool == true,
                  storage.attribute(.latexBlockOffsetY, at: range.location, effectiveRange: nil) == nil else {
                return
            }
            usesBlockImage = true
            stop.pointee = true
        }
        return usesBlockImage
    }

    /// FB22524198: AppKit drops the trailing-`\n` caret onto the previous line's top — snap it to `lastLineMaxY + paragraphSpacing` instead. (Companion to FB15131180; this one fixes Y, the other fixes height.)
    func fixPhantomTrailingCaret() {
        if let indicator = insertionIndicatorViews().first,
           observedCaretIndicator !== indicator {
            caretIndicatorObservation?.invalidate()
            observedCaretIndicator = indicator
            caretIndicatorObservation = indicator.observe(\.frame, options: [.new]) { [weak self] _, _ in
                guard let self, !self.isApplyingCaretShift else { return }
                self.applyBlockImageCaretPolicy()
                self.fixPhantomTrailingCaret()
                self.applyFontSizedCaretPolicy()
            }
        }
        guard let ts = textStorage, let indicator = observedCaretIndicator,
              let tlm = textLayoutManager,
              let tcs = tlm.textContentManager as? NSTextContentStorage else { return }
        let sel = selectedRange()
        let ns = ts.string as NSString
        guard sel.length == 0, sel.location == ns.length, ns.length > 0,
              ns.character(at: ns.length - 1) == 0x0A,
              let trailingLoc = tcs.location(tcs.documentRange.location, offsetBy: ns.length - 1) else {
            return
        }
        var desiredY: CGFloat?
        tlm.enumerateTextLayoutFragments(from: trailingLoc, options: [.ensuresLayout]) { fragment in
            // Use the LAST text line (length > 0) so multi-line wrapped paragraphs aren't pulled to the first line.
            let lastTextLine = fragment.textLineFragments.last { $0.characterRange.length > 0 }
                ?? fragment.textLineFragments.last
            guard let line = lastTextLine else { return false }
            let lineMaxY = fragment.layoutFragmentFrame.origin.y + line.typographicBounds.maxY
            let style = ts.attribute(.paragraphStyle, at: ns.length - 1, effectiveRange: nil) as? NSParagraphStyle
            // Layout-fragment Y is textContainer-relative; the indicator frame is textView-relative — add the textContainerInset offset so the snap stays correct when an embedder configures non-zero text insets.
            var y = lineMaxY + (style?.paragraphSpacing ?? 0) + self.textContainerInset.height
            if self.configuration.caret.heightPolicy == .fontSize {
                let lineHeight = self.configuration.paragraph.lineHeight
                    ?? layoutBridgeDefaultLineHeight(for: self.baseFont, using: self.layoutBridge)
                y += max(0, (lineHeight - self.baseFont.pointSize) / 2)
            }
            desiredY = y
            return false
        }
        guard let desiredY, abs(indicator.frame.origin.y - desiredY) >= 0.5 else { return }
        isApplyingCaretShift = true
        indicator.frame.origin.y = desiredY
        isApplyingCaretShift = false
    }
}
