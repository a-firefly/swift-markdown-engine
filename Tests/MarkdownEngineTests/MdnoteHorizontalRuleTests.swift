import AppKit
import Testing
@testable import MarkdownEngine

@Suite("mdnote AST horizontal rules")
struct MdnoteHorizontalRuleTests {
    private var styleSheet: MdnoteStyleSheet { .default }
    private var fontName: String { NSFont.systemFont(ofSize: 15).fontName }

    @Test("AST preserves full lines and exact marker runs")
    func semanticRanges() {
        let source = "  ---  \n***\r\n___"
        let nodes = DocumentAST.parse(source).compactMap { block -> ThematicBreakNode? in
            guard case .thematicBreak(let node) = block else { return nil }
            return node
        }

        #expect(nodes == [
            ThematicBreakNode(
                range: NSRange(location: 0, length: 8),
                contentRange: NSRange(location: 0, length: 7),
                markerRange: NSRange(location: 2, length: 3)
            ),
            ThematicBreakNode(
                range: NSRange(location: 8, length: 5),
                contentRange: NSRange(location: 8, length: 3),
                markerRange: NSRange(location: 8, length: 3)
            ),
            ThematicBreakNode(
                range: NSRange(location: 13, length: 3),
                contentRange: NSRange(location: 13, length: 3),
                markerRange: NSRange(location: 13, length: 3)
            ),
        ])
    }

    @Test("inactive mdnote rule uses fixed geometry theme color and AST decoration")
    func inactivePresentation() throws {
        let presentation = resolve("---", caret: -1)
        let color: NSColor = try #require(attribute(.foregroundColor, at: 0, in: presentation))
        let paragraph: NSParagraphStyle = try #require(attribute(.paragraphStyle, at: 0, in: presentation))
        let style = styleSheet.editorConfiguration().horizontalRule

        #expect(color == .clear)
        #expect(paragraph.minimumLineHeight == 27)
        #expect(paragraph.maximumLineHeight == 27)
        #expect(style.color == styleSheet.theme.horizontalRule)
        #expect(style.thickness == 1)
        #expect(presentation.decorations.contains {
            $0.kind == .horizontalRule && $0.range == NSRange(location: 0, length: 3)
        })
    }

    @Test("active source marker keeps line geometry and suppresses rendered rule")
    func activePresentation() throws {
        let presentation = resolve("***", caret: 3)
        let color: NSColor = try #require(attribute(.foregroundColor, at: 0, in: presentation))
        let paragraph: NSParagraphStyle = try #require(attribute(.paragraphStyle, at: 0, in: presentation))

        #expect(color == styleSheet.theme.syntaxMarker)
        #expect(paragraph.minimumLineHeight == 27)
        #expect(paragraph.maximumLineHeight == 27)
        #expect(!presentation.decorations.contains { $0.kind == .horizontalRule })
    }

    @Test("renderer geometry consumes thickness and horizontal inset configuration")
    func rendererGeometry() {
        let rect = HorizontalRuleGeometry.bandRect(
            leftEdge: 10,
            centerY: 20,
            containerWidth: 200,
            style: HorizontalRuleStyle(thickness: 2, horizontalInset: 12)
        )

        #expect(rect == CGRect(x: 22, y: 19, width: 176, height: 2))
    }

    @Test("upstream defaults preserve historical natural metrics and stroke fallback")
    func upstreamDefaults() {
        let style = MarkdownEditorConfiguration.default.horizontalRule

        #expect(style.color == nil)
        #expect(style.markerColor == nil)
        #expect(style.lineHeight == nil)
        #expect(style.thickness == 1)
        #expect(style.horizontalInset == 0)
    }

    private func resolve(_ source: String, caret: Int) -> MarkdownPresentation {
        MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: caret,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )
    }

    private func attribute<T>(
        _ key: NSAttributedString.Key,
        at location: Int,
        in presentation: MarkdownPresentation
    ) -> T? {
        var result: T?
        for (range, attributes) in presentation.styledRanges
            where NSLocationInRange(location, range) {
            if let value = attributes[key] as? T {
                result = value
            }
        }
        return result
    }
}
