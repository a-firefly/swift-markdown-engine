//
//  NativeTextViewCoordinator+Restyling.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 16.03.26.
//
//  Re-tokenization, paragraph-scoped restyling, and the inline-replacement
//  pipeline. The TextDelegate extension decides WHEN and on WHICH ranges to
//  restyle; this extension owns the tokenize cache and the actual call into
//  `TextStylingService`.
//

import AppKit

struct ProgressiveViewportAnchor {
    let textRange: NSTextRange
    let offsetFromFragmentTop: CGFloat
    let scrollOrigin: NSPoint
}

extension NativeTextViewCoordinator {
    /// Atomically rebuilds contents + base attrs + Markdown styling from storage-form `text`.
    @discardableResult
    func rebuildTextStorageAndStyle(
        _ textView: NSTextView,
        from text: String,
        invalidateLayout: Bool = false,
        performanceDocumentID: String? = nil,
        restoringDocumentSelection: Bool = false
    ) -> Bool {
        cancelProgressiveStyling()
        let rebuildStartedAt = PerfTrace.timestamp()
        isRebuildingDocument = true
        defer { isRebuildingDocument = false }
        resolvedCaretColor = nil
        // Storage is raw Markdown; only wiki links transform on display.
        // In raw source mode display IS storage — no transform, no metadata.
        let services = configuration.services
        let rawMode = configuration.rawSourceMode
        let displayText: String
        if rawMode {
            displayText = text
            wikiLinkMetadata = [:]
        } else {
            let displayState = WikiLinkService.makeDisplayState(from: text) { services.wikiLinks.name(forID: $0) }
            displayText = displayState.display
            wikiLinkMetadata = displayState.metadata
        }

        // Claimed BEFORE the assignment: `textView.string =` re-enters
        // textViewDidChangeSelection synchronously, whose updateCodeBlockSelection
        // laid out the whole (still unstyled) document — 141ms / 7714 fragments that
        // the ensureLayout below rebuilds from scratch anyway. This rebuild's own
        // ensureLayout IS that one-shot per-document layout.
        didEnsureLayoutForCurrentDocument = true
        if textView.string != displayText {
            textView.string = displayText
            parseGeneration &+= 1
        }
        lastSyncedText = text
        lastComputedStorage = text
        previousDisplayLength = (displayText as NSString).length
        let nsDisplay = displayText as NSString
        let restoredSelection: NSRange? = restoringDocumentSelection
            ? documentId.flatMap { documentSelections[$0]?.restoredRange(in: displayText) }
                ?? NSRange(location: 0, length: 0)
            : nil
        if let restoredSelection {
            textView.setSelectedRange(restoredSelection)
        }
        // Fresh document baseline: drop the incremental parse state and reseed
        // the backtick census (a stale count from the previous document would
        // force a spurious full-document restyle on the first keystroke).
        parseState.invalidate()
        pendingBacktickWindow = nil
        backtickCensusNeedsRescan = false
        previousBacktickCount = MarkdownDetection.tripleBacktickCount(in: nsDisplay)
        let fullRange = NSRange(location: 0, length: nsDisplay.length)
        let usesProgressiveStyling = !rawMode
            && performanceDocumentID != nil
            && nsDisplay.length >= 32_768
        let initialStyleRange = usesProgressiveStyling
            ? progressiveInitialRange(in: nsDisplay)
            : fullRange

        let (baseFont, paragraph) = TextStylingService.makeBaseFontAndStyle(
            fontName: fontName,
            fontSize: fontSize,
            layoutBridge: layoutBridge,
            configuration: configuration
        )
        let baseBaselineOffset = TextStylingService.centeredBaselineOffset(
            font: baseFont,
            lineHeight: paragraph.minimumLineHeight,
            configuration: configuration
        )
        var baseAttrs: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: configuration.theme.bodyText,
            .paragraphStyle: paragraph,
        ]
        if baseBaselineOffset != 0 {
            baseAttrs[.baselineOffset] = baseBaselineOffset
        }
        let built = NSMutableAttributedString(string: displayText)
        built.setAttributes(baseAttrs, range: fullRange)

        // Kept for the end-of-rebuild selection replay (see below); raw mode leaves it nil.
        var parsedForReplay: ParsedDocument?
        if rawMode {
            // Base attributes only — the source stays verbatim and unstyled.
            activeTokenIndices = []
            (textView as? NativeTextView)?.presentationInteractionRegions = []
            // Raw mode draws no code-block overlays; drop the styled document's
            // tokens so a later no-`parsed` refresh doesn't substring this text
            // with them.
            cachedCodeBlockTokens = []
            lastCodeSelKey = nil
        } else {
            let parseStartedAt = PerfTrace.timestamp()
            let parsed = parsedDocument(for: displayText)
            if let performanceDocumentID {
                PerfTrace.noteLoadStage(
                    "Markdown 解析",
                    documentID: performanceDocumentID,
                    startedAt: parseStartedAt,
                    detail: "characters=\(nsDisplay.length) tokens=\(parsed.tokens.count)"
                )
            }
            parsedForReplay = parsed
            // A rebuild replaces the text under the code-block token cache, but
            // only the typing/caret delegate paths refresh that cache — a
            // programmatic swap (document switch, external binding change) never
            // does. The deferred no-`parsed` refresh in `updateNSView` then cut
            // substrings out of THIS text with the PREVIOUS document's ranges:
            // out of range on any shorter text → NSRangeException → abort. This
            // parse is the current text's, so hand its tokens over here.
            cachedCodeBlockTokens = parsed.codeBlockTokensWithIndices
            lastCodeSelKey = nil
            let tokens = parsed.tokens
            // View-first documents stay in rendered presentation until the
            // user explicitly enters editing, just like read-only documents.
            let presentsEditingCaret = presentsEditingCaret(in: textView)
            let caretLocation = presentsEditingCaret
                ? textView.selectedRange().location
                : -1
            activeTokenIndices = activeTokenIndices(
                parsed: parsed,
                selection: textView.selectedRange(),
                in: nsDisplay,
                suppressed: !presentsEditingCaret
            )

            var resolvedPresentation: MarkdownPresentation?
            let styleGenerationStartedAt = PerfTrace.timestamp()
            let ranges = MarkdownStyler.styleAttributes(
                text: displayText,
                fontName: fontName,
                fontSize: fontSize,
                layoutBridge: layoutBridge,
                caretLocation: caretLocation,
                // Selection-revealed syntax (task checkboxes) needs the full
                // range, not just the caret; read-only suppresses it like the caret.
                selection: textView.isEditable ? textView.selectedRange() : nil,
                activeTokenIndices: activeTokenIndices,
                // FIX: apply .wikiLinkID attributes on load/node-switch too. Without this the uuid
                // survived only in the range-keyed wikiLinkMetadata; once a later writeback shifted a
                // link's range the metadata key missed and makeStorageState wrote [[Name]] (uuid lost).
                // wikiLinkMetadata was just refreshed by makeDisplayState above, so ranges match here.
                wikiLinkIDProvider: { [weak self] range in self?.wikiLinkID(for: range) },
                precomputedTokens: tokens,
                classified: parsed.classified,
                precomputedBlocks: parsed.blocks,
                scopedRanges: usesProgressiveStyling
                    ? [initialStyleRange]
                    : nil,
                imageLoadRange: NSRange(location: NSNotFound, length: 0),
                configuration: configuration,
                presentationHandler: { resolvedPresentation = $0 },
                performanceDocumentID: performanceDocumentID,
                includeAutoLinks: !usesProgressiveStyling,
                includeRenderedBlocks: !usesProgressiveStyling
            )
            if let performanceDocumentID {
                PerfTrace.noteLoadStage(
                    usesProgressiveStyling ? "首屏样式生成" : "样式生成",
                    documentID: performanceDocumentID,
                    startedAt: styleGenerationStartedAt,
                    detail: "ranges=\(ranges.count) scope=\(initialStyleRange.length)"
                )
            }
            let styleApplicationStartedAt = PerfTrace.timestamp()
            let runs = MarkdownStyler.flattenedRuns(
                ranges, base: baseAttrs, documentLength: fullRange.length
            )
            for (range, attrs) in runs {
                built.setAttributes(attrs, range: range)
            }
            if let nativeTextView = textView as? NativeTextView,
               let resolvedPresentation {
                nativeTextView.applyInteractionPresentation(
                    resolvedPresentation,
                    documentLength: nsDisplay.length
                )
            }
            if let performanceDocumentID {
                PerfTrace.noteLoadStage(
                    usesProgressiveStyling ? "首屏样式应用" : "样式应用",
                    documentID: performanceDocumentID,
                    startedAt: styleApplicationStartedAt,
                    detail: "ranges=\(ranges.count)"
                )
            }
        }

        textView.textStorage?.beginEditing()
        if usesProgressiveStyling {
            // 渐进首屏的正文已经一致，只批量更新属性；整串替换会再次发出
            // editedCharacters，使 TextKit 丢弃全文段落和布局，抵消本地渐进流程。
            textView.textStorage?.setAttributes(baseAttrs, range: fullRange)
            built.enumerateAttributes(in: initialStyleRange, options: []) { attrs, range, _ in
                textView.textStorage?.setAttributes(attrs, range: range)
            }
        } else {
            textView.textStorage?.setAttributedString(built)
        }
        textView.textStorage?.endEditing()
        // 整体替换 attributed string 会再次将选区移到末尾，布局前重放已校验的范围。
        if let restoredSelection {
            textView.setSelectedRange(restoredSelection)
        }

        (textView as? NativeTextView)?.refreshBlockImageViewportOverscan()

        textView.typingAttributes = TextStylingService.makeBaseTypingAttributes(
            font: baseFont,
            paragraphStyle: paragraph,
            baselineOffset: baseBaselineOffset,
            theme: configuration.theme
        )

        if let tlm = textView.textLayoutManager {
            let layoutStartedAt = PerfTrace.timestamp()
            if invalidateLayout {
                tlm.invalidateLayout(for: tlm.documentRange)
            }
            if usesProgressiveStyling,
               let contentStorage = tlm.textContentManager
                    as? NSTextContentStorage,
               let textRange = TextStylingService.textRange(
                    from: initialStyleRange,
                    in: contentStorage
               ) {
                tlm.ensureLayout(for: textRange)
            } else {
                tlm.ensureLayout(for: tlm.documentRange)
            }
            if let performanceDocumentID {
                PerfTrace.noteLoadStage(
                    usesProgressiveStyling ? "首屏 TextKit 布局" : "TextKit 布局",
                    documentID: performanceDocumentID,
                    startedAt: layoutStartedAt,
                    detail: "characters=\(usesProgressiveStyling ? initialStyleRange.length : nsDisplay.length)"
                )
            }
        }

        if usesProgressiveStyling,
           let performanceDocumentID {
            let parsed = parsedDocument(for: displayText)
            startProgressiveStyling(
                textView: textView,
                documentID: performanceDocumentID,
                text: nsDisplay,
                parsed: parsed,
                firstDisplayStartedAt: rebuildStartedAt
            )
        }

        // The re-entrant textViewDidChangeSelection was suppressed for this rebuild
        // (isRebuildingDocument), so replay the one selection-derived side effect nothing
        // else runs afterwards: spell/grammar/quote toggles for the loaded caret. Also seed
        // the selection bookkeeping the next real selection change diffs against, so it
        // starts from the loaded document instead of the previous one's stale caret. Raw
        // mode / active Writing Tools skip both, exactly as the suppressed handler's own
        // rawSourceMode / isWritingToolsActive early-returns would have.
        if let parsed = parsedForReplay, !isWritingToolsActive {
            let finalSelection = textView.selectedRange()
            updateAutocorrectSettings(
                textView,
                caretLocation: finalSelection.location,
                codeTokens: parsed.codeTokens,
                latexTokens: parsed.latexTokens,
                allTokens: parsed.tokens
            )
            previousActiveTokenIndices = activeTokenIndices
            previousCaretLocation = finalSelection.location
            previousSelectedRange = finalSelection
        }

        // Reconcile wide-table overlays after layout settles.
        if let nativeTextView = textView as? NativeTextView {
            nativeTextView.updateWideTableOverlays()
        }
        if let performanceDocumentID {
            PerfTrace.noteLoadStage(
                usesProgressiveStyling ? "编辑器首屏重建总计" : "编辑器全文重建总计",
                documentID: performanceDocumentID,
                startedAt: rebuildStartedAt,
                detail: "characters=\(nsDisplay.length) scope=\(initialStyleRange.length)"
            )
        }
        return usesProgressiveStyling
    }

    func cancelProgressiveStyling() {
        progressiveStyleGeneration &+= 1
        progressiveStyleWorkItem?.cancel()
        progressiveStyleWorkItem = nil
        progressiveStyleSession = nil
    }

    private func progressiveInitialRange(in text: NSString) -> NSRange {
        let targetLength = min(text.length, 8_192)
        return text.paragraphRange(for: NSRange(
            location: 0,
            length: targetLength
        ))
    }

    private func progressiveStyleRanges(in text: NSString) -> [NSRange] {
        let targetChunkLength = 4_096
        var ranges: [NSRange] = []
        var location = 0
        while location < text.length {
            let candidateLength = min(
                targetChunkLength,
                text.length - location
            )
            let range = text.paragraphRange(for: NSRange(
                location: location,
                length: candidateLength
            ))
            guard NSMaxRange(range) > location else { break }
            ranges.append(NSRange(
                location: location,
                length: NSMaxRange(range) - location
            ))
            location = NSMaxRange(range)
        }
        return ranges
    }

    private func startProgressiveStyling(
        textView: NSTextView,
        documentID: String,
        text: NSString,
        parsed: ParsedDocument,
        firstDisplayStartedAt: UInt64
    ) {
        progressiveStyleGeneration &+= 1
        let session = ProgressiveStyleSession(
            generation: progressiveStyleGeneration,
            documentID: documentID,
            expectedParseGeneration: parseGeneration,
            parsed: parsed,
            ranges: progressiveStyleRanges(in: text),
            firstDisplayStartedAt: firstDisplayStartedAt,
            startedAt: PerfTrace.timestamp(),
            initialScrollOriginY: textView.enclosingScrollView?.contentView.bounds.origin.y
        )
        progressiveStyleSession = session
        scheduleProgressiveStylingAfterFirstDisplay(
            in: textView,
            session: session
        )
    }

    /// 先把 SwiftUI/AppKit 当前事务中的首屏提交给窗口，再启动高成本分段。
    /// 如果直接在 8ms 后处理首段，表格渲染可能在窗口首次 display 前占住主线程，
    /// 导致“首屏重建”日志很快，但用户仍要等到首个重任务结束才看到正文。
    private func scheduleProgressiveStylingAfterFirstDisplay(
        in textView: NSTextView,
        session: ProgressiveStyleSession
    ) {
        let workItem = DispatchWorkItem { [weak self, weak textView] in
            guard let self,
                  let textView,
                  self.textView === textView,
                  self.documentId == session.documentID,
                  self.progressiveStyleSession === session,
                  self.progressiveStyleGeneration == session.generation else {
                return
            }
            self.progressiveStyleWorkItem = nil
            textView.needsDisplay = true
            textView.window?.displayIfNeeded()
            PerfTrace.noteLoadStage(
                "首屏提交窗口",
                documentID: session.documentID,
                startedAt: session.firstDisplayStartedAt
            )
            self.scheduleNextProgressiveStyleChunk(
                in: textView,
                session: session
            )
        }
        progressiveStyleWorkItem = workItem
        DispatchQueue.main.async(execute: workItem)
    }

    private func scheduleNextProgressiveStyleChunk(
        in textView: NSTextView,
        session: ProgressiveStyleSession
    ) {
        let workItem = DispatchWorkItem { [weak self, weak textView] in
            guard let self,
                  let textView,
                  self.textView === textView,
                  self.documentId == session.documentID,
                  self.progressiveStyleSession === session,
                  self.progressiveStyleGeneration == session.generation else {
                return
            }
            self.progressiveStyleWorkItem = nil

            guard self.parseGeneration == session.expectedParseGeneration else {
                let currentText = textView.string as NSString
                let parsed = self.parsedDocument(for: textView.string)
                self.startProgressiveStyling(
                    textView: textView,
                    documentID: session.documentID,
                    text: currentText,
                    parsed: parsed,
                    firstDisplayStartedAt: PerfTrace.timestamp()
                )
                return
            }

            guard session.nextIndex < session.ranges.count else {
                self.finishProgressiveStyling(
                    in: textView,
                    session: session
                )
                return
            }

            let range = session.ranges[session.nextIndex]
            session.nextIndex += 1
            let viewportAnchor = self.captureProgressiveViewportAnchor(
                in: textView
            )
            self.restyleTextView(
                textView,
                paragraphCandidates: [range],
                tokens: session.parsed.tokens,
                classified: session.parsed.classified,
                blocks: session.parsed.blocks
            )
            if let layoutManager = textView.textLayoutManager,
               let contentStorage = layoutManager.textContentManager
                    as? NSTextContentStorage,
               let textRange = TextStylingService.textRange(
                    from: range,
                    in: contentStorage
            ) {
                layoutManager.ensureLayout(for: textRange)
            }
            if let viewportAnchor {
                self.restoreProgressiveViewportAnchor(
                    viewportAnchor,
                    in: textView
                )
            }
            self.scheduleNextProgressiveStyleChunk(
                in: textView,
                session: session
            )
        }
        progressiveStyleWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.008,
            execute: workItem
        )
    }

    /// 渐进样式会改变已布局表格的高度。记录当前视口顶部所在的文本片段，
    /// 让后续布局以内容而不是绝对滚动坐标为锚点。
    func captureProgressiveViewportAnchor(
        in textView: NSTextView
    ) -> ProgressiveViewportAnchor? {
        guard let nativeTextView = textView as? NativeTextView,
              let scrollView = textView.enclosingScrollView,
              let layoutManager = textView.textLayoutManager else {
            return nil
        }
        let clipView = scrollView.contentView
        let minimumY = -scrollView.contentInsets.top
        guard clipView.bounds.origin.y > minimumY + 0.5 else { return nil }

        let visualTopDocumentY = clipView.bounds.origin.y
            + scrollView.contentInsets.top
        let visualTopTextY = visualTopDocumentY - nativeTextView.frame.origin.y
        let probePoint = NSPoint(
            x: nativeTextView.textContainerInset.width + 1,
            y: max(visualTopTextY + 1, 0)
        )
        var resolvedFragment = layoutManager.textLayoutFragment(for: probePoint)
        // 段前距、折叠表格占位和 overscroll 可能让视口顶点落在没有 glyph 的
        // 空白带中。此时 point 查询会返回 nil，用最近的插入位置反查文本片段，
        // 否则恰好处理该分段时就会漏掉一次锚点恢复。
        if resolvedFragment == nil,
           let contentManager = layoutManager.textContentManager {
            let documentLength = (textView.string as NSString).length
            let insertionIndex = nativeTextView.characterIndexForInsertion(
                at: probePoint
            )
            if insertionIndex != NSNotFound,
               let location = contentManager.location(
                layoutManager.documentRange.location,
                offsetBy: min(max(insertionIndex, 0), documentLength)
               ) {
                layoutManager.enumerateTextLayoutFragments(
                    from: location,
                    options: [.ensuresLayout]
                ) { fragment in
                    resolvedFragment = fragment
                    return false
                }
            }
        }
        guard let fragment = resolvedFragment else { return nil }
        let fragmentTopDocumentY = fragment.layoutFragmentFrame.minY
            + nativeTextView.frame.origin.y
        return ProgressiveViewportAnchor(
            textRange: fragment.rangeInElement,
            offsetFromFragmentTop: visualTopDocumentY - fragmentTopDocumentY,
            scrollOrigin: clipView.bounds.origin
        )
    }

    func restoreProgressiveViewportAnchor(
        _ anchor: ProgressiveViewportAnchor,
        in textView: NSTextView
    ) {
        guard let nativeTextView = textView as? NativeTextView,
              let scrollView = textView.enclosingScrollView,
              let layoutManager = textView.textLayoutManager else {
            return
        }
        let clipView = scrollView.contentView
        var resolvedScrollY: CGFloat?
        layoutManager.ensureLayout(for: anchor.textRange)
        layoutManager.enumerateTextLayoutFragments(
            from: anchor.textRange.location,
            options: [.ensuresLayout]
        ) { fragment in
            let anchoredDocumentY = fragment.layoutFragmentFrame.minY
                + nativeTextView.frame.origin.y
                + anchor.offsetFromFragmentTop
            resolvedScrollY = anchoredDocumentY - scrollView.contentInsets.top
            return false
        }
        guard let resolvedScrollY,
              abs(resolvedScrollY - anchor.scrollOrigin.y) > 0.5 else {
            return
        }

        // 新布局中的锚点可能已经落在旧 frame 的滚动上限之外。先只补足当前
        // 锚点所需的高度，避免 scroll(to:) 被 NSClipView 夹回旧位置；最终分段
        // 完成时仍会执行一次权威的全文高度测量。
        let currentMaximumY = max(
            -scrollView.contentInsets.top,
            ((scrollView.documentView as? NativeTextViewContainer)?
                .scrollableContentHeight ?? scrollView.documentView?.bounds.height ?? 0)
                - clipView.bounds.height
        )
        if resolvedScrollY > currentMaximumY {
            nativeTextView.baseContentHeight += resolvedScrollY - currentMaximumY
            nativeTextView.applyManagedFrameSize(width: nativeTextView.frame.width)
        }
        clipView.scroll(to: NSPoint(
            x: anchor.scrollOrigin.x,
            y: resolvedScrollY
        ))
        scrollView.reflectScrolledClipView(clipView)
        (scrollView as? ClampedScrollView)?.clampToInsets()
    }

    private func finishProgressiveStyling(
        in textView: NSTextView,
        session: ProgressiveStyleSession
    ) {
        guard progressiveStyleSession === session else { return }
        progressiveStyleSession = nil
        progressiveStyleWorkItem = nil

        defer {
            if pendingScrollRestoreDocumentId == session.documentID {
                pendingScrollRestoreDocumentId = nil
            }
        }

        if let nativeTextView = textView as? NativeTextView,
           let scrollView = textView.enclosingScrollView {
            let clipView = scrollView.contentView
            let viewportAnchor = captureProgressiveViewportAnchor(in: textView)
            let minimumY = -scrollView.contentInsets.top
            let previousMaximumY = max(
                minimumY,
                ((scrollView.documentView as? NativeTextViewContainer)?
                    .scrollableContentHeight ?? scrollView.documentView?.bounds.height ?? 0)
                    - clipView.bounds.height
            )
            // 用户可能已经滚到了“首屏样式”阶段所知道的文档底部。表格在后续
            // 分段中展开后，正文高度会继续增长；若保留旧的绝对 Y，视口就会落回
            // 较早的段落。先记录底部锚定状态，重测后再跟到新的真正底部。
            let wasAtProgressiveBottom = clipView.bounds.origin.y
                >= previousMaximumY - 1
            nativeTextView.pendingFullLayoutMeasure = true
            nativeTextView.recalcOverscroll(
                for: scrollView,
                debugTag: "progressiveStyleComplete"
            )
            let savedY = restoreScrollOffset?(session.documentID) ?? scrollOffsets[session.documentID]
            if let savedY,
               let initialY = session.initialScrollOriginY,
               abs(clipView.bounds.origin.y - initialY) <= 0.5 {
                clipView.scroll(to: NSPoint(
                    x: clipView.bounds.origin.x,
                    y: savedY
                ))
                scrollView.reflectScrolledClipView(clipView)
            } else if wasAtProgressiveBottom {
                let resolvedMaximumY = max(
                    minimumY,
                    ((scrollView.documentView as? NativeTextViewContainer)?
                        .scrollableContentHeight ?? scrollView.documentView?.bounds.height ?? 0)
                        - clipView.bounds.height
                )
                clipView.scroll(to: NSPoint(
                    x: clipView.bounds.origin.x,
                    y: resolvedMaximumY
                ))
                scrollView.reflectScrolledClipView(clipView)
            } else if let viewportAnchor {
                restoreProgressiveViewportAnchor(
                    viewportAnchor,
                    in: textView
                )
            }
            (scrollView as? ClampedScrollView)?.clampToInsets()
            nativeTextView.updateWideTableOverlays()
        }
        PerfTrace.noteLoadStage(
            "渐进样式与布局完成",
            documentID: session.documentID,
            startedAt: session.startedAt,
            detail: "chunks=\(session.ranges.count)"
        )
    }

    @discardableResult
    func restyleTextView(
        _ textView: NSTextView,
        paragraphCandidates: [NSRange],
        tokens: [MarkdownToken]? = nil,
        classified: MarkdownStyler.ClassifiedStyleTokens? = nil,
        blocks: [Block]? = nil,
        sourceText: String? = nil,
        content: TextStylingService.RestyleContent = .all
    ) -> [NSRange] {
        // Raw mode: no restyling; typing keeps base attrs via the typing shim.
        guard !configuration.rawSourceMode else { return [] }
        let (baseFont, paragraphStyle) = TextStylingService.makeBaseFontAndStyle(
            fontName: fontName,
            fontSize: fontSize,
            layoutBridge: layoutBridge,
            configuration: configuration
        )
        let presentsEditingCaret = presentsEditingCaret(in: textView)

        let wideTableAnchorRanges = TextStylingService.restyle(
            textView: textView,
            layoutBridge: layoutBridge,
            paragraphCandidates: paragraphCandidates,
            baseFont: baseFont,
            paragraphStyle: paragraphStyle,
            caretLocation: presentsEditingCaret
                ? textView.selectedRange().location
                : -1,
            selection: presentsEditingCaret ? textView.selectedRange() : nil,
            activeTokenIndices: activeTokenIndices,
            wikiLinkIDProvider: { [weak self] range in
                self?.wikiLinkID(for: range)
            },
            precomputedTokens: tokens,
            classified: classified,
            precomputedBlocks: blocks,
            imageLoadRange: NSRange(location: NSNotFound, length: 0),
            sourceText: sourceText,
            content: content,
            configuration: configuration
        )
        (textView as? NativeTextView)?.refreshBlockImageViewportOverscan()
        // Width-specific callers already have the exact new wide-table anchor
        // set and reconcile it after the one full height layout. Ordinary
        // styling still uses the coalesced storage-discovery path.
        if case .all = content,
           let nativeTextView = textView as? NativeTextView {
            nativeTextView.updateWideTableOverlays()
        }
        return wideTableAnchorRanges
    }

    func parsedDocument(for text: String, edit: ParseEditDescriptor? = nil) -> ParsedDocument {
        let length = (text as NSString).length
        if let cachedParsedDocument, cachedParsedLength == length {
            // O(1) hit: nothing has edited the storage since the cached parse.
            if cachedParseGeneration == parseGeneration {
                publishOutlineIfNeeded(
                    text: text,
                    parsed: cachedParsedDocument
                )
                return cachedParsedDocument
            }
            // Generation moved but the text may still be identical (e.g. an
            // attribute-only pass): confirm via NSString.isEqual (a byte
            // compare — the bridged Swift `==` walked 139k chars per keystroke).
            if let cachedParsedText, (cachedParsedText as NSString).isEqual(to: text) {
                cachedParseGeneration = parseGeneration
                publishOutlineIfNeeded(
                    text: text,
                    parsed: cachedParsedDocument
                )
                return cachedParsedDocument
            }
        }

        let tokens = parseState.tokens(for: text, edit: edit, registry: cachedExtensionRegistry)
        let tClassify = DispatchTime.now().uptimeNanoseconds
        var codeTokens: [MarkdownToken] = []
        var latexTokens: [MarkdownToken] = []
        var blockLatexTokens: [MarkdownToken] = []
        var wikiLinkTokens: [MarkdownToken] = []
        var imageEmbedTokens: [MarkdownToken] = []
        var tableTokens: [MarkdownToken] = []
        var codeBlockTokensWithIndices: [(index: Int, token: MarkdownToken)] = []
        var inlineLatexIdx: [(index: Int, token: MarkdownToken)] = []
        var blockLatexIdx: [(index: Int, token: MarkdownToken)] = []
        var imageEmbedIdx: [(index: Int, token: MarkdownToken)] = []
        var imageLinkIdx: [(index: Int, token: MarkdownToken)] = []
        var tableIdx: [(index: Int, token: MarkdownToken)] = []

        codeTokens.reserveCapacity(tokens.count / 2)
        latexTokens.reserveCapacity(tokens.count / 4)
        blockLatexTokens.reserveCapacity(tokens.count / 4)
        wikiLinkTokens.reserveCapacity(tokens.count / 4)

        for (index, token) in tokens.enumerated() {
            switch token.kind {
            case .codeBlock, .inlineCode:
                codeTokens.append(token)
                if token.kind == .codeBlock {
                    codeBlockTokensWithIndices.append((index, token))
                }
            case .inlineLatex:
                latexTokens.append(token)
                inlineLatexIdx.append((index, token))
            case .blockLatex:
                blockLatexTokens.append(token)
                blockLatexIdx.append((index, token))
            case .wikiLink:
                wikiLinkTokens.append(token)
            case .imageEmbed:
                imageEmbedTokens.append(token)
                imageEmbedIdx.append((index, token))
            case .imageLink:
                imageLinkIdx.append((index, token))
            case .table:
                tableTokens.append(token)
                tableIdx.append((index, token))
            default:
                break
            }
        }

        let nsText = text as NSString
        let tableParagraphRanges = tableTokens.compactMap {
            $0.standaloneParagraphRange(in: nsText)
        }
        parsedDocumentVersion &+= 1
        let parsed = ParsedDocument(
            tokens: tokens,
            blocks: parseState.currentBlocks,
            codeTokens: codeTokens,
            latexTokens: latexTokens,
            blockLatexTokens: blockLatexTokens,
            wikiLinkTokens: wikiLinkTokens,
            imageEmbedTokens: imageEmbedTokens,
            tableTokens: tableTokens,
            tableParagraphRanges: tableParagraphRanges,
            codeBlockTokensWithIndices: codeBlockTokensWithIndices,
            classified: MarkdownStyler.ClassifiedStyleTokens(
                inlineLatex: inlineLatexIdx, blockLatex: blockLatexIdx,
                imageEmbed: imageEmbedIdx, imageLink: imageLinkIdx,
                table: tableIdx, fencedCode: codeBlockTokensWithIndices, code: codeTokens),
            version: parsedDocumentVersion
        )
        cachedParsedText = text
        cachedParsedLength = length
        cachedParseGeneration = parseGeneration
        cachedParsedDocument = parsed
        publishOutlineIfNeeded(text: text, parsed: parsed)
        PerfTrace.note {
            let ms = Double(DispatchTime.now().uptimeNanoseconds - tClassify) / 1_000_000
            return "classify=\(String(format: "%.2f", ms))ms #tokens=\(tokens.count)"
        }
        return parsed
    }

    /// Memoized computeActiveTokenIndices — a pure function of
    /// (parsed.version, selection, suppressed) that otherwise runs up to
    /// three times per keystroke on identical inputs (pre-edit ask,
    /// selection change, textDidChange).
    func activeTokenIndices(parsed: ParsedDocument, selection: NSRange, in text: NSString, suppressed: Bool) -> Set<Int> {
        if let memo = activeTokenMemo, memo.version == parsed.version,
           memo.selection == selection, memo.suppressed == suppressed {
            return memo.result
        }
        var result = MarkdownDetection.computeActiveTokenIndices(
            selectionRange: selection, tokens: parsed.tokens, in: text, suppressed: suppressed)
        if let selectedImage = (textView as? NativeTextView)?.selectedBlockImageRange,
           selection == selectedImage {
            // A single-click selection is a rendered-block selection, not a
            // request to reveal Markdown source. Double-click clears this state.
            result = Set(result.filter { index in
                guard parsed.tokens.indices.contains(index) else { return true }
                let token = parsed.tokens[index]
                return token.range != selectedImage
                    || (token.kind != .imageEmbed && token.kind != .imageLink && token.kind != .codeBlock)
            })
        }
        activeTokenMemo = (parsed.version, selection, suppressed, result)
        return result
    }

    func paragraphRanges(
        in text: NSString,
        intersecting editedRange: NSRange
    ) -> [NSRange] {
        guard text.length > 0 else { return [] }
        guard editedRange.location != NSNotFound else { return [] }

        var start = editedRange.location
        let end = min(NSMaxRange(editedRange), text.length)
        if start >= text.length {
            start = max(0, text.length - 1)
        }
        if end <= start {
            return [text.paragraphRange(for: NSRange(location: start, length: 0))]
        }

        var ranges: [NSRange] = []
        var cursor = start
        while cursor < end {
            let paragraph = text.paragraphRange(for: NSRange(location: cursor, length: 0))
            ranges.append(paragraph)
            let next = NSMaxRange(paragraph)
            if next <= cursor { break }
            cursor = next
        }
        return ranges
    }

    func tokenRestyleParagraphs(
        in text: NSString,
        tokens: [MarkdownToken],
        currentActiveTokenIndices: Set<Int>,
        previousActiveTokenIndices: Set<Int>
    ) -> [NSRange] {
        var paragraphs: [NSRange] = []
        let indicesToStyle = currentActiveTokenIndices.union(previousActiveTokenIndices)

        for idx in indicesToStyle where idx >= 0 && idx < tokens.count {
            let token = tokens[idx]
            paragraphs.append(text.paragraphRange(for: token.range))

            if token.kind == .codeBlock || token.kind == .blockLatex {
                for markerRange in token.markerRanges {
                    paragraphs.append(text.paragraphRange(for: markerRange))
                }
            }
        }

        return paragraphs
    }

    func restyleParagraphs(_ paragraphs: [NSRange], in textView: NSTextView) {
        let docText = textView.string      // one O(doc) bridge, reused below
        let parsed = parsedDocument(for: docText)
        let tokens = parsed.tokens
        let nsText = docText as NSString
        activeTokenIndices = activeTokenIndices(
            parsed: parsed,
            selection: textView.selectedRange(),
            in: nsText,
            suppressed: !presentsEditingCaret(in: textView)
        )
        restyleTextView(textView, paragraphCandidates: paragraphs, tokens: tokens,
                        classified: parsed.classified, blocks: parsed.blocks)
    }

    /// Width changes cannot alter non-table Markdown styling. Reuse the
    /// current parse and its indexed table paragraphs, then run only the table
    /// renderer so a resize does not traverse the generic AST or unrelated
    /// image passes.
    func restyleTablesForWidthChange(in textView: NSTextView) -> [NSRange] {
        let documentText: String
        let parsed: ParsedDocument
        if cachedParseGeneration == parseGeneration,
           cachedParsedLength == textView.textStorage?.length,
           let cachedParsedText,
           let cachedParsedDocument {
            documentText = cachedParsedText
            parsed = cachedParsedDocument
        } else {
            documentText = textView.string
            parsed = parsedDocument(for: documentText)
        }
        let nsText = documentText as NSString
        var tableParagraphRanges = parsed.tableParagraphRanges
        if let session = progressiveStyleSession,
           session.expectedParseGeneration == parseGeneration {
            // 宽度事务不能抢先渲染尚未加载的全文表格。只重绘已处理的前缀；
            // 后续分块会直接读取最新宽度，避免冷加载先做一次全文表格和布局。
            let completedEnd = session.nextIndex > 0
                ? NSMaxRange(session.ranges[session.nextIndex - 1])
                : 0
            let styledEnd = max(progressiveInitialRange(in: nsText).length, completedEnd)
            tableParagraphRanges = tableParagraphRanges.filter { $0.location < styledEnd }
        }
        if configuration.services.fencedCode != nil, let storage = textView.textStorage {
            let renderedCode = parsed.codeBlockTokensWithIndices.compactMap { _, token in
                storage.attribute(.renderedFencedCode, at: token.range.location, effectiveRange: nil) != nil
                    ? token.range : nil
            }
            if !renderedCode.isEmpty { restyleParagraphs(renderedCode, in: textView) }
        }
        guard !tableParagraphRanges.isEmpty else { return [] }
        activeTokenIndices = activeTokenIndices(
            parsed: parsed,
            selection: textView.selectedRange(),
            in: nsText,
            suppressed: !textView.isEditable
        )
        return restyleTextView(
            textView,
            paragraphCandidates: tableParagraphRanges,
            tokens: parsed.tokens,
            classified: parsed.classified,
            blocks: parsed.blocks,
            sourceText: documentText,
            content: .tables
        )
    }

    func applyInlineReplacement(_ request: InlineReplacementRequest, to textView: NSTextView) {
        lastAppliedInlineReplacementID = request.id

        let currentText = textView.string as NSString
        let range = request.selection.displayRange
        guard range.location != NSNotFound,
              range.location + range.length <= currentText.length else {
            return
        }

        // Image embeds and node links share one path: insert DISPLAY form `![[Name]]` / `[[Name]]`
        // with the opaque suffix on the `.wikiLinkID` side-channel (displayFragmentAndID handles `!`).
        let replacementInfo = WikiLinkService.displayFragmentAndID(from: request.storageFragment)
        let replacementDisplay = replacementInfo.display
        let linkID = replacementInfo.id

        let undoActionName = request.isImageEmbedMode ? "Insert Image Embed" : "Insert Link"
        textView.breakUndoCoalescing()

        isProgrammaticEdit = true
        defer { isProgrammaticEdit = false }

        guard textView.shouldChangeText(in: range, replacementString: replacementDisplay) else {
            return
        }

        textView.textStorage?.replaceCharacters(in: range, with: replacementDisplay)

        if let linkID, !linkID.isEmpty {
            let isImage = replacementDisplay.hasPrefix("![[")
            let openLen = isImage ? 3 : 2
            let contentLength = max(0, (replacementDisplay as NSString).length - (openLen + 2))
            if contentLength > 0 {
                let contentRange = NSRange(location: range.location + openLen, length: contentLength)
                textView.textStorage?.addAttribute(.wikiLinkID, value: linkID, range: contentRange)
            }
        }

        textView.didChangeText()
        textView.undoManager?.setActionName(undoActionName)
        textView.breakUndoCoalescing()

        let caretRange = WikiLinkService.caretRangeAfterReplacing(
            displayRange: range,
            with: request.storageFragment
        )
        let documentLength = (textView.string as NSString).length
        let clampedCaret = NSRange(location: min(max(caretRange.location, 0), documentLength), length: 0)

        if let bottomTextView = textView as? NativeTextView {
            bottomTextView.suppressAutoRevealOnce = true
        }
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(clampedCaret)
    }

    /// Inserts storage-form Markdown as one undoable display edit. Wiki-link
    /// suffixes stay in `.wikiLinkID` attributes so they remain persisted while
    /// the rendered editor only shows the link label.
    func insertStorageMarkdown(
        _ markdown: String,
        replacing range: NSRange,
        in textView: NSTextView
    ) {
        let displayState: (
            display: String,
            metadata: [WikiLinkService.RangeKey: WikiLinkService.LinkMetadata]
        )
        if configuration.rawSourceMode {
            displayState = (markdown, [:])
        } else {
            let resolver = configuration.services.wikiLinks
            displayState = WikiLinkService.makeDisplayState(
                from: markdown,
                nameForID: { resolver.name(forID: $0) }
            )
        }

        textView.breakUndoCoalescing()
        isProgrammaticEdit = true
        defer { isProgrammaticEdit = false }

        guard textView.shouldChangeText(
            in: range,
            replacementString: displayState.display
        ) else {
            return
        }

        textView.textStorage?.replaceCharacters(
            in: range,
            with: displayState.display
        )
        for (key, metadata) in displayState.metadata {
            guard let id = metadata.id, !id.isEmpty else { continue }
            let localRange = NSRange(location: key.location, length: key.length)
            let fragment = (displayState.display as NSString).substring(
                with: localRange
            )
            let openLength = fragment.hasPrefix("![[") ? 3 : 2
            let contentLength = max(0, localRange.length - openLength - 2)
            guard contentLength > 0 else { continue }
            textView.textStorage?.addAttribute(
                .wikiLinkID,
                value: id,
                range: NSRange(
                    location: range.location + localRange.location + openLength,
                    length: contentLength
                )
            )
        }

        textView.didChangeText()
        textView.undoManager?.setActionName("Paste")
        textView.breakUndoCoalescing()
        textView.setSelectedRange(
            NSRange(
                location: range.location
                    + (displayState.display as NSString).length,
                length: 0
            )
        )
    }
}
