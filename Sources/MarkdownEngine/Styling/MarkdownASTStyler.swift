//
//  MarkdownASTStyler.swift
//  MarkdownEngine
//
//  Walks the document AST and emits [StyledRange], composing attributes on
//  descent: a heading sets a large bold
//  font, descending into bold adds the bold trait (keeping the size), into
//  italic adds italic — so nested/combined inline styles stack instead of
//  overwriting each other.
//

import AppKit
import Accessibility
import Foundation

enum MarkdownASTStyler {

    static func styleAttributes(
        text: String,
        fontName: String,
        fontSize: CGFloat,
        caretLocation: Int = -1,
        wikiLinkIDProvider: @escaping (NSRange) -> String? = { _ in nil },
        scopedRanges: [NSRange]? = nil,
        precomputedBlocks: [Block]? = nil,
        configuration: MarkdownEditorConfiguration = .default,
        performanceDocumentID: String? = nil,
        includeAutoLinks: Bool = true
    ) -> [StyledRange] {
        let baseFont = NSFont(name: fontName, size: fontSize) ?? .systemFont(ofSize: fontSize)
        let baseLineHeight = ceil(baseFont.ascender - baseFont.descender + baseFont.leading)
        let baseParagraphSpacing = ceil(baseLineHeight * configuration.paragraph.spacingFactor)
        let codeFontSize = configuration.codeBlock.fontSize
            ?? round(fontSize * configuration.codeBlock.fontSizeScale)
        let inlineCodeFontSize = configuration.inlineCode.fontSize
            ?? round(fontSize * configuration.inlineCode.fontSizeScale)
        let hiddenSize = configuration.markers.hiddenMarkerFontSize
        let ns = text as NSString
        let codeFont = configuration.services.syntaxHighlighter.codeFont(size: codeFontSize)
        let inlineCodeFont = configuration.services.syntaxHighlighter.codeFont(size: inlineCodeFontSize)
        let syntaxBackground = configuration.codeBlock.backgroundColor
            ?? configuration.services.syntaxHighlighter.backgroundColor()
        let codeLineHeight = configuration.codeBlock.lineHeight
            ?? ceil(codeFont.ascender - codeFont.descender + codeFont.leading)
        let codePara = NSMutableParagraphStyle()
        codePara.lineBreakMode = .byCharWrapping
        codePara.lineSpacing = 0
        codePara.paragraphSpacingBefore = configuration.codeBlock.paragraphSpacing
        codePara.paragraphSpacing = configuration.codeBlock.paragraphSpacing
        codePara.headIndent = configuration.codeBlock.horizontalIndent
        codePara.firstLineHeadIndent = configuration.codeBlock.horizontalIndent
        codePara.tailIndent = -configuration.codeBlock.horizontalIndent
        codePara.minimumLineHeight = codeLineHeight
        codePara.maximumLineHeight = codeLineHeight
        let ctx = Ctx(
            ns: ns,
            fontName: fontName,
            baseFont: baseFont,
            baseLineHeight: baseLineHeight,
            baseParagraphSpacing: baseParagraphSpacing,
            codeFont: codeFont,
            codeForeground: configuration.codeBlock.foregroundColor ?? configuration.theme.bodyText,
            codeBackground: syntaxBackground,
            codeParagraphStyle: codePara,
            inlineCodeFont: inlineCodeFont,
            inlineCodeForeground: configuration.inlineCode.foregroundColor,
            inlineCodeBackground: configuration.inlineCode.backgroundColor ?? syntaxBackground,
            inlineMarkerFont: NSFont(name: fontName, size: hiddenSize) ?? .systemFont(ofSize: hiddenSize),
            caret: caretLocation,
            config: configuration,
            extensionsByID: configuration.extensionsByID,
            wikiLinkID: wikiLinkIDProvider,
            scopedRanges: scopedRanges
        )
        let blockStartedAt = PerfTrace.timestamp()
        let structuralBlocks = precomputedBlocks
            ?? BlockParser.parse(text, registry: configuration.extensionRegistry)
        if let performanceDocumentID {
            PerfTrace.noteLoadStage(
                "样式/Block 准备",
                documentID: performanceDocumentID,
                startedAt: blockStartedAt,
                detail: "blocks=\(structuralBlocks.count) reused=\(precomputedBlocks == nil ? 0 : 1)"
            )
        }
        let astStartedAt = PerfTrace.timestamp()
        let blocks = DocumentAST.parse(
            text,
            scopedRanges: scopedRanges,
            precomputedBlocks: structuralBlocks,
            registry: configuration.extensionRegistry
        )
        if let performanceDocumentID {
            PerfTrace.noteLoadStage(
                "样式/AST 构建",
                documentID: performanceDocumentID,
                startedAt: astStartedAt,
                detail: "nodes=\(blocks.count)"
            )
        }
        var attrs: [StyledRange] = []
        let traversalStartedAt = PerfTrace.timestamp()
        for block in blocks where ctx.inScope(block.range) {
            styleBlock(block, font: baseFont, ctx: ctx, into: &attrs)
        }
        if let performanceDocumentID {
            PerfTrace.noteLoadStage(
                "样式/AST 遍历",
                documentID: performanceDocumentID,
                startedAt: traversalStartedAt,
                detail: "ranges=\(attrs.count)"
            )
        }
        let extrasStartedAt = PerfTrace.timestamp()
        styleListContinuations(
            in: structuralBlocks,
            ctx: ctx,
            into: &attrs
        )
        shrinkInactiveMarkers(in: blocks, ctx: ctx, into: &attrs)

        // Plain URL detection is a text enrichment rather than Markdown
        // recognition. AST ranges prevent it from overlapping code or links.
        let codeRanges = collectCodeRanges(in: blocks)
        let linkRanges = collectLinkRanges(in: blocks)
        if let performanceDocumentID {
            PerfTrace.noteLoadStage(
                "样式/列表与标记补充",
                documentID: performanceDocumentID,
                startedAt: extrasStartedAt
            )
        }
        let autoLinksStartedAt = PerfTrace.timestamp()
        if includeAutoLinks {
            styleAutoLinks(
                ctx: ctx,
                codeRanges: codeRanges,
                linkRanges: linkRanges,
                into: &attrs
            )
        }
        if let performanceDocumentID {
            PerfTrace.noteLoadStage(
                "样式/自动链接",
                documentID: performanceDocumentID,
                startedAt: autoLinksStartedAt
            )
        }
        return attrs
    }

    /// A source-level list continuation is parsed as a following paragraph,
    /// but visually it belongs to the preceding list item. Preserve its raw
    /// indentation while shifting the paragraph so its first glyph and soft
    /// wraps share the owning item's content column.
    private static func styleListContinuations(
        in blocks: [Block],
        ctx: Ctx,
        into attrs: inout [StyledRange]
    ) {
        for block in blocks {
            guard block.kind == .list,
                  block.range.length > 0 else { continue }
            let ownerLocation = max(
                block.range.location,
                NSMaxRange(block.range) - 1
            )
            let ownerLine = ctx.ns.lineRange(for: NSRange(
                location: ownerLocation,
                length: 0
            ))
            let owner = DocumentAST.listItem(
                in: ownerLine,
                text: ctx.ns
            )
            guard let prefix = MarkdownLists.contentContinuationPrefix(
                for: owner,
                in: ctx.ns,
                taskStyle: ctx.config.lists.taskList
            ),
                  !prefix.isEmpty else { continue }

            let prefixLength = (prefix as NSString).length
            var continuationLines: [NSRange] = []
            var cursor = NSMaxRange(owner.range)
            while cursor < ctx.ns.length {
                var line = ctx.ns.lineRange(for: NSRange(
                    location: cursor,
                    length: 0
                ))
                let nextCursor = NSMaxRange(line)
                while line.length > 0 {
                    let last = ctx.ns.character(at: NSMaxRange(line) - 1)
                    guard last == 0x0A || last == 0x0D else { break }
                    line.length -= 1
                }
                guard line.length >= prefixLength,
                      ctx.ns.substring(with: NSRange(
                          location: line.location,
                          length: prefixLength
                      )) == prefix,
                      leadingWhitespaceLength(in: line, text: ctx.ns)
                          == prefixLength,
                      isContinuationParagraph(
                          at: line.location,
                          in: blocks
                      ) else { break }

                if ctx.inScope(line) {
                    continuationLines.append(line)
                }
                guard nextCursor > cursor else { break }
                cursor = nextCursor
            }
            guard !continuationLines.isEmpty else { continue }

            var ownerAttributes: [StyledRange] = []
            styleListItem(owner, ctx: ctx, into: &ownerAttributes)
            guard let ownerParagraph = ownerAttributes.compactMap({ styledRange in
                styledRange.attributes[.paragraphStyle] as? NSParagraphStyle
            }).first else { continue }

            let prefixWidth = (prefix as NSString).size(
                withAttributes: [.font: ctx.baseFont]
            ).width
            for line in continuationLines {
                let paragraph = ownerParagraph.mutableCopy()
                    as? NSMutableParagraphStyle
                    ?? NSMutableParagraphStyle()
                paragraph.firstLineHeadIndent = max(
                    0,
                    ownerParagraph.headIndent - prefixWidth
                )
                paragraph.headIndent = ownerParagraph.headIndent
                attrs.append((line, [.paragraphStyle: paragraph]))
            }
        }
    }

    private static func leadingWhitespaceLength(
        in range: NSRange,
        text: NSString
    ) -> Int {
        var cursor = range.location
        let end = NSMaxRange(range)
        while cursor < end {
            let character = text.character(at: cursor)
            guard character == 0x20 || character == 0x09 else { break }
            cursor += 1
        }
        return cursor - range.location
    }

    private static func isContinuationParagraph(
        at location: Int,
        in blocks: [Block]
    ) -> Bool {
        guard let block = blocks.first(where: {
            NSLocationInRange(location, $0.range)
        }) else { return false }
        switch block.kind {
        case .paragraph, .blank:
            return true
        default:
            return false
        }
    }

    // MARK: - Text enrichments

    private static func collectCodeRanges(in blocks: [BlockNode]) -> [NSRange] {
        var ranges: [NSRange] = []
        func walk(_ nodes: [InlineNode]) {
            for node in nodes {
                switch node {
                case .code(let range, _): ranges.append(range)
                case .emphasis(_, _, _, let children),
                     .link(_, _, _, _, let children): walk(children)
                case .ext(let node): walk(node.children)
                default: break
                }
            }
        }
        for block in blocks {
            switch block {
            case .codeBlock(let node): ranges.append(node.range)
            case .paragraph(_, let inlines), .heading(_, _, _, let inlines), .blockquote(_, _, let inlines):
                walk(inlines)
            case .list(_, let items):
                for item in items { walk(item.inlines) }
            case .ext(let node):
                walk(node.inlines)
            default: break
            }
        }
        return ranges
    }

    private static func isInCode(_ range: NSRange, _ codeRanges: [NSRange]) -> Bool {
        codeRanges.contains { NSIntersectionRange($0, range).length > 0 }
    }

    /// Full ranges of markdown links `[text](url)` and wiki links `[[…]]`. The NSDataDetector
    /// auto-link pass skips URLs inside these, so a link's own `(url)` isn't independently
    /// linkified into a second, competing `.link` region overlapping the link (which offsets
    /// the click edit-zone and makes the raw URL navigable).
    private static func collectLinkRanges(in blocks: [BlockNode]) -> [NSRange] {
        var ranges: [NSRange] = []
        func walk(_ nodes: [InlineNode]) {
            for node in nodes {
                switch node {
                case .link(let range, _, _, _, let children):
                    ranges.append(range)
                    walk(children)
                case .wikiLink(let range, _, _, _):
                    ranges.append(range)
                case .emphasis(_, _, _, let children):
                    walk(children)
                case .ext(let node):
                    walk(node.children)
                default: break
                }
            }
        }
        for block in blocks {
            switch block {
            case .paragraph(_, let inlines), .heading(_, _, _, let inlines), .blockquote(_, _, let inlines):
                walk(inlines)
            case .list(_, let items):
                for item in items { walk(item.inlines) }
            case .ext(let node):
                walk(node.inlines)
            default: break
            }
        }
        return ranges
    }

    /// Tag a thematic-break line for a full-width rule (AST-driven); suppressed while the caret edits it.
    private static func styleThematicBreak(
        _ node: ThematicBreakNode,
        ctx: Ctx,
        into attrs: inout [StyledRange]
    ) {
        guard node.contentRange.length > 0 else { return }
        let style = ctx.config.horizontalRule
        let isActive = NSLocationInRange(ctx.caret, node.contentRange)
            || ctx.caret == NSMaxRange(node.contentRange)
        if let lineHeight = style.lineHeight {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
            attrs.append((node.range, [.paragraphStyle: paragraph]))
        } else if !isActive {
            // Preserve inactive-rule geometry; active source markers inherit
            // the surrounding base paragraph.
            attrs.append((node.range, [
                .paragraphStyle: NSMutableParagraphStyle(),
            ]))
        }

        if isActive {
            attrs.append((node.contentRange, [
                .foregroundColor: style.markerColor ?? ctx.theme.mutedText,
            ]))
        } else {
            attrs.append((node.contentRange, [
                .foregroundColor: NSColor.clear,
                .thematicBreak: true,
            ]))
        }
    }

    /// AST list-item decoration: indent paragraph, `•` bullet, checkbox + strikethrough, all caret-aware.
    private static func styleListItem(_ item: ListItem, ctx: Ctx, into attrs: inout [StyledRange]) {
        // Line content (item line minus its trailing newline).
        var line = item.range
        while line.length > 0 {
            let last = ctx.ns.character(at: NSMaxRange(line) - 1)
            guard last == 0x0A || last == 0x0D else { break }
            line.length -= 1
        }

        // 1. Indent paragraph style (hanging indent so wrapped lines align).
        let wsRange = NSRange(location: item.range.location, length: item.marker.location - item.range.location)
        let ws = ctx.ns.substring(with: wsRange)
        let task = TaskListSemantics.resolve(
            item: item,
            in: ctx.ns,
            style: ctx.config.lists.taskList
        )
        var markerSpacingEnd = NSMaxRange(item.marker)
        while markerSpacingEnd < NSMaxRange(line) {
            let character = ctx.ns.character(at: markerSpacingEnd)
            guard character == 0x20 || character == 0x09 else { break }
            markerSpacingEnd += 1
        }
        let markerAndSpacing = NSRange(
            location: item.marker.location,
            length: markerSpacingEnd - item.marker.location
        )
        // Keep one stable semantic hit region for the complete source prefix.
        // Unlike the visual bullet/checkbox attributes this must remain present
        // while syntax is revealed, so keyboard and mouse navigation never
        // depend on transient presentation state.
        let prefixEnd = task == nil
            ? markerSpacingEnd
            : item.contentRange.location
        let prefix = NSRange(
            location: item.range.location,
            length: max(0, prefixEnd - item.range.location)
        )
        if prefix.length > 0 {
            attrs.append((prefix, [.markdownListPrefix: true]))
        }
        // Revealed while the caret edits the syntax (same test as the early
        // return below): the raw `- [ ]` stays at full advance.
        let taskRevealed: Bool = {
            guard let task else { return false }
            return NSLocationInRange(ctx.caret, task.syntaxRange)
                || ctx.caret == NSMaxRange(task.checkboxRange)
        }()
        // Hidden task item shares the bullet geometry: `[ ] ` collapses to ~zero
        // advance below, so the hanging indent measures only `- ` and task
        // content aligns with bullet content (the box replaces the bullet slot).
        let markerGroup: NSRange
        if task != nil, !taskRevealed {
            markerGroup = markerAndSpacing
        } else if let task {
            var prefixEnd = NSMaxRange(task.checkboxRange)
            while prefixEnd < NSMaxRange(line) {
                let character = ctx.ns.character(at: prefixEnd)
                guard character == 0x20 || character == 0x09 else { break }
                prefixEnd += 1
            }
            markerGroup = NSRange(
                location: item.marker.location,
                length: prefixEnd - item.marker.location
            )
        } else {
            markerGroup = markerAndSpacing
        }
        let markerWidth = (ctx.ns.substring(with: markerGroup) as NSString)
            .size(withAttributes: [.font: ctx.baseFont]).width
        let depthIndent = CGFloat(MarkdownLists.indentLevel(from: ws)) * ctx.config.lists.indentPerLevel
        let ps = NSMutableParagraphStyle()
        let lineHeight = ctx.config.lists.lineHeight
            ?? (ctx.baseLineHeight + ctx.config.lists.extraLineHeight)
        ps.minimumLineHeight = lineHeight
        ps.maximumLineHeight = lineHeight
        ps.lineSpacing = 0
        ps.paragraphSpacing = ctx.baseParagraphSpacing
        ps.paragraphSpacingBefore = 0
        ps.tabStops = []
        ps.defaultTabInterval = ctx.config.lists.indentPerLevel
        let paragraphIndentation = item.ordered
            ? ctx.config.lists.orderedIndentation
            : ctx.config.lists.unorderedIndentation
        if case .sourceWhitespace(let minimumSpaces) = paragraphIndentation {
            // The source-whitespace policy keeps literal indentation; top-level
            // items receive a visual inset without rewriting Markdown.
            let visualWhitespace = ws.isEmpty
                ? String(repeating: " ", count: max(0, minimumSpaces))
                : ws
            let visibleMarkerGroup: String
            if task != nil {
                visibleMarkerGroup = ctx.ns.substring(with: markerGroup)
            } else if item.ordered {
                visibleMarkerGroup = ctx.ns.substring(with: markerGroup)
            } else {
                visibleMarkerGroup = "• "
            }
            let visualIndentWidth = (visualWhitespace as NSString)
                .size(withAttributes: [.font: ctx.baseFont]).width
            let visualPrefixWidth = ((visualWhitespace + visibleMarkerGroup) as NSString)
                .size(withAttributes: [.font: ctx.baseFont]).width
            if let task, !taskRevealed {
                // The collapsed source marker is narrower than the drawn
                // checkbox. Reserve its exact visual slot so the box starts
                // after the source/minimum indent and content + soft wraps
                // begin after the box instead of overlapping it.
                let checkboxSize = TaskCheckboxGeometry.size(
                    for: ctx.baseFont,
                    preferredSize: ctx.config.lists.taskList.checkboxSize
                )
                let checkboxSlotWidth = checkboxSize
                    + ctx.config.lists.taskList.checkboxContentGap
                let sourceMarkerWidth = (visibleMarkerGroup as NSString)
                    .size(withAttributes: [.font: ctx.baseFont]).width
                let slotCorrection = max(0, checkboxSlotWidth - sourceMarkerWidth)
                // 0.1pt hidden source is not truly zero-width: `[ ] ` and
                // `[x] ` differ by a few hundredths of a point. Compensate
                // that exact advance in the first-line indent so toggling a
                // checkbox cannot move CJK glyphs across a subpixel boundary.
                let hiddenPrefixEnd = max(
                    NSMaxRange(task.checkboxRange),
                    item.contentRange.location
                )
                let hiddenPrefixRange = NSRange(
                    location: task.checkboxRange.location,
                    length: hiddenPrefixEnd - task.checkboxRange.location
                )
                let hiddenPrefixWidth = (ctx.ns.substring(with: hiddenPrefixRange) as NSString)
                    .size(withAttributes: [.font: ctx.inlineMarkerFont]).width
                ps.firstLineHeadIndent = max(
                    0,
                    (ws.isEmpty ? visualIndentWidth : 0)
                        + slotCorrection
                        - hiddenPrefixWidth
                )
                ps.headIndent = visualIndentWidth + max(checkboxSlotWidth, sourceMarkerWidth)
            } else {
                ps.firstLineHeadIndent = ws.isEmpty ? visualIndentWidth : 0
                ps.headIndent = visualPrefixWidth
            }
        } else {
            ps.firstLineHeadIndent = ctx.config.lists.indentPerLevel
            // Wrapped lines hang under the first line's content (indent + marker
            // width). No checkbox-specific extra: the box is a drawn overlay that
            // doesn't change text advance, so adding it here (and only here, not to
            // firstLineHeadIndent) shifted an unchecked task's wrapped lines right
            // of its first line.
            ps.headIndent = ctx.config.lists.indentPerLevel + depthIndent + markerWidth
        }
        attrs.append((line, [.paragraphStyle: ps]))

        // 2. Marker decoration (suppressed while the caret edits the syntax).
        if let task {
            if taskRevealed { return }
            let box = task.checkboxRange
            let spacer = NSRange(location: NSMaxRange(item.marker), length: box.location - NSMaxRange(item.marker))
            // `- ` keeps full advance (the box's slot, like the bullet `•`);
            // `[ ]` + trailing space collapse to the hidden-marker font so the
            // content starts at the bullet-content x.
            attrs.append((item.marker, [.foregroundColor: NSColor.clear]))
            if spacer.length > 0 { attrs.append((spacer, [.foregroundColor: NSColor.clear])) }
            attrs.append((box, [.taskCheckbox: task.isChecked, .foregroundColor: NSColor.clear,
                                .font: ctx.inlineMarkerFont]))
            let postGap = NSRange(location: NSMaxRange(box),
                                  length: item.contentRange.location - NSMaxRange(box))
            if postGap.length > 0 {
                attrs.append((postGap, [.foregroundColor: NSColor.clear, .font: ctx.inlineMarkerFont]))
            }
            if task.isChecked,
               ctx.config.lists.taskList.strikethroughCompletedItems,
               item.contentRange.length > 0 {
                attrs.append((item.contentRange, [
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .strikethroughColor: ctx.theme.strikethroughColor,
                ]))
            }
        } else if !item.ordered {
            let syntax = NSRange(location: item.marker.location,
                                 length: item.contentRange.location - item.marker.location)
            if NSLocationInRange(ctx.caret, syntax) { return }
            attrs.append((item.marker, [.bulletMarker: true, .foregroundColor: NSColor.clear]))
        }
    }

    private static func styleAutoLinks(ctx: Ctx, codeRanges: [NSRange], linkRanges: [NSRange], into attrs: inout [StyledRange]) {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return }
        for scan in ctx.scanRanges {
            detector.enumerateMatches(in: ctx.text, range: scan) { match, _, _ in
                // Skip URLs inside code and inside a markdown/wiki link's own range — a link's
                // `(url)` must not become a second `.link` region competing with the link itself.
                guard let match, let url = match.url,
                      !isInCode(match.range, codeRanges),
                      !isInCode(match.range, linkRanges) else { return }
                attrs.append((match.range, [.link: url]))
            }
        }
    }

    /// Shared inputs threaded through the walk.
    private struct Ctx {
        let ns: NSString
        let fontName: String
        let baseFont: NSFont
        let baseLineHeight: CGFloat
        let baseParagraphSpacing: CGFloat
        let codeFont: NSFont
        let codeForeground: NSColor
        let codeBackground: NSColor
        let codeParagraphStyle: NSParagraphStyle
        let inlineCodeFont: NSFont
        let inlineCodeForeground: NSColor?
        let inlineCodeBackground: NSColor
        let inlineMarkerFont: NSFont
        let caret: Int
        let config: MarkdownEditorConfiguration
        let extensionsByID: [String: any MarkdownExtension]
        let wikiLinkID: (NSRange) -> String?
        let scopedRanges: [NSRange]?

        /// Active (syntax revealed) when the caret is inside the range or at its end (minus a newline).
        func isActive(_ range: NSRange) -> Bool {
            if NSLocationInRange(caret, range) { return true }
            guard range.length > 0, caret == NSMaxRange(range) else { return false }
            let last = ns.character(at: caret - 1)
            return last != 0x0A && last != 0x0D
        }
        var theme: MarkdownEditorTheme { config.theme }
        var text: String { ns as String }
        var fullRange: NSRange { NSRange(location: 0, length: ns.length) }
        /// Whether a range falls in the styled region (nil scope = whole doc).
        func inScope(_ r: NSRange) -> Bool {
            guard let scopedRanges else { return true }
            return scopedRanges.contains { NSIntersectionRange($0, r).length > 0 }
        }
        /// Ranges the text enrichment passes scan (edited paragraphs, or whole doc).
        var scanRanges: [NSRange] { scopedRanges ?? [fullRange] }
    }

    // MARK: - Blocks

    private static func styleBlock(_ block: BlockNode, font: NSFont, ctx: Ctx, into attrs: inout [StyledRange]) {
        switch block {
        case .paragraph(_, let inlines):
            styleInlines(inlines, font: font, ctx: ctx, into: &attrs)

        case .heading(let level, let range, let markers, let inlines):
            let fontSize = ctx.config.headings.fontSize(
                for: level,
                baseFontSize: ctx.baseFont.pointSize
            )
            let headingBase = NSFont(name: ctx.fontName, size: fontSize)
                ?? .systemFont(ofSize: fontSize)
            let headingFont = adding(.bold, to: headingBase)
            let naturalLineHeight = ceil(headingFont.ascender - headingFont.descender + headingFont.leading) + 1
            let lineHeight = ctx.config.headings.lineHeight(for: level, fallback: naturalLineHeight)
            let headingPara = NSMutableParagraphStyle()
            headingPara.minimumLineHeight = lineHeight
            headingPara.maximumLineHeight = lineHeight
            headingPara.paragraphSpacingBefore = headingFont.pointSize * ctx.config.headings.topSpacingEm(for: level)
            headingPara.paragraphSpacing = ctx.baseParagraphSpacing
            let baselineOffset = TextStylingService.centeredBaselineOffset(
                font: headingFont,
                lineHeight: lineHeight,
                configuration: ctx.config
            )
            attrs.append((ctx.ns.paragraphRange(for: range), [.paragraphStyle: headingPara]))
            var headingAttributes: [NSAttributedString.Key: Any] = [
                .font: headingFont,
                .foregroundColor: ctx.theme.headingText,
            ]
            if baselineOffset != 0 {
                headingAttributes[.baselineOffset] = baselineOffset
            }
            attrs.append((range, headingAttributes))
            for marker in markers {
                attrs.append((marker, [.foregroundColor: ctx.theme.headingMarker]))
            }
            styleInlines(inlines, font: headingFont, ctx: ctx, into: &attrs)

        case .blockquote(_, let lines, let inlines):
            let quoteFont = ctx.config.blockquote.italicizesText
                ? adding(.italic, to: font)
                : font
            styleBlockquote(lines: lines, font: quoteFont, ctx: ctx, into: &attrs)
            styleInlines(inlines, font: quoteFont, ctx: ctx, into: &attrs)

        case .list(_, let items):
            for item in items {
                styleListItem(item, ctx: ctx, into: &attrs)
                styleInlines(item.inlines, font: font, ctx: ctx, into: &attrs)
            }

        case .codeBlock(let node):
            styleCodeBlock(node, ctx: ctx, into: &attrs)
        case .thematicBreak(let node):
            styleThematicBreak(node, ctx: ctx, into: &attrs)
        case .ext(let node):
            styleExtensionBlock(node, font: font, ctx: ctx, into: &attrs)
        case .blockLatex, .table, .blank:
            break   // Dedicated rendering passes handle these blocks.
        }
    }

    /// Extension fenced block: the extension supplies content ATTRIBUTES only;
    /// they cover the WHOLE block (fence lines included) so the block reads as
    /// one cohesive band — the hidden fences would otherwise sit as uncolored
    /// blank rows above and below the body. Fence lines then mute while the
    /// caret is inside the block and hide otherwise (mirroring code fences —
    /// clear color, unchanged font, so the line keeps its height and layout
    /// stays stable across the active flip).
    private static func styleExtensionBlock(_ node: ExtensionBlockNode, font: NSFont, ctx: Ctx, into attrs: inout [StyledRange]) {
        if let ext = ctx.extensionsByID[node.extensionID] {
            var block = node.range
            // Keep the block's trailing newline out, so the band doesn't
            // bleed a full-width background onto the following line.
            while block.length > 0 {
                let last = ctx.ns.character(at: NSMaxRange(block) - 1)
                guard last == 0x0A || last == 0x0D else { break }
                block.length -= 1
            }
            if block.length > 0 {
                attrs.append((block, ext.contentAttributes(theme: ctx.theme)))
            }
        }
        let markerAttrs: [NSAttributedString.Key: Any] = ctx.isActive(node.range)
            ? [.foregroundColor: ctx.theme.mutedText]
            : [.foregroundColor: NSColor.clear]
        attrs.append((node.openFence, markerAttrs))
        if let close = node.closeFence { attrs.append((close, markerAttrs)) }
        styleInlines(node.inlines, font: font, ctx: ctx, into: &attrs)
    }

    /// Per-line blockquote styling consumes exact AST ranges; no syntax scan
    /// occurs in Presentation or Renderer.
    private static func styleBlockquote(
        lines: [BlockquoteLine],
        font: NSFont,
        ctx: Ctx,
        into attrs: inout [StyledRange]
    ) {
        let style = ctx.config.blockquote
        let blockEnd = lines.last.map { NSMaxRange($0.range) } ?? 0
        for line in lines {
            let textIndent = CGFloat(line.level) * style.indentPerLevel
                + style.indentPerLevel * 0.5
            let para = NSMutableParagraphStyle()
            para.firstLineHeadIndent = textIndent
            para.headIndent = textIndent
            let lineHeight = style.lineHeight
                ?? (ctx.baseLineHeight + style.extraLineHeight)
            para.minimumLineHeight = lineHeight
            para.maximumLineHeight = lineHeight
            // Inner quote lines stay tight (0); the LAST line gets the normal
            para.paragraphSpacing = NSMaxRange(line.range) >= blockEnd
                ? ctx.baseParagraphSpacing
                : 0
            para.paragraphSpacingBefore = 0
            attrs.append((line.range, [.paragraphStyle: para]))

            if line.contentRange.length > 0 {
                attrs.append((line.contentRange, [
                    .foregroundColor: style.textColor ?? ctx.theme.mutedText,
                    .font: font,
                ]))
            }
            let syntaxRange = NSRange(
                location: line.markerRange.location,
                length: line.contentRange.location - line.markerRange.location
            )
            let tokenRange = NSRange(
                location: line.range.location,
                length: NSMaxRange(line.contentRange) - line.range.location
            )
            if ctx.isActive(tokenRange) {
                attrs.append((syntaxRange, [
                    .foregroundColor: ctx.theme.mutedText,
                ]))
            } else {
                attrs.append((syntaxRange, [
                    .foregroundColor: NSColor.clear,
                    .font: ctx.inlineMarkerFont,
                ]))
            }
            // Whole line, not just the first char, so each soft-wrapped visual line
            attrs.append((tokenRange, [.blockquoteLevel: line.level]))
        }
    }

    private static func styleCodeBlock(_ node: CodeBlockNode, ctx: Ctx, into attrs: inout [StyledRange]) {
        attrs.append((node.presentationRange, [
            .font: ctx.codeFont,
            .foregroundColor: ctx.codeForeground,
            .backgroundColor: ctx.codeBackground,
            .paragraphStyle: ctx.codeParagraphStyle,
        ]))
        // Suppress spell-check underlines on the whole fenced block — code is not prose.
        attrs.append((node.presentationRange, [.spellingState: 0]))
        let codeContent = ctx.ns.substring(with: node.contentRange)
        if !codeContent.isEmpty,
           let highlighted = ctx.config.services.syntaxHighlighter.highlight(code: codeContent, language: node.language) {
            highlighted.enumerateAttributes(in: NSRange(location: 0, length: highlighted.length)) { a, r, _ in
                guard let fg = a[.foregroundColor] else { return }
                attrs.append((NSRange(location: node.contentRange.location + r.location, length: r.length), [.foregroundColor: fg]))
            }
        }
        let markerAttrs: [NSAttributedString.Key: Any] = ctx.isActive(node.range)
            ? [.foregroundColor: ctx.theme.mutedText, .font: ctx.codeFont]
            : [.foregroundColor: NSColor.clear, .font: ctx.codeFont]   // hiddenMarkerFont == codeFont
        attrs.append((node.openingLineRange, markerAttrs))
        if let closingMarkerRange = node.closingMarkerRange {
            attrs.append((closingMarkerRange, markerAttrs))
        }
    }

    // MARK: - Inlines (composing)

    private static func styleInlines(
        _ nodes: [InlineNode],
        font: NSFont,
        ctx: Ctx,
        revealEmphasisMarkers: Bool = false,
        into attrs: inout [StyledRange]
    ) {
        for node in nodes {
            switch node {
            case .text:
                break

            case .emphasis(let kind, let range, let markers, let children):
                let composed = adding(traits(for: kind), to: font)
                attrs.append((content(of: markers), [.font: composed]))
                let revealsMarkers = revealEmphasisMarkers || ctx.isActive(range)
                if revealsMarkers {
                    for marker in markers { attrs.append((marker, [.foregroundColor: ctx.theme.mutedText])) }
                }
                styleInlines(
                    children,
                    font: composed,
                    ctx: ctx,
                    revealEmphasisMarkers: revealsMarkers,
                    into: &attrs
                )

            case .ext(let node):
                // Extension-contributed span: the extension supplies content
                // ATTRIBUTES only; every range comes from the parser, so a
                // misbehaving extension can restyle its own span at worst.
                if let ext = ctx.extensionsByID[node.extensionID] {
                    attrs.append((node.contentRange, ext.contentAttributes(theme: ctx.theme)))
                }
                if ctx.isActive(node.range) {
                    for marker in node.markers { attrs.append((marker, [.foregroundColor: ctx.theme.mutedText])) }
                }
                styleInlines(node.children, font: font, ctx: ctx, into: &attrs)

            case .code(let range, let contentRange):
                var contentAttributes: [NSAttributedString.Key: Any] = [
                    .font: ctx.inlineCodeFont,
                    .backgroundColor: ctx.inlineCodeBackground,
                ]
                if let foregroundColor = ctx.inlineCodeForeground {
                    contentAttributes[.foregroundColor] = foregroundColor
                }
                attrs.append((contentRange, contentAttributes))
                // Suppress spell-check underlines on inline `code` spans (markers + content).
                attrs.append((range, [.spellingState: 0]))
                let inactiveMarkerColor: NSColor = ctx.config.markers.inlineCodeMarkerAlpha == 0
                    ? .clear
                    : ctx.theme.mutedText.withAlphaComponent(ctx.config.markers.inlineCodeMarkerAlpha)
                let markerAttrs: [NSAttributedString.Key: Any] = ctx.isActive(range)
                    ? [.foregroundColor: ctx.theme.mutedText, .font: ctx.inlineCodeFont]
                    : [.foregroundColor: inactiveMarkerColor,
                       .font: ctx.inlineMarkerFont]
                for marker in markers(of: range, content: contentRange) { attrs.append((marker, markerAttrs)) }

            case .link(let range, let textRange, let url, let markers, let children):
                styleLink(range: range, textRange: textRange, url: url, markers: markers, children: children, font: font, ctx: ctx, into: &attrs)

            case .wikiLink(let range, let name, _, let markers):
                styleWikiLink(range: range, name: name, markers: markers, ctx: ctx, into: &attrs)

            case .image, .imageEmbed, .inlineLatex, .escape:
                break   // Dedicated rendering passes handle these nodes.
            }
        }
    }

    private static func styleLink(
        range: NSRange, textRange: NSRange, url urlRange: NSRange, markers: [NSRange],
        children: [InlineNode], font: NSFont, ctx: Ctx, into attrs: inout [StyledRange]
    ) {
        attrs.append((range, [.spellingState: 0]))
        let rawTarget = ctx.ns.substring(with: urlRange)
        attrs.append((range, [.markdownLinkTarget: rawTarget]))
        var urlString = rawTarget
        if !urlString.contains("://") { urlString = "https://\(urlString)" }
        let isActive = ctx.isActive(range)
        if let url = URL(string: urlString) {
            if isActive {
                let activeLinkColor = ctx.config.link.activeLinkAlpha == 1
                    ? ctx.theme.link
                    : ctx.theme.link.withAlphaComponent(ctx.config.link.activeLinkAlpha)
                attrs.append((textRange, [
                    .foregroundColor: activeLinkColor,
                ]))
                var destinationAttributes: [NSAttributedString.Key: Any] = [:]
                if let fontSize = ctx.config.link.activeDestinationFontSize {
                    destinationAttributes[.font] = NSFont.systemFont(ofSize: fontSize)
                }
                if let destinationColor = ctx.theme.linkDestinationText {
                    destinationAttributes[.foregroundColor] = destinationColor
                }
                if !destinationAttributes.isEmpty {
                    attrs.append((urlRange, destinationAttributes))
                }
            } else {
                var linkAttributes: [NSAttributedString.Key: Any] = [
                    .link: url,
                    .foregroundColor: ctx.theme.link,
                ]
                if ctx.config.link.underlinesInactiveLinks {
                    linkAttributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                attrs.append((textRange, linkAttributes))
            }
        }
        for marker in markers { attrs.append((marker, [.foregroundColor: ctx.theme.mutedText])) }
        styleInlines(children, font: font, ctx: ctx, into: &attrs)
    }

    private static func styleWikiLink(
        range: NSRange, name: NSRange, markers: [NSRange], ctx: Ctx, into attrs: inout [StyledRange]
    ) {
        attrs.append((range, [.spellingState: 0]))
        let nodeName = ctx.ns.substring(with: name)
        let linkID = ctx.wikiLinkID(range)
        var contentAttrs: [NSAttributedString.Key: Any] = [:]
        if let linkID { contentAttrs[.wikiLinkID] = linkID }
        let state = ctx.config.services.wikiLinks.state(
            displayName: nodeName,
            storedID: linkID,
            range: name
        )
        let accessibilityDescription: String
        switch state {
        case .resolved:
            accessibilityDescription = "笔记链接，\(nodeName)"
            // Keep resolved links visually recognizable while their source
            // markers are active. Only the interactive `.link` attribute is
            // suppressed during editing.
            contentAttrs[.foregroundColor] = ctx.theme.link
            contentAttrs[.underlineStyle] =
                NSUnderlineStyle.single.rawValue
            if !ctx.isActive(range) {
                contentAttrs[.link] = linkID ?? nodeName
            }
        case .pending:
            accessibilityDescription = "待解析的笔记链接，\(nodeName)"
            contentAttrs[.foregroundColor] = ctx.theme.disabledText
            contentAttrs[.underlineStyle] =
                (NSUnderlineStyle.single.rawValue
                    | NSUnderlineStyle.patternDot.rawValue)
            contentAttrs[.toolTip] = "待解析的笔记链接，\(nodeName)"
        case .unavailable:
            accessibilityDescription = "目标不存在的笔记链接，\(nodeName)"
            contentAttrs[.foregroundColor] = ctx.theme.disabledText
            contentAttrs[.underlineStyle] =
                NSUnderlineStyle.single.rawValue
            contentAttrs[.toolTip] = "目标不存在的笔记链接，\(nodeName)"
        }
        contentAttrs[
            NSAttributedString.Key(
                AttributeScopes.AccessibilityAttributes
                    .TextCustomAttribute.name
            )
        ] = [accessibilityDescription]
        if !contentAttrs.isEmpty { attrs.append((name, contentAttrs)) }
        for marker in markers { attrs.append((marker, [.foregroundColor: ctx.theme.mutedText])) }
    }

    // MARK: - Marker shrinking (hide syntax of inactive nodes)

    /// Collapse inactive nodes' markers to a tiny kerned font so syntax vanishes; code/LaTeX skip themselves.
    private static func shrinkInactiveMarkers(in blocks: [BlockNode], ctx: Ctx, into attrs: inout [StyledRange]) {
        for block in blocks where ctx.inScope(block.range) {
            switch block {
            case .heading(_, let range, let markers, let inlines):
                if !ctx.isActive(range) { shrink(markers, ctx: ctx, into: &attrs) }
                shrinkInlineMarkers(inlines, ctx: ctx, into: &attrs)
            case .paragraph(_, let inlines), .blockquote(_, _, let inlines):
                shrinkInlineMarkers(inlines, ctx: ctx, into: &attrs)
            case .list(_, let items):
                // Phase A: shrink only inline markers; the list marker is hidden by the bullet/task pass.
                for item in items { shrinkInlineMarkers(item.inlines, ctx: ctx, into: &attrs) }
            case .ext(let node):
                shrinkInlineMarkers(node.inlines, ctx: ctx, into: &attrs)
            case .codeBlock, .blockLatex, .table, .thematicBreak, .blank:
                break
            }
        }
    }

    /// Shrink inactive markers; an active ancestor reveals its whole subtree via `forceReveal`.
    private static func shrinkInlineMarkers(_ nodes: [InlineNode], ctx: Ctx, forceReveal: Bool = false, into attrs: inout [StyledRange]) {
        for node in nodes {
            switch node {
            case .emphasis(_, let range, let markers, let children):
                let active = forceReveal || ctx.isActive(range)
                if !active { shrink(markers, ctx: ctx, into: &attrs) }
                shrinkInlineMarkers(children, ctx: ctx, forceReveal: active, into: &attrs)
            case .ext(let node):
                let active = forceReveal || ctx.isActive(node.range)
                if !active { shrink(node.markers, ctx: ctx, into: &attrs) }
                shrinkInlineMarkers(node.children, ctx: ctx, forceReveal: active, into: &attrs)
            case .link(let range, _, _, let markers, let children):
                let active = forceReveal || ctx.isActive(range)
                if !active {
                    shrink(markers, ctx: ctx, into: &attrs)
                    if markers.count >= 4 {   // also hide the "(url)" run
                        let hide = NSRange(location: markers[2].location,
                                           length: NSMaxRange(markers[3]) - markers[2].location)
                        attrs.append((hide, [.font: ctx.inlineMarkerFont, .foregroundColor: NSColor.clear]))
                    }
                }
                shrinkInlineMarkers(children, ctx: ctx, forceReveal: active, into: &attrs)
            case .wikiLink(let range, _, _, let markers):
                if !(forceReveal || ctx.isActive(range)) { shrink(markers, ctx: ctx, into: &attrs) }
            case .image(let range, _, _, let markers):
                if !(forceReveal || ctx.isActive(range)) { shrink(markers, ctx: ctx, into: &attrs) }
            case .escape(let range, _, let marker):
                if !(forceReveal || ctx.isActive(range)) { shrink([marker], ctx: ctx, into: &attrs) }
            case .text, .code, .imageEmbed, .inlineLatex:
                break   // own marker handling / not shrunk
            }
        }
    }

    private static func shrink(_ markers: [NSRange], ctx: Ctx, into attrs: inout [StyledRange]) {
        for marker in markers {
            attrs.append((marker, [
                .font: ctx.inlineMarkerFont,
                .foregroundColor: NSColor.clear,
                .kern: -ctx.inlineMarkerFont.pointSize,
            ]))
        }
    }

    // MARK: - Helpers

    private static func traits(for kind: EmphasisKind) -> NSFontDescriptor.SymbolicTraits {
        switch kind {
        case .italic: return .italic
        case .bold: return .bold
        case .boldItalic: return [.bold, .italic]
        }
    }

    private static func adding(_ extra: NSFontDescriptor.SymbolicTraits, to font: NSFont) -> NSFont {
        let merged = font.fontDescriptor.symbolicTraits.union(extra)
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(merged), size: font.pointSize) ?? font
    }

    private static func content(of markers: [NSRange]) -> NSRange {
        let start = NSMaxRange(markers[0])
        return NSRange(location: start, length: markers[1].location - start)
    }

    /// The two backtick marker ranges of an inline code span (range minus content).
    private static func markers(of range: NSRange, content: NSRange) -> [NSRange] {
        [
            NSRange(location: range.location, length: content.location - range.location),
            NSRange(location: NSMaxRange(content), length: NSMaxRange(range) - NSMaxRange(content)),
        ]
    }
}
