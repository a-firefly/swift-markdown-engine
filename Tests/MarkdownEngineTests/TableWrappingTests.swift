//
//  TableWrappingTests.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 13.07.26.
//
//  Obsidian-style table layout: when a table's natural width exceeds the
//  available container width, columns share the available width and cell
//  text WRAPS onto multiple lines instead of growing the table sideways
//  (the horizontal-scroll overlay remains only for tables whose per-column
//  minimums genuinely don't fit).
//

import AppKit
import Foundation
import Testing
@testable import MarkdownEngine

@Suite("Table cell wrapping")
struct TableWrappingTests {

    private let wideSource = """
    | Rechtsform | Gründungskosten | Laufende Kosten |
    |---|---|---|
    | Einzelunternehmen (Kleingewerbe) | 20–60€ Gewerbeanmeldung, jeder Gesellschafter meldet einzeln an | ~0€, nur Steuerberater optional, dreihundert bis achthundert Euro |
    | GbR | Notar und Handelsregister etwa dreihundert bis fünfhundert Euro | Gesellschaftervertrag empfohlen, Anwalt fünfhundert bis eintausendfünfhundert |
    """

    private func render(
        _ source: String,
        availableWidth: CGFloat,
        layout: TableStyle.Layout = .naturalWidth
    ) throws -> NSImage {
        let parsed = try #require(MarkdownStyler.parseTableSource(source))
        let font = NSFont.systemFont(ofSize: 15)
        var configuration = MarkdownEditorConfiguration.default
        configuration.table.layout = layout
        var ctx = MarkdownStyler.StylingContext(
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
        ctx.scopeBounds = nil
        let aqua = try #require(NSAppearance(named: .aqua))
        return MarkdownStyler.tableImage(
            for: source, parsed: parsed, ctx: ctx,
            appearance: aqua, availableWidth: availableWidth
        ).image
    }

    @Test func wideTableWrapsToTheAvailableWidth() throws {
        let image = try render(wideSource, availableWidth: 650)
        #expect(image.size.width <= 650.5)
    }

    @Test func wrappingGrowsTheRowsInstead() throws {
        let narrowRender = try render(wideSource, availableWidth: 650)
        let wideRender = try render(wideSource, availableWidth: 4000)
        // Same content in less width must occupy more height (wrapped lines).
        #expect(narrowRender.size.height > wideRender.size.height + 10)
    }

    // W3C auto layout: columns never shrink below their longest unbreakable
    // word — when even those minimums don't fit, the table stays WIDER than
    // the container and the horizontal-scroll overlay takes over.
    @Test func manyColumnsFallBackToHorizontalScroll() throws {
        let source = """
        | Rechtsformvergleich | Gründungskostenaufstellung | Haftungsbeschränkung | Steuerberaterkosten | Handelsregistereintrag | Stammkapitalanforderung |
        |---|---|---|---|---|---|
        | Einzelunternehmen | Gewerbeanmeldung | unbeschränkt | optional | nein | keines |
        """
        let image = try render(source, availableWidth: 500)
        // The longest-word minimums of six columns can't fit in 500pt — the
        // table must stay wider and scroll horizontally, not crush the columns.
        #expect(image.size.width > 500.5)
    }

    @Test func columnsNeverShrinkBelowTheLongestWord() throws {
        let source = """
        | A | B |
        |---|---|
        | Donaudampfschifffahrtsgesellschaftskapitän | x |
        """
        let image = try render(source, availableWidth: 200)
        // The unbreakable word is wider than 200 — the table must exceed the
        // available width rather than break mid-word.
        #expect(image.size.width > 200.5)
    }

    @Test func smallTableKeepsItsNaturalWidth() throws {
        let source = "| a | b |\n|---|---|\n| 1 | 2 |"
        let image = try render(source, availableWidth: 650)
        // Far below the available width — no artificial stretching.
        #expect(image.size.width < 200)
    }

    @Test("正文表格铺满正文且与自然宽度布局分开缓存")
    func bodyWidthTablesFillTheContainer() throws {
        let source = "| 编号 | 内容 |\n|---|---|\n| 1 | 简短内容 |"
        let widths: [CGFloat] = [273.25, 650.0]
        for width in widths {
            let natural = try render(source, availableWidth: width)
            let body = try render(source, availableWidth: width, layout: .bodyWidth)
            #expect(natural.size.width < width)
            #expect(body.size.width == width)
            #expect(body !== natural)
        }
    }

    @Test("长说明分配更多宽度，阈值处仍保留列布局")
    func bodyWidthColumnsRespectTheReadabilityThreshold() throws {
        let naturalWidths: [CGFloat] = [18, 40, 1_500]
        let threshold: CGFloat = 110
        let widthsAtThreshold = try #require(MarkdownStyler.bodyWidthTableColumns(
            naturalWidths: naturalWidths, readableWidth: 30,
            availableWidth: threshold, columnSpacing: 16
        ))
        #expect(widthsAtThreshold == [18, 30, 30])
        #expect(MarkdownStyler.bodyWidthTableColumns(
            naturalWidths: naturalWidths, readableWidth: 30,
            availableWidth: threshold.nextDown, columnSpacing: 16
        ) == nil)

        let widthsAtNaturalTotal = try #require(MarkdownStyler.bodyWidthTableColumns(
            naturalWidths: naturalWidths, readableWidth: 30,
            availableWidth: 1_590, columnSpacing: 16
        ))
        #expect(widthsAtNaturalTotal == naturalWidths)

        let width: CGFloat = 500.25
        let widths = try #require(MarkdownStyler.bodyWidthTableColumns(
            naturalWidths: naturalWidths, readableWidth: 30,
            availableWidth: width, columnSpacing: 16
        ))
        #expect(widths[0] == 18)
        #expect(widths[1] == 40)
        #expect(widths[1] < widths[2])
        #expect(abs(widths.reduce(32, +) - width) < 0.0001)
    }

    @Test("无空格的长代码在列布局内换行")
    func bodyWidthTablesWrapUnbrokenText() throws {
        let cell = String(repeating: "LongIdentifier", count: 24)
        let source = "| 编号 | 说明 |\n|---|---|\n| 1 | `\(cell)` |"
        let short = try render(
            "| 编号 | 说明 |\n|---|---|\n| 1 | `LongIdentifier` |",
            availableWidth: 240, layout: .bodyWidth
        )
        let narrow = try render(source, availableWidth: 240, layout: .bodyWidth)
        let wide = try render(source, availableWidth: 900, layout: .bodyWidth)
        #expect(narrow.size.width == 240)
        #expect(narrow.size.height > wide.size.height)
        #expect(narrow.size.height > short.size.height * 2)
    }

    @Test("高表格可从可见区域绘制中段和末段")
    func bodyWidthTablesRenderClippedBands() throws {
        let header = "| 名称 | 内容 | 结果 | 备注 | 类型 | 状态 | 负责人 | 编号 |"
        let separator = "| --- | --- | --- | --- | --- | --- | --- | --- |"
        let row = "| 条目 | 第一行<br>第二行 | 较长内容 | 备注 | 示例 | 完成 | 开发团队 | 1 |"
        let source = ([header, separator] + Array(repeating: row, count: 120)).joined(separator: "\n")
        let image = try render(source, availableWidth: 266, layout: .bodyWidth)
        #expect(image.size.height > 40_000)
        let representation = try #require(image.representations.first as? BodyWidthTableImageRepresentation)

        for offset in [floor(image.size.height / 2), image.size.height - 160] {
            let bitmap = try #require(CGContext(
                data: nil, width: 266, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            bitmap.translateBy(x: 0, y: 160)
            bitmap.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
            representation.drawClipped(
                in: CGRect(x: 0, y: -offset, width: image.size.width, height: image.size.height),
                context: bitmap
            )
            let pixels = try #require(bitmap.makeImage()?.dataProvider?.data)
            #expect((pixels as Data).contains { $0 != 0 })
        }
        // 正文绘制不生成整张图的位图缓存。
        #expect(image.representations.count == 1)
        #expect(image.representations.first === representation)
    }

    @Test func differentAvailableWidthsRenderFreshImages() throws {
        let source = "| wrapcache | test |\n|---|---|\n| some fairly long sentence that needs wrapping in narrow layouts | x |"
        let parsed = try #require(MarkdownStyler.parseTableSource(source))
        let font = NSFont.systemFont(ofSize: 15)
        let ctx = MarkdownStyler.StylingContext(
            nsText: source as NSString,
            tokens: [], codeTokens: [], activeTokenIndices: [],
            baseFont: font, layoutBridge: nil, baseDefaultLineHeight: 18,
            codeBackgroundColor: .windowBackgroundColor, latexMarkerFont: font,
            configuration: .default, wikiLinkIDProvider: { _ in nil }
        )
        let aqua = try #require(NSAppearance(named: .aqua))

        let first = MarkdownStyler.tableImage(for: source, parsed: parsed, ctx: ctx, appearance: aqua, availableWidth: 300)
        let second = MarkdownStyler.tableImage(for: source, parsed: parsed, ctx: ctx, appearance: aqua, availableWidth: 900)
        let third = MarkdownStyler.tableImage(for: source, parsed: parsed, ctx: ctx, appearance: aqua, availableWidth: 300)

        #expect(first.rendered)
        #expect(second.rendered)          // width is part of the cache key
        #expect(!third.rendered)          // same width again → cache hit
        #expect(first.image.size.width != second.image.size.width)
    }
}
