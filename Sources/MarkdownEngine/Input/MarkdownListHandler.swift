//
//  MarkdownListHandler.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 18.02.26.
//

// Makes list editing feel natural by continuing items, handling indentation,
// and applying spacing/alignment that keeps lists easy to read.
import AppKit

struct MarkdownLists {
    @discardableResult
    static func performEdit(_ textView: NSTextView, replace range: NSRange, with string: String) -> Bool {
        let ns = textView.string as NSString
        let loc = min(range.location, ns.length)
        let maxLen = ns.length - loc
        let len = min(range.length, max(0, maxLen))
        let safeRange = NSRange(location: loc, length: len)

        if let coord = textView.delegate as? NativeTextViewWrapper.Coordinator {
            coord.isProgrammaticEdit = true
            // This edit REPLACES a suppressed keystroke that never applied.
            // Dropping its pending count lets the shouldChangeText below
            // re-register as the cycle's single tracked edit, so textDidChange
            // keeps the trusted fast paths (the descriptor is refreshed for
            // every proposed edit and describes THIS transition exactly).
            coord.pendingEditCount = 0
        }
        defer {
            if let coord = textView.delegate as? NativeTextViewWrapper.Coordinator { coord.isProgrammaticEdit = false }
        }

        guard textView.shouldChangeText(in: safeRange, replacementString: string) else { return false }
        textView.textStorage?.replaceCharacters(in: safeRange, with: string)
        textView.didChangeText()
        return true
    }

    private struct SourceListItem {
        let semantic: ListItem
        let prefixRange: NSRange
        let indentation: String
        let marker: String
        let isTask: Bool
        let isEmpty: Bool
    }

    /// Resolves source details inside ranges already identified by the AST.
    /// This scans only whitespace anchored by semantic marker/checkbox ranges;
    /// it does not recognize list syntax independently.
    private static func sourceListItem(
        _ item: ListItem,
        in text: NSString,
        taskStyle: TaskListStyle
    ) -> SourceListItem? {
        guard item.range.location >= 0,
              item.marker.location >= item.range.location,
              NSMaxRange(item.range) <= text.length,
              NSMaxRange(item.marker) <= NSMaxRange(item.range) else { return nil }

        var lineEnd = NSMaxRange(item.range)
        while lineEnd > item.range.location {
            let character = text.character(at: lineEnd - 1)
            if character == 0x0A || character == 0x0D { lineEnd -= 1 } else { break }
        }

        var prefixEnd = NSMaxRange(item.marker)
        while prefixEnd < lineEnd {
            let character = text.character(at: prefixEnd)
            guard character == 0x20 || character == 0x09 else { break }
            prefixEnd += 1
        }
        let task = TaskListSemantics.resolve(item: item, in: text, style: taskStyle)
        if let task {
            prefixEnd = max(prefixEnd, NSMaxRange(task.checkboxRange))
            while prefixEnd < lineEnd {
                let character = text.character(at: prefixEnd)
                guard character == 0x20 || character == 0x09 else { break }
                prefixEnd += 1
            }
        }

        let indentationRange = NSRange(
            location: item.range.location,
            length: item.marker.location - item.range.location
        )
        let content = text.substring(
            with: NSRange(location: prefixEnd, length: max(0, lineEnd - prefixEnd))
        )
        return SourceListItem(
            semantic: item,
            prefixRange: NSRange(
                location: item.range.location,
                length: prefixEnd - item.range.location
            ),
            indentation: text.substring(with: indentationRange),
            marker: text.substring(with: item.marker),
            isTask: task != nil,
            isEmpty: content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
    }

    private static func indentUnit(for policy: ListIndentPolicy) -> String {
        switch policy {
        case .tab:
            return "\t"
        case .spaces(let count):
            return String(repeating: " ", count: max(1, count))
        }
    }

    /// Visual-depth calculation used by list layout. Source writeback uses
    /// `ListIndentPolicy` separately.
    static func indentLevel(from leadingWhitespace: String) -> Int {
        let tabs = leadingWhitespace.filter { $0 == "\t" }.count
        let spaces = leadingWhitespace.filter { $0 == " " }.count
        return tabs + spaces / 2
    }

    private static func nestingLevel(in indentation: String, policy: ListIndentPolicy) -> Int {
        let tabs = indentation.filter { $0 == "\t" }.count
        let spaces = indentation.filter { $0 == " " }.count
        switch policy {
        case .tab:
            return tabs + spaces / 2
        case .spaces(let count):
            return tabs + spaces / max(1, count)
        }
    }

    static func outdentLength(in indentation: String, policy: ListIndentPolicy) -> Int? {
        if indentation.hasPrefix("\t") { return 1 }
        let leadingSpaces = indentation.prefix { $0 == " " }.count
        switch policy {
        case .tab:
            return leadingSpaces > 0 ? min(2, leadingSpaces) : nil
        case .spaces(let count):
            let unit = max(1, count)
            return leadingSpaces >= unit ? unit : nil
        }
    }

    private static func continuationPrefix(for source: SourceListItem) -> String {
        let item = source.semantic
        let marker: String
        if item.ordered, let number = item.number {
            let delimiter = source.marker.last.map(String.init) ?? "."
            marker = "\(number + 1)\(delimiter)"
        } else {
            marker = source.marker
        }
        return source.indentation + marker + (source.isTask ? " [ ] " : " ")
    }

    /// Whitespace used by a list item's source-level continuation paragraph.
    /// Keep literal nesting indentation (including tabs), then fill the marker /
    /// checkbox width with spaces so the continuation begins at the content
    /// column without repeating visible list syntax.
    static func contentContinuationPrefix(
        for item: ListItem,
        in text: NSString,
        taskStyle: TaskListStyle
    ) -> String? {
        guard let source = sourceListItem(item, in: text, taskStyle: taskStyle) else {
            return nil
        }
        let indentationLength = source.indentation.utf16.count
        let syntaxWidth = max(0, source.prefixRange.length - indentationLength)
        return source.indentation + String(repeating: " ", count: syntaxWidth)
    }

    /// AppKit does not consistently map Shift-Enter to `insertLineBreak:`:
    /// some macOS versions keep `insertNewline:` and expose Shift only on the
    /// current key event. Normalize both routes without consuming modified
    /// Return commands such as Command-Shift-Return.
    static func isContentLineBreakCommand(
        _ commandSelector: Selector,
        modifierFlags: NSEvent.ModifierFlags
    ) -> Bool {
        if commandSelector == #selector(NSResponder.insertLineBreak(_:)) {
            return true
        }
        let relevantModifiers = modifierFlags.intersection([
            .shift,
            .control,
            .option,
            .command,
        ])
        return commandSelector == #selector(NSResponder.insertNewline(_:))
            && relevantModifiers == .shift
    }

    /// Handles Shift-Enter inside a semantic list item.
    /// The explicit whitespace keeps the new physical line in the same Markdown
    /// item while presenting it as ordinary text aligned with the item body.
    static func handleContentLineBreakCommand(
        textView: NSTextView,
        listItem: ListItem?
    ) -> Bool {
        guard let listItem else { return false }
        let text = textView.string as NSString
        let taskStyle = (textView as? NativeTextView)?
            .configuration.lists.taskList ?? .default
        guard let prefix = contentContinuationPrefix(
            for: listItem,
            in: text,
            taskStyle: taskStyle
        ) else { return false }

        let range = textView.selectedRange()
        let insertion = "\n" + prefix
        textView.breakUndoCoalescing()
        guard performEdit(textView, replace: range, with: insertion) else {
            textView.breakUndoCoalescing()
            return true
        }
        textView.setSelectedRange(NSRange(
            location: range.location + insertion.utf16.count,
            length: 0
        ))
        textView.undoManager?.setActionName("Insert List Continuation")
        textView.breakUndoCoalescing()
        return true
    }

    /// Remove the current line's leading marker and put the caret at line start (exit empty block on Enter).
    private static func removeLinePrefixAndExit(
        textView: NSTextView,
        currentLineRange: NSRange,
        prefixLength: Int,
        additionalTSMReplayPrefixes: [String] = []
    ) -> Bool {
        let lineEnd = currentLineRange.location + currentLineRange.length
        let hasNewline = currentLineRange.length > 0
            && (textView.string as NSString)
                .substring(with: NSRange(location: lineEnd - 1, length: 1)) == "\n"
        let maxBodyLen = hasNewline ? currentLineRange.length - 1 : currentLineRange.length
        let removalLength = min(prefixLength, maxBodyLen)
        let removalRange = NSRange(location: currentLineRange.location, length: removalLength)
        let removedPrefix = (textView.string as NSString).substring(with: removalRange)
        guard performEdit(textView, replace: removalRange, with: "") else { return false }
        if let coordinator = textView.delegate as? NativeTextViewWrapper.Coordinator {
            coordinator.armTSMBlockExitSuppression(
                location: currentLineRange.location,
                removedPrefix: removedPrefix,
                additionalReplayPrefixes: additionalTSMReplayPrefixes
            )
        }
        textView.setSelectedRange(NSRange(location: currentLineRange.location, length: 0))
        return false
    }

    /// Mirror Enter-key quote continuation for multi-line pastes: when `location`
    /// sits on a blockquote line, prefix every line after the first with that
    /// line's `>` marker run so the whole paste stays inside the quote. Returns
    /// `pasted` unchanged when it has no newline or the caret isn't in a quote.
    static func blockquoteContinuedPaste(
        _ pasted: String,
        line: BlockquoteLine?,
        in document: NSString
    ) -> String {
        guard pasted.contains("\n"), let line else { return pasted }
        let indentation = document.substring(with: line.indentationRange)
        let markers = document.substring(with: line.markerRange)
        let prefix = indentation + markers + " "
        return pasted.replacingOccurrences(of: "\n", with: "\n" + prefix)
    }

    // MARK: - Input Handling

    /// `isInsideCodeBlock` is the caller's pre-parsed answer for
    /// `affectedCharRange.location`.
    static func handleInsertion(
        textView: NSTextView,
        affectedCharRange: NSRange,
        replacementString: String?,
        isInsideCodeBlock: Bool,
        codeBlock: CodeBlockNode? = nil,
        listItem: ListItem? = nil,
        blockquoteLine: BlockquoteLine? = nil
    ) -> Bool {
        guard let replacementString = replacementString else { return true }

        // Fast path: plain characters never trigger list/pair/arrow handling.
        if replacementString.count == 1,
           let ch = replacementString.first,
           ch != ">" && ch != "[" && ch != "(" && ch != "{" &&
           ch != "\t" && ch != " " && ch != "\n" {
            return true
        }

        let activeConfig = (textView as? NativeTextView)?.configuration ?? .default
        let listsEnabled = activeConfig.lists.helpersEnabled
        let autoClosePairsEnabled = activeConfig.lists.autoClosePairsEnabled

        func insertAutoPair(open openChar: String, close closeChar: String) -> Bool {
            let insertionLocation = affectedCharRange.location
            MarkdownLists.performEdit(textView, replace: affectedCharRange, with: "\(openChar)\(closeChar)")
            textView.setSelectedRange(NSRange(location: insertionLocation + openChar.count, length: 0))
            return false
        }

        if replacementString == ">" && affectedCharRange.length == 0 && !isInsideCodeBlock {
            let insertionLocation = affectedCharRange.location
            guard insertionLocation > 0 else { return true }
            let nsText = textView.string as NSString
            let previousCharRange = NSRange(location: insertionLocation - 1, length: 1)
            let previousChar = nsText.substring(with: previousCharRange)
            if previousChar == "-" {
                MarkdownLists.performEdit(textView, replace: previousCharRange, with: "→")
                textView.setSelectedRange(NSRange(location: insertionLocation, length: 0))
                return false
            }
        }

        // Autocomplete Obsidian-style node brackets and single square brackets
        if replacementString == "[" {
            let nsText = textView.string as NSString
            let insertionLocation = affectedCharRange.location
            if insertionLocation > 0 {
                let prevChar = nsText.substring(with: NSRange(location: insertionLocation - 1, length: 1))
                if prevChar == "[" {
                    let hasAutoCloseBracket = insertionLocation < nsText.length
                        && nsText.substring(with: NSRange(location: insertionLocation, length: 1)) == "]"
                    if hasAutoCloseBracket {
                        // Collapse auto-paired "[]" into "[[]]" without changing surrounding text.
                        MarkdownLists.performEdit(
                            textView,
                            replace: NSRange(location: insertionLocation - 1, length: 2),
                            with: "[[]]"
                        )
                    } else {
                        // If the char to the right is not "]" (e.g. newline), do not delete it.
                        MarkdownLists.performEdit(textView, replace: affectedCharRange, with: "[]]")
                    }
                    textView.setSelectedRange(NSRange(location: insertionLocation + 1, length: 0))
                    return false
                }
            }
            guard autoClosePairsEnabled else { return true }
            return insertAutoPair(open: "[", close: "]")
        }

        // Autocomplete parentheses / braces
        if replacementString == "(" || replacementString == "{" {
            guard autoClosePairsEnabled else { return true }
            let closeChar = (replacementString == "(") ? ")" : "}"
            return insertAutoPair(open: replacementString, close: closeChar)
        }

        // TAB: indent list items (skip in code blocks)
        if replacementString == "\t" && !isInsideCodeBlock {
            guard listsEnabled else { return true }
            guard let listItem,
                  let source = sourceListItem(
                    listItem,
                    in: textView.string as NSString,
                    taskStyle: activeConfig.lists.taskList
                  ) else {
                return true
            }
            let insertionLocation = affectedCharRange.location
            let policy = activeConfig.lists.indentPolicy
            guard nestingLevel(in: source.indentation, policy: policy)
                    < activeConfig.lists.maximumNestingLevel else { return false }
            let unit = indentUnit(for: policy)
            guard MarkdownLists.performEdit(
                textView,
                replace: NSRange(location: source.semantic.range.location, length: 0),
                with: unit
            ) else { return false }
            textView.setSelectedRange(NSRange(
                location: insertionLocation + unit.utf16.count,
                length: 0
            ))
            return false
        }

        // ENTER: list continuation/outdent
        if replacementString == "\n" {
            let nsText = textView.string as NSString
            let safeLocENTER = min(affectedCharRange.location, nsText.length)
            let currentLineRange = nsText.lineRange(for: NSRange(location: safeLocENTER, length: 0))
            // Horizontal rules render via the styler; source stays literal `---` so files round-trip.

            if let codeBlock,
               codeBlock.closingMarkerRange == nil,
               codeBlock.openingLineRange.location == currentLineRange.location,
               codeBlock.openingMarkerRange.length == 3,
               isSimpleFenceInfo(codeBlock, in: nsText),
               affectedCharRange.location == openingLineContentEnd(codeBlock, in: nsText) {
                let insertionLocation = affectedCharRange.location
                let completion = "\n\n```"
                MarkdownLists.performEdit(textView, replace: affectedCharRange, with: completion)
                textView.setSelectedRange(NSRange(location: insertionLocation + 1, length: 0))
                return false
            }

            // Skip structural continuation in code blocks.
            guard !isInsideCodeBlock else { return true }

            // Blockquote continuation consumes the current AST line ranges.
            if activeConfig.blockquote.helpersEnabled,
               let blockquoteLine {
                let content = nsText.substring(with: blockquoteLine.contentRange)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if content.isEmpty {
                    return removeLinePrefixAndExit(
                        textView: textView,
                        currentLineRange: currentLineRange,
                        prefixLength: blockquoteLine.prefixRange.length
                    )
                }
                let indentation = nsText.substring(with: blockquoteLine.indentationRange)
                let markers = nsText.substring(with: blockquoteLine.markerRange)
                MarkdownLists.performEdit(
                    textView,
                    replace: affectedCharRange,
                    with: "\n" + indentation + markers + " "
                )
                return false
            }

            guard listsEnabled else { return true }
            if let listItem,
               let source = sourceListItem(
                   listItem,
                   in: nsText,
                   taskStyle: activeConfig.lists.taskList
               ) {
                let currentLineStartsItem = currentLineRange.location
                    == source.semantic.range.location
                if currentLineStartsItem, source.isEmpty {
                    let taskMarkerPrefix = source.isTask
                        ? [source.indentation + source.marker + " "]
                        : []
                    return removeLinePrefixAndExit(
                        textView: textView,
                        currentLineRange: currentLineRange,
                        prefixLength: source.prefixRange.length,
                        additionalTSMReplayPrefixes: taskMarkerPrefix
                    )
                }
                let newListItem = "\n" + continuationPrefix(for: source)
                guard MarkdownLists.performEdit(
                    textView,
                    replace: affectedCharRange,
                    with: newListItem
                ) else { return false }
                textView.setSelectedRange(NSRange(
                    location: affectedCharRange.location + newListItem.utf16.count,
                    length: 0
                ))
                return false
            }
        }

        return true
    }

    /// Accept only a three-backtick fence followed by an alphanumeric or
    /// underscore language identifier.
    private static func isSimpleFenceInfo(_ node: CodeBlockNode, in text: NSString) -> Bool {
        guard let info = node.infoRange else {
            return NSMaxRange(node.openingMarkerRange) == openingLineContentEnd(node, in: text)
        }
        guard info.location == NSMaxRange(node.openingMarkerRange),
              NSMaxRange(info) == openingLineContentEnd(node, in: text) else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        return text.substring(with: info).unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func openingLineContentEnd(_ node: CodeBlockNode, in text: NSString) -> Int {
        var end = NSMaxRange(node.openingLineRange)
        while end > node.openingLineRange.location {
            let character = text.character(at: end - 1)
            guard character == 0x0A || character == 0x0D else { break }
            end -= 1
        }
        return end
    }

    /// Handles deletion only at semantic list boundaries. `currentItem` and
    /// `nextItem` are resolved by the coordinator from its current parsed
    /// document; this function only derives exact source ranges inside those
    /// already-classified list lines.
    static func handleDeletionCommand(
        textView: NSTextView,
        commandSelector: Selector,
        currentItem: ListItem?,
        nextItem: ListItem?
    ) -> Bool {
        let config = (textView as? NativeTextView)?.configuration ?? .default
        guard config.lists.helpersEnabled,
              textView.selectedRange().length == 0 else { return false }
        let text = textView.string as NSString
        let location = min(textView.selectedRange().location, text.length)

        if commandSelector == #selector(NSResponder.deleteBackward(_:)),
           let currentItem,
           let source = sourceListItem(
               currentItem,
               in: text,
               taskStyle: config.lists.taskList
           ),
           location == NSMaxRange(source.prefixRange) {
            let removalRange: NSRange
            if let outdentLength = outdentLength(
                in: source.indentation,
                policy: config.lists.indentPolicy
            ) {
                removalRange = NSRange(
                    location: source.semantic.range.location,
                    length: outdentLength
                )
            } else {
                removalRange = source.prefixRange
            }
            guard performEdit(textView, replace: removalRange, with: "") else {
                return true
            }
            textView.setSelectedRange(NSRange(
                location: max(source.semantic.range.location, location - removalRange.length),
                length: 0
            ))
            return true
        }

        guard commandSelector == #selector(NSResponder.deleteForward(_:)) else {
            return false
        }

        // At the previous line's end, remove the physical newline together
        // with the next semantic list prefix so the two bodies join directly.
        if let nextItem,
           let source = sourceListItem(
               nextItem,
               in: text,
               taskStyle: config.lists.taskList
           ),
           location < source.prefixRange.location,
           isLineBreak(at: location, in: text) {
            let removalRange = NSRange(
                location: location,
                length: NSMaxRange(source.prefixRange) - location
            )
            guard performEdit(textView, replace: removalRange, with: "") else {
                return true
            }
            textView.setSelectedRange(NSRange(location: location, length: 0))
            return true
        }

        // AppKit already performs the correct forward delete in non-empty
        // content. At an empty list's EOF consume the command as a no-op so it
        // cannot enter a hidden prefix or trigger a second input channel.
        if let currentItem,
           let source = sourceListItem(
               currentItem,
               in: text,
               taskStyle: config.lists.taskList
           ),
           source.isEmpty,
           location == NSMaxRange(source.prefixRange),
           location >= text.length {
            return true
        }
        return false
    }

    /// Routes list-boundary caret commands through the AST-projected
    /// InteractionRegion cache. Normal character navigation remains AppKit's
    /// responsibility.
    static func handleNavigationCommand(
        textView: NSTextView,
        commandSelector: Selector
    ) -> Bool {
        guard let nativeTextView = textView as? NativeTextView,
              nativeTextView.configuration.lists.helpersEnabled,
              textView.selectedRange().length == 0 else { return false }
        let text = textView.string as NSString
        let location = min(textView.selectedRange().location, text.length)
        let prefixes = nativeTextView.presentationInteractionRegions.filter {
            $0.kind == .listPrefix
        }

        if commandSelector == #selector(NSResponder.moveLeft(_:)),
           let prefix = prefixes.first(where: { NSMaxRange($0.range) == location }) {
            textView.setSelectedRange(NSRange(
                location: max(0, prefix.range.location - 1),
                length: 0
            ))
            return true
        }

        if commandSelector == #selector(NSResponder.moveRight(_:)) {
            if let prefix = prefixes.first(where: {
                NSLocationInRange(location, $0.range)
            }) {
                textView.setSelectedRange(NSRange(
                    location: NSMaxRange(prefix.range),
                    length: 0
                ))
                return true
            }

            if let nextLineStart = nextLineStart(after: location, in: text),
               let prefix = prefixes.first(where: {
                   $0.range.location == nextLineStart
               }) {
                textView.setSelectedRange(NSRange(
                    location: NSMaxRange(prefix.range),
                    length: 0
                ))
                return true
            }
        }

        let commandName = NSStringFromSelector(commandSelector)
        if commandName == "moveToBeginningOfLine:"
            || commandName == "moveToLeftEndOfLine:" {
            let lineRange = text.lineRange(for: NSRange(
                location: location,
                length: 0
            ))
            if let prefix = prefixes.first(where: {
                $0.range.location >= lineRange.location
                    && $0.range.location < NSMaxRange(lineRange)
            }) {
                textView.setSelectedRange(NSRange(
                    location: NSMaxRange(prefix.range),
                    length: 0
                ))
                return true
            }
        }
        return false
    }

    private static func nextLineStart(
        after location: Int,
        in text: NSString
    ) -> Int? {
        guard location >= 0, location < text.length else { return nil }
        let first = text.character(at: location)
        guard first == 0x0A || first == 0x0D else { return nil }
        var next = location + 1
        if first == 0x0D,
           next < text.length,
           text.character(at: next) == 0x0A {
            next += 1
        }
        return next < text.length ? next : nil
    }

    private static func isLineBreak(at location: Int, in text: NSString) -> Bool {
        guard location >= 0, location < text.length else { return false }
        let character = text.character(at: location)
        return character == 0x0A || character == 0x0D
    }
}
