import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("mdnote AST code blocks")
struct MdnoteCodeBlockTests {
    private struct StubSyntaxHighlighter: SyntaxHighlighter {
        let background = NSColor.systemGray
        var appearanceDidChangeNotification: Notification.Name? { nil }

        func codeFont(size: CGFloat) -> NSFont {
            .monospacedSystemFont(ofSize: size, weight: .regular)
        }

        func backgroundColor() -> NSColor { background }

        func highlight(code: String, language: String?) -> NSAttributedString? {
            NSAttributedString(
                string: code,
                attributes: [.foregroundColor: NSColor.systemPurple]
            )
        }
    }

    private var styleSheet: MdnoteStyleSheet { .default }
    private var fontName: String { NSFont.systemFont(ofSize: 15).fontName }

    @Test("AST preserves fence info body and CRLF ranges")
    func semanticRanges() throws {
        let source = "```` swift  \r\nlet x\r\n````\r\n"
        let node = try #require(codeBlock(in: source))

        #expect(node == CodeBlockNode(
            range: NSRange(location: 0, length: 27),
            presentationRange: NSRange(location: 0, length: 25),
            openingLineRange: NSRange(location: 0, length: 14),
            openingMarkerRange: NSRange(location: 0, length: 4),
            infoRange: NSRange(location: 5, length: 5),
            contentRange: NSRange(location: 14, length: 7),
            closingLineRange: NSRange(location: 21, length: 6),
            closingMarkerRange: NSRange(location: 21, length: 4),
            language: "swift"
        ))
    }

    @Test("unclosed fence runs to EOF without inventing a closing marker")
    func unclosedFence() throws {
        let source = "```js\nx\n"
        let node = try #require(codeBlock(in: source))

        #expect(node.range == NSRange(location: 0, length: 8))
        #expect(node.presentationRange == NSRange(location: 0, length: 7))
        #expect(node.contentRange == NSRange(location: 6, length: 2))
        #expect(node.closingLineRange == nil)
        #expect(node.closingMarkerRange == nil)
        #expect(node.language == "js")
    }

    @Test("mdnote code presentation consumes fixed metrics and semantic colors")
    func presentation() throws {
        let source = "```swift\nlet x = 1\n```"
        let resolved = resolve(source, caret: -1)
        let body = (source as NSString).range(of: "let x = 1").location
        let paragraph: NSParagraphStyle = try #require(
            effectiveAttribute(.paragraphStyle, at: body, in: resolved)
        )
        let font: NSFont = try #require(effectiveAttribute(.font, at: body, in: resolved))
        let foreground: NSColor = try #require(
            effectiveAttribute(.foregroundColor, at: body, in: resolved)
        )
        let background: NSColor = try #require(
            effectiveAttribute(.backgroundColor, at: body, in: resolved)
        )
        let openingColor: NSColor = try #require(
            effectiveAttribute(.foregroundColor, at: 0, in: resolved)
        )

        #expect(font.pointSize == 14)
        #expect(paragraph.minimumLineHeight == 27)
        #expect(paragraph.maximumLineHeight == 27)
        #expect(foreground == styleSheet.theme.codeBlockText)
        #expect(background == styleSheet.theme.codeBlockBackground)
        #expect(openingColor == .clear)
    }

    @Test("active code block reveals both fences without changing geometry")
    func activeMarkers() throws {
        let source = "```swift\nlet x = 1\n```"
        let resolved = resolve(source, caret: 12)
        let close = (source as NSString).range(of: "```", options: .backwards).location
        let openColor: NSColor = try #require(
            effectiveAttribute(.foregroundColor, at: 0, in: resolved)
        )
        let closeColor: NSColor = try #require(
            effectiveAttribute(.foregroundColor, at: close, in: resolved)
        )
        let paragraph: NSParagraphStyle = try #require(
            effectiveAttribute(.paragraphStyle, at: 0, in: resolved)
        )

        #expect(openColor == styleSheet.theme.syntaxMarker)
        #expect(closeColor == styleSheet.theme.syntaxMarker)
        #expect(paragraph.minimumLineHeight == 27)
        #expect(paragraph.maximumLineHeight == 27)
    }

    @Test("renderer background geometry remains full width")
    func rendererGeometry() {
        let rect = CodeBlockGeometry.backgroundRect(
            leftEdge: 10,
            minY: 20,
            maxY: 74,
            containerWidth: 240
        )

        #expect(rect == CGRect(x: 10, y: 20, width: 240, height: 54))
    }

    @Test("HTML export consumes AST body and language ranges")
    func htmlExport() {
        #expect(MarkdownHTMLRenderer.html(from: "```swift\r\nlet x = 1\r\n```")
            == "<pre><code class=\"language-swift\">let x = 1</code></pre>")
        #expect(MarkdownHTMLRenderer.html(from: "```js\nconst x = 1")
            == "<pre><code class=\"language-js\">const x = 1</code></pre>")
    }

    @Test("Enter completes only a semantic unclosed opening fence")
    func enterCompletion() {
        let textView = makeEditor(text: "```swift")
        textView.setSelectedRange(NSRange(location: 8, length: 0))

        textView.insertText("\n", replacementRange: textView.selectedRange())

        #expect(textView.string == "```swift\n\n```")
        #expect(textView.selectedRange() == NSRange(location: 9, length: 0))
    }

    @Test("default code style uses natural metrics and highlighter colors")
    func upstreamDefaults() {
        let style = MarkdownEditorConfiguration.default.codeBlock

        #expect(style.fontSize == nil)
        #expect(style.lineHeight == nil)
        #expect(style.foregroundColor == nil)
        #expect(style.backgroundColor == nil)
        #expect(style.fontSizeScale == 0.85)
    }

    @Test("mdnote can delegate code background and token colors to the upstream highlighter")
    func syntaxHighlighterPalette() throws {
        let source = "```swift\nlet x = 1\n```"
        let highlighter = StubSyntaxHighlighter()
        let configuration = styleSheet.editorConfiguration(
            services: MarkdownEditorServices(syntaxHighlighter: highlighter),
            useSyntaxHighlighterCodeBlockBackground: true
        )
        let presentation = MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: -1,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: configuration
        )
        let body = (source as NSString).range(of: "let x = 1").location
        let foreground: NSColor = try #require(
            effectiveAttribute(.foregroundColor, at: body, in: presentation)
        )
        let background: NSColor = try #require(
            effectiveAttribute(.backgroundColor, at: body, in: presentation)
        )

        #expect(configuration.codeBlock.backgroundColor == nil)
        #expect(foreground == .systemPurple)
        #expect(background == highlighter.background)
    }

    @Test("行内代码留白支持多反引号且保留原始文本")
    func inlineCodePadding() throws {
        let source = "before ``a`b`` after"
        var configuration = styleSheet.editorConfiguration()
        configuration.inlineCode.horizontalPadding = 8
        for caret in [-1, 10] {
            let presentation = MarkdownPresentationResolver.resolve(
                text: source, fontName: fontName, fontSize: 15,
                caretLocation: caret, wikiLinkIDProvider: { _ in nil },
                scopedRanges: nil, precomputedBlocks: nil, configuration: configuration
            )
            for location in [7, 12] {
                let font: NSFont = try #require(effectiveAttribute(.font, at: location, in: presentation))
                let kern: CGFloat = try #require(effectiveAttribute(.kern, at: location, in: presentation))
                let color: NSColor = try #require(effectiveAttribute(.backgroundColor, at: location, in: presentation))
                let markerWidth = ("``" as NSString).size(withAttributes: [.font: font]).width
                let expectedWidth = caret == -1 ? 8 : markerWidth + 8
                #expect(abs(markerWidth + kern * 2 - expectedWidth) < 0.01)
                #expect(color == styleSheet.theme.inlineCodeBackground)
            }
        }
        #expect(MarkdownHTMLRenderer.html(from: source) == "<p>before <code>a`b</code> after</p>")
    }

    @Test("圆角行内代码共用代码块配色且禁用系统矩形底色")
    func roundedInlineCodePresentation() throws {
        let source = "before `code` after"
        var configuration = styleSheet.editorConfiguration()
        configuration.codeBlock.backgroundColor = .systemGray
        configuration.inlineCode.backgroundColor = nil
        configuration.inlineCode.cornerRadius = 4
        configuration.inlineCode.horizontalPadding = 4
        let presentation = MarkdownPresentationResolver.resolve(
            text: source, fontName: fontName, fontSize: 15,
            caretLocation: -1, wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil, precomputedBlocks: nil, configuration: configuration
        )
        for index in 7...12 {
            let color: NSColor? = effectiveAttribute(.inlineCodeBackground, at: index, in: presentation)
            let rectangle: NSColor? = effectiveAttribute(.backgroundColor, at: index, in: presentation)
            #expect(color == .systemGray)
            #expect(rectangle == nil)
        }
        let outside: NSColor? = effectiveAttribute(.inlineCodeBackground, at: 6, in: presentation)
        #expect(outside == nil)
    }

    private func codeBlock(in source: String) -> CodeBlockNode? {
        DocumentAST.parse(source).compactMap { block -> CodeBlockNode? in
            guard case .codeBlock(let node) = block else { return nil }
            return node
        }.first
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

    private func effectiveAttribute<T>(
        _ key: NSAttributedString.Key,
        at location: Int,
        in presentation: MarkdownPresentation
    ) -> T? {
        var value: T?
        for range in presentation.styledRanges where NSLocationInRange(location, range.range) {
            if let candidate = range.attributes[key] as? T {
                value = candidate
            }
        }
        return value
    }

    private func makeEditor(text: String) -> NativeTextView {
        _ = NSApplication.shared
        let textView = NativeTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        textView.isEditable = true
        textView.configuration = styleSheet.editorConfiguration()
        let coordinator = NativeTextViewCoordinator(
            text: .constant(text),
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.configuration = textView.configuration
        coordinator.textView = textView
        textView.delegate = coordinator
        textView.string = text
        coordinator.lastSyncedText = text
        coordinator.lastComputedStorage = text
        coordinator.previousDisplayLength = (text as NSString).length
        return textView
    }
}
