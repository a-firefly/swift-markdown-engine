import AppKit
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("Image paste handling")
struct ImagePasteHandlingTests {
    @Test("PNG data wins when the pasteboard exposes multiple image flavors")
    func pngDataTakesPriority() {
        let pasteboard = NSPasteboard(
            name: .init("ImagePasteHandlingTests.\(UUID().uuidString)")
        )
        defer { pasteboard.releaseGlobally() }
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        pasteboard.clearContents()
        pasteboard.setData(Data([0x49, 0x49]), forType: .tiff)
        pasteboard.setData(png, forType: .png)

        #expect(PasteboardImageReader.canPasteImage(from: pasteboard))
        #expect(PasteboardImageReader.imageData(from: pasteboard) == png)
    }

    @Test("plain text remains outside the image paste path")
    func plainTextFallsThrough() {
        let pasteboard = NSPasteboard(
            name: .init("ImagePasteHandlingTests.\(UUID().uuidString)")
        )
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("ordinary text", forType: .string)

        #expect(!PasteboardImageReader.canPasteImage(from: pasteboard))
        #expect(PasteboardImageReader.imageData(from: pasteboard) == nil)
    }

    @Test("nil result falls through to the remaining paste pipeline")
    func nilFallsThrough() {
        let (textView, pasteboard) = makeTextView()
        defer { pasteboard.releaseGlobally() }
        textView.onPasteImage = { _ in nil }

        #expect(!textView.handleImagePaste(from: pasteboard))
        #expect(textView.string == "unchanged")
    }

    @Test("empty result consumes a cancelled image paste without mutation")
    func emptyResultIsConsumed() {
        let (textView, pasteboard) = makeTextView()
        defer { pasteboard.releaseGlobally() }
        textView.onPasteImage = { _ in "" }

        #expect(textView.handleImagePaste(from: pasteboard))
        #expect(textView.string == "unchanged")
    }

    @Test("Markdown result inserts a standalone image block")
    func markdownResultInserts() {
        let (textView, pasteboard) = makeTextView()
        defer { pasteboard.releaseGlobally() }
        textView.setSelectedRange(NSRange(location: 9, length: 0))
        textView.onPasteImage = { _ in "![photo](attachments/photo.png)" }

        #expect(textView.handleImagePaste(from: pasteboard))
        #expect(textView.string == "unchanged\n![photo](attachments/photo.png)")
    }

    private func makeTextView() -> (NativeTextView, NSPasteboard) {
        let textView = NativeTextView(frame: .zero)
        textView.isEditable = true
        textView.string = "unchanged"
        let pasteboard = NSPasteboard(
            name: .init("ImagePasteHandlingTests.\(UUID().uuidString)")
        )
        return (textView, pasteboard)
    }
}
