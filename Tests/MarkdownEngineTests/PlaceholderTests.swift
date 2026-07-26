import AppKit
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("Editor placeholder")
struct PlaceholderTests {
    @Test("占位文本使用与空文档光标一致的行高和基线")
    func alignsWithEmptyDocumentCaret() throws {
        let styleSheet = MdnoteStyleSheet.default
        let configuration = styleSheet.editorConfiguration()
        let font = NSFont.systemFont(
            ofSize: styleSheet.metrics.bodyFontSize
        )
        let textView = NativeTextView(frame: .zero)
        textView.configuration = configuration
        textView.baseFont = font
        textView.font = font

        textView.setPlaceholder(
            NSAttributedString(
                string: "开始写笔记",
                attributes: [.font: font]
            )
        )

        let placeholder = try #require(
            textView.placeholderView?.attributedText
        )
        let paragraph = try #require(
            placeholder.attribute(
                .paragraphStyle,
                at: 0,
                effectiveRange: nil
            ) as? NSParagraphStyle
        )
        let baselineOffset = try #require(
            placeholder.attribute(
                .baselineOffset,
                at: 0,
                effectiveRange: nil
            ) as? CGFloat
        )

        #expect(
            paragraph.minimumLineHeight
                == styleSheet.metrics.bodyLineHeight
        )
        #expect(
            baselineOffset
                == (styleSheet.metrics.bodyLineHeight - font.pointSize) / 2
        )
    }
}
