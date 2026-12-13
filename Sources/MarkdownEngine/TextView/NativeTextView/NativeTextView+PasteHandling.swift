//
//  NativeTextView+PasteHandling.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 16.03.26.
//
//

import AppKit

extension NativeTextView {
    private static let pastableTextExtensions: Set<String> = [
        "md", "markdown", "mdown", "mkd", "txt", "text"
    ]

    override func paste(_ sender: Any?) {
        guard isEditable else {
            super.paste(sender)
            return
        }

        let pasteboard = NSPasteboard.general

        if handleImagePaste(from: pasteboard) {
            return
        }

        if handleRawMarkdownPaste(from: pasteboard) {
            return
        }

        // Rich paste: convert an HTML flavor (Claude, browsers, Word, Notion)
        // into Markdown so lists, headings, tables, and inline formatting
        // survive — the Obsidian-style incoming direction. Only run the
        // converter when the HTML actually carries block-level structure;
        // inline-only HTML (VS Code's per-line <div>s, a casually copied bold
        // word or link) would otherwise lose code indentation or gain stray
        // markdown, so we let it fall through to the clean plain-text flavor.
        if let html = pasteboard.string(forType: .html),
           Self.htmlHasBlockStructure(html),
           let markdown = HTMLToMarkdownConverter.markdown(fromHTML: html) {
            let sanitized = sanitizePastedText(markdown)
            if !sanitized.isEmpty {
                insertPreservingBlockquote(sanitized)
                return
            }
        }

        if let pasted = pasteboard.string(forType: .string) {
            let sanitized = sanitizePastedText(pasted)
            if !sanitized.isEmpty {
                insertPreservingBlockquote(sanitized)
                return
            }
        }

        if let fileText = textFromPastedFileURL(pasteboard: pasteboard) {
            let sanitized = sanitizePastedText(fileText)
            if !sanitized.isEmpty {
                insertPreservingBlockquote(sanitized)
                return
            }
        }

        pasteAsPlainText(sender)
    }

    /// Prefers the lossless raw Markdown flavor written by the engine or a
    /// host. Keeping this branch independently testable avoids touching the
    /// process-wide general pasteboard in unit tests.
    func handleRawMarkdownPaste(from pasteboard: NSPasteboard) -> Bool {
        guard let ownMarkdown = pasteboard.string(
            forType: MarkdownPasteboardWriter.markdownType
        ) else {
            return false
        }
        let sanitized = sanitizePastedText(ownMarkdown)
        guard !sanitized.isEmpty else { return false }
        insertRawMarkdownPreservingBlockquote(sanitized)
        return true
    }

    /// Returns `true` once the host has explicitly handled image content.
    /// An empty result intentionally consumes a cancelled or failed image
    /// paste without letting a file URL fall through as ordinary text.
    func handleImagePaste(from pasteboard: NSPasteboard) -> Bool {
        guard let imageEmbed = onPasteImage?(pasteboard) else {
            return false
        }
        if !imageEmbed.isEmpty {
            insertBlockEmbed(imageEmbed)
        }
        return true
    }

    /// Insert pasted content as its own coalescing-fenced undo step: the paste
    /// enters via `insertText` (the typing path), so without fences before and
    /// after, the next edit coalesces into it and one Cmd+Z reverts both.
    private func insertPasted(
        _ text: String,
        replacementRange: NSRange,
        actionName: String = "Paste"
    ) {
        breakUndoCoalescing()
        insertText(text, replacementRange: replacementRange)
        undoManager?.setActionName(actionName)
        breakUndoCoalescing()
    }

    /// Insert pasted text, extending the `>` prefix to every line when the
    /// caret sits on a blockquote line — so a multi-line paste stays quoted
    /// instead of only its first line landing after the existing marker.
    private func insertPreservingBlockquote(_ text: String) {
        insertPasted(
            preparedPastePreservingBlockquote(text),
            replacementRange: selectedRange()
        )
    }

    /// Raw Markdown carries wiki-link IDs in storage form. Convert it to the
    /// editor's display form before insertion and retain each ID as a TextKit
    /// attribute, otherwise `[[Name|ID]]` would remain visible and the next
    /// display-to-storage sync would treat it as ordinary text.
    private func insertRawMarkdownPreservingBlockquote(_ markdown: String) {
        let prepared = preparedPastePreservingBlockquote(markdown)
        let selection = selectedRange()
        guard let coordinator = delegate as? NativeTextViewCoordinator else {
            insertPasted(prepared, replacementRange: selection)
            return
        }
        coordinator.insertStorageMarkdown(
            prepared,
            replacing: selection,
            in: self
        )
    }

    private func preparedPastePreservingBlockquote(_ text: String) -> String {
        let sel = selectedRange()
        let document = string
        let nsDocument = document as NSString
        let quoteLine: BlockquoteLine? = {
            guard configuration.blockquote.helpersEnabled,
                  let coordinator = delegate as? NativeTextViewCoordinator else {
                return nil
            }
            let parsed = coordinator.parsedDocument(for: document)
            return coordinator.semanticBlockquoteLine(
                at: sel.location,
                in: nsDocument,
                parsed: parsed
            )
        }()
        var prepared = MarkdownLists.blockquoteContinuedPaste(
            text,
            line: quoteLine,
            in: nsDocument
        )
        // A paste ENDING in a table row would park the caret inside the table,
        // keeping its raw pipe source on screen. Add a line break so the caret
        // lands on a fresh line below and the table renders immediately.
        if endsInTableRow(prepared) { prepared += "\n" }
        return prepared
    }

    /// Last line looks like a `|…|` table row and no newline follows it yet.
    private func endsInTableRow(_ text: String) -> Bool {
        guard !text.hasSuffix("\n"),
              let lastLine = text.split(separator: "\n", omittingEmptySubsequences: false).last
        else { return false }
        let t = lastLine.trimmingCharacters(in: .whitespaces)
        return t.count >= 3 && t.hasPrefix("|") && t.hasSuffix("|")
    }

    private func insertBlockEmbed(_ embed: String) {
        insertBlockEmbeds(
            [embed],
            replacementRange: selectedRange(),
            actionName: "Paste"
        )
    }

    /// 将一批图片语法作为独立块一次写入，使 Finder 多文件拖放保持顺序，
    /// 并且整个批次只占用一个撤销事务。
    func insertBlockEmbeds(
        _ embeds: [String],
        replacementRange: NSRange,
        actionName: String
    ) {
        let nonEmptyEmbeds = embeds.filter { !$0.isEmpty }
        guard !nonEmptyEmbeds.isEmpty else { return }

        let sel = replacementRange
        let nsText = string as NSString
        var prefix = ""
        var suffix = ""
        if sel.location > 0, nsText.character(at: sel.location - 1) != 0x0A {
            prefix = "\n"
        }
        let afterLocation = sel.location + sel.length
        if afterLocation < nsText.length, nsText.character(at: afterLocation) != 0x0A {
            suffix = "\n"
        }
        let block = nonEmptyEmbeds.joined(separator: "\n")
        insertPasted(
            prefix + block + suffix,
            replacementRange: sel,
            actionName: actionName
        )
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard isEditable,
              onDropFiles != nil,
              !PasteboardImageReader.fileURLs(from: sender.draggingPasteboard).isEmpty else {
            return super.draggingEntered(sender)
        }
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard isEditable,
              onDropFiles != nil,
              !PasteboardImageReader.fileURLs(from: sender.draggingPasteboard).isEmpty else {
            return super.draggingUpdated(sender)
        }
        return .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let fileURLs = PasteboardImageReader.fileURLs(from: sender.draggingPasteboard)
        guard isEditable, !fileURLs.isEmpty, let onDropFiles else {
            return super.performDragOperation(sender)
        }

        let dropPoint = convert(sender.draggingLocation, from: nil)
        let location = min(
            characterIndexForInsertion(at: dropPoint),
            (string as NSString).length
        )
        imageDropLocation = location
        defer { imageDropLocation = nil }
        let markdowns = onDropFiles(fileURLs)
        insertBlockEmbeds(
            markdowns,
            replacementRange: NSRange(location: location, length: 0),
            actionName: "Drop Images"
        )
        // 宿主已接管文件拖放；即使全部文件校验失败，也不能退回到
        // NSTextView 的默认路径文本插入，错误说明由宿主统一展示。
        return true
    }

    /// Reads the textual content of a pasted markdown/text file URL — the
    /// fallback that makes iOS Universal Clipboard pastes useful.
    private func textFromPastedFileURL(pasteboard: NSPasteboard) -> String? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []
        for url in urls where url.isFileURL {
            guard Self.pastableTextExtensions.contains(url.pathExtension.lowercased()) else { continue }
            if let s = try? String(contentsOf: url, encoding: .utf8) { return s }
            if let s = try? String(contentsOf: url) { return s }
        }
        return nil
    }

    private func sanitizePastedText(_ s: String) -> String {
        var out = s
        // Normalize pasted bullet glyphs (• ‣ ◦ ·) at line start to Markdown '- ' lists.
        if let bulletRegex = try? NSRegularExpression(pattern: #"^([ \t]*)[•‣◦·][ \t]+"#, options: [.anchorsMatchLines]) {
            let nsRange = NSRange(location: 0, length: (out as NSString).length)
            out = bulletRegex.stringByReplacingMatches(in: out, range: nsRange, withTemplate: "$1- ")
        }
        if let regex = try? NSRegularExpression(pattern: "\\n{3,}") {
            let nsRange = NSRange(location: 0, length: (out as NSString).length)
            out = regex.stringByReplacingMatches(in: out, range: nsRange, withTemplate: "\n\n")
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) {
            let pasteboard = NSPasteboard.general
            if PasteboardImageReader.canPasteImage(from: pasteboard) { return true }
            if textFromPastedFileURL(pasteboard: pasteboard) != nil { return true }
        }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: - HTML structure guard

    /// True when `html` carries block-level structure worth converting to
    /// Markdown — a list, heading, table, blockquote, preformatted block, or
    /// horizontal rule. Inline-only markup (<div>/<span>/<b>/<i>/<a>/<p>) is not
    /// enough: converting it would mangle VS Code's per-line <div> code or turn
    /// a casually copied bold word / link into stray markdown, so those pastes
    /// should fall through to the clean plain-text flavor instead.
    static func htmlHasBlockStructure(_ html: String) -> Bool {
        // "li" included bare: Chromium serializes a within-list selection as
        // naked <li> elements without the ul/ol wrapper (Claude/ChatGPT copies).
        let blockTags = ["ul", "ol", "li", "h1", "h2", "h3", "h4", "h5", "h6",
                         "table", "blockquote", "pre", "hr"]
        for tag in blockTags where openingTagCount(html, tag, stopAfter: 1) > 0 {
            return true
        }
        // Formatted prose (chatbot / web / Word copy): several real paragraphs
        // plus inline formatting. A lone styled word/sentence (≤1 <p>) and
        // VS Code's div/span code (no <p> at all) stay on the plain-text path.
        let inlineTags = ["strong", "em", "b", "i", "code", "mark", "del", "s", "a", "u"]
        if openingTagCount(html, "p", stopAfter: 2) >= 2,
           inlineTags.contains(where: { openingTagCount(html, $0, stopAfter: 1) > 0 }) {
            return true
        }
        return false
    }

    /// Occurrences of an opening `<tag>` / `<tag …>` / `<tag/>` in `html`,
    /// case-insensitive. The boundary check keeps prefixes from matching
    /// (`<p` vs `<pre`, `<b` vs `<br>`, `<s` vs `<span`). Stops counting at
    /// `stopAfter` so callers pay only for the answer they need.
    private static func openingTagCount(_ html: String, _ tag: String, stopAfter: Int) -> Int {
        let needle = "<" + tag
        var count = 0
        var searchRange = html.startIndex..<html.endIndex
        while let r = html.range(of: needle, options: .caseInsensitive, range: searchRange) {
            if r.upperBound < html.endIndex {
                let c = html[r.upperBound]
                if c == ">" || c == "/" || c == " " || c == "\t" || c == "\n" || c == "\r" {
                    count += 1
                    if count >= stopAfter { return count }
                }
            }
            searchRange = r.upperBound..<html.endIndex
        }
        return count
    }
}

/// 在同步粘贴、拖放或文件选择时捕获插入位置，异步导入后仍由原编辑器执行撤销操作。
@MainActor
public final class MarkdownImageInsertionTarget {
    weak var textView: NativeTextView?

    public init() {}

    public func capture() -> (@MainActor ([String]) -> Bool)? {
        guard let view = textView, view.isEditable, !view.hasMarkedText() else { return nil }
        let documentID = (view.delegate as? NativeTextViewCoordinator)?.documentId
        let selection = view.selectedRange()
        let range = view.imageDropLocation.map { NSRange(location: $0, length: 0) } ?? selection
        let original = view.string
        guard range.location != NSNotFound, NSMaxRange(range) <= original.utf16.count else { return nil }
        var consumed = false
        return { [weak self, weak view] markdowns in
            guard !consumed, let view, self?.textView === view,
                  (view.delegate as? NativeTextViewCoordinator)?.documentId == documentID,
                  view.isEditable, !view.hasMarkedText(), view.selectedRange() == selection,
                  view.string.utf8.elementsEqual(original.utf8) else { return false }
            consumed = true
            view.insertBlockEmbeds(markdowns, replacementRange: range, actionName: "插入图片")
            return view.string != original
        }
    }
}
