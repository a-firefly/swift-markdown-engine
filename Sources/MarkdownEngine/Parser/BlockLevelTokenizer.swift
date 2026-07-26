//
//  BlockLevelTokenizer.swift
//  MarkdownEngine
//
//  Projects already-classified semantic blocks into MarkdownTokens for
//  interaction lookup and dedicated image/LaTeX rendering passes. Inline
//  tokens are projected separately from InlineNode values.
//

import Foundation

enum BlockLevelTokenizer {

    private static let dollar: unichar = 0x24
    private static let hash: unichar = 0x23
    private static let gt: unichar = 0x3E
    private static let space: unichar = 0x20
    private static let tab: unichar = 0x09
    private static let lf: unichar = 0x0A
    private static let cr: unichar = 0x0D

    private static func isWS(_ c: unichar) -> Bool { c == space || c == tab }

    /// Content end (excludes trailing CR/LF) and next-line start for the line at `start`.
    private static func line(in s: NSString, from start: Int) -> (contentEnd: Int, nextStart: Int) {
        let len = s.length
        var i = start
        while i < len, s.character(at: i) != lf, s.character(at: i) != cr { i += 1 }
        let contentEnd = i
        if i < len, s.character(at: i) == cr { i += 1 }
        if i < len, s.character(at: i) == lf { i += 1 }
        return (contentEnd, i)
    }

    /// Block-level tokens for one block substring, dispatched by its kind.
    static func tokens(for kind: BlockKind, in sub: NSString, registry: ExtensionRegistry = .empty) -> [MarkdownToken] {
        switch kind {
        case .fencedCode:  return codeBlock(in: sub)
        case .heading:     return heading(in: sub)
        case .blockquote:  return blockquote(in: sub)
        case .table:       return semanticTable(in: sub)
        case .blockLatex:  return blockLatex(in: sub)
        case .ext(let id): return extensionBlock(in: sub, id: id,
                                                 fence: registry.blockEntry(for: id)?.fence ?? "")
        case .paragraph, .list, .thematicBreak, .blank:
            return []
        }
    }

    // MARK: - Extension fenced block  (open fence line … closing fence line / EOF)

    private static func extensionBlock(in s: NSString, id: String, fence: String) -> [MarkdownToken] {
        let len = s.length
        guard len > 0 else { return [] }
        let afterOpenLine = line(in: s, from: 0).nextStart
        // Closing fence: the LAST line, when it starts with the fence (the
        // block parser guarantees no interior fence line).
        var closeStart = -1
        var closeEnd = -1
        if afterOpenLine < len, !fence.isEmpty {
            var lineStart = afterOpenLine
            while lineStart < len {
                let (contentEnd, next) = line(in: s, from: lineStart)
                if next >= len {
                    let text = s.substring(with: NSRange(location: lineStart, length: contentEnd - lineStart))
                    if text.hasPrefix(fence) { closeStart = lineStart; closeEnd = contentEnd }
                    break
                }
                if next <= lineStart { break }
                lineStart = next
            }
        }
        let contentEnd = closeStart >= 0 ? closeStart : len
        var markers = [NSRange(location: 0, length: afterOpenLine)]
        if closeStart >= 0 { markers.append(NSRange(location: closeStart, length: closeEnd - closeStart)) }
        return [MarkdownToken(
            kind: .extensionBlock(id),
            range: NSRange(location: 0, length: len),
            contentRange: NSRange(location: afterOpenLine, length: max(0, contentEnd - afterOpenLine)),
            markerRanges: markers)]
    }

    // MARK: - Heading

    private static func heading(in s: NSString) -> [MarkdownToken] {
        let len = s.length
        var i = 0
        while i < len, isWS(s.character(at: i)) { i += 1 }
        let hashStart = i
        while i < len, s.character(at: i) == hash { i += 1 }
        let hashEnd = i
        guard hashEnd > hashStart, hashEnd - hashStart <= 6,
              hashEnd < len, s.character(at: hashEnd) == space else { return [] }
        var contentStart = hashEnd
        while contentStart < len, s.character(at: contentStart) == space { contentStart += 1 }
        let lineEnd = line(in: s, from: 0).contentEnd
        let tokenRange = NSRange(location: hashStart, length: lineEnd - hashStart)
        let markers = [NSRange(location: hashStart, length: hashEnd - hashStart),
                       NSRange(location: hashEnd, length: 1)]
        let content = NSRange(location: contentStart, length: max(0, lineEnd - contentStart))
        return [MarkdownToken(kind: .heading, range: tokenRange, contentRange: content, markerRanges: markers)]
    }

    // MARK: - Blockquote

    private static func blockquote(in s: NSString) -> [MarkdownToken] {
        let len = s.length
        var tokens: [MarkdownToken] = []
        var lineStart = 0
        while lineStart < len {
            let (contentEnd, nextStart) = line(in: s, from: lineStart)
            var i = lineStart
            var indent = 0
            while i < contentEnd, indent < 3, isWS(s.character(at: i)) { i += 1; indent += 1 }
            let markerStart = i
            if i < contentEnd, s.character(at: i) == gt {
                while i < contentEnd, s.character(at: i) == gt {
                    i += 1
                    if i < contentEnd, isWS(s.character(at: i)) { i += 1 }
                }
                let markerEnd = i
                tokens.append(MarkdownToken(
                    kind: .blockquote,
                    range: NSRange(location: lineStart, length: contentEnd - lineStart),
                    contentRange: NSRange(location: markerEnd, length: contentEnd - markerEnd),
                    markerRanges: [NSRange(location: markerStart, length: markerEnd - markerStart)]))
            }
            if nextStart <= lineStart { break }
            lineStart = nextStart
        }
        return tokens
    }

    // MARK: - Fenced code

    private static func codeBlock(in s: NSString) -> [MarkdownToken] {
        guard s.length >= 3 else { return [] }
        let node = DocumentAST.codeBlock(
            in: NSRange(location: 0, length: s.length),
            text: s
        )
        guard let closingMarker = node.closingMarkerRange else {
            return []
        }
        return [MarkdownToken(
            kind: .codeBlock,
            range: NSRange(location: 0, length: NSMaxRange(closingMarker)),
            contentRange: node.contentRange,
            markerRanges: [node.openingLineRange, closingMarker])]
    }

    // MARK: - Table

    private static func semanticTable(in s: NSString) -> [MarkdownToken] {
        guard s.length > 0 else { return [] }
        let node = DocumentAST.table(
            in: NSRange(location: 0, length: s.length),
            text: s,
            scoped: false
        )
        return [MarkdownToken(
            kind: .table,
            range: node.presentationRange,
            contentRange: node.presentationRange,
            markerRanges: node.markerRanges
        )]
    }

    // MARK: - Block LaTeX

    private static func blockLatex(in s: NSString) -> [MarkdownToken] {
        let len = s.length
        var tokens: [MarkdownToken] = []
        var i = 0
        while i + 1 < len {
            if s.character(at: i) == dollar, s.character(at: i + 1) == dollar {
                if i > 0, s.character(at: i - 1) == dollar { i += 1; continue }   // (?<!\$)
                var j = i + 2
                var closeAt = -1
                while j + 1 < len {
                    if s.character(at: j) == dollar, s.character(at: j + 1) == dollar, j > i + 2 {
                        closeAt = j; break
                    }
                    j += 1
                }
                if closeAt >= 0 {
                    tokens.append(MarkdownToken(
                        kind: .blockLatex,
                        range: NSRange(location: i, length: (closeAt + 2) - i),
                        contentRange: NSRange(location: i + 2, length: closeAt - (i + 2)),
                        markerRanges: [NSRange(location: i, length: 2),
                                       NSRange(location: closeAt, length: 2)]))
                    i = closeAt + 2
                    continue
                }
            }
            i += 1
        }
        return tokens
    }
}
