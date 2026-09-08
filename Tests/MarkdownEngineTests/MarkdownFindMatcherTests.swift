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
