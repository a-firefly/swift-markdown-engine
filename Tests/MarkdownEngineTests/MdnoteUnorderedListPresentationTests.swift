import AppKit
import Foundation
import Testing
@testable import MarkdownEngine

@Suite("mdnote unordered-list presentation")
struct MdnoteUnorderedListPresentationTests {
    private var fontName: String { NSFont.systemFont(ofSize: 15).fontName }

    @Test("AST decorations retain markers and exact product geometry")
    func presentationPipeline() throws {
        let source = "- first\n* second\n+ third"
        let styleSheet = MdnoteStyleSheet.default
        let blocks = DocumentAST.parse(source)
        let items = try #require(blocks.compactMap { block -> [ListItem]? in
            if case .list(_, let items) = block { return items }
            return nil
        }.first)

        #expect(items.map(\.marker) == [
            NSRange(location: 0, length: 1),
            NSRange(location: 8, length: 1),
            NSRange(location: 17, length: 1),
        ])
        #expect(items.map(\.contentRange) == [
            NSRange(location: 2, length: 5),
            NSRange(location: 10, length: 6),
            NSRange(location: 19, length: 5),
        ])

        let presentation = resolve(source, styleSheet: styleSheet)
        let expectedMarkers = Set(items.map(\.marker))
        let expectedPrefixes = Set(items.map {
            NSRange(
                location: $0.range.location,
                length: $0.contentRange.location - $0.range.location
            )
        })
        let bulletRanges = Set(presentation.decorations.compactMap {
            $0.kind == .bullet ? $0.range : nil
        })
        let interactionRanges = Set(presentation.interactionRegions.compactMap {
            $0.kind == .listPrefix ? $0.range : nil
        })
        let paragraph = try #require(effectiveParagraph(in: presentation.styledRanges, at: 0))
        let font = NSFont(name: fontName, size: styleSheet.metrics.bodyFontSize) ?? .systemFont(ofSize: 15)
        let expectedFirstLineIndent = ("  " as NSString).size(withAttributes: [.font: font]).width
        let expectedWrappedIndent = ("  • " as NSString).size(withAttributes: [.font: font]).width

        #expect(bulletRanges == expectedMarkers)
        #expect(interactionRanges == expectedPrefixes)
        #expect(paragraph.minimumLineHeight == 27)
        #expect(paragraph.maximumLineHeight == 27)
        #expect(abs(paragraph.firstLineHeadIndent - expectedFirstLineIndent) < 0.01)
        #expect(abs(paragraph.headIndent - expectedWrappedIndent) < 0.01)
        #expect(source == "- first\n* second\n+ third")
    }

    @Test("nested item respects source indentation and aligns wrapped lines")
    func nestedPresentation() throws {
        let source = "  - nested content"
        let styleSheet = MdnoteStyleSheet.default
        let presentation = resolve(source, styleSheet: styleSheet)
        let paragraph = try #require(effectiveParagraph(in: presentation.styledRanges, at: 0))
        let font = NSFont(name: fontName, size: styleSheet.metrics.bodyFontSize) ?? .systemFont(ofSize: 15)
        let expectedWrappedIndent = ("  • " as NSString).size(withAttributes: [.font: font]).width

        #expect(paragraph.minimumLineHeight == 27)
        #expect(paragraph.firstLineHeadIndent == 0)
        #expect(abs(paragraph.headIndent - expectedWrappedIndent) < 0.01)
        #expect(presentation.decorations.contains {
            $0.kind == .bullet && $0.range == NSRange(location: 2, length: 1)
        })
    }

    @Test("empty items render while text without marker spacing stays plain")
    func emptyAndPlainItems() {
        for source in ["- ", "* ", "+ "] {
            let presentation = resolve(source, styleSheet: .default)
            #expect(presentation.decorations.contains { $0.kind == .bullet })
        }

        let plain = resolve("-item", styleSheet: .default)
        #expect(!plain.decorations.contains { $0.kind == .bullet })
        #expect(!plain.interactionRegions.contains { $0.kind == .listPrefix })
    }

    @Test("caret in prefix reveals raw marker without losing list paragraph geometry")
    func activePrefixPresentation() throws {
        let styleSheet = MdnoteStyleSheet.default
        let presentation = MarkdownPresentationResolver.resolve(
            text: "- item",
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: 0,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )
        let paragraph = try #require(effectiveParagraph(in: presentation.styledRanges, at: 0))

        #expect(!presentation.decorations.contains { $0.kind == .bullet })
        #expect(presentation.interactionRegions.contains {
            $0 == InteractionRegion(
                kind: .listPrefix,
                range: NSRange(location: 0, length: 2)
            )
        })
        #expect(paragraph.minimumLineHeight == 27)
    }

    @Test("upstream list defaults retain level-based geometry")
    func upstreamDefaultsRemainCompatible() throws {
        let font = NSFont(name: fontName, size: 15) ?? .systemFont(ofSize: 15)
        let presentation = MarkdownPresentationResolver.resolve(
            text: "- item",
            fontName: fontName,
            fontSize: 15,
            caretLocation: -1,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: .default
        )
        let paragraph = try #require(effectiveParagraph(in: presentation.styledRanges, at: 0))
        let naturalLineHeight = ceil(font.ascender - font.descender + font.leading)

        #expect(paragraph.minimumLineHeight == naturalLineHeight + 2)
        #expect(paragraph.firstLineHeadIndent == 27.5)
    }

    @Test("mdnote bullet is larger and follows centered text baseline")
    func bulletGeometry() {
        let styleSheet = MdnoteStyleSheet.default
        let configuration = styleSheet.editorConfiguration()
        let sourceFont = NSFont.systemFont(ofSize: styleSheet.metrics.bodyFontSize)
        let bulletFont = BulletMarkerGeometry.font(
            sourceFont: sourceFont,
            pointSize: configuration.lists.bulletFontSize
        )
        let baselineOffset = TextStylingService.centeredBaselineOffset(
            font: sourceFont,
            lineHeight: styleSheet.metrics.bodyLineHeight,
            configuration: configuration
        )
        let origin = BulletMarkerGeometry.origin(
            markerX: 20,
            markerWidth: 6,
            bulletWidth: 10,
            baselineY: 30,
            baselineOffset: baselineOffset,
            sourceFont: sourceFont,
            bulletFont: bulletFont
        )
        let inkBounds = BulletMarkerGeometry.inkBounds(for: bulletFont)
        let renderedCenterY = origin.y + bulletFont.ascender - inkBounds.midY
        let expectedCenterY = 30
            - baselineOffset
            + (max(0, -sourceFont.descender) - max(0, sourceFont.ascender)) / 2

        #expect(bulletFont.pointSize == 30)
        #expect(origin.x == 18)
        #expect(abs(renderedCenterY - expectedCenterY) < 0.01)
    }

    @Test("rendering remains enabled when typing helpers are disabled")
    func renderingDoesNotDependOnInputHelpers() {
        var configuration = MdnoteStyleSheet.default.editorConfiguration()
        configuration.lists.helpersEnabled = false
        let presentation = MarkdownPresentationResolver.resolve(
            text: "- item",
            fontName: fontName,
            fontSize: 15,
            caretLocation: -1,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: configuration
        )

        #expect(presentation.decorations.contains {
            $0.kind == .bullet && $0.range == NSRange(location: 0, length: 1)
        })
    }

    @Test("scoped presentation invalidates only the edited list block")
    func scopedPresentation() {
        let source = "before\n\n- first\n- changed\n\nafter"
        let scope = NSRange(location: 8, length: 18)
        let styleSheet = MdnoteStyleSheet.default
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: NSMaxRange(scope),
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: [scope],
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )

        #expect(presentation.invalidatedRanges == [scope])
        #expect(presentation.decorations.count == 2)
        #expect(presentation.decorations.allSatisfy { $0.kind == .bullet })
        #expect(presentation.decorations.map(\.range) == [
            NSRange(location: 8, length: 1),
            NSRange(location: 16, length: 1),
        ])
        #expect(presentation.styledRanges.allSatisfy {
            NSIntersectionRange($0.range, scope).length > 0
        })
    }

    private func resolve(
        _ source: String,
        styleSheet: MdnoteStyleSheet
    ) -> MarkdownPresentation {
        MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: -1,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )
    }

    private func effectiveParagraph(
        in ranges: [StyledRange],
        at location: Int
    ) -> NSParagraphStyle? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let paragraph = styledRange.attributes[.paragraphStyle] as? NSParagraphStyle else {
                return result
            }
            return paragraph
        }
    }
}
