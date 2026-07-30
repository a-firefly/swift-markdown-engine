//
//  NativeTextViewSelectionTypes.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 16.03.26.
//
//  Public selection / replacement value types exposed by NativeTextViewWrapper.
//

import Foundation

/// The wiki-link destination carried by an activation event.
public enum WikiLinkActivationTarget: Hashable, Sendable {
    /// A stable identifier supplied by the host's wiki-link resolver.
    case resolvedID(String)
    /// A visible name that the resolver could not currently resolve.
    case unresolvedName(String)
}

/// How the user activated a wiki-link.
public enum WikiLinkActivationMethod: Hashable, Sendable {
    case singleClick
    case doubleClick
    case keyboard
}

/// Device-independent modifier keys captured with a wiki-link activation.
public struct WikiLinkActivationModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    public static let shift = Self(rawValue: 1 << 0)
    public static let control = Self(rawValue: 1 << 1)
    public static let option = Self(rawValue: 1 << 2)
    public static let command = Self(rawValue: 1 << 3)
    public static let capsLock = Self(rawValue: 1 << 4)
    public static let function = Self(rawValue: 1 << 5)
}

/// A host-facing, editor-independent wiki-link activation.
public struct WikiLinkActivation: Hashable, Sendable {
    public let target: WikiLinkActivationTarget
    public let method: WikiLinkActivationMethod
    /// Modifier keys present when the activation began.
    public let modifiers: WikiLinkActivationModifiers
    /// Full `[[Name]]` range in display-text coordinates.
    public let displayRange: NSRange

    public init(
        target: WikiLinkActivationTarget,
        method: WikiLinkActivationMethod,
        modifiers: WikiLinkActivationModifiers,
        displayRange: NSRange
    ) {
        self.target = target
        self.method = method
        self.modifiers = modifiers
        self.displayRange = displayRange
    }
}

/// Lifecycle transition emitted while the pointer moves across a wiki-link.
public enum WikiLinkHoverPhase: Hashable, Sendable {
    case enter
    case move
    case exit
}

/// Host-facing wiki-link hover information with no TextKit or AST objects.
public struct WikiLinkHover: Hashable, Sendable {
    public let phase: WikiLinkHoverPhase
    public let state: WikiLinkResolutionState
    public let displayName: String
    /// Full `[[Name]]` range in display-text coordinates.
    public let displayRange: NSRange
    /// The rendered link bounds in the wrapper scroll view's coordinate space.
    public let anchorRect: CGRect
    /// Localized semantic description suitable for VoiceOver and status UI.
    public let accessibilityDescription: String
    /// `true` only for pointer departure, allowing a host popover a short
    /// grace period. Editing, scrolling, and document teardown set this false.
    public let allowsDelayedDismissal: Bool

    public init(
        phase: WikiLinkHoverPhase,
        state: WikiLinkResolutionState,
        displayName: String,
        displayRange: NSRange,
        anchorRect: CGRect,
        accessibilityDescription: String,
        allowsDelayedDismissal: Bool = false
    ) {
        self.phase = phase
        self.state = state
        self.displayName = displayName
        self.displayRange = displayRange
        self.anchorRect = anchorRect
        self.accessibilityDescription = accessibilityDescription
        self.allowsDelayedDismissal = allowsDelayedDismissal
    }
}

/// A range of text occupied by a wiki-link `[[Name]]`, in both the display
/// and (where known) the storage coordinate systems.
public struct WikiLinkSelection: Sendable {
    /// Range of the link in the document the user is editing (display form).
    public let displayRange: NSRange
    /// Equivalent range in the underlying storage form `[[Name|<id>]]`,
    /// or `nil` when the storage range is unknown / the link is new.
    public let storageRange: NSRange?
    /// Plain text the user will see inside the brackets — used by embedders
    /// to seed a rename popover or autocomplete.
    public let placeholder: String

    public init(displayRange: NSRange, storageRange: NSRange?, placeholder: String) {
        self.displayRange = displayRange
        self.storageRange = storageRange
        self.placeholder = placeholder
    }
}

/// Which kind of inline token the caret is currently inside.
public enum InlineSelectionKind: Sendable {
    /// A `[[Name]]` wiki-link.
    case wikiLink
    /// A `![[Name]]` embedded-image reference.
    case imageEmbed
}

/// Snapshot of the inline token the caret is inside, delivered through
/// ``NativeTextViewWrapper/onInlineSelectionChange``.
public struct InlineSelectionState: Sendable {
    /// Whether the active token is a wiki-link or an image embed.
    public let kind: InlineSelectionKind
    /// Range and seed text of the active inline token.
    public let selection: WikiLinkSelection

    public init(kind: InlineSelectionKind, selection: WikiLinkSelection) {
        self.kind = kind
        self.selection = selection
    }
}

/// A keyboard command forwarded to an open inline preview (the `[[…]]` autocomplete)
/// via ``NativeTextViewWrapper/onInlinePreviewKey``. The embedder returns `true` to
/// consume the key (it drove its list), or `false` to let the editor handle it normally.
public enum InlinePreviewKey: Sendable {
    case moveUp, moveDown, confirm, confirmAndOpen, cancel
}

/// Request to replace an inline token's source with a new storage fragment.
///
/// Embedders push one of these into
/// ``NativeTextViewWrapper/pendingInlineReplacement`` to commit the result of
/// a rename / autocomplete UI. The engine applies the replacement, restores
/// the caret past it, and clears the binding.
public struct InlineReplacementRequest: Sendable {
    /// Stable identifier so the engine can detect already-applied requests
    /// across SwiftUI re-renders.
    public let id: UUID
    /// Document the replacement targets. Ignored if it doesn't match the
    /// editor's current `documentId` (prevents cross-document writes).
    public let documentId: String
    /// Inline-token range being replaced.
    public let selection: WikiLinkSelection
    /// New storage-form text, e.g. `"[[New Name|<id>]]"` or
    /// `"![[image-name]]"`.
    public let storageFragment: String
    /// `true` when the fragment is a `![[…]]` image embed and the engine
    /// should treat it as a standalone block.
    public let isImageEmbedMode: Bool

    public init(
        id: UUID = UUID(),
        documentId: String,
        selection: WikiLinkSelection,
        storageFragment: String,
        isImageEmbedMode: Bool
    ) {
        self.id = id
        self.documentId = documentId
        self.selection = selection
        self.storageFragment = storageFragment
        self.isImageEmbedMode = isImageEmbedMode
    }
}
