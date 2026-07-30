//
//  NativeTextViewCoordinator+WikiLinkActivation.swift
//  MarkdownEngine
//

import AppKit

extension NativeTextViewCoordinator {
    func wikiLinkActivationCandidate(
        in textView: NSTextView,
        at characterIndex: Int
    ) -> (target: WikiLinkActivationTarget, displayRange: NSRange)? {
        let document = parsedDocument(for: textView.string)
        guard let token = document.tokens.first(where: {
            $0.kind == .wikiLink && NSLocationInRange(characterIndex, $0.range)
        }) else {
            return nil
        }

        let nsText = textView.string as NSString
        guard NSMaxRange(token.contentRange) <= nsText.length else { return nil }
        let displayName = nsText.substring(with: token.contentRange)

        if let storedID = wikiLinkID(for: token.range), !storedID.isEmpty {
            let resolver = configuration.services.wikiLinks
            if resolver.name(forID: storedID) != nil
                || (resolver.resolve(
                    displayName: storedID,
                    range: token.contentRange
                )?.exists ?? false) {
                return (.resolvedID(storedID), token.range)
            }
            return (.unresolvedName(displayName), token.range)
        }

        if let resolution = configuration.services.wikiLinks.resolve(
            displayName: displayName,
            range: token.range
        ), resolution.exists {
            return (.resolvedID(resolution.id), token.range)
        }
        return (.unresolvedName(displayName), token.range)
    }

    func wikiLinkHoverCandidate(
        in textView: NSTextView,
        at characterIndex: Int
    ) -> (
        state: WikiLinkResolutionState,
        displayName: String,
        displayRange: NSRange
    )? {
        let document = parsedDocument(for: textView.string)
        guard let token = document.tokens.first(where: {
            $0.kind == .wikiLink && NSLocationInRange(characterIndex, $0.range)
        }) else {
            return nil
        }
        let nsText = textView.string as NSString
        guard NSMaxRange(token.contentRange) <= nsText.length else { return nil }
        let displayName = nsText.substring(with: token.contentRange)
        let state = configuration.services.wikiLinks.state(
            displayName: displayName,
            storedID: wikiLinkID(for: token.range),
            range: token.contentRange
        )
        return (state, displayName, token.range)
    }

    static func wikiLinkAccessibilityDescription(
        state: WikiLinkResolutionState,
        displayName: String
    ) -> String {
        switch state {
        case .resolved:
            "笔记链接，\(displayName)"
        case .pending:
            "待解析的笔记链接，\(displayName)"
        case .unavailable:
            "目标不存在的笔记链接，\(displayName)"
        }
    }

    @discardableResult
    func activateWikiLinkAtSelection(
        in textView: NSTextView,
        modifiers: NSEvent.ModifierFlags
    ) -> Bool {
        let selection = textView.selectedRange()
        let length = (textView.string as NSString).length
        guard selection.length == 0, length > 0 else { return false }
        let characterIndex = min(selection.location, length - 1)
        guard let candidate = wikiLinkActivationCandidate(
            in: textView,
            at: characterIndex
        ), case .resolvedID = candidate.target else {
            return false
        }

        wikiLinkActivationDispatcher.receiveKeyboard(
            target: candidate.target,
            modifiers: WikiLinkActivationModifiers(modifiers),
            displayRange: candidate.displayRange
        )
        return true
    }
}

extension WikiLinkActivationModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        let flags = flags.intersection(.deviceIndependentFlagsMask)
        var result: Self = []
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.capsLock) { result.insert(.capsLock) }
        if flags.contains(.function) { result.insert(.function) }
        self = result
    }
}
