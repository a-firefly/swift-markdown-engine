import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("mdnote list caret and mouse snapping")
struct MdnoteListNavigationTests {
    @Test("presentation projects complete unordered ordered task and nested prefixes")
    func completeSemanticPrefixes() {
        let source = "- item\n12) item\n- [ ] task\n  * nested"
        let (textView, coordinator) = makeEditor(text: source)

        coordinator.rebuildTextStorageAndStyle(textView, from: source)

        let prefixes = textView.presentationInteractionRegions.compactMap {
            $0.kind == .listPrefix ? $0.range : nil
        }
        #expect(prefixes == [
            NSRange(location: 0, length: 2),
            NSRange(location: 7, length: 4),
            NSRange(location: 16, length: 6),
            NSRange(location: 27, length: 4),
        ])
        #expect(textView.presentationInteractionRegions.contains {
            $0 == InteractionRegion(
                kind: .taskCheckbox(isChecked: false),
                range: NSRange(location: 18, length: 3)
            )
        })
    }

    @Test("invalid mdnote task syntax keeps only the ordinary list prefix")
    func invalidTaskPrefix() {
        let source = "* [ ] task"
        let (textView, coordinator) = makeEditor(text: source)

        coordinator.rebuildTextStorageAndStyle(textView, from: source)

        #expect(textView.presentationInteractionRegions.contains {
            $0 == InteractionRegion(
                kind: .listPrefix,
                range: NSRange(location: 0, length: 2)
            )
        })
        #expect(!textView.presentationInteractionRegions.contains {
            if case .taskCheckbox = $0.kind { return true }
            return false
        })
    }

    @Test("Left from list content start crosses the hidden prefix")
    func moveLeftAcrossPrefix() {
        for source in ["abc\n- item", "abc\n12) item", "abc\n- [ ] task"] {
            let (textView, coordinator) = makeEditor(text: source)
            coordinator.rebuildTextStorageAndStyle(textView, from: source)
            let prefix = textView.presentationInteractionRegions.first {
                $0.kind == .listPrefix && $0.range.location > 0
            }!
            textView.setSelectedRange(NSRange(
                location: NSMaxRange(prefix.range),
                length: 0
            ))

            #expect(coordinator.textView(
                textView,
                doCommandBy: #selector(NSResponder.moveLeft(_:))
            ), "source: \(source)")
            #expect(textView.selectedRange().location == 3, "source: \(source)")
        }
    }

    @Test("Right from a line break skips the next complete prefix including CRLF")
    func moveRightAcrossPrefix() {
        let cases = [
            ("abc\n- item", 3, 6),
            ("abc\n12) item", 3, 8),
            ("abc\r\n- [ ] task", 3, 11),
        ]

        for (source, caret, expected) in cases {
            let (textView, coordinator) = makeEditor(text: source)
            coordinator.rebuildTextStorageAndStyle(textView, from: source)
            textView.setSelectedRange(NSRange(location: caret, length: 0))

            #expect(coordinator.textView(
                textView,
                doCommandBy: #selector(NSResponder.moveRight(_:))
            ), "source: \(source)")
            #expect(textView.selectedRange().location == expected, "source: \(source)")
        }
    }

    @Test("Right inside a prefix and line-start commands land at semantic content")
    func prefixAndLineStartCommands() {
        let source = "  12) item"
        let (textView, coordinator) = makeEditor(text: source)
        coordinator.rebuildTextStorageAndStyle(textView, from: source)

        textView.setSelectedRange(NSRange(location: 3, length: 0))
        #expect(coordinator.textView(
            textView,
            doCommandBy: #selector(NSResponder.moveRight(_:))
        ))
        #expect(textView.selectedRange().location == 6)

        textView.setSelectedRange(NSRange(location: 9, length: 0))
        #expect(coordinator.textView(
            textView,
            doCommandBy: #selector(NSResponder.moveToBeginningOfLine(_:))
        ))
        #expect(textView.selectedRange().location == 6)
    }

    @Test("mouse insertion resolution uses the same semantic prefix cache")
    func mouseInsertionResolution() {
        let source = "- [x] task"
        let (textView, coordinator) = makeEditor(text: source)
        coordinator.rebuildTextStorageAndStyle(textView, from: source)

        for location in 0..<6 {
            #expect(textView.listContentStart(forInsertionAt: location) == 6)
        }
        #expect(textView.listContentStart(forInsertionAt: 6) == nil)
        #expect(textView.listContentStart(forInsertionAt: 8) == nil)
    }

    @Test("selection and disabled helpers preserve AppKit navigation")
    func navigationFallthrough() {
        let (selectedView, selectedCoordinator) = makeEditor(text: "- item")
        selectedCoordinator.rebuildTextStorageAndStyle(
            selectedView,
            from: selectedView.string
        )
        selectedView.setSelectedRange(NSRange(location: 2, length: 2))
        #expect(!selectedCoordinator.textView(
            selectedView,
            doCommandBy: #selector(NSResponder.moveLeft(_:))
        ))

        var configuration = MdnoteStyleSheet.default.editorConfiguration()
        configuration.lists.helpersEnabled = false
        let (disabledView, disabledCoordinator) = makeEditor(
            text: "- item",
            configuration: configuration
        )
        disabledCoordinator.rebuildTextStorageAndStyle(
            disabledView,
            from: disabledView.string
        )
        disabledView.setSelectedRange(NSRange(location: 2, length: 0))
        #expect(!disabledCoordinator.textView(
            disabledView,
            doCommandBy: #selector(NSResponder.moveLeft(_:))
        ))
    }

    private func makeEditor(
        text: String,
        configuration: MarkdownEditorConfiguration = MdnoteStyleSheet.default.editorConfiguration()
    ) -> (NativeTextView, NativeTextViewCoordinator) {
        _ = NSApplication.shared
        let textView = NativeTextView(
            frame: NSRect(x: 0, y: 0, width: 800, height: 600)
        )
        textView.isEditable = true
        textView.configuration = configuration
        textView.string = text
        textView.setSelectedRange(NSRange(
            location: (text as NSString).length,
            length: 0
        ))
        let coordinator = NativeTextViewCoordinator(
            text: .constant(text),
            fontName: "SF Pro Text",
            fontSize: 15,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.configuration = configuration
        coordinator.textView = textView
        textView.delegate = coordinator
        coordinator.lastSyncedText = text
        coordinator.lastComputedStorage = text
        coordinator.previousDisplayLength = (text as NSString).length
        return (textView, coordinator)
    }
}
