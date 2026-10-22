//
//  BlockParserTests.swift
//  MarkdownEngineTests
//
//  Exact block-structure checks. Every UTF-16 unit must belong to one block.
//

import Foundation
import Testing
@testable import MarkdownEngine

@Suite("Block parser")
struct BlockParserTests {

    private func b(_ kind: BlockKind, _ location: Int, _ length: Int) -> Block {
        Block(kind: kind, range: NSRange(location: location, length: length))
    }

    /// Sanity: the parsed blocks must tile `text` with no gaps or overlaps.
    private func assertTiles(_ text: String) {
        let blocks = BlockParser.parse(text)
        let total = (text as NSString).length
        guard total > 0 else { return }
        var cursor = 0
        for block in blocks {
            #expect(block.range.location == cursor, "gap/overlap before \(block)")
            cursor = NSMaxRange(block.range)
        }
        #expect(cursor == total, "blocks do not cover the whole string")
    }

    @Test("single line is one paragraph")
    func singleParagraph() {
        #expect(BlockParser.parse("hello world") == [b(.paragraph, 0, 11)])
    }

    @Test("blank line separates blocks and the result tiles the whole string")
    func blankSeparates() {
        let text = "a\n\nb"
        #expect(BlockParser.parse(text) == [b(.paragraph, 0, 2), b(.blank, 2, 1), b(.paragraph, 3, 1)])
        assertTiles(text)
    }

    @Test("consecutive plain lines merge into one paragraph")
    func mergedParagraph() {
        #expect(BlockParser.parse("a\nb\nc") == [b(.paragraph, 0, 5)])
    }

    @Test("ATX heading is its own block")
    func heading() {
        let text = "# Title\n\nbody"
        #expect(BlockParser.parse(text) == [b(.heading, 0, 8), b(.blank, 8, 1), b(.paragraph, 9, 4)])
        assertTiles(text)
    }

    @Test("thematic break is its own block")
    func thematicBreak() {
        let text = "a\n\n---\n\nb"
        #expect(BlockParser.parse(text) == [
            b(.paragraph, 0, 2), b(.blank, 2, 1), b(.thematicBreak, 3, 4), b(.blank, 7, 1), b(.paragraph, 8, 1),
        ])
        assertTiles(text)
    }

    @Test("fenced code block is a single opaque block")
    func fencedCode() {
        #expect(BlockParser.parse("```\ncode\n```\n") == [b(.fencedCode, 0, 13)])
    }

    @Test("未闭合 fence 延续本地 AST 的不透明代码块语义")
    func unclosedFenceRemainsOpaque() {
        let text = "```\n\n|a|b|\n|-|-|\n|1|2|\n\n---\n\n$$x$$\n\n[l](u)"
        #expect(BlockParser.parse(text) == [b(.fencedCode, 0, (text as NSString).length)])
        #expect(BlockParser.parse("a\n```swift") == [b(.paragraph, 0, 2), b(.fencedCode, 2, 8)])
        assertTiles(text)
    }

    @Test("a closed fence below an unclosed opener pairs with it")
    func fencePairing() {
        // The first ``` pairs with the next fence line — CommonMark pairing —
        // so this is one code block followed by a paragraph.
        let text = "```\ncode\n```\ntail"
        #expect(BlockParser.parse(text) == [b(.fencedCode, 0, 13), b(.paragraph, 13, 4)])
        assertTiles(text)
    }

    @Test("consecutive blockquote lines form one block, ended by a non-quote line")
    func blockquote() {
        let text = "> a\n> b\nc"
        #expect(BlockParser.parse(text) == [b(.blockquote, 0, 8), b(.paragraph, 8, 1)])
        assertTiles(text)
    }
}
