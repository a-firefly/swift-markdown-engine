//
//  WikiLinkActivationDispatcher.swift
//  MarkdownEngine
//

import AppKit
import Foundation

/// Resolves AppKit's separate click callbacks into mutually exclusive single-
/// and double-click activations. Pending singles are keyed per link so rapid
/// clicks on different links remain independent.
final class WikiLinkActivationDispatcher {
    static func permitsMouseActivation(
        travel: CGFloat,
        modifierFlags: NSEvent.ModifierFlags,
        clickCount: Int
    ) -> Bool {
        let selectionModifiers = modifierFlags.intersection([.shift, .control, .option, .command])
        return travel < 2
            && selectionModifiers.isEmpty
            && (clickCount == 1 || clickCount == 2)
    }

    private struct PendingKey: Hashable {
        let target: WikiLinkActivationTarget
        let location: Int
        let length: Int
    }

    private var pendingSingles: [PendingKey: DispatchWorkItem] = [:]
    var onActivate: ((WikiLinkActivation) -> Void)?
    var doubleClickInterval: TimeInterval

    init(doubleClickInterval: TimeInterval) {
        self.doubleClickInterval = doubleClickInterval
    }

    func receiveClick(
        target: WikiLinkActivationTarget,
        clickCount: Int,
        modifiers: WikiLinkActivationModifiers,
        displayRange: NSRange
    ) {
        let key = PendingKey(
            target: target,
            location: displayRange.location,
            length: displayRange.length
        )

        switch clickCount {
        case 1:
            pendingSingles[key]?.cancel()
            let activation = WikiLinkActivation(
                target: target,
                method: .singleClick,
                modifiers: modifiers,
                displayRange: displayRange
            )
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingSingles.removeValue(forKey: key)
                self.onActivate?(activation)
            }
            pendingSingles[key] = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + max(0, doubleClickInterval),
                execute: workItem
            )
        case 2:
            pendingSingles.removeValue(forKey: key)?.cancel()
            onActivate?(
                WikiLinkActivation(
                    target: target,
                    method: .doubleClick,
                    modifiers: modifiers,
                    displayRange: displayRange
                )
            )
        default:
            break
        }
    }

    func receiveKeyboard(
        target: WikiLinkActivationTarget,
        modifiers: WikiLinkActivationModifiers,
        displayRange: NSRange
    ) {
        onActivate?(
            WikiLinkActivation(
                target: target,
                method: .keyboard,
                modifiers: modifiers,
                displayRange: displayRange
            )
        )
    }

    func cancelPending() {
        for workItem in pendingSingles.values {
            workItem.cancel()
        }
        pendingSingles.removeAll()
    }

    deinit {
        for workItem in pendingSingles.values {
            workItem.cancel()
        }
    }
}
