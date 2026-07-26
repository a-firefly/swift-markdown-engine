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

    @MainActor
    @Test("visible image source keeps the font-sized caret policy")
    func visibleImageSourceUsesFontSizedCaret() {
        let textView = NativeTextView(frame: .zero)
        textView.string = "![image](attachment.png)"
        textView.setSelectedRange(NSRange(location: 4, length: 0))
        let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
        textView.textStorage?.addAttribute(.latexIsBlock, value: true, range: fullRange)
        textView.textStorage?.addAttribute(.latexBlockOffsetY, value: CGFloat(35), range: fullRange)

        #expect(!textView.caretUsesCollapsedBlockImageLayout())

        textView.textStorage?.removeAttribute(.latexBlockOffsetY, range: fullRange)
        #expect(textView.caretUsesCollapsedBlockImageLayout())
    }

    @Test("visible image source preserves mdnote body line geometry")
    func visibleImageSourceUsesBodyLineHeight() throws {
        let source = "![image](attachments/example.png)"
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: source)
        let imageIndex = try #require(tokens.firstIndex { $0.kind == .imageLink })
        let services = MarkdownEditorServices(images: FixedImageProvider())
        let configuration = MdnoteStyleSheet.default.editorConfiguration(
            services: services
        )
        let attributes = MarkdownStyler.styleAttributes(
            text: source,
            fontName: fontName,
            fontSize: MdnoteStyleSheet.default.metrics.bodyFontSize,
            caretLocation: 4,
            activeTokenIndices: [imageIndex],
            precomputedTokens: tokens,
            configuration: configuration
        )
        let paragraph = try #require(effectiveParagraph(in: attributes, at: 4))
        let blockOffset = try #require(attributes.compactMap { range, values -> CGFloat? in
            guard NSLocationInRange(4, range) else { return nil }
            return values[.latexBlockOffsetY] as? CGFloat
        }.last)

        #expect(paragraph.minimumLineHeight == 27)
        #expect(paragraph.maximumLineHeight == 27)
        #expect(blockOffset == 27 + configuration.imageEmbed.imageGap)
    }

    @MainActor
    @Test("visible block image height expands the layout viewport upward")
    func blockImageViewportOverscan() {
        let viewport = CGRect(x: 0, y: 500, width: 640, height: 400)
        let expanded = BlockImageViewportGeometry.expandedViewport(
            viewport,
            overscan: 635
        )

        #expect(expanded == CGRect(x: 0, y: -135, width: 640, height: 1_035))

        let textView = NativeTextView(frame: .zero)
        textView.string = "![image](attachment.png)"
        let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
        textView.textStorage?.addAttribute(
            .latexBounds,
            value: NSValue(rect: CGRect(x: 0, y: 0, width: 640, height: 600)),
            range: fullRange
        )
        textView.textStorage?.addAttribute(
            .latexBlockOffsetY,
            value: CGFloat(35),
            range: fullRange
        )

        textView.refreshBlockImageViewportOverscan()
        #expect(textView.blockImageViewportOverscan == 635)

        textView.textStorage?.removeAttribute(.latexBlockOffsetY, range: fullRange)
        textView.refreshBlockImageViewportOverscan()
        #expect(textView.blockImageViewportOverscan == 0)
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

    @Test("mdnote bold uses AST ranges and hides inactive markers without changing source")
    func boldPresentationPipeline() throws {
        let source = "before **bold** after"
        let expectedTokenRange = NSRange(location: 7, length: 8)
        let expectedContentRange = NSRange(location: 9, length: 4)
        let expectedMarkers = [
            NSRange(location: 7, length: 2),
            NSRange(location: 13, length: 2),
        ]
        let token = try #require(
            MarkdownTokenizer.parseTokensViaAST(in: source).first { $0.kind == .bold }
        )

        #expect(token.range == expectedTokenRange)
        #expect(token.contentRange == expectedContentRange)
        #expect(token.markerRanges == expectedMarkers)

        let styleSheet = MdnoteStyleSheet.default
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: 0,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )
        let contentFont = try #require(effectiveFont(in: presentation.styledRanges, at: expectedContentRange.location))

        #expect(contentFont.pointSize == styleSheet.metrics.bodyFontSize)
        #expect(contentFont.fontDescriptor.symbolicTraits.contains(.bold))
        for marker in expectedMarkers {
            #expect(effectiveFont(in: presentation.styledRanges, at: marker.location)?.pointSize == styleSheet.behavior.hiddenMarkerFontSize)
            #expect(effectiveColor(in: presentation.styledRanges, at: marker.location) == .clear)
            #expect(effectiveKern(in: presentation.styledRanges, at: marker.location) == -styleSheet.behavior.hiddenMarkerFontSize)
        }
        #expect(source == "before **bold** after")
    }

    @Test("caret inside mdnote bold reveals markers with the configured syntax color")
    func boldActiveMarkerPresentation() {
        let markerColor = NSColor.systemPurple
        let source = "**bold**"
        let styleSheet = MdnoteStyleSheet(theme: MdnoteTheme(syntaxMarker: markerColor))
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: 4,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )

        for markerLocation in [0, 1, 6, 7] {
            #expect(effectiveColor(in: presentation.styledRanges, at: markerLocation) == markerColor)
            #expect(effectiveFont(in: presentation.styledRanges, at: markerLocation)?.pointSize != styleSheet.behavior.hiddenMarkerFontSize)
        }
    }

    @Test("scoped mdnote bold presentation invalidates only the edited paragraph")
    func boldScopedPresentation() throws {
        let source = "first\n\n**bold** changed\n\nlast"
        let nsSource = source as NSString
        let scope = nsSource.paragraphRange(for: nsSource.range(of: "bold"))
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
        let boldLocation = nsSource.range(of: "bold").location
        let font = try #require(effectiveFont(in: presentation.styledRanges, at: boldLocation))

        #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
        #expect(presentation.invalidatedRanges == [scope])
        #expect(presentation.styledRanges.allSatisfy { NSIntersectionRange($0.range, scope).length > 0 })
    }

    @MainActor
    @Test("copying mdnote bold preserves raw markdown and emits semantic HTML")
    func boldCopyFidelity() throws {
        let source = "before **bold** after"
        let pasteboard = NSPasteboard(name: .init("MdnotePresentationTests.\(UUID().uuidString)"))

        MarkdownPasteboardWriter.write(markdown: source, to: pasteboard)

        #expect(pasteboard.string(forType: .string) == source)
        #expect(pasteboard.string(forType: MarkdownPasteboardWriter.markdownType) == source)
        let htmlData = try #require(pasteboard.data(forType: .html))
        let html = try #require(String(data: htmlData, encoding: .utf8))
        #expect(html.contains("<strong>bold</strong>"))
        pasteboard.clearContents()
    }

    @Test("mdnote italic supports asterisk and underscore AST markers")
    func italicPresentationPipeline() throws {
        let styleSheet = MdnoteStyleSheet.default
        for markerCharacter in ["*", "_"] {
            let source = "before \(markerCharacter)italic\(markerCharacter) after"
            let token = try #require(
                MarkdownTokenizer.parseTokensViaAST(in: source).first { $0.kind == .italic }
            )
            let expectedMarkers = [
                NSRange(location: 7, length: 1),
                NSRange(location: 14, length: 1),
            ]

            #expect(token.range == NSRange(location: 7, length: 8))
            #expect(token.contentRange == NSRange(location: 8, length: 6))
            #expect(token.markerRanges == expectedMarkers)

            let presentation = MarkdownPresentationResolver.resolve(
                text: source,
                fontName: fontName,
                fontSize: styleSheet.metrics.bodyFontSize,
                caretLocation: 0,
                wikiLinkIDProvider: { _ in nil },
                scopedRanges: nil,
                precomputedBlocks: nil,
                configuration: styleSheet.editorConfiguration()
            )
            let contentFont = try #require(effectiveFont(in: presentation.styledRanges, at: 8))

            #expect(contentFont.pointSize == styleSheet.metrics.bodyFontSize)
            #expect(contentFont.fontDescriptor.symbolicTraits.contains(.italic))
            #expect(!contentFont.fontDescriptor.symbolicTraits.contains(.bold))
            for marker in expectedMarkers {
                #expect(effectiveFont(in: presentation.styledRanges, at: marker.location)?.pointSize == styleSheet.behavior.hiddenMarkerFontSize)
                #expect(effectiveColor(in: presentation.styledRanges, at: marker.location) == .clear)
                #expect(effectiveKern(in: presentation.styledRanges, at: marker.location) == -styleSheet.behavior.hiddenMarkerFontSize)
            }
            #expect(source == "before \(markerCharacter)italic\(markerCharacter) after")
        }
    }

    @Test("caret inside mdnote italic reveals markers with the configured syntax color")
    func italicActiveMarkerPresentation() {
        let markerColor = NSColor.systemOrange
        let source = "*italic*"
        let styleSheet = MdnoteStyleSheet(theme: MdnoteTheme(syntaxMarker: markerColor))
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: 4,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )

        for markerLocation in [0, 7] {
            #expect(effectiveColor(in: presentation.styledRanges, at: markerLocation) == markerColor)
            #expect(effectiveFont(in: presentation.styledRanges, at: markerLocation)?.pointSize != styleSheet.behavior.hiddenMarkerFontSize)
        }
    }

    @Test("scoped mdnote italic presentation invalidates only the edited paragraph")
    func italicScopedPresentation() throws {
        let source = "first\n\n*italic* changed\n\nlast"
        let nsSource = source as NSString
        let contentRange = nsSource.range(of: "italic")
        let scope = nsSource.paragraphRange(for: contentRange)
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
        let font = try #require(effectiveFont(in: presentation.styledRanges, at: contentRange.location))

        #expect(font.fontDescriptor.symbolicTraits.contains(.italic))
        #expect(presentation.invalidatedRanges == [scope])
        #expect(presentation.styledRanges.allSatisfy { NSIntersectionRange($0.range, scope).length > 0 })
    }

    @MainActor
    @Test("copying mdnote italic preserves raw markdown and emits semantic HTML")
    func italicCopyFidelity() throws {
        let source = "before *italic* after"
        let pasteboard = NSPasteboard(name: .init("MdnotePresentationTests.\(UUID().uuidString)"))

        MarkdownPasteboardWriter.write(markdown: source, to: pasteboard)

        #expect(pasteboard.string(forType: .string) == source)
        #expect(pasteboard.string(forType: MarkdownPasteboardWriter.markdownType) == source)
        let htmlData = try #require(pasteboard.data(forType: .html))
        let html = try #require(String(data: htmlData, encoding: .utf8))
        #expect(html.contains("<em>italic</em>"))
        pasteboard.clearContents()
    }

    @Test("mdnote bold italic supports triple asterisk and underscore markers")
    func boldItalicPresentationPipeline() throws {
        let styleSheet = MdnoteStyleSheet.default
        for marker in ["***", "___"] {
            let source = "before \(marker)both\(marker) after"
            let token = try #require(
                MarkdownTokenizer.parseTokensViaAST(in: source).first { $0.kind == .boldItalic }
            )
            let expectedMarkers = [
                NSRange(location: 7, length: 3),
                NSRange(location: 14, length: 3),
            ]

            #expect(token.range == NSRange(location: 7, length: 10))
            #expect(token.contentRange == NSRange(location: 10, length: 4))
            #expect(token.markerRanges == expectedMarkers)

            let presentation = MarkdownPresentationResolver.resolve(
                text: source,
                fontName: fontName,
                fontSize: styleSheet.metrics.bodyFontSize,
                caretLocation: 0,
                wikiLinkIDProvider: { _ in nil },
                scopedRanges: nil,
                precomputedBlocks: nil,
                configuration: styleSheet.editorConfiguration()
            )
            let font = try #require(effectiveFont(in: presentation.styledRanges, at: 10))

            #expect(font.pointSize == styleSheet.metrics.bodyFontSize)
            #expect(font.fontDescriptor.symbolicTraits.contains([.bold, .italic]))
            for markerRange in expectedMarkers {
                #expect(effectiveFont(in: presentation.styledRanges, at: markerRange.location)?.pointSize == styleSheet.behavior.hiddenMarkerFontSize)
                #expect(effectiveColor(in: presentation.styledRanges, at: markerRange.location) == .clear)
            }
        }
    }

    @Test("active mdnote emphasis ancestor reveals nested markers with syntax color")
    func activeAncestorRevealsNestedMarkers() {
        let markerColor = NSColor.systemTeal
        let source = "**outer *inner* end**"
        let styleSheet = MdnoteStyleSheet(theme: MdnoteTheme(syntaxMarker: markerColor))
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: 4,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )

        for markerLocation in [0, 1, 8, 14, 19, 20] {
            #expect(effectiveColor(in: presentation.styledRanges, at: markerLocation) == markerColor)
            #expect(effectiveFont(in: presentation.styledRanges, at: markerLocation)?.pointSize != styleSheet.behavior.hiddenMarkerFontSize)
        }
        let nestedFont = effectiveFont(in: presentation.styledRanges, at: 10)
        #expect(nestedFont?.fontDescriptor.symbolicTraits.contains([.bold, .italic]) == true)
    }

    @Test("scoped mdnote nested emphasis presentation stays inside edited paragraph")
    func nestedEmphasisScopedPresentation() throws {
        let source = "first\n\n**outer *inner* end** changed\n\nlast"
        let nsSource = source as NSString
        let contentRange = nsSource.range(of: "inner")
        let scope = nsSource.paragraphRange(for: contentRange)
        let styleSheet = MdnoteStyleSheet.default
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: contentRange.location,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: [scope],
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )
        let font = try #require(effectiveFont(in: presentation.styledRanges, at: contentRange.location))

        #expect(font.fontDescriptor.symbolicTraits.contains([.bold, .italic]))
        #expect(presentation.invalidatedRanges == [scope])
        #expect(presentation.styledRanges.allSatisfy { NSIntersectionRange($0.range, scope).length > 0 })
    }

    @MainActor
    @Test("copying mdnote bold italic preserves source and nested HTML semantics")
    func boldItalicCopyFidelity() throws {
        let source = "before ***both*** after"
        let pasteboard = NSPasteboard(name: .init("MdnotePresentationTests.\(UUID().uuidString)"))

        MarkdownPasteboardWriter.write(markdown: source, to: pasteboard)

        #expect(pasteboard.string(forType: .string) == source)
        #expect(pasteboard.string(forType: MarkdownPasteboardWriter.markdownType) == source)
        let htmlData = try #require(pasteboard.data(forType: .html))
        let html = try #require(String(data: htmlData, encoding: .utf8))
        #expect(html.contains("<strong><em>both</em></strong>"))
        pasteboard.clearContents()
    }

    @Test("mdnote inline code uses its AST ranges and dedicated visual style")
    func inlineCodePresentationPipeline() throws {
        let textColor = NSColor.systemPink
        let backgroundColor = NSColor.systemGray.withAlphaComponent(0.2)
        let source = "before `code` after"
        let styleSheet = MdnoteStyleSheet(theme: MdnoteTheme(
            inlineCodeText: textColor,
            inlineCodeBackground: backgroundColor
        ))
        let token = try #require(
            MarkdownTokenizer.parseTokensViaAST(in: source).first { $0.kind == .inlineCode }
        )

        #expect(token.range == NSRange(location: 7, length: 6))
        #expect(token.contentRange == NSRange(location: 8, length: 4))
        #expect(token.markerRanges == [NSRange(location: 7, length: 1), NSRange(location: 12, length: 1)])

        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: 0,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )
        let codeFont = try #require(effectiveFont(in: presentation.styledRanges, at: 8))

        #expect(codeFont.pointSize == 14)
        #expect(codeFont.fontDescriptor.symbolicTraits.contains(.monoSpace))
        #expect(effectiveColor(in: presentation.styledRanges, at: 8) == textColor)
        #expect(effectiveBackgroundColor(in: presentation.styledRanges, at: 8) == backgroundColor)
        for markerLocation in [7, 12] {
            #expect(effectiveFont(in: presentation.styledRanges, at: markerLocation)?.pointSize == styleSheet.behavior.hiddenMarkerFontSize)
            #expect(effectiveColor(in: presentation.styledRanges, at: markerLocation) == .clear)
        }
        #expect(source == "before `code` after")
    }

    @Test("caret inside mdnote inline code reveals markers at inline code font size")
    func inlineCodeActiveMarkerPresentation() {
        let markerColor = NSColor.systemPurple
        let source = "`code`"
        let styleSheet = MdnoteStyleSheet(theme: MdnoteTheme(syntaxMarker: markerColor))
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: 3,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )

        for markerLocation in [0, 5] {
            #expect(effectiveColor(in: presentation.styledRanges, at: markerLocation) == markerColor)
            #expect(effectiveFont(in: presentation.styledRanges, at: markerLocation)?.pointSize == 14)
        }
    }

    @Test("scoped mdnote inline code presentation stays inside edited paragraph")
    func inlineCodeScopedPresentation() throws {
        let source = "first\n\n`code` changed\n\nlast"
        let nsSource = source as NSString
        let contentRange = nsSource.range(of: "code")
        let scope = nsSource.paragraphRange(for: contentRange)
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
        let font = try #require(effectiveFont(in: presentation.styledRanges, at: contentRange.location))

        #expect(font.pointSize == 14)
        #expect(font.fontDescriptor.symbolicTraits.contains(.monoSpace))
        #expect(presentation.invalidatedRanges == [scope])
        #expect(presentation.styledRanges.allSatisfy { NSIntersectionRange($0.range, scope).length > 0 })
    }

    @MainActor
    @Test("copying mdnote inline code preserves source and emits code HTML")
    func inlineCodeCopyFidelity() throws {
        let source = "before `code` after"
        let pasteboard = NSPasteboard(name: .init("MdnotePresentationTests.\(UUID().uuidString)"))

        MarkdownPasteboardWriter.write(markdown: source, to: pasteboard)

        #expect(pasteboard.string(forType: .string) == source)
        #expect(pasteboard.string(forType: MarkdownPasteboardWriter.markdownType) == source)
        let htmlData = try #require(pasteboard.data(forType: .html))
        let html = try #require(String(data: htmlData, encoding: .utf8))
        #expect(html.contains("<code>code</code>"))
        pasteboard.clearContents()
    }

    @Test("mdnote strikethrough uses extension AST ranges and secondary styling")
    func strikethroughPresentationPipeline() throws {
        let secondaryColor = NSColor.systemPurple
        let source = "before ~~gone~~ after"
        let styleSheet = MdnoteStyleSheet(theme: MdnoteTheme(secondaryText: secondaryColor))
        let configuration = styleSheet.editorConfiguration(extensions: [StrikethroughExtension()])
        let token = try #require(
            MarkdownTokenizer.parseTokensViaAST(
                in: source,
                registry: configuration.extensionRegistry
            ).first { $0.kind == .extensionSpan(StrikethroughExtension.identifier) }
        )

        #expect(token.range == NSRange(location: 7, length: 8))
        #expect(token.contentRange == NSRange(location: 9, length: 4))
        #expect(token.markerRanges == [NSRange(location: 7, length: 2), NSRange(location: 13, length: 2)])

        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: 0,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: configuration
        )

        #expect(effectiveColor(in: presentation.styledRanges, at: 9) == secondaryColor)
        #expect(effectiveStrikethroughStyle(in: presentation.styledRanges, at: 9) == NSUnderlineStyle.single.rawValue)
        #expect(effectiveStrikethroughColor(in: presentation.styledRanges, at: 9) == secondaryColor)
        for markerLocation in [7, 8, 13, 14] {
            #expect(effectiveFont(in: presentation.styledRanges, at: markerLocation)?.pointSize == styleSheet.behavior.hiddenMarkerFontSize)
            #expect(effectiveColor(in: presentation.styledRanges, at: markerLocation) == .clear)
        }
        #expect(source == "before ~~gone~~ after")
    }

    @Test("caret inside mdnote strikethrough reveals markers with syntax color")
    func strikethroughActiveMarkerPresentation() {
        let markerColor = NSColor.systemOrange
        let source = "~~gone~~"
        let styleSheet = MdnoteStyleSheet(theme: MdnoteTheme(syntaxMarker: markerColor))
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: 4,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration(extensions: [StrikethroughExtension()])
        )

        for markerLocation in [0, 1, 6, 7] {
            #expect(effectiveColor(in: presentation.styledRanges, at: markerLocation) == markerColor)
            #expect(effectiveFont(in: presentation.styledRanges, at: markerLocation)?.pointSize != styleSheet.behavior.hiddenMarkerFontSize)
        }
    }

    @Test("mdnote strikethrough composes with nested emphasis")
    func strikethroughNestedEmphasisPresentation() throws {
        let source = "~~**gone**~~"
        let styleSheet = MdnoteStyleSheet.default
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: 5,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration(extensions: [StrikethroughExtension()])
        )
        let font = try #require(effectiveFont(in: presentation.styledRanges, at: 4))

        #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
        #expect(effectiveStrikethroughStyle(in: presentation.styledRanges, at: 4) == NSUnderlineStyle.single.rawValue)
    }

    @Test("scoped mdnote strikethrough presentation stays inside edited paragraph")
    func strikethroughScopedPresentation() {
        let source = "first\n\n~~gone~~ changed\n\nlast"
        let nsSource = source as NSString
        let contentRange = nsSource.range(of: "gone")
        let scope = nsSource.paragraphRange(for: contentRange)
        let styleSheet = MdnoteStyleSheet.default
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: NSMaxRange(scope),
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: [scope],
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration(extensions: [StrikethroughExtension()])
        )

        #expect(effectiveStrikethroughStyle(in: presentation.styledRanges, at: contentRange.location) == NSUnderlineStyle.single.rawValue)
        #expect(presentation.invalidatedRanges == [scope])
        #expect(presentation.styledRanges.allSatisfy { NSIntersectionRange($0.range, scope).length > 0 })
    }

    @MainActor
    @Test("copying mdnote strikethrough preserves source and emits del HTML")
    func strikethroughCopyFidelity() throws {
        let source = "before ~~gone~~ after"
        let pasteboard = NSPasteboard(name: .init("MdnotePresentationTests.\(UUID().uuidString)"))

        MarkdownPasteboardWriter.write(
            markdown: source,
            to: pasteboard,
            extensions: [StrikethroughExtension()]
        )

        #expect(pasteboard.string(forType: .string) == source)
        #expect(pasteboard.string(forType: MarkdownPasteboardWriter.markdownType) == source)
        let htmlData = try #require(pasteboard.data(forType: .html))
        let html = try #require(String(data: htmlData, encoding: .utf8))
        #expect(html.contains("<del>gone</del>"))
        pasteboard.clearContents()
    }

    @Test("mdnote link uses AST ranges, hides inactive destination, and projects interaction")
    func linkPresentationPipeline() throws {
        let linkColor = NSColor.systemPink
        let source = "before [site](example.com) after"
        let styleSheet = MdnoteStyleSheet(theme: MdnoteTheme(linkText: linkColor))
        let configuration = styleSheet.editorConfiguration(extensions: [StrikethroughExtension()])
        let token = try #require(
            MarkdownTokenizer.parseTokensViaAST(in: source).first { $0.kind == .link }
        )

        #expect(token.range == NSRange(location: 7, length: 19))
        #expect(token.contentRange == NSRange(location: 8, length: 4))
        #expect(token.markerRanges == [
            NSRange(location: 7, length: 1),
            NSRange(location: 12, length: 1),
            NSRange(location: 13, length: 1),
            NSRange(location: 25, length: 1),
        ])

        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: 0,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: configuration
        )

        #expect(effectiveColor(in: presentation.styledRanges, at: 8) == linkColor)
        #expect(effectiveUnderlineStyle(in: presentation.styledRanges, at: 8) == nil)
        #expect(effectiveLink(in: presentation.styledRanges, at: 8)?.absoluteString == "https://example.com")
        for markerLocation in [7, 12, 13, 14, 25] {
            #expect(effectiveFont(in: presentation.styledRanges, at: markerLocation)?.pointSize == styleSheet.behavior.hiddenMarkerFontSize)
            #expect(effectiveColor(in: presentation.styledRanges, at: markerLocation) == .clear)
        }
        #expect(presentation.interactionRegions.contains {
            $0.kind == .link(target: "example.com") && $0.range == token.range
        })
        #expect(source == "before [site](example.com) after")
    }

    @Test("caret inside mdnote link reveals 12pt destination and keeps full link color")
    func linkActivePresentation() {
        let linkColor = NSColor.systemPink
        let secondaryColor = NSColor.systemPurple
        let markerColor = NSColor.systemOrange
        let source = "[site](example.com)"
        let styleSheet = MdnoteStyleSheet(theme: MdnoteTheme(
            secondaryText: secondaryColor,
            syntaxMarker: markerColor,
            linkText: linkColor
        ))
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: 3,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: styleSheet.editorConfiguration()
        )

        #expect(effectiveColor(in: presentation.styledRanges, at: 1) == linkColor)
        #expect(effectiveLink(in: presentation.styledRanges, at: 1) == nil)
        for markerLocation in [0, 5, 6, 18] {
            #expect(effectiveColor(in: presentation.styledRanges, at: markerLocation) == markerColor)
            #expect(effectiveFont(in: presentation.styledRanges, at: markerLocation)?.pointSize != styleSheet.behavior.hiddenMarkerFontSize)
        }
        #expect(effectiveFont(in: presentation.styledRanges, at: 7)?.pointSize == 12)
        #expect(effectiveColor(in: presentation.styledRanges, at: 7) == secondaryColor.withAlphaComponent(0.5))
        #expect(presentation.interactionRegions.contains {
            $0.kind == .link(target: "example.com") && $0.range == NSRange(location: 0, length: 19)
        })
    }

    @Test("mdnote link composes with nested emphasis")
    func linkNestedEmphasisPresentation() throws {
        let source = "[**site**](example.com)"
        let styleSheet = MdnoteStyleSheet.default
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
        let font = try #require(effectiveFont(in: presentation.styledRanges, at: 3))

        #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
        #expect(effectiveLink(in: presentation.styledRanges, at: 3)?.absoluteString == "https://example.com")
    }

    @Test("scoped mdnote link presentation stays inside edited paragraph")
    func linkScopedPresentation() {
        let source = "first\n\n[site](example.com) changed\n\nlast"
        let nsSource = source as NSString
        let contentRange = nsSource.range(of: "site")
        let scope = nsSource.paragraphRange(for: contentRange)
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

        #expect(effectiveLink(in: presentation.styledRanges, at: contentRange.location)?.absoluteString == "https://example.com")
        #expect(presentation.invalidatedRanges == [scope])
        #expect(presentation.styledRanges.allSatisfy { NSIntersectionRange($0.range, scope).length > 0 })
    }

    @MainActor
    @Test("copying mdnote link preserves source and emits anchor HTML")
    func linkCopyFidelity() throws {
        let source = "before [site](https://example.com) after"
        let pasteboard = NSPasteboard(name: .init("MdnotePresentationTests.\(UUID().uuidString)"))

        MarkdownPasteboardWriter.write(markdown: source, to: pasteboard)

        #expect(pasteboard.string(forType: .string) == source)
        #expect(pasteboard.string(forType: MarkdownPasteboardWriter.markdownType) == source)
        let htmlData = try #require(pasteboard.data(forType: .html))
        let html = try #require(String(data: htmlData, encoding: .utf8))
        #expect(html.contains("<a href=\"https://example.com\">site</a>"))
        pasteboard.clearContents()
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

    private func effectiveBackgroundColor(in ranges: [StyledRange], at location: Int) -> NSColor? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let color = styledRange.attributes[.backgroundColor] as? NSColor else {
                return result
            }
            return color
        }
    }

    private func effectiveStrikethroughStyle(in ranges: [StyledRange], at location: Int) -> Int? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let style = styledRange.attributes[.strikethroughStyle] as? Int else {
                return result
            }
            return style
        }
    }

    private func effectiveStrikethroughColor(in ranges: [StyledRange], at location: Int) -> NSColor? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let color = styledRange.attributes[.strikethroughColor] as? NSColor else {
                return result
            }
            return color
        }
    }

    private func effectiveUnderlineStyle(in ranges: [StyledRange], at location: Int) -> Int? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let style = styledRange.attributes[.underlineStyle] as? Int else {
                return result
            }
            return style
        }
    }

    private func effectiveLink(in ranges: [StyledRange], at location: Int) -> URL? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let url = styledRange.attributes[.link] as? URL else {
                return result
            }
            return url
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

    private func effectiveKern(in ranges: [StyledRange], at location: Int) -> CGFloat? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let kern = styledRange.attributes[.kern] as? CGFloat else {
                return result
            }
            return kern
        }
    }
}

private struct FixedImageProvider: EmbeddedImageProvider, @unchecked Sendable {
    func state(for reference: EmbeddedImageRequest) -> MarkdownImageState {
        .ready(
            image: NSImage(size: NSSize(width: 640, height: 400)),
            revision: 1
        )
    }

    func fingerprint() -> AnyHashable { 1 }
}
