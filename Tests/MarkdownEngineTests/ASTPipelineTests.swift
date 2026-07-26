//
//  ASTPipelineTests.swift
//  MarkdownEngineTests
//
//  End-to-end checks for the block parser, inline parser, and token projection.
//

import Foundation
import Testing
@testable import MarkdownEngine

@Suite("AST pipeline end-to-end")
struct ASTPipelineTests {

    @Test("fenced code blocks do not emit inline markup tokens")
    func fencedCodeIsOpaque() {
        let text = "```swift\n*not italic* `not code`\n```\n"
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: text)
        #expect(!tokens.isEmpty)
        #expect(tokens.allSatisfy { $0.kind == .codeBlock })
    }

    @Test("balanced URL parentheses remain inside one link token")
    func balancedLinkParentheses() {
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: "see [w](a(b)) end")
        let link = tokens.first { $0.kind == .link }
        #expect(link?.range == NSRange(location: 4, length: 9))
    }

    @Test("inline math does not cross code spans")
    func inlineMathDoesNotCrossCode() {
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: "the `$a` and `$b` vars")
        #expect(!tokens.contains { $0.kind == .inlineLatex })
        #expect(tokens.filter { $0.kind == .inlineCode }.count == 2)
    }

    @Test("block-level tokens are preserved (heading + emphasis in the title)")
    func headingPlusInline() {
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: "# Title *x*")
        #expect(tokens.contains { $0.kind == .heading })
        #expect(tokens.contains { $0.kind == .italic })
    }
}
