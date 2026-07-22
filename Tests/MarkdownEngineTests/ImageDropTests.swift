import AppKit
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("Image file drop")
struct ImageDropTests {
    @Test("Finder file URLs preserve order and image filtering")
    func pasteboardFileOrder() {
        let pasteboard = NSPasteboard(
            name: .init("ImageDropTests.\(UUID().uuidString)")
        )
        defer { pasteboard.releaseGlobally() }
        let first = URL(fileURLWithPath: "/tmp/first.png")
        let unsupported = URL(fileURLWithPath: "/tmp/readme.txt")
        let second = URL(fileURLWithPath: "/tmp/second.jpg")
        pasteboard.clearContents()
        pasteboard.writeObjects([first as NSURL, unsupported as NSURL, second as NSURL])

        #expect(PasteboardImageReader.fileURLs(from: pasteboard) == [
            first, unsupported, second
        ])
        #expect(PasteboardImageReader.imageFileURLs(from: pasteboard) == [
            first, second
        ])
    }

    @Test("multiple dropped images insert as ordered standalone blocks")
    func orderedBlockInsertion() {
        let textView = NativeTextView(frame: .zero)
        textView.isEditable = true
        textView.string = "before after"

        textView.insertBlockEmbeds(
            ["![first](attachments/first.png)", "![second](attachments/second.png)"],
            replacementRange: NSRange(location: 6, length: 0),
            actionName: "Drop Images"
        )

        #expect(textView.string == """
        before
        ![first](attachments/first.png)
        ![second](attachments/second.png)
         after
        """)
    }

    @Test("an entirely rejected batch does not modify source")
    func rejectedBatchDoesNotInsert() {
        let textView = NativeTextView(frame: .zero)
        textView.isEditable = true
        textView.string = "unchanged"

        textView.insertBlockEmbeds(
            [],
            replacementRange: NSRange(location: 4, length: 0),
            actionName: "Drop Images"
        )

        #expect(textView.string == "unchanged")
    }
}
