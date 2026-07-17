import AppKit
import Foundation
import Testing
@testable import MarkdownEngine

@Suite("mdnote presentation seam")
struct MdnotePresentationTests {
    private var fontName: String { NSFont.systemFont(ofSize: 15).fontName }

    @Test("mdnote body and H1-H6 use exact product metrics")
    func exactTypographyMetrics() throws {
        let styleSheet = MdnoteStyleSheet.default
        let configuration = styleSheet.editorConfiguration()
        let (_, bodyParagraph) = TextStylingService.makeBaseFontAndStyle(
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            configuration: configuration
        )

        #expect(bodyParagraph.minimumLineHeight == 27)
        #expect(bodyParagraph.maximumLineHeight == 27)
        let bodyOffset = TextStylingService.centeredBaselineOffset(
            font: NSFont(name: fontName, size: styleSheet.metrics.bodyFontSize) ?? .systemFont(ofSize: 15),
            lineHeight: bodyParagraph.minimumLineHeight,
            configuration: configuration
        )
        #expect(bodyOffset == 6)

        for level in 1...6 {
            let text = String(repeating: "#", count: level) + " Heading"
            let presentation = MarkdownPresentationResolver.resolve(
                text: text,
                fontName: fontName,
                fontSize: styleSheet.metrics.bodyFontSize,
                caretLocation: -1,
                wikiLinkIDProvider: { _ in nil },
                scopedRanges: nil,
                precomputedBlocks: nil,
                configuration: configuration
            )
            let contentLocation = level + 1
            let font = try #require(effectiveFont(in: presentation.styledRanges, at: contentLocation))
            let paragraph = try #require(effectiveParagraph(in: presentation.styledRanges, at: contentLocation))

            #expect(font.pointSize == styleSheet.metrics.headingFontSizes[level - 1])
            #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
            #expect(paragraph.minimumLineHeight == styleSheet.metrics.headingLineHeights[level - 1])
            #expect(paragraph.maximumLineHeight == styleSheet.metrics.headingLineHeights[level - 1])
            let expectedOffset = (
                styleSheet.metrics.headingLineHeights[level - 1]
                    - styleSheet.metrics.headingFontSizes[level - 1]
            ) / 2
            #expect(effectiveBaselineOffset(in: presentation.styledRanges, at: contentLocation) == expectedOffset)
        }
    }

    @Test("font-sized caret is centered inside fixed body and heading line boxes")
    func fontSizedCaretGeometry() {
        let indicator = CGRect(x: 12, y: 20, width: 2, height: 68)
        let body = CaretGeometry.fontSizedFrame(
            indicatorFrame: indicator,
            lineFrame: CGRect(x: 0, y: 20, width: 300, height: 27),
            fontSize: 15
        )
        let heading = CaretGeometry.fontSizedFrame(
            indicatorFrame: indicator,
            lineFrame: CGRect(x: 0, y: 20, width: 300, height: 68),
            fontSize: 34
        )

        #expect(body.height == 15)
        #expect(body.midY == 33.5)
        #expect(heading.height == 34)
        #expect(heading.midY == 54)
        #expect(body.origin.x == indicator.origin.x)
        #expect(heading.width == indicator.width)
    }

    @Test("theme colors flow through presentation without changing the source")
    func themeColorsAndSourceFidelity() throws {
        let headingColor = NSColor.systemPurple
        let source = "# Title\n\nBody"
        let styleSheet = MdnoteStyleSheet(theme: MdnoteTheme(headingText: headingColor))
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: -1,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )

        #expect(effectiveColor(in: presentation.styledRanges, at: 2) == headingColor)
        #expect(source == "# Title\n\nBody")
    }

    @Test("resolver projects existing semantic attributes into decorations and interactions")
    func semanticProjection() {
        let source = "- item\n- [x] task\n\n---\n\n> quote"
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: 15,
            caretLocation: -1,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: MdnoteStyleSheet.default.editorConfiguration()
        )

        #expect(presentation.decorations.contains { $0.kind == .bullet })
        #expect(presentation.decorations.contains { $0.kind == .taskCheckbox(isChecked: true) })
        #expect(presentation.decorations.contains { $0.kind == .horizontalRule })
        #expect(presentation.decorations.contains { $0.kind == .blockquote(level: 1) })
        #expect(presentation.interactionRegions.contains { $0.kind == .listPrefix })
        #expect(presentation.interactionRegions.contains { $0.kind == .taskCheckbox(isChecked: true) })
        #expect(presentation.invalidatedRanges == [NSRange(location: 0, length: (source as NSString).length)])
    }

    private func effectiveFont(in ranges: [StyledRange], at location: Int) -> NSFont? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let font = styledRange.attributes[.font] as? NSFont else {
                return result
            }
            return font
        }
    }

    private func effectiveParagraph(in ranges: [StyledRange], at location: Int) -> NSParagraphStyle? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let paragraph = styledRange.attributes[.paragraphStyle] as? NSParagraphStyle else {
                return result
            }
            return paragraph
        }
    }

    private func effectiveColor(in ranges: [StyledRange], at location: Int) -> NSColor? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let color = styledRange.attributes[.foregroundColor] as? NSColor else {
                return result
            }
            return color
        }
    }

    private func effectiveBaselineOffset(in ranges: [StyledRange], at location: Int) -> CGFloat {
        ranges.reduce(0) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let offset = styledRange.attributes[.baselineOffset] as? CGFloat else {
                return result
            }
            return offset
        }
    }
}
