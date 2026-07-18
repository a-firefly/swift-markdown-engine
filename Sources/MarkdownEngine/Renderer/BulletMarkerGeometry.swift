//
//  BulletMarkerGeometry.swift
//  MarkdownEngine
//
//  Shared geometry for the unordered-list bullet overlay. The source marker
//  keeps its Markdown width while the drawn bullet may use a larger font.
//

import AppKit
import CoreText

enum BulletMarkerGeometry {
    static func font(sourceFont: NSFont, pointSize: CGFloat?) -> NSFont {
        guard let pointSize, pointSize > 0 else { return sourceFont }
        return NSFont(descriptor: sourceFont.fontDescriptor, size: pointSize)
            ?? .systemFont(ofSize: pointSize)
    }

    static func origin(
        markerX: CGFloat,
        markerWidth: CGFloat,
        bulletWidth: CGFloat,
        baselineY: CGFloat,
        baselineOffset: CGFloat,
        sourceFont: NSFont,
        bulletFont: NSFont
    ) -> CGPoint {
        let sourceAscent = max(0, sourceFont.ascender)
        let sourceDescent = max(0, -sourceFont.descender)
        let sourceCenterY = baselineY
            - baselineOffset
            + (sourceDescent - sourceAscent) / 2
        let bulletBaselineY = sourceCenterY + inkBounds(for: bulletFont).midY

        return CGPoint(
            x: markerX + (markerWidth - bulletWidth) / 2,
            y: bulletBaselineY - bulletFont.ascender
        )
    }

    /// Bullet glyph bounds in Core Text coordinates (Y grows upward from the
    /// baseline). Using the ink center avoids large bullets drifting merely
    /// because their font ascender is much taller than the body font's.
    static func inkBounds(for font: NSFont) -> CGRect {
        let ctFont = font as CTFont
        var character: UniChar = 0x2022
        var glyph = CGGlyph()
        guard CTFontGetGlyphsForCharacters(ctFont, &character, &glyph, 1) else {
            return CGRect(
                x: 0,
                y: font.descender,
                width: 0,
                height: font.ascender - font.descender
            )
        }
        var bounds = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(ctFont, .default, &glyph, &bounds, 1)
        return bounds
    }
}
