//
//  TableCellSourceTests.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 18.08.26.
//
//  What a GFM row can and cannot hold: the delimiter is escapable, and `<br>`
//  is the only line break a cell has — a row IS one source line.
//

import AppKit
import Testing
@testable import MarkdownEngine

@Suite("Table cell source")
@MainActor
struct TableCellSourceTests {

    // MARK: - Escaped delimiters

    @Test func escapedPipeKeepsTheRowInOneCell() throws {
        let source = """
        | Statement | Verdict |
        |---|---|
        | `P(k)` does not depend on `z̄` | **TRUE**. `Var[x(1) \\| z(1:3)]`-style claims go by *index* |
        """
        let parsed = try #require(MarkdownStyler.parseTableSource(source))
        let row = try #require(parsed.rows.first)
        #expect(row.count == 2)
        // Everything past the first `\|` used to be dropped on the floor.
        #expect(row[1].hasSuffix("by *index*"))
        // …and the escape resolves to the literal character GFM promises.
        #expect(row[1].contains("Var[x(1) | z(1:3)]"))
        #expect(!row[1].contains("\\|"))
    }

    @Test("表格 AST 转义竖线保留原始 UTF-16 范围")
    func escapedPipeKeepsSourceRanges() throws {
        let source = "| 甲 | 乙 |\n|---|---|\n| 中文 \\| 内容 | 末尾 |"
        let ns = source as NSString
        let table = DocumentAST.table(in: NSRange(location: 0, length: ns.length), text: ns)
        let row = try #require(table.rows.first)
        #expect(row.cells.count == 2)
        #expect(row.markerRanges.count == 3)
        #expect(ns.substring(with: row.cells[0].range) == "中文 \\| 内容")
        #expect(ns.substring(with: row.cells[1].range) == "末尾")
        #expect(source == ns as String)
    }

    @Test("偶数个反斜线后的竖线仍是表格边界")
    func evenBackslashesKeepDelimiter() throws {
        let source = "| A | B |\n|---|---|\n| left \\\\| right |"
        let ns = source as NSString
        let table = DocumentAST.table(in: NSRange(location: 0, length: ns.length), text: ns)
        let row = try #require(table.rows.first)
        #expect(row.cells.count == 2)
        #expect(row.markerRanges.count == 3)
        #expect(ns.substring(with: row.cells[0].range) == "left \\\\")
        #expect(ns.substring(with: row.cells[1].range) == "right")
    }

    @Test("共同长表头不能让不同行内容的表格哈希集中碰撞")
    func tableHashesIncludeContentAfterLongSharedHeader() {
        let header = "| 编号 | 模块 | 类型 | 职责 | 备注 | 状态 | 输入 | 输出 |\n|---|---|---|---|---|---|---|---|\n"
        let sources = (1_000..<1_256).map {
            header + "| \($0) | 引擎 | AST | 布局 | 基线 | 完成 | 原文 | 视图 |"
        }
        let cacheHashes = Set(sources.map { MarkdownStyler.TableSourceKey($0).hashValue })
        #expect(cacheHashes.count == sources.count)
        let contentHashes = Set(sources.map { MarkdownStyler.stableTableContentHash(for: $0) })
        let sourceIDs = Set(sources.map { MarkdownStyler.stableTableSourceID(for: $0, occurrenceIndex: 0) })
        #expect(contentHashes.count == sources.count)
        #expect(sourceIDs.count == sources.count)
    }

    @Test("表格元数据缓存不能合并 UTF-16 长度不同的规范等价源码")
    func metadataCacheKeepsExactSourceIdentity() throws {
        let composed = "| \u{00e9} | B |\n|---|---|\n| value | tail |"
        let decomposed = "| e\u{0301} | B |\n|---|---|\n| value | tail |"
        #expect(composed == decomposed)
        #expect((composed as NSString).length != (decomposed as NSString).length)
        _ = MarkdownStyler.tableMeta(for: composed)
        let actual = MarkdownStyler.tableMeta(for: decomposed)
        let expected = try #require(MarkdownStyler.parseTableSource(decomposed))
        #expect(actual.parsed?.markerRanges == expected.markerRanges)
        #expect(actual.hash == MarkdownStyler.stableTableContentHash(for: decomposed))
        #expect(MarkdownStyler.stableTableContentHash(for: composed) != actual.hash)
        #expect(MarkdownStyler.stableTableSourceID(for: composed, occurrenceIndex: 0)
            != MarkdownStyler.stableTableSourceID(for: decomposed, occurrenceIndex: 0))
    }

    // MARK: - In-cell line breaks

    @Test func brRendersAsALineBreakInsteadOfLiteralText() {
        let cell = MarkdownStyler.formattedCellString(
            "first<br>second",
            baseFont: .systemFont(ofSize: 15),
            header: false,
            theme: MarkdownEditorConfiguration.default.theme,
            codeBackgroundColor: .windowBackgroundColor,
            latex: NoOpLatexRenderer()
        )
        #expect(cell.string == "first\nsecond")
    }

    @Test func aCellBrokenByBrMakesItsRowTaller() throws {
        func height(_ source: String) throws -> CGFloat {
            let parsed = try #require(MarkdownStyler.parseTableSource(source))
            let font = NSFont.systemFont(ofSize: 15)
            var ctx = MarkdownStyler.StylingContext(
                nsText: source as NSString,
                tokens: [], codeTokens: [], activeTokenIndices: [],
                baseFont: font, layoutBridge: nil, baseDefaultLineHeight: 18,
                codeBackgroundColor: .windowBackgroundColor, latexMarkerFont: font,
                configuration: .default, wikiLinkIDProvider: { _ in nil }
            )
            ctx.scopeBounds = nil
            let aqua = try #require(NSAppearance(named: .aqua))
            return MarkdownStyler.tableImage(
                for: source, parsed: parsed, ctx: ctx, appearance: aqua, availableWidth: 650
            ).image.size.height
        }
        let flat = try height("| A | B |\n|---|---|\n| one | two |")
        let broken = try height("| A | B |\n|---|---|\n| one | two<br>three |")
        #expect(broken > flat + 5)
    }

    // MARK: - Return inside a row

    private func textView(_ text: String) -> NSTextView {
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        tv.string = text
        return tv
    }

    @Test func returnInsideARowInsertsABreakInsteadOfSplittingIt() throws {
        let source = "| A | B |\n|---|---|\n| one | two |"
        let tv = textView(source)
        let tables = MarkdownTokenizer.parseTokensViaAST(in: source).filter { $0.kind == .table }
        let caret = (source as NSString).range(of: "two").upperBound

        let handled = MarkdownInputHandler.handleTableCellNewline(
            textView: tv,
            affectedCharRange: NSRange(location: caret, length: 0),
            replacementString: "\n",
            tableTokens: tables
        )
        #expect(handled)
        #expect(tv.string == "| A | B |\n|---|---|\n| one | two<br> |")
        #expect(tv.selectedRange().location == caret + 4)
    }

    /// The table's outer edges stay a plain newline — otherwise a table that
    /// reaches the end of the document has no way out.
    @Test func returnAtTheTableEdgesStaysANormalNewline() {
        let source = "| A | B |\n|---|---|\n| one | two |"
        let tables = MarkdownTokenizer.parseTokensViaAST(in: source).filter { $0.kind == .table }
        for caret in [0, (source as NSString).length] {
            let tv = textView(source)
            let handled = MarkdownInputHandler.handleTableCellNewline(
                textView: tv,
                affectedCharRange: NSRange(location: caret, length: 0),
                replacementString: "\n",
                tableTokens: tables
            )
            #expect(!handled)
            #expect(tv.string == source)
        }
    }

    @Test func returnOutsideAnyTableIsUntouched() {
        let source = "just prose\n\n| A | B |\n|---|---|\n| one | two |"
        let tv = textView(source)
        let tables = MarkdownTokenizer.parseTokensViaAST(in: source).filter { $0.kind == .table }
        let handled = MarkdownInputHandler.handleTableCellNewline(
            textView: tv,
            affectedCharRange: NSRange(location: 4, length: 0),
            replacementString: "\n",
            tableTokens: tables
        )
        #expect(!handled)
        #expect(tv.string == source)
    }
}
