//
//  ContextMenu.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 20.06.25.
//
//  Right-click menu with toggleable Markdown formatting actions.
//
//  Two rules here, both learned from silent data loss (25.07.26):
//
//  1. Never publish the binding. `didChangeText()` already enqueues the STORAGE
//     form; a handler enqueueing `self.text = tv.string` lands second on the
//     same queue and wins — and `tv.string` is the DISPLAY form, where every
//     `|UUID` has been moved out of the text into metadata.
//  2. Never rewrite retained text. Rebuilding a span from `tv.string` and
//     writing it back destroys `.wikiLinkID` on anything inside it, which is the
//     only copy of a link's UUID once its metadata range shifts. Use
//     `replacePreservingAttributes` or edit only the characters that change.
//

import Cocoa
import SwiftUI

private final class BlockImageMenuContext: NSObject {
    let sourceRange: NSRange
    let source: String
    let destination: String
    let editLocation: Int
    let isRemote: Bool
    let canRetry: Bool
    let canLoad: Bool

    init(
        sourceRange: NSRange,
        source: String,
        destination: String,
        editLocation: Int,
        isRemote: Bool,
        canRetry: Bool,
        canLoad: Bool
    ) {
        self.sourceRange = sourceRange
        self.source = source
        self.destination = destination
        self.editLocation = editLocation
        self.isRemote = isRemote
        self.canRetry = canRetry
        self.canLoad = canLoad
    }
}

extension NativeTextViewWrapper.Coordinator {
    // The engine augments rendered image blocks with their semantic actions, then hands
    // the resulting NSMenu + current selection to the embedder's onBuildContextMenu hook.
    // The didMarkdown* actions below stay so embedders can drive them via the bus.
    public func textView(_ textView: NSTextView,
                         menu: NSMenu,
                         for event: NSEvent,
                         at charIndex: Int) -> NSMenu? {
        // Drop the system rich-text "Font" submenu (Bold/Italic/Show Colors…). Those apply
        // NSFont traits/colors that do nothing in a markdown editor (the engine owns styling),
        // so showing them would mislead. Identified by its font-panel action (locale-independent),
        // with a title fallback.
        if let fontIndex = menu.items.firstIndex(where: { item in
            if item.title == "Font" { return true }
            return item.submenu?.items.contains {
                $0.action == #selector(NSFontManager.orderFrontFontPanel(_:))
            } ?? false
        }) {
            menu.removeItem(at: fontIndex)
        }
        if let nativeTextView = textView as? NativeTextView,
           let imageRange = nativeTextView.blockImageSourceRange(
               atInsertionIndex: charIndex
           ),
           let imageContext = blockImageMenuContext(
               sourceRange: imageRange,
               in: textView.string
           ) {
            nativeTextView.selectedBlockImageRange = imageRange
            nativeTextView.setSelectedRange(imageRange)
            insertBlockImageMenuItems(into: menu, context: imageContext)
        }
        guard let build = onBuildContextMenu else { return menu }
        return build(menu, textView.selectedRange())
    }

    private func blockImageMenuContext(
        sourceRange: NSRange,
        in text: String
    ) -> BlockImageMenuContext? {
        let nsText = text as NSString
        guard sourceRange.location != NSNotFound,
              NSMaxRange(sourceRange) <= nsText.length else { return nil }
        let parsed = parsedDocument(for: text)
        guard let token = parsed.tokens.first(where: {
            $0.range == sourceRange
                && ($0.kind == .imageLink || $0.kind == .imageEmbed)
        }) else { return nil }

        let destination: String
        if token.kind == .imageLink,
           token.markerRanges.count >= 4 {
            let start = NSMaxRange(token.markerRanges[2])
            let end = token.markerRanges[3].location
            guard end >= start else { return nil }
            destination = nsText.substring(with: NSRange(
                location: start,
                length: end - start
            ))
        } else {
            destination = nsText.substring(with: token.contentRange)
        }
        let scheme = URL(string: destination)?.scheme?.lowercased()
        let isRemote = scheme == "https" || scheme == "http"
        var canRetry = false
        var canLoad = false
        if isRemote {
            switch configuration.services.images.state(
                for: EmbeddedImageRequest(name: destination)
            ) {
            case .failed:
                canRetry = true
            case .blocked(.automaticLoadingDisabled), .blocked(.insecureTransport):
                canLoad = true
            case .idle, .loading, .ready, .blocked:
                break
            }
        }
        return BlockImageMenuContext(
            sourceRange: sourceRange,
            source: nsText.substring(with: sourceRange),
            destination: destination,
            editLocation: token.contentRange.location,
            isRemote: isRemote,
            canRetry: canRetry,
            canLoad: canLoad
        )
    }

    private func insertBlockImageMenuItems(
        into menu: NSMenu,
        context: BlockImageMenuContext
    ) {
        var items: [NSMenuItem] = []
        if context.canLoad, onLoadImage != nil {
            items.append(blockImageMenuItem(
                title: "加载此图片",
                action: #selector(loadBlockImage(_:)),
                context: context
            ))
        }
        if context.canRetry, onRetryImage != nil {
            items.append(blockImageMenuItem(
                title: "重试加载",
                action: #selector(retryBlockImage(_:)),
                context: context
            ))
        }
        if onOpenImage != nil {
            items.append(blockImageMenuItem(
                title: context.isRemote ? "打开来源" : "查看原图",
                action: #selector(openBlockImage(_:)),
                context: context
            ))
        }
        if context.isRemote {
            items.append(blockImageMenuItem(
                title: "复制地址",
                action: #selector(copyBlockImageAddress(_:)),
                context: context
            ))
        }
        if textView?.isEditable == true {
            items.append(blockImageMenuItem(
                title: "编辑 Markdown",
                action: #selector(editBlockImageMarkdown(_:)),
                context: context
            ))
        }
        items.append(blockImageMenuItem(
            title: "复制 Markdown",
            action: #selector(copyBlockImageMarkdown(_:)),
            context: context
        ))
        if textView?.isEditable == true {
            items.append(blockImageMenuItem(
                title: "删除图片",
                action: #selector(deleteBlockImage(_:)),
                context: context
            ))
        }

        let separator = menu.items.isEmpty ? [] : [NSMenuItem.separator()]
        for item in (items + separator).reversed() {
            menu.insertItem(item, at: 0)
        }
    }

    private func blockImageMenuItem(
        title: String,
        action: Selector,
        context: BlockImageMenuContext
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = context
        return item
    }

    @objc private func openBlockImage(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? BlockImageMenuContext else { return }
        onOpenImage?(context.destination)
    }

    @objc private func retryBlockImage(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? BlockImageMenuContext else { return }
        onRetryImage?(context.destination)
    }

    @objc private func loadBlockImage(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? BlockImageMenuContext else { return }
        onLoadImage?(context.destination)
    }

    @objc private func copyBlockImageAddress(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? BlockImageMenuContext else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(context.destination, forType: .string)
    }

    @objc private func editBlockImageMarkdown(_ sender: NSMenuItem) {
        guard let textView = textView as? NativeTextView,
              let context = sender.representedObject as? BlockImageMenuContext else { return }
        textView.selectedBlockImageRange = nil
        textView.suppressImageContentAutoSelectionOnce = true
        textView.setSelectedRange(NSRange(location: context.editLocation, length: 0))
    }

    @objc private func copyBlockImageMarkdown(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? BlockImageMenuContext else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(context.source, forType: .string)
    }

    @objc private func deleteBlockImage(_ sender: NSMenuItem) {
        guard let textView = textView as? NativeTextView,
              let context = sender.representedObject as? BlockImageMenuContext,
              NSMaxRange(context.sourceRange) <= (textView.string as NSString).length,
              (textView.string as NSString).substring(with: context.sourceRange) == context.source else {
            return
        }
        textView.selectedBlockImageRange = context.sourceRange
        textView.setSelectedRange(context.sourceRange)
        _ = textView.deleteSelectedBlockImageIfNeeded()
    }

    /// Returns the smallest bold or boldItalic token that fully contains the selection, or nil when the selection isn't enclosed by emphasis with a bold trait.
    func enclosingBoldToken(for selection: NSRange, in text: String) -> MarkdownToken? {
        let tokens = parsedDocument(for: text).tokens
        return smallestEnclosingToken(in: tokens, selection: selection) { token in
            token.kind == .bold || token.kind == .boldItalic
        }
    }

    /// Returns the smallest italic or boldItalic token that fully contains the selection, or nil when the selection isn't enclosed by emphasis with an italic trait.
    func enclosingItalicToken(for selection: NSRange, in text: String) -> MarkdownToken? {
        let tokens = parsedDocument(for: text).tokens
        return smallestEnclosingToken(in: tokens, selection: selection) { token in
            token.kind == .italic || token.kind == .boldItalic
        }
    }

    func isSelectionBold(in nsText: NSString, range: NSRange) -> Bool {
        return enclosingBoldToken(for: range, in: nsText as String) != nil
    }

    func isSelectionItalic(in nsText: NSString, range: NSRange) -> Bool {
        return enclosingItalicToken(for: range, in: nsText as String) != nil
    }

    /// Returns the smallest highlight token that fully contains the selection, or nil.
    /// Highlight is extension-supplied; without a registered `HighlightExtension`
    /// no such token exists and the toggle only wraps/unwraps literal `==`.
    func enclosingHighlightToken(for selection: NSRange, in text: String) -> MarkdownToken? {
        enclosingToken(of: .extensionSpan(HighlightExtension.identifier), for: selection, in: text)
    }

    func isSelectionHighlight(in nsText: NSString, range: NSRange) -> Bool {
        return enclosingHighlightToken(for: range, in: nsText as String) != nil
    }

    /// Strikethrough is extension-supplied; without a registered
    /// `StrikethroughExtension` no such token exists and the toggle only
    /// wraps/unwraps literal `~~`.
    func isSelectionStrikethrough(in nsText: NSString, range: NSRange) -> Bool {
        return enclosingToken(of: .extensionSpan(StrikethroughExtension.identifier), for: range, in: nsText as String) != nil
    }

    func isSelectionInlineCode(in nsText: NSString, range: NSRange) -> Bool {
        return enclosingToken(of: .inlineCode, for: range, in: nsText as String) != nil
    }

    /// Returns the smallest token of `kind` that fully contains the selection, or nil.
    private func enclosingToken(of kind: MarkdownTokenKind, for selection: NSRange, in text: String) -> MarkdownToken? {
        let tokens = parsedDocument(for: text).tokens
        return smallestEnclosingToken(in: tokens, selection: selection) {
            $0.kind == kind
        }
    }

    /// Inline AST tokens are emitted parent-first. Formatting commands must act
    /// on the innermost matching node at the selection, not an enclosing parent.
    private func smallestEnclosingToken(
        in tokens: [MarkdownToken],
        selection: NSRange,
        matching predicate: (MarkdownToken) -> Bool
    ) -> MarkdownToken? {
        tokens.filter {
            predicate($0) && self.tokenEncloses($0, selection: selection)
        }.min { lhs, rhs in
            if lhs.range.length != rhs.range.length {
                return lhs.range.length < rhs.range.length
            }
            return lhs.range.location > rhs.range.location
        }
    }

    /// Expands the given text location outward to the nearest alphanumeric
    /// + underscore word boundaries. Returns nil when no word characters
    /// are adjacent to the location.
    private func wordRange(at location: Int, in nsText: NSString) -> NSRange? {
        guard location >= 0, location <= nsText.length else { return nil }
        let charSet = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        var start = location
        while start > 0 {
            let ch = nsText.character(at: start - 1)
            guard let scalar = Unicode.Scalar(ch), charSet.contains(scalar) else { break }
            start -= 1
        }
        var end = location
        while end < nsText.length {
            let ch = nsText.character(at: end)
            guard let scalar = Unicode.Scalar(ch), charSet.contains(scalar) else { break }
            end += 1
        }
        let length = end - start
        return length > 0 ? NSRange(location: start, length: length) : nil
    }

    private func tokenEncloses(_ token: MarkdownToken, selection: NSRange) -> Bool {
        return selection.location >= token.range.location
            && NSMaxRange(selection) <= NSMaxRange(token.range)
    }

    /// Replace `range` with `newText`, carrying the attributes of `retained`
    /// onto its new home at `newOffset` within `newText`.
    ///
    /// `retained` is a subrange of the CURRENT storage whose characters survive
    /// verbatim. See the file header for why a plain replacement is unsafe.
    /// Returns false when the text view refused the edit, so callers can skip
    /// their selection update.
    @discardableResult
    private func replacePreservingAttributes(
        in range: NSRange,
        with newText: String,
        retaining retained: NSRange,
        at newOffset: Int
    ) -> Bool {
        guard let tv = textView, let storage = tv.textStorage else { return false }
        guard tv.shouldChangeText(in: range, replacementString: newText) else { return false }

        let replacement = NSMutableAttributedString(string: newText, attributes: tv.typingAttributes)
        let carried = storage.attributedSubstring(from: retained)
        let target = NSRange(location: newOffset, length: carried.length)
        // Defensive: a caller that miscomputes the offset would corrupt the
        // document rather than merely lose styling, so fall back to the plain
        // replacement instead of trapping on a bad range.
        if NSMaxRange(target) <= replacement.length {
            replacement.replaceCharacters(in: target, with: carried)
        }
        storage.replaceCharacters(in: range, with: replacement)
        tv.didChangeText()
        return true
    }

    private func unwrapToken(_ token: MarkdownToken, leftReplacement: String, rightReplacement: String) {
        guard let tv = textView else { return }
        let nsText = tv.string as NSString
        let content = nsText.substring(with: token.contentRange)
        let newText = leftReplacement + content + rightReplacement
        guard replacePreservingAttributes(
            in: token.range,
            with: newText,
            retaining: token.contentRange,
            at: (leftReplacement as NSString).length
        ) else { return }
        let newSelectionLocation = token.range.location + leftReplacement.count
        tv.setSelectedRange(NSRange(location: newSelectionLocation, length: content.count))
    }

    /// Preserve the source marker family when reducing bold-italic to one
    /// remaining trait (`___text___` → `_text_` or `__text__`).
    private func emphasisMarker(for token: MarkdownToken, count: Int, in text: String) -> String {
        guard count > 0,
              let markerRange = token.markerRanges.first,
              markerRange.location != NSNotFound,
              NSMaxRange(markerRange) <= (text as NSString).length else {
            return String(repeating: "*", count: max(0, count))
        }
        let rawMarker = (text as NSString).substring(with: markerRange)
        let markerCharacter = rawMarker.first == "_" ? "_" : "*"
        return String(repeating: markerCharacter, count: count)
    }

    func isSelectionHeading(level: Int, in nsText: NSString, range: NSRange) -> Bool {
        let lineRange = nsText.lineRange(for: range)
        let line = nsText.substring(with: lineRange)
        let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedLine.hasPrefix(String(repeating: "#", count: level) + " ")
    }

    func isSelectionList(in nsText: NSString, range: NSRange) -> Bool {
        let lineRange = nsText.lineRange(for: range)
        let line = nsText.substring(with: lineRange)
        return line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ")
            || line.hasPrefix("\t• ") || line.hasPrefix("1. ")
    }

    func isSelectionBlockquote(in nsText: NSString, range: NSRange) -> Bool {
        let lineRange = nsText.lineRange(for: range)
        let line = nsText.substring(with: lineRange)
        return line.hasPrefix("> ")
    }

    private func applyHeading(level: Int) {
        guard let tv = textView else { return }
        let nsText = tv.string as NSString
        let range = tv.selectedRange()
        let lineRange = nsText.lineRange(for: range)
        let originalLine = nsText.substring(with: lineRange)
        let rawLine = originalLine.trimmingCharacters(in: .whitespacesAndNewlines)
        var content = rawLine
        while content.hasPrefix("#") { content.removeFirst() }
        content = content.trimmingCharacters(in: .whitespaces)
        let prefix = String(repeating: "#", count: level) + " "
        // lineRange(for:) includes the trailing line terminator; preserve it so
        // applying a heading to a non-final line doesn't swallow the newline and
        // merge the line with the next one (mirrors applyList's suffix handling).
        let suffix = originalLine.hasSuffix("\n") ? "\n" : ""
        let newLine = prefix + content + suffix
        // `content` is a verbatim slice of the line — locate it so its styling,
        // and any wiki link inside it, survives the rewrite.
        let contentRange = (originalLine as NSString).range(of: content)
        let retained = contentRange.location == NSNotFound
            ? NSRange(location: lineRange.location, length: 0)
            : NSRange(location: lineRange.location + contentRange.location, length: contentRange.length)
        guard replacePreservingAttributes(
            in: lineRange,
            with: newLine,
            retaining: retained,
            at: (prefix as NSString).length
        ) else { return }
        let newSel = NSRange(location: lineRange.location + prefix.count, length: content.count)
        tv.setSelectedRange(newSel)
    }

    @objc func didMarkdownHeading(_ sender: NSMenuItem) {
        applyHeading(level: sender.tag)
    }

    private func applyList(prefix: String) {
        guard let tv = textView else { return }
        let nsText = tv.string as NSString
        let selRange = tv.selectedRange()
        let startLine = nsText.lineRange(for: selRange)
        let originalLine = nsText.substring(with: startLine)
        let lineText = originalLine.trimmingCharacters(in: .newlines)
        var content = lineText
        if content.hasPrefix(prefix) {
            content = String(content.dropFirst(prefix.count))
        }
        let newLine = prefix + content
        let suffix = originalLine.hasSuffix("\n") ? "\n" : ""
        let replacement = newLine + suffix
        // See applyHeading: `content` survives verbatim, so its attributes must
        // travel with it or a wiki link on this line loses its UUID.
        let contentRange = (originalLine as NSString).range(of: content)
        let retained = contentRange.location == NSNotFound
            ? NSRange(location: startLine.location, length: 0)
            : NSRange(location: startLine.location + contentRange.location, length: contentRange.length)
        guard replacePreservingAttributes(
            in: startLine,
            with: replacement,
            retaining: retained,
            at: (prefix as NSString).length
        ) else { return }
        let newSel = NSRange(location: startLine.location + prefix.count, length: content.count)
        tv.setSelectedRange(newSel)
    }

    @objc func didMarkdownUnorderedList(_ sender: Any?) {
        applyList(prefix: "- ")
    }

    @objc func didMarkdownOrderedList(_ sender: Any?) {
        applyList(prefix: "1. ")
    }

    @objc func didMarkdownBold(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()

        if let token = enclosingBoldToken(for: range, in: tv.string) {
            // Toggle off: bold → plain, boldItalic → italic.
            let remainingMarker = token.kind == .boldItalic
                ? emphasisMarker(for: token, count: 1, in: tv.string)
                : ""
            let (left, right) = (remainingMarker, remainingMarker)
            unwrapToken(token, leftReplacement: left, rightReplacement: right)
            return
        }

        if range.length == 0, let wr = wordRange(at: range.location, in: tv.string as NSString), wr.length > 0 {
            let cursorOffset = range.location - wr.location
            wrapWordRange(wr, with: "**", cursorOffset: cursorOffset)
            return
        }

        if range.length == 0 {
            insertEmptyMarkers("**")
            return
        }

        wrapSelection(with: "**")
    }

    @objc func didMarkdownItalic(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()

        if let token = enclosingItalicToken(for: range, in: tv.string) {
            // Toggle off: italic → plain, boldItalic → bold.
            let remainingMarker = token.kind == .boldItalic
                ? emphasisMarker(for: token, count: 2, in: tv.string)
                : ""
            let (left, right) = (remainingMarker, remainingMarker)
            unwrapToken(token, leftReplacement: left, rightReplacement: right)
            return
        }

        if range.length == 0, let wr = wordRange(at: range.location, in: tv.string as NSString), wr.length > 0 {
            let cursorOffset = range.location - wr.location
            wrapWordRange(wr, with: "*", cursorOffset: cursorOffset)
            return
        }

        if range.length == 0 {
            insertEmptyMarkers("*")
            return
        }

        wrapSelection(with: "*")
    }

    @objc func didMarkdownHighlight(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()

        if let token = enclosingHighlightToken(for: range, in: tv.string) {
            unwrapToken(token, leftReplacement: "", rightReplacement: "")
            return
        }

        if range.length == 0 {
            insertEmptyMarkers("==")
            return
        }

        wrapSelection(with: "==")
    }

    @objc func didMarkdownStrikethrough(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()

        if let token = enclosingToken(of: .extensionSpan(StrikethroughExtension.identifier), for: range, in: tv.string) {
            unwrapToken(token, leftReplacement: "", rightReplacement: "")
            return
        }

        if range.length == 0, let wr = wordRange(at: range.location, in: tv.string as NSString), wr.length > 0 {
            let cursorOffset = range.location - wr.location
            wrapWordRange(wr, with: "~~", cursorOffset: cursorOffset)
            return
        }

        if range.length == 0 {
            insertEmptyMarkers("~~")
            return
        }

        wrapSelection(with: "~~")
    }

    @objc func didMarkdownInlineCode(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()

        if let token = enclosingToken(of: .inlineCode, for: range, in: tv.string) {
            unwrapToken(token, leftReplacement: "", rightReplacement: "")
            return
        }

        if range.length == 0, let wr = wordRange(at: range.location, in: tv.string as NSString), wr.length > 0 {
            let cursorOffset = range.location - wr.location
            wrapWordRange(wr, with: "`", cursorOffset: cursorOffset)
            return
        }

        if range.length == 0 {
            insertEmptyMarkers("`")
            return
        }

        wrapSelectionAsInlineCode()
    }

    /// Toggles the `> ` prefix by editing only the prefix, leaving every
    /// attribute on the rest of the line untouched. It used to replace the whole
    /// line to add two characters, which is how it stripped wiki-link UUIDs.
    @objc func didMarkdownBlockquote(_ sender: Any?) {
        guard let tv = textView else { return }
        let nsText = tv.string as NSString
        let range = tv.selectedRange()
        let lineRange = nsText.lineRange(for: range)
        let parsed = parsedDocument(for: tv.string)

        if let quoteLine = semanticBlockquoteLine(
            at: range.location,
            in: nsText,
            parsed: parsed
        ) {
            if tv.shouldChangeText(in: quoteLine.prefixRange, replacementString: "") {
                tv.replaceCharacters(in: quoteLine.prefixRange, with: "")
                tv.didChangeText()
                let newLoc = max(
                    lineRange.location,
                    range.location - quoteLine.prefixRange.length
                )
                tv.setSelectedRange(NSRange(location: newLoc, length: 0))
            }
        } else {
            let insertRange = NSRange(location: lineRange.location, length: 0)
            if tv.shouldChangeText(in: insertRange, replacementString: "> ") {
                tv.replaceCharacters(in: insertRange, with: "> ")
                tv.didChangeText()
                tv.setSelectedRange(NSRange(location: range.location + 2, length: range.length))
            }
        }
    }

    @objc func didMarkdownLink(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        let url = (sender as? NSNotification)?.userInfo?["url"] as? String ?? ""

        if let token = enclosingToken(of: .link, for: range, in: tv.string) {
            let label = (tv.string as NSString).substring(with: token.contentRange)
            let replacement = "[\(label)](\(url))"
            if tv.shouldChangeText(in: token.range, replacementString: replacement) {
                tv.replaceCharacters(in: token.range, with: replacement)
                tv.didChangeText()
                tv.setSelectedRange(NSRange(
                    location: token.range.location + 1,
                    length: (label as NSString).length
                ))
            }
            return
        }

        if range.length > 0 {
            let nsText = tv.string as NSString
            let selected = nsText.substring(with: range)
            let newText = "[\(selected)](\(url))"
            // The selected text becomes the link label and survives verbatim.
            guard replacePreservingAttributes(
                in: range,
                with: newText,
                retaining: range,
                at: 1 // past the opening "["
            ) else { return }
            tv.setSelectedRange(NSRange(location: range.location + newText.count, length: 0))
        } else {
            let insertion = "[](\(url))"
            if tv.shouldChangeText(in: range, replacementString: insertion) {
                tv.replaceCharacters(in: range, with: insertion)
                tv.didChangeText()
                tv.setSelectedRange(NSRange(location: range.location + 1, length: 0))
            }
        }
    }

    @objc func didMarkdownCodeBlock(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        let nsText = tv.string as NSString
        let lineRange = nsText.lineRange(for: range)
        let prefix = range.location > lineRange.location ? "\n" : ""
        let insertion = "\(prefix)```\n\n```\n"
        if tv.shouldChangeText(in: range, replacementString: insertion) {
            tv.replaceCharacters(in: range, with: insertion)
            tv.didChangeText()
            let cursorLoc = range.location + prefix.count + 4
            tv.setSelectedRange(NSRange(location: cursorLoc, length: 0))
        }
    }

    @objc func didMarkdownHorizontalRule(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        let nsText = tv.string as NSString
        let lineRange = nsText.lineRange(for: range)
        let prefix = range.location > lineRange.location ? "\n" : ""
        let insertion = "\(prefix)---\n"
        if tv.shouldChangeText(in: range, replacementString: insertion) {
            tv.replaceCharacters(in: range, with: insertion)
            tv.didChangeText()
            let cursorLoc = range.location + insertion.count
            tv.setSelectedRange(NSRange(location: cursorLoc, length: 0))
        }
    }

    @objc func didMarkdownImage(_ sender: Any?) {
        guard let tv = textView else { return }
        let notification = sender as? NSNotification
        if let targetDocumentID = notification?.userInfo?["documentID"] as? String,
           targetDocumentID != documentId {
            return
        }
        let range = tv.selectedRange()
        let markdown: String
        if let requestedMarkdown = notification?.userInfo?["markdown"] as? String,
           !requestedMarkdown.isEmpty {
            markdown = requestedMarkdown
        } else {
            let url = notification?.userInfo?["url"] as? String ?? ""
            markdown = "![](\(url))"
        }

        let nsText = tv.string as NSString
        let previousIsNewline = range.location == 0
            || nsText.character(at: range.location - 1) == 0x0A
        let rangeEnd = NSMaxRange(range)
        let nextIsNewline = rangeEnd >= nsText.length
            || nsText.character(at: rangeEnd) == 0x0A
        let prefix = previousIsNewline ? "" : "\n"
        let suffix = nextIsNewline ? "" : "\n"
        let insertion = prefix + markdown + suffix
        if tv.shouldChangeText(in: range, replacementString: insertion) {
            tv.breakUndoCoalescing()
            tv.replaceCharacters(in: range, with: insertion)
            tv.didChangeText()
            let requestedCursorOffset = notification?
                .userInfo?["cursorOffset"] as? Int
            let markdownOffset = min(
                max(requestedCursorOffset ?? markdown.utf16.count, 0),
                markdown.utf16.count
            )
            tv.setSelectedRange(NSRange(
                location: range.location + prefix.utf16.count + markdownOffset,
                length: 0
            ))
            tv.undoManager?.setActionName("Insert Image")
            tv.breakUndoCoalescing()
        }
    }

    /// Wraps the range with markers while preserving the cursor's relative
    /// offset within the original text. For example `wo|rd` with `**`
    /// becomes `**wo|rd**`.
    private func wrapWordRange(_ range: NSRange, with marker: String, cursorOffset: Int) {
        guard let tv = textView else { return }
        let nsText = tv.string as NSString
        let original = nsText.substring(with: range)
        let newText = marker + original + marker
        guard replacePreservingAttributes(
            in: range,
            with: newText,
            retaining: range,
            at: (marker as NSString).length
        ) else { return }
        tv.setSelectedRange(NSRange(location: range.location + marker.count + cursorOffset, length: 0))
    }

    private func insertEmptyMarkers(_ marker: String) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        let insertion = marker + marker
        if tv.shouldChangeText(in: range, replacementString: insertion) {
            tv.replaceCharacters(in: range, with: insertion)
            tv.didChangeText()
            tv.setSelectedRange(NSRange(location: range.location + marker.count, length: 0))
        }
    }

    private func wrapSelection(with marker: String) {
        guard let tv = textView else { return }
        let nsText = tv.string as NSString
        let range = tv.selectedRange()
        let original = nsText.substring(with: range)
        let leadingWS = original.prefix { $0.isWhitespace }.count
        let trailingWS = original.reversed().prefix { $0.isWhitespace }.count
        let coreStart = original.index(original.startIndex, offsetBy: leadingWS)
        let coreEnd = original.index(original.endIndex, offsetBy: -trailingWS)
        let core = coreStart <= coreEnd ? String(original[coreStart..<coreEnd]) : ""
        let leading = String(original[..<coreStart])
        let trailing = String(original[coreEnd...])
        let newText = leading + marker + core + marker + trailing
        // Only the markers are new; `core` is the user's text and keeps its
        // attributes, including a wiki link's UUID if the selection spans one.
        let coreOldRange = NSRange(location: range.location + (leading as NSString).length,
                                   length: (core as NSString).length)
        guard replacePreservingAttributes(
            in: range,
            with: newText,
            retaining: coreOldRange,
            at: (leading as NSString).length + (marker as NSString).length
        ) else { return }
        let newRange = NSRange(location: range.location + leadingWS + marker.count, length: core.count)
        tv.setSelectedRange(newRange)
    }

    /// CommonMark allows a code span to use a longer backtick run when the
    /// content itself contains backticks. Pick the shortest safe delimiter so
    /// the selected source remains one AST token.
    private func wrapSelectionAsInlineCode() {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        let original = (tv.string as NSString).substring(with: range)
        let marker = inlineCodeMarker(for: original)
        let padding = original.hasPrefix("`") || original.hasSuffix("`") ? " " : ""
        let replacement = marker + padding + original + padding + marker

        if tv.shouldChangeText(in: range, replacementString: replacement) {
            tv.replaceCharacters(in: range, with: replacement)
            tv.didChangeText()
            let selectionLocation = range.location
                + (marker as NSString).length
                + (padding as NSString).length
            tv.setSelectedRange(NSRange(
                location: selectionLocation,
                length: (original as NSString).length
            ))
        }
    }

    private func inlineCodeMarker(for content: String) -> String {
        var longestRun = 0
        var currentRun = 0
        for character in content {
            if character == "`" {
                currentRun += 1
                longestRun = max(longestRun, currentRun)
            } else {
                currentRun = 0
            }
        }
        return String(repeating: "`", count: max(1, longestRun + 1))
    }
}

// Menu Item Validation (checkmark state) removed together with the built-in menu —
// engine ships no UI. Expose the isSelection* checks as a query API if embedders
// need menu state.
