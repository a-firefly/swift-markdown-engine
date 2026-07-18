//
//  NativeTextView+InteractionRegions.swift
//  MarkdownEngine
//
//  Keeps AST-projected interaction ranges synchronized with incremental edits
//  and paragraph-scoped presentation updates.
//

import AppKit

extension NativeTextView {
    func listContentStart(forInsertionAt location: Int) -> Int? {
        presentationInteractionRegions.first { region in
            region.kind == .listPrefix
                && NSLocationInRange(location, region.range)
        }.map { NSMaxRange($0.range) }
    }

    /// A plain click on hidden list syntax is caret placement, not syntax
    /// editing. Task-checkbox controls get first refusal in `mouseDown`; all
    /// remaining prefix clicks land at the semantic content boundary.
    func snapCaretFromListPrefixClick(_ event: NSEvent) -> Bool {
        guard isEditable,
              !configuration.rawSourceMode,
              configuration.lists.helpersEnabled,
              event.clickCount == 1,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else {
            return false
        }
        let point = convert(event.locationInWindow, from: nil)
        let location = characterIndexForInsertion(at: point)
        guard let contentStart = listContentStart(forInsertionAt: location) else {
            return false
        }
        setSelectedRange(NSRange(location: contentStart, length: 0))
        return true
    }

    func applyInteractionPresentation(
        _ presentation: MarkdownPresentation,
        documentLength: Int
    ) {
        let invalidated = presentation.invalidatedRanges.filter {
            $0.location != NSNotFound
        }
        let replacesDocument = invalidated.contains {
            $0.location == 0 && NSMaxRange($0) >= documentLength
        }

        if replacesDocument {
            presentationInteractionRegions = presentation.interactionRegions
        } else {
            presentationInteractionRegions.removeAll { region in
                invalidated.contains {
                    NSIntersectionRange($0, region.range).length > 0
                        || ($0.length == 0 && $0.location == region.range.location)
                }
            }
            presentationInteractionRegions.append(contentsOf: presentation.interactionRegions)
        }
        presentationInteractionRegions.sort {
            if $0.range.location != $1.range.location {
                return $0.range.location < $1.range.location
            }
            return $0.range.length < $1.range.length
        }
    }

    /// Rebase cached source ranges before a scoped presentation replaces the
    /// edited paragraphs. Regions touched by the edit are dropped; regions
    /// after it move by the UTF-16 length delta.
    func rebaseInteractionRegions(
        editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedRange.location != NSNotFound else {
            presentationInteractionRegions = []
            return
        }
        let oldLength = max(0, editedRange.length - delta)
        let oldEnd = editedRange.location + oldLength
        presentationInteractionRegions = presentationInteractionRegions.compactMap { region in
            if NSMaxRange(region.range) <= editedRange.location {
                return region
            }
            if region.range.location >= oldEnd {
                return InteractionRegion(
                    kind: region.kind,
                    range: NSRange(
                        location: max(0, region.range.location + delta),
                        length: region.range.length
                    )
                )
            }
            return nil
        }
    }
}
