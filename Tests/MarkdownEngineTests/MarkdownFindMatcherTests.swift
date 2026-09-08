import Foundation
import Testing
@testable import MarkdownEngine

@Suite("Markdown visible-text find matcher")
struct MarkdownFindMatcherTests {
    @Test("default matching ignores case but keeps diacritics significant")
    func caseAndDiacriticDefaults() {
        let text = "Alpha alpha ALPHA résumé resume" as NSString

        #expect(matches("alpha", in: text).count == 3)
        #expect(matches("resume", in: text).count == 1)
        #expect(
            matches(
                "Alpha",
                in: text,
                options: MarkdownFindOptions(matchesCase: true)
            ).count == 1
        )
    }

    @Test("canonical Unicode equivalents match")
    func canonicalEquivalence() {
        let text = "Café Cafe\u{301}" as NSString
        #expect(matches("Café", in: text).count == 2)
    }

    @Test("match ranges use UTF-16 coordinates")
    func emojiRangesUseUTF16Coordinates() {
        let ranges = matches("😀", in: "a😀中😀" as NSString)

        #expect(ranges == [
            NSRange(location: 1, length: 2),
            NSRange(location: 4, length: 2),
        ])
    }

    @Test("whole-word boundaries support Latin, underscore, and CJK")
    func wholeWordBoundaries() {
        let options = MarkdownFindOptions(matchesWholeWord: true)
        let text = "cat scatter cat_1 猫 猫咪" as NSString

        #expect(matches("cat", in: text, options: options).count == 1)
        #expect(matches("猫", in: text, options: options).count == 1)
    }

    @Test("hidden Markdown syntax and destinations are excluded")
    func excludesHiddenMarkdown() {
        let source = "# alpha **alpha** [alpha](https://alpha.test) ![alpha](alpha.png) $alpha+1$"
        let text = source as NSString
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: source)
        let excluded = MarkdownFindMatcher.excludedRanges(
            from: tokens,
            documentLength: text.length
        )

        #expect(
            MarkdownFindMatcher.matches(
                query: "alpha",
                in: text,
                excluding: excluded,
                options: MarkdownFindOptions()
            ).count == 3
        )
        #expect(
            MarkdownFindMatcher.matches(
                query: "https",
                in: text,
                excluding: excluded,
                options: MarkdownFindOptions()
            ).isEmpty
        )
        #expect(
            MarkdownFindMatcher.matches(
                query: "**",
                in: text,
                excluding: excluded,
                options: MarkdownFindOptions()
            ).isEmpty
        )
    }

    @Test("matches never cross an excluded syntax range")
    func doesNotCrossSyntax() {
        let text = "one**two" as NSString
        let excluded = [NSRange(location: 3, length: 2)]
        let found = MarkdownFindMatcher.matches(
            query: "one**two",
            in: text,
            excluding: excluded,
            options: MarkdownFindOptions()
        )
        #expect(found.isEmpty)
    }

    @Test("preserve-case recognizes lowercase, uppercase, and initial capital")
    func preserveCase() {
        #expect(
            MarkdownFindMatcher.replacement("World", preservingCaseOf: "hello", enabled: true)
                == "world"
        )
        #expect(
            MarkdownFindMatcher.replacement("World", preservingCaseOf: "HELLO", enabled: true)
                == "WORLD"
        )
        #expect(
            MarkdownFindMatcher.replacement("WORLD", preservingCaseOf: "Hello", enabled: true)
                == "World"
        )
        #expect(
            MarkdownFindMatcher.replacement("World", preservingCaseOf: "hELLo", enabled: true)
                == "World"
        )
        #expect(
            MarkdownFindMatcher.replacement("World", preservingCaseOf: "hello", enabled: false)
                == "World"
        )
    }

    @Test("200k UTF-16 and 10k matches stay within the query budget")
    func largeMixedDocumentPerformanceFixture() {
        let visibleChunk = "needle 中文 😀 "
        var source = String(repeating: visibleChunk, count: 10_000)
        let minimumLength = 200_000
        let currentLength = (source as NSString).length
        if currentLength < minimumLength {
            source += String(repeating: "填", count: minimumLength - currentLength)
        }
        source += "\n[链接](https://needle.invalid) ![图片](needle.png) [[维基|opaque-id]]\n"

        let text = source as NSString
        // The editor parses while loading/styling the document. Query latency
        // therefore measures filtering and matching against that stable token snapshot.
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: source)
        let clock = ContinuousClock()
        let startedAt = clock.now
        let excluded = MarkdownFindMatcher.excludedRanges(
            from: tokens,
            documentLength: text.length
        )
        let ranges = MarkdownFindMatcher.matches(
            query: "needle",
            in: text,
            excluding: excluded,
            options: MarkdownFindOptions()
        )
        let elapsed = startedAt.duration(to: clock.now)

        #expect(text.length >= minimumLength)
        #expect(ranges.count == 10_000)
        #expect(elapsed < .milliseconds(150))
    }

    private func matches(
        _ query: String,
        in text: NSString,
        options: MarkdownFindOptions = MarkdownFindOptions()
    ) -> [NSRange] {
        MarkdownFindMatcher.matches(
            query: query,
            in: text,
            excluding: [],
            options: options
        )
    }
}
