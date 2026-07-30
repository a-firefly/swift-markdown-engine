import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("AST task-checkbox interaction")
struct TaskCheckboxInteractionTests {
    @Test("initial presentation caches the semantic checkbox region")
    func initialPresentationCache() throws {
        let (textView, coordinator) = makeEditor(text: "- [ ] 汉字")

        coordinator.rebuildTextStorageAndStyle(textView, from: textView.string)

        let region = try #require(textView.presentationInteractionRegions.first {
            if case .taskCheckbox = $0.kind { return true }
            return false
        })
        #expect(region == InteractionRegion(
            kind: .taskCheckbox(isChecked: false),
            range: NSRange(location: 2, length: 3)
        ))
    }

    @Test("hit testing consumes the cached interaction instead of rescanning attributes")
    func hitTestingUsesInteractionCache() throws {
        let (textView, coordinator) = makeEditor(text: "- [ ] 汉字")
        coordinator.rebuildTextStorageAndStyle(textView, from: textView.string)
        let region = try #require(textView.presentationInteractionRegions.first {
            $0.kind == .taskCheckbox(isChecked: false)
        })
        let bridge = try #require(textView.layoutBridge)
        let container = try #require(textView.textContainer)
        textView.textLayoutManager?.ensureLayout(
            for: textView.textLayoutManager!.documentRange
        )
        let anchor = bridge.boundingRect(
            forCharacterRange: region.range,
            in: container
        )
        let size = MdnoteStyleSheet.default.metrics.taskCheckboxSize
        let point = CGPoint(
            x: TaskCheckboxGeometry.boxX(
                contentX: anchor.minX,
                size: size,
                contentGap: textView.configuration.lists.taskList.checkboxContentGap
            ) + size / 2,
            y: anchor.midY
        )

        textView.textStorage?.removeAttribute(
            .taskCheckbox,
            range: NSRange(location: 0, length: textView.textStorage?.length ?? 0)
        )
        let hit = try #require(textView.taskCheckboxHit(at: point))

        #expect(hit.range == region.range)
        #expect(!hit.isChecked)
    }

    @Test("semantic toggle changes only the checkbox source and refreshes its region")
    func semanticToggle() throws {
        let source = "- [ ] 中文内容"
        let (textView, coordinator) = makeEditor(text: source)
        coordinator.rebuildTextStorageAndStyle(textView, from: source)
        let region = try #require(textView.presentationInteractionRegions.first {
            $0.kind == .taskCheckbox(isChecked: false)
        })

        #expect(textView.toggleTaskCheckbox(
            in: region.range,
            isChecked: false
        ))
        #expect(textView.string == "- [x] 中文内容")
        #expect(textView.presentationInteractionRegions.contains {
            $0 == InteractionRegion(
                kind: .taskCheckbox(isChecked: true),
                range: region.range
            )
        })
    }

    @Test("stale interaction range cannot rewrite non-checkbox source")
    func staleRegionIsRejected() {
        let (textView, _) = makeEditor(text: "- [q] 中文内容")

        #expect(!textView.toggleTaskCheckbox(
            in: NSRange(location: 2, length: 3),
            isChecked: false
        ))
        #expect(textView.string == "- [q] 中文内容")

        textView.string = "- [x] 中文内容"
        #expect(!textView.toggleTaskCheckbox(
            in: NSRange(location: 2, length: 3),
            isChecked: false
        ))
        #expect(textView.string == "- [x] 中文内容")
    }

    @Test("cached regions after an edit rebase before scoped replacement")
    func cacheRebaseAndScopedMerge() {
        let textView = NativeTextView(frame: .zero)
        textView.presentationInteractionRegions = [
            InteractionRegion(
                kind: .taskCheckbox(isChecked: false),
                range: NSRange(location: 2, length: 3)
            ),
            InteractionRegion(
                kind: .taskCheckbox(isChecked: true),
                range: NSRange(location: 14, length: 3)
            ),
        ]

        textView.rebaseInteractionRegions(
            editedRange: NSRange(location: 0, length: 1),
            changeInLength: 1
        )
        #expect(textView.presentationInteractionRegions.map(\.range) == [
            NSRange(location: 3, length: 3),
            NSRange(location: 15, length: 3),
        ])

        textView.applyInteractionPresentation(
            MarkdownPresentation(
                styledRanges: [],
                decorations: [],
                interactionRegions: [InteractionRegion(
                    kind: .taskCheckbox(isChecked: true),
                    range: NSRange(location: 3, length: 3)
                )],
                invalidatedRanges: [NSRange(location: 0, length: 10)]
            ),
            documentLength: 24
        )
        #expect(textView.presentationInteractionRegions == [
            InteractionRegion(
                kind: .taskCheckbox(isChecked: true),
                range: NSRange(location: 3, length: 3)
            ),
            InteractionRegion(
                kind: .taskCheckbox(isChecked: true),
                range: NSRange(location: 15, length: 3)
            ),
        ])
    }

    private func makeEditor(
        text: String
    ) -> (NativeTextView, NativeTextViewCoordinator) {
        _ = NSApplication.shared
        let configuration = MdnoteStyleSheet.default.editorConfiguration()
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
        if let textLayoutManager = textView.textLayoutManager {
            let bridge = LayoutBridge(textLayoutManager)
            coordinator.layoutBridge = bridge
            textView.layoutBridge = bridge
        }
        textView.delegate = coordinator
        return (textView, coordinator)
    }
}
