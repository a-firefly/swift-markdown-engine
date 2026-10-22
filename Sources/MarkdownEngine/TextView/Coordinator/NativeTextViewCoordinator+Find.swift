//
//  NativeTextViewCoordinator+Find.swift
//  MarkdownEngine
//
//  Find-in-document highlighting and replacement. Matching is performed in
//  text-storage coordinates while Markdown syntax that is not visibly rendered
//  is excluded.
//

import AppKit

extension NSAttributedString.Key {
    /// Marks a background this file painted. `.backgroundColor` has other owners
    /// (extension spans, code fences, table cells), so find has to recognize its
    /// own highlights before removing any.
    static let findHighlight = NSAttributedString.Key("FindHighlight")
}

extension NativeTextViewCoordinator {
    @objc func handleFindQuery(_ notification: Notification) {
        guard let tv = textView,
              let info = notification.userInfo,
              requestTargetsCurrentDocument(info),
              let query = info["query"] as? String else { return }

        guard tv.window != nil else { return }

        let selectionAnchor = info["usesEditorSelectionAnchor"] as? Bool == true
            ? NSMaxRange(tv.selectedRange())
            : nil
        let request = ActiveMarkdownFindRequest(
            query: query,
            options: MarkdownFindOptions(userInfo: info),
            currentIndex: info["currentIndex"] as? Int ?? 0,
            requestID: info["requestID"] as? UUID,
            preferredLocation: info["preferredLocation"] as? Int ?? selectionAnchor
        )
        activeFindRequest = request
        renderAndReportFindRequest(request, in: tv)
    }

    /// All visible-text matches in text-storage coordinates. Shared by find
    /// and replace so their option and Markdown-boundary semantics cannot drift.
    func findMatches(
        of query: String,
        in text: NSString,
        options: MarkdownFindOptions = MarkdownFindOptions()
    ) -> [NSRange] {
        let parsed = parsedDocument(for: text as String)
        let excluded = MarkdownFindMatcher.excludedRanges(
            from: parsed.tokens,
            documentLength: text.length
        )
        return MarkdownFindMatcher.matches(
            query: query,
            in: text,
            excluding: excluded,
            options: options
        )
    }

    /// Re-runs the active query after a user edit. Programmatic replacement
    /// handlers refresh explicitly after their atomic edit completes.
    func refreshActiveFindAfterTextChange(in textView: NSTextView) {
        guard !isProgrammaticEdit, let request = activeFindRequest else { return }
        renderAndReportFindRequest(request, in: textView)
    }

    func prepareForFindDocumentSwitch(in textView: NSTextView) {
        restoreFindHighlightStyling(in: textView)
        activeFindRequest = nil
    }

    @objc func handleReplaceCurrent(_ notification: Notification) {
        guard let tv = textView, tv.isEditable,
              let info = notification.userInfo,
              requestTargetsCurrentDocument(info),
              let query = info["query"] as? String, !query.isEmpty,
              let replacement = info["replacement"] as? String else { return }

        let options = MarkdownFindOptions(userInfo: info)
        let requestedIndex = info["currentIndex"] as? Int ?? 0
        let requestID = info["requestID"] as? UUID
        guard requestVersionMatches(info, in: tv), !tv.hasMarkedText() else {
            let request = ActiveMarkdownFindRequest(
                query: query,
                options: options,
                currentIndex: requestedIndex,
                requestID: requestID,
                preferredLocation: nil
            )
            activeFindRequest = request
            renderAndReportFindRequest(request, in: tv)
            return
        }
        let matches = findMatches(of: query, in: tv.string as NSString, options: options)
        guard !matches.isEmpty else {
            activeFindRequest = ActiveMarkdownFindRequest(
                query: query,
                options: options,
                currentIndex: 0,
                requestID: requestID,
                preferredLocation: nil
            )
            restoreFindHighlightStyling(in: tv)
            postFindResults(count: 0, currentIndex: 0, requestID: requestID, replacedCount: 0)
            return
        }

        let index = min(max(requestedIndex, 0), matches.count - 1)
        let target = matches[index]
        let text = tv.string as NSString
        guard NSMaxRange(target) <= text.length else { return }
        let effectiveReplacement = MarkdownFindMatcher.replacement(
            replacement,
            preservingCaseOf: text.substring(with: target),
            enabled: info["preservesCase"] as? Bool ?? false
        )

        restoreFindHighlightStyling(in: tv)
        tv.breakUndoCoalescing()
        isProgrammaticEdit = true
        defer { isProgrammaticEdit = false }
        guard tv.shouldChangeText(in: target, replacementString: effectiveReplacement) else { return }
        tv.textStorage?.replaceCharacters(in: target, with: effectiveReplacement)
        tv.didChangeText()
        tv.undoManager?.setActionName("替换")
        tv.breakUndoCoalescing()

        let updated = findMatches(of: query, in: tv.string as NSString, options: options)
        let nextIndex = updated.isEmpty ? 0 : min(index, updated.count - 1)
        activeFindRequest = ActiveMarkdownFindRequest(
            query: query,
            options: options,
            currentIndex: nextIndex,
            requestID: requestID,
            preferredLocation: updated.indices.contains(nextIndex) ? updated[nextIndex].location : nil
        )
        renderFindMatches(updated, currentIndex: nextIndex)
        postFindResults(
            count: updated.count,
            currentIndex: nextIndex,
            requestID: requestID,
            currentLocation: updated.indices.contains(nextIndex) ? updated[nextIndex].location : nil,
            replacedCount: 1,
            operation: "replaceCurrent"
        )
    }

    @objc func handleReplaceAll(_ notification: Notification) {
        guard let tv = textView, tv.isEditable,
              let info = notification.userInfo,
              requestTargetsCurrentDocument(info),
              let query = info["query"] as? String, !query.isEmpty,
              let replacement = info["replacement"] as? String else { return }

        let options = MarkdownFindOptions(userInfo: info)
        let requestID = info["requestID"] as? UUID
        let requestedIndex = info["currentIndex"] as? Int ?? 0
        guard requestVersionMatches(info, in: tv), !tv.hasMarkedText() else {
            let request = ActiveMarkdownFindRequest(
                query: query,
                options: options,
                currentIndex: requestedIndex,
                requestID: requestID,
                preferredLocation: nil
            )
            activeFindRequest = request
            renderAndReportFindRequest(request, in: tv)
            return
        }
        let text = tv.string as NSString
        let matches = findMatches(of: query, in: text, options: options)
        guard !matches.isEmpty else {
            activeFindRequest = ActiveMarkdownFindRequest(
                query: query,
                options: options,
                currentIndex: 0,
                requestID: requestID,
                preferredLocation: nil
            )
            restoreFindHighlightStyling(in: tv)
            postFindResults(
                count: 0,
                currentIndex: 0,
                requestID: requestID,
                replacedCount: 0,
                operation: "replaceAll"
            )
            return
        }

        let preservesCase = info["preservesCase"] as? Bool ?? false
        let edits = matches.map { match in
            (
                range: match,
                replacement: MarkdownFindMatcher.replacement(
                    replacement,
                    preservingCaseOf: text.substring(with: match),
                    enabled: preservesCase
                )
            )
        }
        let reversedEdits = Array(edits.reversed())
        let orderedRanges = reversedEdits.map { NSValue(range: $0.range) }
        let replacements = reversedEdits.map(\.replacement)

        restoreFindHighlightStyling(in: tv)
        tv.breakUndoCoalescing()
        isProgrammaticEdit = true
        defer { isProgrammaticEdit = false }
        guard tv.shouldChangeText(inRanges: orderedRanges, replacementStrings: replacements) else { return }

        let undoManager = tv.undoManager
        undoManager?.beginUndoGrouping()
        tv.textStorage?.beginEditing()
        for edit in reversedEdits {
            tv.textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        tv.textStorage?.endEditing()
        tv.didChangeText()
        undoManager?.setActionName("全部替换")
        undoManager?.endUndoGrouping()
        tv.breakUndoCoalescing()

        let remaining = findMatches(of: query, in: tv.string as NSString, options: options)
        activeFindRequest = ActiveMarkdownFindRequest(
            query: query,
            options: options,
            currentIndex: 0,
            requestID: requestID,
            preferredLocation: remaining.first?.location
        )
        renderFindMatches(remaining, currentIndex: 0)
        postFindResults(
            count: remaining.count,
            currentIndex: 0,
            requestID: requestID,
            currentLocation: remaining.first?.location,
            replacedCount: matches.count,
            operation: "replaceAll"
        )
    }

    private func renderAndReportFindRequest(
        _ request: ActiveMarkdownFindRequest,
        in textView: NSTextView
    ) {
        let ranges = findMatches(
            of: request.query,
            in: textView.string as NSString,
            options: request.options
        )
        let index: Int
        if ranges.isEmpty {
            index = 0
        } else if let preferredLocation = request.preferredLocation {
            index = ranges.firstIndex { $0.location >= preferredLocation } ?? 0
        } else {
            index = min(max(request.currentIndex, 0), ranges.count - 1)
        }
        activeFindRequest?.currentIndex = index
        activeFindRequest?.preferredLocation = ranges.indices.contains(index)
            ? ranges[index].location
            : nil
        renderFindMatches(ranges, currentIndex: index)
        postFindResults(
            count: ranges.count,
            currentIndex: index,
            requestID: request.requestID,
            currentLocation: ranges.indices.contains(index) ? ranges[index].location : nil
        )
    }

    private func postFindResults(
        count: Int,
        currentIndex: Int,
        requestID: UUID?,
        currentLocation: Int? = nil,
        replacedCount: Int? = nil,
        operation: String? = nil
    ) {
        guard let resultsName = configuration.services.bus.findResults else { return }
        var userInfo: [String: Any] = [
            "count": count,
            "currentIndex": currentIndex,
        ]
        if let documentId {
            userInfo["documentID"] = documentId
        }
        if let requestID {
            userInfo["requestID"] = requestID
        }
        if let currentLocation {
            userInfo["currentLocation"] = currentLocation
        }
        if let tv = textView {
            userInfo["documentVersion"] = parsedDocument(for: tv.string).version
        }
        if let replacedCount {
            userInfo["replacedCount"] = replacedCount
        }
        if let operation {
            userInfo["operation"] = operation
        }
        NotificationCenter.default.post(name: resultsName, object: nil, userInfo: userInfo)
    }

    /// Highlights all matches and scrolls the focused result into view.
    private func renderFindMatches(_ allRanges: [NSRange], currentIndex: Int) {
        guard let tv = textView else { return }
        restoreFindHighlightStyling(in: tv)

        let storage = tv.textStorage
        let documentLength = (tv.string as NSString).length
        let theme = configuration.theme
        let matchAlpha = configuration.markers.findMatchHighlightAlpha
        let highlightColor = theme.findMatchHighlight.withAlphaComponent(matchAlpha)
        let currentHighlightColor = theme.findCurrentMatchHighlight
        let validRanges = allRanges.filter {
            $0.location != NSNotFound && $0.length > 0 && NSMaxRange($0) <= documentLength
        }
        let currentLineRange = validRanges.indices.contains(currentIndex)
            ? findVisualLineRange(containing: validRanges[currentIndex], in: tv)
            : nil
        var affectedRanges = validRanges
        if let currentLineRange,
           theme.findCurrentMatchLineHighlight.alphaComponent > 0 {
            affectedRanges.insert(currentLineRange, at: 0)
        }

        // 必须在写入任何查找背景前统一记录原属性，避免重叠的当前行和匹配项
        // 把临时颜色误记为需要恢复的正文样式。
        for range in affectedRanges {
            storage?.enumerateAttribute(.backgroundColor, in: range) { value, effectiveRange, _ in
                findBackgroundRuns.append(
                    MarkdownFindBackgroundRun(range: effectiveRange, value: value)
                )
            }
        }
        if let currentLineRange,
           theme.findCurrentMatchLineHighlight.alphaComponent > 0 {
            storage?.addAttribute(
                .backgroundColor,
                value: theme.findCurrentMatchLineHighlight,
                range: currentLineRange
            )
        }
        for (index, range) in validRanges.enumerated() {
            let color = index == currentIndex ? currentHighlightColor : highlightColor
            storage?.addAttribute(.backgroundColor, value: color, range: range)
        }
        findHighlightedRanges = affectedRanges

        if let textLayoutManager = tv.textLayoutManager {
            // 丢弃缓存的文本行绘制属性；仅重绘 NSView 不会重建 TextKit 2 渲染表面。
            textLayoutManager.invalidateLayout(for: textLayoutManager.documentRange)
            textLayoutManager.ensureLayout(for: textLayoutManager.documentRange)
            textLayoutManager.textViewportLayoutController.layoutViewport()
        }
        // TextKit 2 在仅修改渲染属性时不一定让视图失效。导航会原地更新背景色，
        // 因此显式重绘可见区域，让当前匹配项高亮随索引移动。
        tv.setNeedsDisplay(tv.visibleRect)

        guard validRanges.indices.contains(currentIndex) else { return }
        scrollFindMatchToVisible(validRanges[currentIndex], in: tv)
    }

    /// 采用排版后的屏幕行；同一段落自动折行后，背景也应随匹配项移动。
    func findVisualLineRange(containing match: NSRange, in textView: NSTextView) -> NSRange {
        let source = textView.string as NSString
        guard let manager = textView.textLayoutManager,
              let content = manager.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: match.location),
              let end = content.location(start, offsetBy: match.length),
              let target = NSTextRange(location: start, end: end) else {
            return source.lineRange(for: match)
        }
        manager.ensureLayout(for: target)
        guard let fragment = manager.textLayoutFragment(for: start) else {
            return source.lineRange(for: match)
        }
        let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        for line in fragment.textLineFragments {
            let range = NSRange(location: offset + line.characterRange.location, length: line.characterRange.length)
            if NSLocationInRange(match.location, range) {
                return NSIntersectionRange(range, NSRange(location: 0, length: source.length))
            }
        }
        return source.lineRange(for: match)
    }

    /// Restores the exact background runs hidden by prior result highlights.
    /// It is called before text mutation so all stored UTF-16 ranges are valid.
    func restoreFindHighlightStyling(in textView: NSTextView) {
        guard !findHighlightedRanges.isEmpty else { return }
        let documentLength = (textView.string as NSString).length
        for range in findHighlightedRanges where NSMaxRange(range) <= documentLength {
            textView.textStorage?.removeAttribute(.backgroundColor, range: range)
        }
        for run in findBackgroundRuns where NSMaxRange(run.range) <= documentLength {
            if let value = run.value {
                textView.textStorage?.addAttribute(.backgroundColor, value: value, range: run.range)
            }
        }
        findHighlightedRanges.removeAll(keepingCapacity: true)
        findBackgroundRuns.removeAll(keepingCapacity: true)
        if let manager = textView.textLayoutManager {
            manager.invalidateLayout(for: manager.documentRange)
        }
        textView.setNeedsDisplay(textView.visibleRect)
    }

    private func scrollFindMatchToVisible(_ range: NSRange, in textView: NSTextView) {
        guard let textLayoutManager = textView.textLayoutManager,
              let scrollView = textView.enclosingScrollView,
              let matchStart = textLayoutManager.textContentManager?.location(
                textLayoutManager.documentRange.location,
                offsetBy: range.location
              ) else {
            textView.scrollRangeToVisible(range)
            return
        }

        textLayoutManager.enumerateTextLayoutFragments(from: matchStart, options: [.ensuresLayout]) { fragment in
            let contentView = scrollView.contentView
            let topInset = scrollView.contentInsets.top
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: textView.frame.origin.y)
            let visibleTop = contentView.bounds.origin.y + topInset
            let visibleBottom = contentView.bounds.origin.y + contentView.bounds.height
            if frame.minY < visibleTop || frame.maxY > visibleBottom {
                let targetY = frame.minY - topInset - contentView.bounds.height * 0.2
                (scrollView as? ClampedScrollView)?.cancelPendingScrollRestore()
                contentView.scroll(to: NSPoint(x: contentView.bounds.origin.x, y: targetY))
                scrollView.reflectScrolledClipView(contentView)
                (scrollView as? ClampedScrollView)?.clampToInsets()
            }
            return false
        }
    }

    @objc func handleFindClearHighlights(_ notification: Notification) {
        guard let tv = textView else { return }
        if let info = notification.userInfo, !requestTargetsCurrentDocument(info) { return }
        activeFindRequest = nil

        let scrollView = tv.enclosingScrollView
        let preY = scrollView?.contentView.bounds.origin.y ?? 0
        let topInset = scrollView?.contentInsets.top ?? 0
        let visualTop = preY + topInset
        var anchorOffsetFromTop: CGFloat = 0
        var anchorTextRange: NSTextRange?
        let textViewTop = tv.frame.origin.y
        if let textLayoutManager = tv.textLayoutManager {
            textLayoutManager.enumerateTextLayoutFragments(
                from: textLayoutManager.documentRange.location,
                options: [.ensuresLayout]
            ) { fragment in
                let frame = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: textViewTop)
                if frame.maxY < visualTop { return true }
                anchorTextRange = fragment.rangeInElement
                anchorOffsetFromTop = visualTop - frame.minY
                return false
            }
        }

        restoreFindHighlightStyling(in: tv)
        if let textLayoutManager = tv.textLayoutManager {
            textLayoutManager.ensureLayout(for: textLayoutManager.documentRange)
        }

        if let textLayoutManager = tv.textLayoutManager, let anchor = anchorTextRange {
            textLayoutManager.enumerateTextLayoutFragments(from: anchor.location, options: [.ensuresLayout]) { fragment in
                let newDocumentY = fragment.layoutFragmentFrame.minY + textViewTop + anchorOffsetFromTop
                let targetScrollY = newDocumentY - topInset
                if let contentView = scrollView?.contentView,
                   abs(contentView.bounds.origin.y - targetScrollY) > 0.5 {
                    contentView.scroll(to: NSPoint(x: contentView.bounds.origin.x, y: targetScrollY))
                    scrollView?.reflectScrolledClipView(contentView)
                }
                return false
            }
        }
    }

    private func requestTargetsCurrentDocument(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let requestedDocumentID = userInfo["documentID"] as? String else { return true }
        return requestedDocumentID == documentId
    }

    private func requestVersionMatches(
        _ userInfo: [AnyHashable: Any],
        in textView: NSTextView
    ) -> Bool {
        guard let expectedVersion = userInfo["documentVersion"] as? UInt64 else { return true }
        return parsedDocument(for: textView.string).version == expectedVersion
    }
}
