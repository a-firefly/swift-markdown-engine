import AppKit
import Foundation
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("mdnote AST tables")
struct MdnoteTableTests {
    @Test("AST preserves CRLF rows trimmed cells alignments and exact pipes")
    func semanticRanges() throws {
        let source = "| **名** | value |\r\n|:---:|---:|\r\n| 张三 | 1 |\r\n"
        let ns = source as NSString
        let node = try #require(tableNode(in: source))

        #expect(node.range == NSRange(location: 0, length: ns.length))
        #expect(node.presentationRange == NSRange(location: 0, length: ns.length - 2))
        #expect(node.header.range == ns.lineRange(for: NSRange(location: 0, length: 0)))
        #expect(node.header.cells.map(\.range) == [
            ns.range(of: "**名**"),
            ns.range(of: "value"),
        ])
        #expect(node.header.cells[0].inlines.contains { inline in
            guard case .emphasis(.bold, _, _, _) = inline else { return false }
            return true
        })
        #expect(node.separator.cells.allSatisfy { $0.inlines.isEmpty })
        #expect(node.alignments == [.center, .right])
        #expect(node.rows.count == 1)
        #expect(node.rows[0].cells.map { ns.substring(with: $0.range) } == ["张三", "1"])
        #expect(node.markerRanges.count == 9)
        #expect(node.markerRanges.allSatisfy {
            $0.length == 1 && ns.substring(with: $0) == "|"
        })
    }

    @Test("block token consumes TableNode presentation and marker ranges")
    func tokenProjection() throws {
        let source = "| a | b |\n|:---|---:|\n| 1 | 2 |\n"
        let node = try #require(tableNode(in: source))
        let token = try #require(
            MarkdownTokenizer.parseTokensViaAST(in: source).first { $0.kind == .table }
        )

        #expect(token.range == node.presentationRange)
        #expect(token.contentRange == node.presentationRange)
        #expect(token.markerRanges == node.markerRanges)
    }

    @Test("active source mutes only AST-projected pipe markers")
    func activeMarkers() throws {
        let source = "| a | b |\n|---|---|\n| 1 | 2 |"
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: source)
        let tableIndex = try #require(tokens.firstIndex { $0.kind == .table })
        let token = tokens[tableIndex]
        let font = NSFont.systemFont(ofSize: 15)
        let configuration = MdnoteStyleSheet.default.editorConfiguration()
        let context = MarkdownStyler.StylingContext(
            nsText: source as NSString,
            tokens: tokens,
            codeTokens: [],
            activeTokenIndices: [tableIndex],
            baseFont: font,
            layoutBridge: nil,
            baseDefaultLineHeight: 18,
            codeBackgroundColor: .windowBackgroundColor,
            latexMarkerFont: font,
            configuration: configuration,
            wikiLinkIDProvider: { _ in nil }
        )

        let styled = MarkdownStyler.styleTables(context)
        let mutedMarkers = styled.compactMap { item -> NSRange? in
            guard item.attributes[.foregroundColor] as? NSColor
                    == configuration.theme.mutedText,
                  item.range.length == 1 else { return nil }
            return item.range
        }
        #expect(mutedMarkers == token.markerRanges)
    }

    @Test("mdnote maps semantic table palette and geometry")
    func styleSheetMapping() {
        let theme = MdnoteTheme(
            tableText: .systemBlue,
            tableHeaderText: .systemPurple,
            tableBorder: .systemOrange,
            tableHeaderBackground: .systemYellow
        )
        let metrics = MdnoteMetrics(
            tableCellHorizontalPadding: 21,
            tableCellVerticalPadding: 9,
            tableBorderWidth: 2,
            tableMinimumColumnContentWidth: 24,
            tableParagraphSpacingFactor: 0.75
        )
        let table = MdnoteStyleSheet(theme: theme, metrics: metrics)
            .editorConfiguration().table

        #expect(table.textColor == .systemBlue)
        #expect(table.headerTextColor == .systemPurple)
        #expect(table.borderColor == .systemOrange)
        #expect(table.headerBackgroundColor == .systemYellow)
        #expect(table.cellHorizontalPadding == 21)
        #expect(table.cellVerticalPadding == 9)
        #expect(table.borderWidth == 2)
        #expect(table.minimumColumnContentWidth == 24)
        #expect(table.paragraphSpacingFactor == 0.75)
    }

    @Test("renderer consumes table padding metrics and caches each style separately")
    func rendererGeometry() throws {
        let source = "| tablemetric | b |\n|---|---|\n| 1 | 2 |"
        let parsed = try #require(MarkdownStyler.parseTableSource(source))
        let normal = configuration(horizontalPadding: 12, verticalPadding: 6)
        let spacious = configuration(horizontalPadding: 30, verticalPadding: 12)
        let first = try render(source, parsed: parsed, configuration: normal)
        let second = try render(source, parsed: parsed, configuration: spacious)
        let third = try render(source, parsed: parsed, configuration: spacious)

        #expect(second.image.size.width > first.image.size.width)
        #expect(second.image.size.height > first.image.size.height)
        #expect(second.rendered)
        #expect(!third.rendered)
    }

    @Test("HTML export consumes table cell ranges without reparsing rows")
    func htmlExport() {
        let source = "| 名称 | 值 |\r\n|:---|---:|\r\n| A&B | <1> |\r\n"
        #expect(MarkdownHTMLRenderer.html(from: source)
            == "<table><thead><tr><th>名称</th><th>值</th></tr></thead><tbody><tr><td>A&amp;B</td><td>&lt;1&gt;</td></tr></tbody></table>")
    }

    private func tableNode(in source: String) -> TableNode? {
        DocumentAST.parse(source).compactMap { block -> TableNode? in
            guard case .table(let node) = block else { return nil }
            return node
        }.first
    }

    private func configuration(
        horizontalPadding: CGFloat,
        verticalPadding: CGFloat
    ) -> MarkdownEditorConfiguration {
        MarkdownEditorConfiguration(table: TableStyle(
            cellHorizontalPadding: horizontalPadding,
            cellVerticalPadding: verticalPadding
        ))
    }

    private func render(
        _ source: String,
        parsed: MarkdownStyler.ParsedTable,
        configuration: MarkdownEditorConfiguration
    ) throws -> (image: NSImage, rendered: Bool) {
        let font = NSFont.systemFont(ofSize: 15)
        let context = MarkdownStyler.StylingContext(
            nsText: source as NSString,
            tokens: [],
            codeTokens: [],
            activeTokenIndices: [],
            baseFont: font,
            layoutBridge: nil,
            baseDefaultLineHeight: 18,
            codeBackgroundColor: .windowBackgroundColor,
            latexMarkerFont: font,
            configuration: configuration,
            wikiLinkIDProvider: { _ in nil }
        )
        let aqua = try #require(NSAppearance(named: .aqua))
        return MarkdownStyler.tableImage(
            for: source,
            parsed: parsed,
            ctx: context,
            appearance: aqua,
            availableWidth: 800
        )
    }
}
