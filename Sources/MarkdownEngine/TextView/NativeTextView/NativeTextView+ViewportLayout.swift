//
//  NativeTextView+ViewportLayout.swift
//  MarkdownEngine
//
//  源码可见块图片的 TextKit 2 视口保活策略。
//

import AppKit

enum BlockImageViewportGeometry {
    static func expandedViewport(_ viewport: CGRect, overscan: CGFloat) -> CGRect {
        let resolvedOverscan = max(0, overscan)
        guard resolvedOverscan > 0 else { return viewport }
        return CGRect(
            x: viewport.origin.x,
            y: viewport.origin.y - resolvedOverscan,
            width: viewport.width,
            height: viewport.height + resolvedOverscan
        )
    }
}

/// NSTextView 本身是 TextKit 2 的默认视口代理。这里保留并转发其渲染表面配置，
/// 只扩展布局视口的上边界，避免承载大图的源码片段过早离开活动范围。
final class MarkdownViewportLayoutDelegate: NSObject, NSTextViewportLayoutControllerDelegate {
    weak var originalDelegate: (any NSTextViewportLayoutControllerDelegate)?
    weak var textView: NativeTextView?
    var onDidLayout: (() -> Void)?

    init(
        originalDelegate: (any NSTextViewportLayoutControllerDelegate)?,
        textView: NativeTextView
    ) {
        self.originalDelegate = originalDelegate
        self.textView = textView
    }

    func viewportBounds(
        for textViewportLayoutController: NSTextViewportLayoutController
    ) -> CGRect {
        let viewport = originalDelegate?.viewportBounds(
            for: textViewportLayoutController
        ) ?? textView?.visibleRect ?? .zero
        return BlockImageViewportGeometry.expandedViewport(
            viewport,
            overscan: textView?.blockImageViewportOverscan ?? 0
        )
    }

    func textViewportLayoutController(
        _ textViewportLayoutController: NSTextViewportLayoutController,
        configureRenderingSurfaceFor textLayoutFragment: NSTextLayoutFragment
    ) {
        originalDelegate?.textViewportLayoutController(
            textViewportLayoutController,
            configureRenderingSurfaceFor: textLayoutFragment
        )
    }

    func textViewportLayoutControllerWillLayout(
        _ textViewportLayoutController: NSTextViewportLayoutController
    ) {
        originalDelegate?.textViewportLayoutControllerWillLayout?(
            textViewportLayoutController
        )
    }

    func textViewportLayoutControllerDidLayout(
        _ textViewportLayoutController: NSTextViewportLayoutController
    ) {
        originalDelegate?.textViewportLayoutControllerDidLayout?(
            textViewportLayoutController
        )
        onDidLayout?()
    }
}

extension NativeTextView {
    func installMarkdownViewportLayoutDelegate() {
        guard let controller = textLayoutManager?.textViewportLayoutController,
              !(controller.delegate is MarkdownViewportLayoutDelegate) else { return }
        let proxy = MarkdownViewportLayoutDelegate(
            originalDelegate: controller.delegate,
            textView: self
        )
        viewportLayoutDelegateProxy = proxy
        controller.delegate = proxy
    }

    func refreshBlockImageViewportOverscan() {
        guard let storage = textStorage, storage.length > 0 else {
            updateBlockImageViewportOverscan(0)
            return
        }

        // visibleSource 只会出现在当前激活的 token，因此检查光标所在段落即可。
        // 这条路径会在输入时执行，不能为查找一个活动图片扫描整篇笔记。
        let selection = selectedRange()
        guard selection.location <= storage.length else {
            updateBlockImageViewportOverscan(0)
            return
        }
        let anchor = min(selection.location, storage.length - 1)
        let activeParagraph = (storage.string as NSString).paragraphRange(
            for: NSRange(location: anchor, length: 0)
        )
        var maximumOverscan: CGFloat = 0
        storage.enumerateAttribute(.latexBlockOffsetY, in: activeParagraph, options: []) {
            value, range, _ in
            guard let blockOffsetY = value as? CGFloat,
                  let bounds = storage.attribute(
                    .latexBounds,
                    at: range.location,
                    effectiveRange: nil
                  ) as? NSValue else { return }
            maximumOverscan = max(
                maximumOverscan,
                blockOffsetY + bounds.rectValue.height
            )
        }
        updateBlockImageViewportOverscan(maximumOverscan)
    }

    private func updateBlockImageViewportOverscan(_ overscan: CGFloat) {
        guard abs(blockImageViewportOverscan - overscan) > 0.5 else { return }
        blockImageViewportOverscan = overscan
        textLayoutManager?.textViewportLayoutController.layoutViewport()
    }
}
