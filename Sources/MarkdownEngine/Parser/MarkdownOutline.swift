//
//  MarkdownOutline.swift
//  MarkdownEngine
//
//  Public, immutable outline values plus the parser-facing projection that
//  derives them from the live editor's existing heading and inline tokens.
//

import Foundation

/// A document-scoped, revision-bound destination for one Markdown heading.
///
/// The location uses the editor display text's UTF-16 coordinate space. It is
/// intentionally ephemeral: embedders may retain and return it to the same
/// editor, but must not persist it or use it after the outline revision changes.
public struct MarkdownOutlineAnchor: Hashable, Sendable {
    public let documentID: String
    public let revision: UInt64
    public let utf16Location: Int

    public init(
        documentID: String,
        revision: UInt64,
        utf16Location: Int
    ) {
        self.documentID = documentID
        self.revision = revision
        self.utf16Location = utf16Location
    }
}

/// One ATX H1-H6 heading projected for an embedder-owned outline UI.
public struct MarkdownOutlineItem: Identifiable, Equatable, Sendable {
    public let id: MarkdownOutlineAnchor
    public let level: Int
    public let title: String
    public let fullRange: NSRange
    public let contentRange: NSRange

    public init(
        id: MarkdownOutlineAnchor,
        level: Int,
        title: String,
        fullRange: NSRange,
        contentRange: NSRange
    ) {
        self.id = id
        self.level = level
        self.title = title
        self.fullRange = fullRange
        self.contentRange = contentRange
    }
}

/// The complete outline for one live editor document revision.
public struct MarkdownOutlineSnapshot: Equatable, Sendable {
    public let documentID: String
    public let revision: UInt64
    public let items: [MarkdownOutlineItem]

    public init(
        documentID: String,
        revision: UInt64,
        items: [MarkdownOutlineItem]
    ) {
        self.documentID = documentID
        self.revision = revision
        self.items = items
    }
}

/// A one-shot request to reveal a heading without moving the editor selection.
public struct MarkdownEditorScrollRequest: Equatable, Sendable {
    public let id: UUID
    public let anchor: MarkdownOutlineAnchor
    public let topPadding: CGFloat
    public let animated: Bool

    public init(
        id: UUID = UUID(),
        anchor: MarkdownOutlineAnchor,
        topPadding: CGFloat = 0,
        animated: Bool = true
    ) {
        self.id = id
        self.anchor = anchor
        self.topPadding = topPadding
        self.animated = animated
    }
}

/// Revision-independent projection used to decide whether a public snapshot
/// actually changed. Keeping it internal prevents embedders from manufacturing
/// parser results while still giving the coordinator a cheap equality key.
struct MarkdownOutlineEntry: Equatable {
    let level: Int
    let title: String
    let fullRange: NSRange
    let contentRange: NSRange
}

enum MarkdownOutlineProjection {
    /// Projects headings from the token stream already produced for `text`.
    ///
    /// Heading blocks emit their block token before any contained inline
    /// tokens, so the inner scan is linear across heading content rather than
    /// reparsing Markdown or walking the complete token list per heading.
    static func entries(
        in text: String,
        tokens: [MarkdownToken]
    ) -> [MarkdownOutlineEntry] {
        let source = text as NSString
        var result: [MarkdownOutlineEntry] = []
        result.reserveCapacity(tokens.count / 8)

        for (index, heading) in tokens.enumerated()
        where heading.kind == .heading {
            guard let marker = heading.markerRanges.first,
                  (1...6).contains(marker.length),
                  valid(heading.range, in: source),
                  valid(heading.contentRange, in: source) else {
                continue
            }

            let contentEnd = NSMaxRange(heading.contentRange)
            var inlineTokens: [MarkdownToken] = []
            var next = index + 1
            while next < tokens.count,
                  tokens[next].range.location < contentEnd {
                let token = tokens[next]
                if token.range.location >= heading.contentRange.location,
                   NSMaxRange(token.range) <= contentEnd {
                    inlineTokens.append(token)
                }
                next += 1
            }

            result.append(MarkdownOutlineEntry(
                level: marker.length,
                title: visibleTitle(
                    in: source,
                    contentRange: heading.contentRange,
                    inlineTokens: inlineTokens
                ),
                fullRange: heading.range,
                contentRange: heading.contentRange
            ))
        }
        return result
    }

    private static func visibleTitle(
        in source: NSString,
        contentRange: NSRange,
        inlineTokens: [MarkdownToken]
    ) -> String {
        guard contentRange.length > 0 else { return "无标题" }
        var visible = [Bool](repeating: true, count: contentRange.length)

        func hide(_ absoluteRange: NSRange) {
            let intersection = NSIntersectionRange(
                absoluteRange,
                contentRange
            )
            guard intersection.length > 0 else { return }
            let lower = intersection.location - contentRange.location
            let upper = lower + intersection.length
            for index in lower..<upper {
                visible[index] = false
            }
        }

        for token in inlineTokens {
            switch token.kind {
            case .link, .wikiLink, .inlineCode, .inlineLatex,
                 .imageEmbed, .imageLink:
                let prefixLength = max(
                    0,
                    token.contentRange.location - token.range.location
                )
                hide(NSRange(
                    location: token.range.location,
                    length: prefixLength
                ))
                let suffixStart = NSMaxRange(token.contentRange)
                hide(NSRange(
                    location: suffixStart,
                    length: max(0, NSMaxRange(token.range) - suffixStart)
                ))
            case .italic, .boldItalic, .bold, .backslashEscape,
                 .extensionSpan:
                token.markerRanges.forEach(hide)
            case .heading, .blockquote, .codeBlock, .blockLatex,
                 .table, .extensionBlock:
                break
            }
        }

        var units = [unichar](repeating: 0, count: contentRange.length)
        source.getCharacters(&units, range: contentRange)
        let filtered = units.enumerated().compactMap { index, unit in
            visible[index] ? unit : nil
        }
        let projected = String(decoding: filtered, as: UTF16.self)
        let normalized = projected
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return normalized.isEmpty ? "无标题" : normalized
    }

    private static func valid(
        _ range: NSRange,
        in source: NSString
    ) -> Bool {
        range.location != NSNotFound
            && range.location >= 0
            && range.length >= 0
            && NSMaxRange(range) <= source.length
    }
}

struct MarkdownOutlinePublisher {
    private(set) var snapshot: MarkdownOutlineSnapshot?
    private var documentID: String?
    private var revision: UInt64 = 0
    private var entries: [MarkdownOutlineEntry] = []

    mutating func update(
        documentID newDocumentID: String,
        entries newEntries: [MarkdownOutlineEntry]
    ) -> MarkdownOutlineSnapshot? {
        if documentID != newDocumentID {
            documentID = newDocumentID
            revision = 0
            entries = []
            snapshot = nil
        }
        guard snapshot == nil || entries != newEntries else { return nil }

        revision &+= 1
        if revision == 0 {
            revision = 1
        }
        entries = newEntries
        let items = newEntries.map { entry in
            MarkdownOutlineItem(
                id: MarkdownOutlineAnchor(
                    documentID: newDocumentID,
                    revision: revision,
                    utf16Location: entry.fullRange.location
                ),
                level: entry.level,
                title: entry.title,
                fullRange: entry.fullRange,
                contentRange: entry.contentRange
            )
        }
        let next = MarkdownOutlineSnapshot(
            documentID: newDocumentID,
            revision: revision,
            items: items
        )
        snapshot = next
        return next
    }
}
