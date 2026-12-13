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

    @Test("异步导入只允许原视图与原选区在原落点插入一次")
    func deferredDrop() throws {
        let view = NativeTextView(frame: .zero)
        view.isEditable = true
        view.string = "甲乙"
        view.setSelectedRange(NSRange(location: 0, length: 0))
        let target = MarkdownImageInsertionTarget()
        target.textView = view
        view.imageDropLocation = 1
        let insert = try #require(target.capture())
        view.imageDropLocation = nil
        #expect(insert(["![图](a.png)", "![图](b.png)"]))
        #expect(view.string == "甲\n![图](a.png)\n![图](b.png)\n乙")
        #expect(!insert(["重复"]))
        view.setSelectedRange(NSRange(location: 1, length: 0))
        let changed = try #require(target.capture())
        view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(!changed(["选区已改变"]))
        let edited = try #require(target.capture())
        view.string = "新正文"
        #expect(!edited(["旧正文"]))
        let detached = try #require(target.capture())
        target.textView = nil
        #expect(!detached(["已关闭"]))
        #expect(view.string == "新正文")
    }
}
