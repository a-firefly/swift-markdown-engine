//
//  NativeTextView.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 18.02.26.
//
//  AppKit `NSTextView` subclass used by the markdown editor. Stored state
//  lives here; behavior is split across `NativeTextView+<Feature>.swift`
//  files in this folder (frame & overscroll, caret workarounds, click remap,
//  paste handling, drag-select boost, task checkbox, spelling policy).
//
//  Bottom-overscroll math lives in `BottomOverscrollPolicy.swift`.
//  Pasteboard image inspection lives in `PasteboardImageReader.swift`.
//

import AppKit
import UniformTypeIdentifiers

class NativeTextView: NSTextView {
    struct PendingWikiLinkMouseActivation {
        let target: WikiLinkActivationTarget
        let displayRange: NSRange
        let clickCount: Int
        let modifiers: WikiLinkActivationModifiers
    }

    // MARK: Frame & overscroll state
    var baseContentHeight: CGFloat = 0
    var activeBottomOverscroll: CGFloat = 0
    var isApplyingManagedFrameSize = false
    /// Set on switch/resize to force full-layout height measurement until the cascade settles.
    var pendingFullLayoutMeasure = false
    /// 滚动通知复用同一任务，避免持续取消导致覆盖层无法更新。
    var wideTableOverlayUpdateWorkItem: DispatchWorkItem?
    /// Coalesces table restyles to the latest width once per run-loop turn.
    var pendingTableWidthChangeUpdate = false
    var suppressAutoRevealOnce: Bool = false
    /// 源码可见图片绘制在源码行下方；视口需向上多保留这段距离，
    /// 否则源码行滚出屏幕后 TextKit 会回收仍承载可见图片的布局片段。
    var blockImageViewportOverscan: CGFloat = 0
    var viewportLayoutDelegateProxy: MarkdownViewportLayoutDelegate?
    var onViewportDidLayout: (() -> Void)?
    // Set by clickedOnLink during a mouseDown: did the delegate fire (so
    // mouseDown can re-dispatch a click AppKit dropped), and did it navigate
    // (so the pre-click caret is restored — a link click isn't caret placement).
    var linkClickDidFire = false
    var linkClickDidNavigate = false
    var pendingWikiLinkMouseActivation: PendingWikiLinkMouseActivation?
    var activeMouseDownClickCount: Int?
    var activeMouseDownModifierFlags: NSEvent.ModifierFlags?
    var wikiLinkTrackingArea: NSTrackingArea?
    var activeWikiLinkHover: WikiLinkHover?

    // MARK: Configuration
    var configuration: MarkdownEditorConfiguration = .default {
        didSet {
            overscrollPercent = configuration.overscroll.percent
            maxOverscrollPoints = configuration.overscroll.maxPoints
            minOverscrollPoints = configuration.overscroll.minPoints
        }
    }
    var overscrollPercent: CGFloat = MarkdownEditorConfiguration.default.overscroll.percent
    var maxOverscrollPoints: CGFloat = MarkdownEditorConfiguration.default.overscroll.maxPoints
    var minOverscrollPoints: CGFloat = MarkdownEditorConfiguration.default.overscroll.minPoints

    // MARK: Editor wiring
    var onPasteImage: ((NSPasteboard) -> String?)?
    weak var imageInsertionTarget: MarkdownImageInsertionTarget? {
        didSet {
            if oldValue !== imageInsertionTarget, oldValue?.textView === self {
                oldValue?.textView = nil
            }
            imageInsertionTarget?.textView = self
        }
    }
    var imageDropLocation: Int?
    var onDropFiles: (([URL]) -> [String])?
    /// Modifier flags for the key event currently being interpreted by AppKit.
    /// `NSApp.currentEvent` is not guaranteed to remain available when the
    /// text-command delegate is called.
    var activeKeyEventModifierFlags: NSEvent.ModifierFlags?
    weak var layoutBridge: LayoutBridge?
    var baseFont: NSFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    /// When enabled by an embedder, mounting or switching a document must not
    /// let AppKit automatically focus this reusable text view. A direct body
    /// click or an explicit focus request unlocks first-responder eligibility.
    var requiresUserInteractionForFocus = false
    var allowsEditingFocus = true
    /// Latest AST-projected interaction map, maintained alongside scoped restyles.
    var presentationInteractionRegions: [InteractionRegion] = []
    /// A rendered image selected as one atomic block. While this matches the
    /// NSTextView selection, the coordinator keeps the image source collapsed.
    var selectedBlockImageRange: NSRange? {
        didSet {
            guard oldValue != selectedBlockImageRange else { return }
            (delegate as? NativeTextViewCoordinator)?.activeTokenMemo = nil
            // 图片边框由布局片段根据这个临时状态绘制；状态切换不应等待下一次文本编辑。
            needsDisplay = true
        }
    }
    /// Double-click explicitly enters source editing and bypasses the
    /// single-click block selection step.
    var suppressImageContentAutoSelectionOnce = false

    // MARK: Caret-workaround state
    var caretIndicatorObservation: NSKeyValueObservation?
    weak var observedCaretIndicator: NSView?
    var isApplyingCaretShift: Bool = false

    // MARK: Drag-select state
    var dragStartMouseScreenLoc: NSPoint?

    // MARK: Placeholder state
    /// Click-through ghost-text label shown while the document is empty;
    /// managed by `NativeTextView+Placeholder.swift`.
    weak var placeholderView: PlaceholderLabelView?

    // MARK: Cursor exclusion
    /// Embedder-supplied predicate that suppresses the I-beam cursor in edit mode.
    /// Called on every mouse-move with the event location in window coordinates.
    /// Return `true` to show the arrow cursor instead of the edit-mode I-beam.
    var isCursorExcluded: ((CGPoint) -> Bool)?

    // MARK: Wide-table overlay state
    /// Live NSScrollView per wide table; keyed by source-ID hash.
    var wideTableOverlays: [Int: WideTableOverlay] = [:]
    /// Persisted horizontal scroll offset per wide table; survives restyles.
    var tableHorizontalScrollOffsets: [Int: CGFloat] = [:]

    override var acceptsFirstResponder: Bool {
        super.acceptsFirstResponder
            && (!requiresUserInteractionForFocus || allowsEditingFocus)
    }

    override func becomeFirstResponder() -> Bool {
        guard !requiresUserInteractionForFocus || allowsEditingFocus else {
            return false
        }
        return super.becomeFirstResponder()
    }

    func allowEditingFocus() {
        allowsEditingFocus = true
    }

    func requireUserInteractionBeforeEditing() {
        guard requiresUserInteractionForFocus else { return }
        allowsEditingFocus = false
        applyBlockImageCaretPolicy()
    }

    var presentsEditingCaret: Bool {
        isEditable
            && (!requiresUserInteractionForFocus || allowsEditingFocus)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // Forward appearance changes to the embedder's highlighter via its registered notification.
        if let name = configuration.services.syntaxHighlighter.appearanceDidChangeNotification {
            NotificationCenter.default.post(name: name, object: self)
        }
    }

    override func keyDown(with event: NSEvent) {
        clearWikiLinkHover()
        activeKeyEventModifierFlags = event.modifierFlags
        defer { activeKeyEventModifierFlags = nil }
        super.keyDown(with: event)
    }

    // setMarkedText skips textDidChange, so restyle the marked paragraph to apply markdown attrs.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        clearWikiLinkHover()
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        guard hasMarkedText(),
              let coord = delegate as? NativeTextViewCoordinator else { return }
        let marked = markedRange()
        guard marked.location != NSNotFound, marked.length > 0 else { return }
        // The composition mutated the storage without textDidChange, and
        // shouldChangeTextIn's own parse re-cached the PRE-edit string at the
        // current generation — bump so the restyle below reparses instead of
        // serving that stale document (same-length composition updates).
        coord.parseGeneration &+= 1
        // Census bookkeeping never saw this mutation → next census full-scans.
        coord.backtickCensusNeedsRescan = true
        let nsText = self.string as NSString
        let paragraph = nsText.paragraphRange(for: marked)
        coord.restyleParagraphs([paragraph], in: self)
    }

    deinit {
        clearWikiLinkHover()
        caretIndicatorObservation?.invalidate()
    }
}
