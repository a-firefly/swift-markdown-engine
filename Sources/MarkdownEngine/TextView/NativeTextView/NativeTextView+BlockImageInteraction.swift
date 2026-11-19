//
//  NativeTextView+BlockImageInteraction.swift
//  MarkdownEngine
//
//  Atomic mouse and keyboard interaction for rendered image blocks.
//

import AppKit

extension NativeTextView {
    /// Resolves the complete Markdown source range carried by a rendered image.
    /// Checking the character immediately before the insertion index handles
    /// clicks on the trailing half of the image's single wide anchor glyph.
    func blockImageSourceRange(atInsertionIndex index: Int) -> NSRange? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let candidates = [index, index - 1]
        for candidate in candidates where candidate >= 0 && candidate < storage.length {
            var range = NSRange()
            if storage.attribute(
                .renderedFencedCode, at: candidate, longestEffectiveRange: &range,
                in: NSRange(location: 0, length: storage.length)
            ) != nil {
                return range
            }
        }
        for candidate in candidates where candidate >= 0 && candidate < storage.length {
            guard storage.attribute(
                .latexIsBlock,
                at: candidate,
                effectiveRange: nil
            ) as? Bool == true else { continue }
            if let value = storage.attribute(
                .blockImageSourceRange,
                at: candidate,
                effectiveRange: nil
            ) as? NSValue {
                return value.rangeValue
            }
        }

        // `.latexIsBlock` lives only on the collapsed anchor. The source-range
        // metadata spans the token, so resolve it first and verify its anchor.
        for candidate in candidates where candidate >= 0 && candidate < storage.length {
            guard let value = storage.attribute(
                .blockImageSourceRange,
                at: candidate,
                effectiveRange: nil
            ) as? NSValue else { continue }
            let sourceRange = value.rangeValue
            var isRenderedBlock = false
            storage.enumerateAttribute(.latexIsBlock, in: sourceRange, options: []) { value, _, stop in
                if value as? Bool == true {
                    isRenderedBlock = true
                    stop.pointee = true
                }
            }
            if isRenderedBlock { return sourceRange }
        }
        return nil
    }

    /// Single click selects the rendered image atomically; double click enters
    /// its editable source at the semantic content start.
    func handleBlockImageClick(_ event: NSEvent) -> Bool {
        guard isEditable,
              !configuration.rawSourceMode,
              event.clickCount == 1 || event.clickCount == 2,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else {
            return false
        }
        let point = convert(event.locationInWindow, from: nil)
        let insertionIndex = characterIndexForInsertion(at: point)
        guard let sourceRange = blockImageSourceRange(atInsertionIndex: insertionIndex) else {
            return false
        }

        if event.clickCount == 1 {
            if loadBlockedImageIfNeeded(atInsertionIndex: insertionIndex) {
                return true
            }
            selectedBlockImageRange = sourceRange
            setSelectedRange(sourceRange)
        } else {
            if enterRenderedFencedCode(sourceRange) { return true }
            selectedBlockImageRange = nil
            suppressImageContentAutoSelectionOnce = true
            let editLocation: Int
            if let coordinator = delegate as? NativeTextViewCoordinator {
                let parsed = coordinator.parsedDocument(for: string)
                editLocation = parsed.tokens.first {
                    $0.range == sourceRange
                        && ($0.kind == .imageEmbed || $0.kind == .imageLink)
                }?.contentRange.location ?? sourceRange.location
            } else {
                editLocation = sourceRange.location
            }
            setSelectedRange(NSRange(location: editLocation, length: 0))
        }
        return true
    }

    private func enterRenderedFencedCode(_ range: NSRange) -> Bool {
        guard textStorage?.attribute(.renderedFencedCode, at: range.location, effectiveRange: nil) != nil,
              let coordinator = delegate as? NativeTextViewCoordinator,
              let token = coordinator.parsedDocument(for: string).codeBlockTokensWithIndices.first(
                  where: { $0.token.range == range }
              )?.token else { return false }
        selectedBlockImageRange = nil
        setSelectedRange(NSRange(location: token.contentRange.location, length: 0))
        return true
    }

    /// A blocked placeholder is itself the load control. The destination
    /// attribute exists only while the rendered token is collapsed.
    func loadBlockedImageIfNeeded(atInsertionIndex index: Int) -> Bool {
        guard
            let storage = textStorage,
            storage.length > 0,
            let coordinator = delegate as? NativeTextViewCoordinator,
            let load = coordinator.onLoadImage
        else {
            return false
        }
        for candidate in [index, index - 1] where candidate >= 0 && candidate < storage.length {
            if let destination = storage.attribute(
                .blockImageLoadDestination,
                at: candidate,
                effectiveRange: nil
            ) as? String {
                load(destination)
                return true
            }
        }
        return false
    }

    /// Handles selection deletion and horizontal navigation as a single image
    /// block. Returns `false` when normal AppKit behavior should continue.
    func handleBlockImageCommand(_ commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if let selected = selectedBlockImageRange, selected == selectedRange(),
               enterRenderedFencedCode(selected) { return true }
            return insertParagraphAdjacentToBlockImageIfNeeded()
        }
        if commandSelector == #selector(NSResponder.deleteBackward(_:))
            || commandSelector == #selector(NSResponder.deleteForward(_:)) {
            return deleteSelectedBlockImageIfNeeded()
        }

        let selection = selectedRange()
        if let selected = selectedBlockImageRange, selection == selected {
            if commandSelector == #selector(NSResponder.moveLeft(_:)) {
                selectedBlockImageRange = nil
                setSelectedRange(NSRange(location: selected.location, length: 0))
                return true
            }
            if commandSelector == #selector(NSResponder.moveRight(_:)) {
                selectedBlockImageRange = nil
                setSelectedRange(NSRange(location: NSMaxRange(selected), length: 0))
                return true
            }
            return false
        }

        guard selection.length == 0 else { return false }
        let imageRange: NSRange?
        if commandSelector == #selector(NSResponder.moveRight(_:)) {
            imageRange = blockImageSourceRange(atInsertionIndex: selection.location)
                .flatMap { $0.location == selection.location ? $0 : nil }
        } else if commandSelector == #selector(NSResponder.moveLeft(_:)) {
            imageRange = blockImageSourceRange(atInsertionIndex: selection.location - 1)
                .flatMap { NSMaxRange($0) == selection.location ? $0 : nil }
        } else {
            return false
        }
        guard let imageRange else { return false }
        selectedBlockImageRange = imageRange
        setSelectedRange(imageRange)
        return true
    }

    /// Return at the leading/trailing block boundary creates an ordinary empty
    /// paragraph without replacing the image selection. A selected image uses
    /// the trailing boundary, matching the usual Return-after-block behavior.
    func insertParagraphAdjacentToBlockImageIfNeeded() -> Bool {
        let selection = selectedRange()
        let imageRange: NSRange
        let insertBefore: Bool
        if let selected = selectedBlockImageRange, selection == selected {
            imageRange = selected
            insertBefore = false
        } else if selection.length == 0,
                  let leading = blockImageSourceRange(atInsertionIndex: selection.location),
                  leading.location == selection.location {
            imageRange = leading
            insertBefore = true
        } else if selection.length == 0,
                  let trailing = blockImageSourceRange(atInsertionIndex: selection.location - 1),
                  NSMaxRange(trailing) == selection.location {
            imageRange = trailing
            insertBefore = false
        } else {
            return false
        }

        selectedBlockImageRange = nil
        let insertionLocation = insertBefore ? imageRange.location : NSMaxRange(imageRange)
        breakUndoCoalescing()
        insertText("\n", replacementRange: NSRange(location: insertionLocation, length: 0))
        // Inserting before would normally leave the caret at the beginning of
        // the image line. Move it into the newly-created empty paragraph.
        if insertBefore {
            setSelectedRange(NSRange(location: insertionLocation, length: 0))
        }
        undoManager?.setActionName("Insert Paragraph")
        breakUndoCoalescing()
        return true
    }

    func deleteSelectedBlockImageIfNeeded() -> Bool {
        let selection = selectedRange()
        guard let imageRange = selectedBlockImageRange,
              selection == imageRange else { return false }
        let deletionRange = blockImageDeletionRange(
            sourceRange: imageRange,
            in: string as NSString
        )
        selectedBlockImageRange = nil
        breakUndoCoalescing()
        // `insertText` owns the complete NSTextInputClient mutation path,
        // including shouldChangeText and undo registration. Calling
        // shouldChangeText separately would register the deletion twice.
        insertText("", replacementRange: deletionRange)
        undoManager?.setActionName("Delete Image")
        breakUndoCoalescing()
        return true
    }

    /// Removes the image's otherwise-empty source line together with its line
    /// separator. At EOF the preceding separator is retained, preserving a
    /// trailing editable line after the previous paragraph.
    func blockImageDeletionRange(sourceRange: NSRange, in text: NSString) -> NSRange {
        guard text.length > 0 else { return sourceRange }
        let paragraph = text.paragraphRange(for: sourceRange)
        let paragraphBody = text.substring(with: paragraph)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let source = text.substring(with: sourceRange)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return paragraphBody == source ? paragraph : sourceRange
    }
}
