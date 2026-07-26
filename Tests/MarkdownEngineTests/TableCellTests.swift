//
//  TableCellTests.swift
//  MarkdownEngineTests
//
//  Table cells use the shared `InlineParser`, so they format identically to
//  body text, including recursively nested emphasis.
//

import AppKit
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("Table cell inline formatting")
struct TableCellTests {

    private func cell(_ raw: String, header: Bool = false) -> NSAttributedString {
        _ = NSApplication.shared
        let cfg = MarkdownEditorConfiguration.default
        return MarkdownStyler.formattedCellString(
            raw, baseFont: NSFont.systemFont(ofSize: 14), header: header,
            theme: cfg.theme, codeBackgroundColor: .clear, latex: cfg.services.latex,
            extensions: [HighlightExtension(), StrikethroughExtension()]
        )
    }

    /// Symbolic traits of the font on the first occurrence of `ch` in the
    /// (marker-stripped) rendered string.
    private func traits(_ s: NSAttributedString, _ ch: Character) -> NSFontDescriptor.SymbolicTraits {
        let ns = s.string as NSString
        let idx = ns.range(of: String(ch)).location
        guard idx != NSNotFound,
              let font = s.attribute(.font, at: idx, effectiveRange: nil) as? NSFont else { return [] }
        return font.fontDescriptor.symbolicTraits
    }

    @Test func plainCellHasNoEmphasis() {
        let s = cell("hello")
        #expect(s.string == "hello")
        #expect(!traits(s, "h").contains(.bold))
        #expect(!traits(s, "h").contains(.italic))
    }

    @Test func boldItalicStripMarkers() {
        #expect(cell("a **b** c").string == "a b c")
        #expect(traits(cell("a **b** c"), "b").contains(.bold))
        #expect(traits(cell("a *b* c"), "b").contains(.italic))
        #expect(traits(cell("***z***"), "z").contains(.bold))
        #expect(traits(cell("***z***"), "z").contains(.italic))
    }

    @Test func inlineCodeGetsCodeBackground() {
        let s = cell("`x`")
        #expect(s.string == "x")
        #expect(s.attribute(.backgroundColor, at: 0, effectiveRange: nil) != nil)
    }

    @Test func strikethroughIsApplied() {
        let s = cell("~~gone~~")
        #expect(s.string == "gone")
        #expect(s.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) != nil)
    }

    @Test func highlightIsApplied() {
        let s = cell("==note==")
        #expect(s.string == "note")
        #expect(s.attribute(.backgroundColor, at: 0, effectiveRange: nil) != nil)
    }

    @Test func headerCellStartsBold() {
        #expect(traits(cell("h", header: true), "h").contains(.bold))
    }

    /// Nested emphasis composes recursively inside a table cell.
    @Test func nestedEmphasisComposesToAnyDepth() {
        let s = cell("**a *b* c**")
        #expect(traits(s, "a").contains(.bold))
        #expect(!traits(s, "a").contains(.italic))
        #expect(traits(s, "b").contains(.bold))
        #expect(traits(s, "b").contains(.italic))
        #expect(traits(s, "c").contains(.bold))
    }
}
