//
//  NativeTextView+TaskCheckbox.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 16.03.26.
//
//  Hit-test AST-projected task-checkbox interaction regions and toggle only
//  their underlying `[ ]` / `[x]` source range.
//

import AppKit

extension NativeTextView {

    /// The drawn checkbox square under `containerPoint`, if any.
    ///
    /// The `[ ]` chars are collapsed to ~zero width, so their bounding rect sits
    /// at the content edge; reconstruct the DRAWN square from the shared
    /// `TaskCheckboxGeometry` (right-aligned to it). `baseFont`, not
    /// NSTextView.font (see the draw site). `searchRange` bounds the scan —
    /// the hovered line for cursor checks, nil (whole doc) for clicks.
    func taskCheckboxHit(at containerPoint: CGPoint, in searchRange: NSRange? = nil) -> (range: NSRange, isChecked: Bool)? {
        guard let textContainer = textContainer,
              let bridge = layoutBridge else { return nil }
        let boxSize = TaskCheckboxGeometry.size(
            for: baseFont,
            preferredSize: configuration.lists.taskList.checkboxSize
        )
        let contentGap = configuration.lists.taskList.checkboxContentGap
        for region in presentationInteractionRegions {
            guard case .taskCheckbox(let isChecked) = region.kind else { continue }
            if let searchRange,
               NSIntersectionRange(searchRange, region.range).length == 0 {
                continue
            }
            let anchor = bridge.boundingRect(forCharacterRange: region.range, in: textContainer)
            let rect = CGRect(
                x: TaskCheckboxGeometry.boxX(
                    contentX: anchor.minX,
                    size: boxSize,
                    contentGap: contentGap
                ),
                y: anchor.minY,
                width: boxSize,
                height: max(anchor.height, boxSize)
            )
            if rect.contains(containerPoint) {
                return (region.range, isChecked)
            }
        }
        return nil
    }

    func toggleTaskCheckboxIfHit(event: NSEvent) -> Bool? {
        let localPoint = convert(event.locationInWindow, from: nil)
        let containerPoint = CGPoint(
            x: localPoint.x - textContainerOrigin.x,
            y: localPoint.y - textContainerOrigin.y
        )

        guard let (effectiveRange, hitIsChecked) = taskCheckboxHit(at: containerPoint) else { return nil }

        return toggleTaskCheckbox(
            in: effectiveRange,
            isChecked: hitIsChecked
        )
    }

    @discardableResult
    func toggleTaskCheckbox(in sourceRange: NSRange, isChecked: Bool) -> Bool {
        guard let storage = textStorage,
              sourceRange.location != NSNotFound,
              NSMaxRange(sourceRange) <= storage.length else { return false }
        let currentSource = (storage.string as NSString).substring(with: sourceRange)
        let validSource = isChecked
            ? currentSource == "[x]"
                || (configuration.lists.taskList.acceptsUppercaseX && currentSource == "[X]")
            : currentSource == "[ ]"
        guard validSource else { return false }

        let replacement = isChecked ? "[ ]" : "[x]"
        guard shouldChangeText(in: sourceRange, replacementString: replacement) else {
            return false
        }
        // Keep the character replacement and its hidden presentation in
        // one TextStorage transaction. Otherwise TextKit can briefly lay
        // out `[x]` with the previous task state between edit callbacks.
        storage.beginEditing()
        storage.replaceCharacters(in: sourceRange, with: replacement)
        storage.addAttribute(.taskCheckbox, value: !isChecked, range: sourceRange)
        storage.addAttribute(.foregroundColor, value: NSColor.clear, range: sourceRange)
        storage.endEditing()
        didChangeText()
        layoutBridge?.invalidateDisplay(forCharacterRange: sourceRange)
        return true
    }
}
