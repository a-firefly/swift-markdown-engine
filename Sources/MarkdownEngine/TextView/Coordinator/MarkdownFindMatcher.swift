//
//  MarkdownFindMatcher.swift
//  MarkdownEngine
//
//  Search semantics shared by find and replace. Matches are kept in text-storage
//  coordinates so the coordinator can highlight and edit them directly.
//

import Foundation

struct MarkdownFindBackgroundRun {
    let range: NSRange
    let value: Any?
}

struct MarkdownFindOptions: Equatable {
    var matchesCase = false
    var matchesWholeWord = false

    init(matchesCase: Bool = false, matchesWholeWord: Bool = false) {
        self.matchesCase = matchesCase
        self.matchesWholeWord = matchesWholeWord
    }

    init(userInfo: [AnyHashable: Any]) {
        matchesCase = userInfo["matchesCase"] as? Bool ?? false
        matchesWholeWord = userInfo["matchesWholeWord"] as? Bool ?? false
    }
}

struct ActiveMarkdownFindRequest {
    let query: String
    let options: MarkdownFindOptions
    var currentIndex: Int
    let requestID: UUID?
    var preferredLocation: Int?
}

enum MarkdownFindMatcher {
    static func matches(
        query: String,
        in text: NSString,
        excluding excludedRanges: [NSRange],
        options: MarkdownFindOptions
    ) -> [NSRange] {
        guard !query.isEmpty, text.length > 0 else { return [] }

        let excluded = mergedValidRanges(excludedRanges, documentLength: text.length)
        let comparisonOptions: NSString.CompareOptions = options.matchesCase ? [] : [.caseInsensitive]
        var matches: [NSRange] = []
        var searchStart = 0

        while searchStart < text.length {
            let searchRange = NSRange(location: searchStart, length: text.length - searchStart)
            let candidate = text.range(of: query, options: comparisonOptions, range: searchRange)
            guard candidate.location != NSNotFound else { break }

            if !intersects(candidate, any: excluded),
               (!options.matchesWholeWord || isWholeWord(candidate, in: text)) {
                matches.append(candidate)
            }
            searchStart = NSMaxRange(candidate)
        }

        return matches
    }

    /// Markdown markers, link destinations, and rendered-only nodes do not
    /// participate in visible-text search. A query that crosses one of these
    /// hidden ranges is rejected rather than replacing syntax accidentally.
    static func excludedRanges(
        from tokens: [MarkdownToken],
        documentLength: Int
    ) -> [NSRange] {
        var ranges: [NSRange] = []

        for token in tokens {
            switch token.kind {
            case .imageEmbed, .imageLink, .inlineLatex, .blockLatex:
                ranges.append(token.range)
            case .link:
                ranges.append(contentsOf: portionsOutsideContent(of: token))
            default:
                ranges.append(contentsOf: token.markerRanges)
            }
        }

        return mergedValidRanges(ranges, documentLength: documentLength)
    }

    static func replacement(
        _ replacement: String,
        preservingCaseOf matchedText: String,
        enabled: Bool
    ) -> String {
        guard enabled, !matchedText.isEmpty, !replacement.isEmpty else {
            return replacement
        }

        let lowercasedMatch = matchedText.lowercased()
        let uppercasedMatch = matchedText.uppercased()
        if lowercasedMatch != uppercasedMatch {
            if matchedText == lowercasedMatch {
                return replacement.lowercased()
            }
            if matchedText == uppercasedMatch {
                return replacement.uppercased()
            }

            let titlecasedMatch = uppercaseFirstCharacter(of: lowercasedMatch)
            if matchedText == titlecasedMatch {
                return uppercaseFirstCharacter(of: replacement.lowercased())
            }
        }

        return replacement
    }

    private static func portionsOutsideContent(of token: MarkdownToken) -> [NSRange] {
        let tokenStart = token.range.location
        let tokenEnd = NSMaxRange(token.range)
        let contentStart = max(tokenStart, token.contentRange.location)
        let contentEnd = min(tokenEnd, NSMaxRange(token.contentRange))
        guard contentStart <= contentEnd else { return [token.range] }

        var ranges: [NSRange] = []
        if contentStart > tokenStart {
            ranges.append(NSRange(location: tokenStart, length: contentStart - tokenStart))
        }
        if contentEnd < tokenEnd {
            ranges.append(NSRange(location: contentEnd, length: tokenEnd - contentEnd))
        }
        return ranges
    }

    private static func isWholeWord(_ range: NSRange, in text: NSString) -> Bool {
        let hasWordBefore = range.location > 0 && isWordCharacter(at: range.location - 1, in: text)
        let end = NSMaxRange(range)
        let hasWordAfter = end < text.length && isWordCharacter(at: end, in: text)
        return !hasWordBefore && !hasWordAfter
    }

    private static func isWordCharacter(at utf16Offset: Int, in text: NSString) -> Bool {
        guard utf16Offset >= 0, utf16Offset < text.length else { return false }
        let composedRange = text.rangeOfComposedCharacterSequence(at: utf16Offset)
        let character = text.substring(with: composedRange)
        return character.unicodeScalars.contains { scalar in
            CharacterSet.letters.contains(scalar)
                || CharacterSet.decimalDigits.contains(scalar)
                || CharacterSet.nonBaseCharacters.contains(scalar)
                || CharacterSet(charactersIn: "_").contains(scalar)
        }
    }

    private static func intersects(_ range: NSRange, any excludedRanges: [NSRange]) -> Bool {
        for excluded in excludedRanges {
            if excluded.location >= NSMaxRange(range) { return false }
            if NSIntersectionRange(range, excluded).length > 0 { return true }
        }
        return false
    }

    private static func mergedValidRanges(
        _ ranges: [NSRange],
        documentLength: Int
    ) -> [NSRange] {
        let valid = ranges
            .filter {
                $0.location != NSNotFound
                    && $0.location >= 0
                    && $0.length > 0
                    && NSMaxRange($0) <= documentLength
            }
            .sorted {
                $0.location == $1.location ? $0.length < $1.length : $0.location < $1.location
            }
        guard var current = valid.first else { return [] }

        var merged: [NSRange] = []
        for range in valid.dropFirst() {
            if range.location <= NSMaxRange(current) {
                current.length = max(NSMaxRange(current), NSMaxRange(range)) - current.location
            } else {
                merged.append(current)
                current = range
            }
        }
        merged.append(current)
        return merged
    }

    private static func uppercaseFirstCharacter(of value: String) -> String {
        guard let first = value.first else { return value }
        return first.uppercased() + value.dropFirst()
    }
}
