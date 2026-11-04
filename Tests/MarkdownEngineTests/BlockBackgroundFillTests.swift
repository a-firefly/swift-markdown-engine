//
//  BlockBackgroundFillTests.swift
//  MarkdownEngineTests
//
//  `.markdownBlockBackground` fills the LINE BOX, not the glyph box: a
//  highlight that wraps over several lines has to come out as one block with
//  no seam between the lines, at any font size and any line-height extra
//  spacing. Headless — the fills are geometry, no window needed.
//

import AppKit
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("Block background fills")
struct BlockBackgroundFillTests {

    /// Text view laid out in a narrow container so the sample text wraps.
    private func makeTextView(
        _ text: String,
        width: CGFloat = 160,
        fontSize: CGFloat = 16,
        extraLineSpacing: CGFloat = 2
    ) -> NativeTextView {
        let tv = NativeTextView(frame: NSRect(x: 0, y: 0, width: width, height: 400))
        var config = MarkdownEditorConfiguration.default
        config.paragraph.lineHeightExtraSpacing = extraLineSpacing
        tv.configuration = config
        let (font, style) = TextStylingService.makeBaseFontAndStyle(
            fontName: NSFont.systemFont(ofSize: fontSize).fontName,
            fontSize: fontSize,
            layoutBridge: tv.layoutBridge,
            configuration: config
        )
        tv.baseFont = font
        tv.textContainer?.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        tv.textStorage?.setAttributedString(NSAttributedString(
            string: text,
            attributes: [.font: font, .paragraphStyle: style]
        ))
        return tv
    }

    /// Every fill in the document, in layout order, plus the line boxes they
    /// were painted over.
    private func fills(in tv: NativeTextView) -> [(rect: CGRect, color: NSColor)] {
        guard let tlm = tv.textLayoutManager, let tcm = tlm.textContentManager else { return [] }
        let delegate = MarkdownLayoutManagerDelegate()
        tlm.delegate = delegate
        tlm.invalidateLayout(for: tlm.documentRange)
        tlm.ensureLayout(for: tlm.documentRange)

        var result: [(rect: CGRect, color: NSColor)] = []
        tlm.enumerateTextLayoutFragments(from: tcm.documentRange.location, options: [.ensuresLayout]) { fragment in
            guard let fragment = fragment as? MarkdownTextLayoutFragment else { return true }
            // Fragment-local rects lifted into document space, the way the
            // fragment's own draw origin does it.
            let origin = fragment.layoutFragmentFrame.origin
            result += fragment.blockBackgroundFills(at: origin).map {
                (rect: $0.rect, color: $0.color)
            }
            return true
        }
        return result
    }

    private func lineHeight(of tv: NativeTextView) -> CGFloat {
        guard let tlm = tv.textLayoutManager, let tcm = tlm.textContentManager else { return 0 }
        tlm.ensureLayout(for: tlm.documentRange)
        var height: CGFloat = 0
        tlm.enumerateTextLayoutFragments(from: tcm.documentRange.location, options: [.ensuresLayout]) { fragment in
            height = fragment.textLineFragments.first?.typographicBounds.height ?? 0
            return false
        }
        return height
    }

    private static let wrapping = "one two three four five six seven eight nine ten eleven twelve"

    @Test("a wrapped run fills every line box, seamlessly")
    func wrappedRunIsOneBlock() throws {
        let tv = makeTextView(Self.wrapping)
        let full = NSRange(location: 0, length: (Self.wrapping as NSString).length)
        tv.textStorage?.addAttribute(.markdownBlockBackground, value: NSColor.systemOrange, range: full)

        let rects = fills(in: tv).map(\.rect)
        #expect(rects.count >= 3, "sample must wrap over several lines, got \(rects.count)")

        let box = lineHeight(of: tv)
        for rect in rects {
            #expect(abs(rect.height - box) < 0.01, "fill \(rect) should span the \(box)pt line box")
        }
        for (upper, lower) in zip(rects, rects.dropFirst()) {
            #expect(abs(lower.minY - upper.maxY) < 0.01, "seam between \(upper) and \(lower)")
        }
    }

    @Test("the line box is followed even with extra line spacing")
    func extraLineSpacingIsCovered() throws {
        let tight = makeTextView(Self.wrapping, extraLineSpacing: 0)
        let loose = makeTextView(Self.wrapping, extraLineSpacing: 12)
        let full = NSRange(location: 0, length: (Self.wrapping as NSString).length)
        tight.textStorage?.addAttribute(.markdownBlockBackground, value: NSColor.systemOrange, range: full)
        loose.textStorage?.addAttribute(.markdownBlockBackground, value: NSColor.systemOrange, range: full)

        let tightHeight = try #require(fills(in: tight).first?.rect.height)
        let looseHeight = try #require(fills(in: loose).first?.rect.height)
        #expect(abs((looseHeight - tightHeight) - 12) < 0.01,
                "12pt of extra line spacing must land inside the fill (\(tightHeight) -> \(looseHeight))")

        // And the loose fills still meet: the spacing is inside the boxes, not between them.
        let rects = fills(in: loose).map(\.rect)
        for (upper, lower) in zip(rects, rects.dropFirst()) {
            #expect(abs(lower.minY - upper.maxY) < 0.01, "seam between \(upper) and \(lower)")
        }
    }

    @Test("a partial run stops at its own characters")
    func partialRunIsClipped() throws {
        let text = "alpha beta"
        let tv = makeTextView(text, width: 400)
        tv.textStorage?.addAttribute(.markdownBlockBackground, value: NSColor.systemOrange,
                                     range: NSRange(location: 0, length: 5))

        let rects = fills(in: tv).map(\.rect)
        #expect(rects.count == 1)
        let fill = try #require(rects.first)
        let whole = ("alpha beta" as NSString).size(withAttributes: [.font: tv.baseFont]).width
        #expect(fill.width < whole, "fill \(fill.width) should stop before the full \(whole)pt line")
        #expect(fill.width > 0)
    }

    @Test("行内圆角背景按实际折行生成，且不会扩展到整段正文")
    func inlineCodeRoundedFills() throws {
        let tv = makeTextView("prefix " + Self.wrapping + " suffix", width: 160)
        let span = NSRange(location: 7, length: (Self.wrapping as NSString).length)
        tv.textStorage?.addAttribute(.inlineCodeBackground, value: NSColor.systemGray, range: span)
        let tlm = try #require(tv.textLayoutManager)
        let tcm = try #require(tlm.textContentManager)
        let delegate = MarkdownLayoutManagerDelegate()
        tlm.delegate = delegate
        tlm.invalidateLayout(for: tlm.documentRange)
        tlm.ensureLayout(for: tlm.documentRange)
        var rects: [CGRect] = []
        tlm.enumerateTextLayoutFragments(from: tcm.documentRange.location, options: [.ensuresLayout]) { fragment in
            if let fragment = fragment as? MarkdownTextLayoutFragment {
                rects += fragment.inlineCodeBackgroundFills(at: fragment.layoutFragmentFrame.origin).map(\.rect)
                #expect(fragment.blockBackgroundFills(at: .zero).isEmpty)
            }
            return true
        }
        #expect(rects.count >= 3)
        let first = try #require(rects.first)
        #expect(first.minX > 0)
        for rect in rects {
            #expect(rect.width > 0 && rect.width <= 160)
            #expect(rect.height > 10 && rect.height < 30)
            #expect(rect.minY >= 0)
        }
        for (upper, lower) in zip(rects, rects.dropFirst()) {
            #expect(lower.minY > upper.minY)
        }
    }

    @Test("居中行高下行内代码背景跟随文字基线", arguments: ["`--name redis`：后台运行", "- `--name redis`：后台运行", "- `one two three four five six seven eight nine ten`：后台运行"])
    func inlineCodeBackgroundFollowsBaseline(source: String) throws {
        let tv = makeTextView(source, width: 160, fontSize: 15)
        var config = MdnoteStyleSheet.default.editorConfiguration()
        config.inlineCode.horizontalPadding = 4
        config.inlineCode.cornerRadius = 4
        tv.configuration = config
        let (font, style) = TextStylingService.makeBaseFontAndStyle(
            fontName: NSFont.systemFont(ofSize: 15).fontName,
            fontSize: 15, layoutBridge: tv.layoutBridge, configuration: config
        )
        tv.baseFont = font
        let tlm = try #require(tv.textLayoutManager)
        let delegate = MarkdownLayoutManagerDelegate()
        tlm.delegate = delegate
        TextStylingService.restyle(
            textView: tv, layoutBridge: tv.layoutBridge,
            paragraphCandidates: [NSRange(location: 0, length: (source as NSString).length)],
            baseFont: font, paragraphStyle: style, caretLocation: -1,
            activeTokenIndices: [], wikiLinkIDProvider: { _ in nil }, configuration: config
        )
        let storage = try #require(tv.textStorage)
        let contentIndex = (source as NSString).range(of: "`").location + 1
        let codeFont = try #require(storage.attribute(.font, at: contentIndex, effectiveRange: nil) as? NSFont)
        let offset = try #require(storage.attribute(.baselineOffset, at: contentIndex, effectiveRange: nil) as? NSNumber)
        #expect(offset.doubleValue > 0)
        tlm.invalidateLayout(for: tlm.documentRange)
        tlm.ensureLayout(for: tlm.documentRange)
        var checkedLines = 0
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { fragment in
            guard let fragment = fragment as? MarkdownTextLayoutFragment else { return true }
            let origin = fragment.layoutFragmentFrame.origin
            let fills = fragment.inlineCodeBackgroundFills(at: origin)
            // 样本从首行开始；正文后缀可以独立折行，不应要求它拥有代码背景。
            let lines = fragment.textLineFragments.filter { $0.characterRange.length > 0 }.prefix(fills.count)
            for (fill, line) in zip(fills, lines) {
                let baseline = origin.y + line.typographicBounds.minY + line.locationForCharacter(at: line.characterRange.location).y
                let glyphTop = baseline - codeFont.ascender - CGFloat(offset.doubleValue)
                #expect(abs(fill.rect.minY - glyphTop) < 0.1,
                        "背景顶边 \(fill.rect.minY) 应与文字顶边 \(glyphTop) 对齐")
                checkedLines += 1
            }
            return true
        }
        #expect(checkedLines > 0)
    }

    @Test("选中的行内代码保留系统选区底色", arguments: [5, 10], [false, true])
    func selectedInlineCodePreservesSelectionColor(selectedLength: Int, precedingParagraph: Bool) throws {
        let prefix = precedingParagraph ? "正文\n" : ""
        let codeStart = (prefix as NSString).length
        let tv = makeTextView(prefix + "abcdefghij", width: 400)
        var config = tv.configuration
        config.inlineCode.cornerRadius = 4
        tv.configuration = config
        tv.textStorage?.addAttribute(.inlineCodeBackground, value: NSColor.white,
                                     range: NSRange(location: codeStart, length: 10))
        let tlm = try #require(tv.textLayoutManager)
        let delegate = MarkdownLayoutManagerDelegate()
        tlm.delegate = delegate
        tv.setSelectedRange(NSRange(location: codeStart, length: selectedLength))
        tlm.invalidateLayout(for: tlm.documentRange)
        tlm.ensureLayout(for: tlm.documentRange)
        let context = try #require(CGContext(data: nil, width: 400, height: 400,
            bitsPerComponent: 8, bytesPerRow: 1600,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        // 模拟系统已绘制的浅蓝选区，再执行真实的行内背景绘制。
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
        var checked = false
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { fragment in
            guard let fragment = fragment as? MarkdownTextLayoutFragment,
                  let fill = fragment.inlineCodeBackgroundFills(at: fragment.layoutFragmentFrame.origin).first,
                  let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return true }
            fragment.drawInlineCodeBackgrounds(at: fragment.layoutFragmentFrame.origin, in: context)
            let y = 399 - Int(fill.rect.midY)
            let selectedX = Int(fill.rect.minX + fill.rect.width * 0.25)
            let selectedRed = data[y * 1600 + selectedX * 4]
            #expect(selectedRed < 100, "选中区域应保留浅蓝底，不能被白色代码背景覆盖")
            let trailingX = Int(fill.rect.minX + fill.rect.width * 0.75)
            let trailingRed = data[y * 1600 + trailingX * 4]
            if selectedLength == 5 {
                #expect(trailingRed > 240, "未选中部分应保留原代码背景")
            } else {
                #expect(trailingRed < 100)
            }
            checked = true
            return false
        }
        #expect(checked)
    }

    @Test("折行代码选区下方保留代码背景", arguments: [false, true], [false, true])
    func wrappedCodeSelectionKeepsBackground(precedingParagraph: Bool, drawLocally: Bool) throws {
        let prefix = precedingParagraph ? "正文\n" : ""
        let source = prefix + "```\ndocker run -d --name redis -e ALLOW_EMPTY_PASSWORD=yes -p 6379:6379 bitnami/redis:latest\n```"
        let tv = makeTextView(source, width: 400, fontSize: 15)
        var config = MdnoteStyleSheet.default.editorConfiguration()
        config.codeBlock.backgroundColor = NSColor(calibratedWhite: 0.8, alpha: 1)
        config.codeBlock.cornerRadius = 10
        tv.configuration = config
        let (font, style) = TextStylingService.makeBaseFontAndStyle(
            fontName: NSFont.systemFont(ofSize: 15).fontName,
            fontSize: 15, layoutBridge: tv.layoutBridge, configuration: config
        )
        tv.baseFont = font
        let manager = try #require(tv.textLayoutManager)
        let delegate = MarkdownLayoutManagerDelegate()
        manager.delegate = delegate
        TextStylingService.restyle(
            textView: tv, layoutBridge: tv.layoutBridge,
            paragraphCandidates: [NSRange(location: 0, length: (source as NSString).length)],
            baseFont: font, paragraphStyle: style, caretLocation: -1,
            activeTokenIndices: [], wikiLinkIDProvider: { _ in nil }, configuration: config
        )
        let selected = (source as NSString).range(of: "redis -e")
        tv.setSelectedRange(selected)
        manager.ensureLayout(for: manager.documentRange)
        let content = try #require(manager.textContentManager)
        let start = try #require(content.location(content.documentRange.location, offsetBy: selected.location))
        let end = try #require(content.location(start, offsetBy: selected.length))
        let range = try #require(NSTextRange(location: start, end: end))
        var selectionRect: CGRect?
        manager.enumerateTextSegments(in: range, type: .selection, options: []) { _, rect, _, _ in
            selectionRect = rect
            return false
        }
        let rect = try #require(selectionRect)
        let fragment = try #require(manager.textLayoutFragment(for: start))
        #expect(fragment.textLineFragments.count >= 2, "样本必须在同一段落中折行")
        let context = try #require(CGContext(data: nil, width: 400, height: 400,
            bitsPerComponent: 8, bytesPerRow: 1600,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
        let origin = fragment.layoutFragmentFrame.origin
        let drawPoint = drawLocally ? CGPoint.zero : origin
        fragment.draw(at: drawPoint, in: context)
        let data = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        // 选区下方下一视觉行的底部没有文字，应仍是灰色代码背景。
        let sampleY = fragment.layoutFragmentFrame.maxY - 2
        #expect(sampleY > rect.maxY)
        let y = Int(sampleY + drawPoint.y - origin.y)
        let x = Int(rect.midX + drawPoint.x - origin.x)
        let red = data[(399 - y) * 1600 + x * 4]
        #expect(red < 230, "选区下方不能露出白色底块，实际红色通道值：\(red)")
    }

    @Test("no attribute, no fill")
    func plainTextDoesNotFill() {
        let tv = makeTextView("plain text", width: 400)
        #expect(fills(in: tv).isEmpty)
    }
}
