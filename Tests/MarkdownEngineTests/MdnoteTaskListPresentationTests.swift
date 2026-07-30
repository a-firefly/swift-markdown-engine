import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MarkdownEngine

@MainActor
@Suite("mdnote task-list presentation")
struct MdnoteTaskListPresentationTests {
    private var styleSheet: MdnoteStyleSheet { .default }
    private var fontName: String { NSFont.systemFont(ofSize: 15).fontName }

    @Test("dash lowercase task markers project checkbox semantics")
    func validTaskMarkers() throws {
        let source = "- [ ] open\n- [x] done"
        let presentation = resolve(source)

        #expect(presentation.decorations.map(\.kind) == [
            .taskCheckbox(isChecked: false),
            .taskCheckbox(isChecked: true),
        ])
        #expect(presentation.decorations.map(\.range) == [
            NSRange(location: 2, length: 3),
            NSRange(location: 13, length: 3),
        ])
        #expect(presentation.interactionRegions.map(\.kind) == [
            .listPrefix,
            .taskCheckbox(isChecked: false),
            .listPrefix,
            .taskCheckbox(isChecked: true),
        ])
        #expect(!presentation.decorations.contains { $0.kind == .bullet })
    }

    @Test("unsupported task forms degrade to ordinary unordered lists")
    func invalidTaskFormsBecomeBullets() {
        for source in ["* [ ] task", "+ [x] task", "- [X] task", "- [ ]", "- [] task"] {
            let presentation = resolve(source)

            #expect(!presentation.decorations.contains {
                if case .taskCheckbox = $0.kind { return true }
                return false
            }, "\(source) must not project task semantics")
            #expect(presentation.decorations.contains { $0.kind == .bullet })
        }
    }

    @Test("completed task keeps body text unchanged")
    func completedTaskHasNoStrikethrough() {
        let presentation = resolve("- [x] done")

        #expect(!presentation.styledRanges.contains { styledRange in
            NSLocationInRange(6, styledRange.range)
                && styledRange.attributes[.strikethroughStyle] != nil
        })
    }

    @Test("mdnote maps strict dialect, size, and semantic checkbox colors")
    func configuration() throws {
        let configuration = styleSheet.editorConfiguration()
        let taskList = configuration.lists.taskList
        let palette = try #require(taskList.checkboxPalette)

        #expect(taskList.markerPolicy == .dashOnly)
        #expect(!taskList.acceptsUppercaseX)
        #expect(taskList.requiresTrailingWhitespace)
        #expect(!taskList.strikethroughCompletedItems)
        #expect(taskList.checkboxSize == 14)
        #expect(taskList.checkboxContentGap == 6)
        #expect(palette.uncheckedBorder.isEqual(styleSheet.theme.taskUncheckedBorder))
        #expect(palette.checkedFill.isEqual(styleSheet.theme.taskCheckedFill))
        #expect(palette.checkedMark.isEqual(styleSheet.theme.taskCheckedMark))
        #expect(TaskCheckboxGeometry.size(
            for: .systemFont(ofSize: 15),
            preferredSize: taskList.checkboxSize
        ) == 14)
    }

    @Test("task paragraphs use mdnote source whitespace and content hanging indent")
    func paragraphGeometry() throws {
        let font = NSFont(name: fontName, size: styleSheet.metrics.bodyFontSize)
            ?? .systemFont(ofSize: styleSheet.metrics.bodyFontSize)

        let topLevel = try #require(effectiveParagraph(in: resolve("- [ ] task").styledRanges, at: 0))
        let visualIndent = ("  " as NSString).size(withAttributes: [.font: font]).width
        let sourceMarkerWidth = ("- " as NSString).size(withAttributes: [.font: font]).width
        let checkboxSlot = styleSheet.metrics.taskCheckboxSize
            + styleSheet.metrics.taskCheckboxContentGap
        let slotCorrection = max(0, checkboxSlot - sourceMarkerWidth)
        let hiddenFont = NSFont(
            name: fontName,
            size: styleSheet.behavior.hiddenMarkerFontSize
        ) ?? .systemFont(ofSize: styleSheet.behavior.hiddenMarkerFontSize)
        let hiddenPrefixWidth = ("[ ] " as NSString)
            .size(withAttributes: [.font: hiddenFont]).width
        let expectedFirstLineIndent = visualIndent + slotCorrection - hiddenPrefixWidth
        let expectedWrappedIndent = visualIndent + max(checkboxSlot, sourceMarkerWidth)
        #expect(topLevel.minimumLineHeight == 27)
        #expect(topLevel.maximumLineHeight == 27)
        #expect(abs(topLevel.firstLineHeadIndent - expectedFirstLineIndent) < 0.01)
        #expect(abs(topLevel.headIndent - expectedWrappedIndent) < 0.01)

        let nested = try #require(effectiveParagraph(in: resolve("  - [ ] task").styledRanges, at: 0))
        #expect(abs(nested.firstLineHeadIndent - (slotCorrection - hiddenPrefixWidth)) < 0.01)
        #expect(abs(nested.headIndent - expectedWrappedIndent) < 0.01)
    }

    @Test("checked and unchecked tasks keep Chinese content at the same horizontal position")
    func chineseContentDoesNotShiftWhenToggled() throws {
        let unchecked = try firstContentX(in: "- [ ] 汉字")
        let checked = try firstContentX(in: "- [x] 汉字")

        #expect(abs(unchecked - checked) < 0.001)
    }

    @Test("checkbox follows the vertically centered body baseline")
    func checkboxVerticalGeometry() {
        let configuration = styleSheet.editorConfiguration()
        let font = NSFont.systemFont(ofSize: styleSheet.metrics.bodyFontSize)
        let baselineOffset = TextStylingService.centeredBaselineOffset(
            font: font,
            lineHeight: styleSheet.metrics.bodyLineHeight,
            configuration: configuration
        )
        let size = styleSheet.metrics.taskCheckboxSize
        let boxY = TaskCheckboxGeometry.boxY(
            baselineY: 30,
            baselineOffset: baselineOffset,
            font: font,
            size: size
        )
        let expectedCenterY = 30
            - baselineOffset
            + (max(0, -font.descender) - max(0, font.ascender)) / 2

        #expect(abs(boxY + size / 2 - expectedCenterY) < 0.01)
    }

    @Test("caret in task prefix reveals source without changing paragraph geometry")
    func activePrefix() throws {
        let source = "- [ ] task"
        let presentation = resolve(source, caret: 3)
        let paragraph = try #require(effectiveParagraph(in: presentation.styledRanges, at: 0))

        #expect(!presentation.decorations.contains {
            if case .taskCheckbox = $0.kind { return true }
            return false
        })
        #expect(paragraph.minimumLineHeight == 27)
        #expect(!hasCollapsedFont(at: 3, in: presentation.styledRanges))
    }

    @Test("task content keeps nested inline presentation")
    func inlineContent() throws {
        let presentation = resolve("- [ ] **important** task")
        let font = try #require(effectiveFont(in: presentation.styledRanges, at: 8))

        #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
    }

    @Test("mdnote task input follows the same strict semantic policy")
    func inputUsesStrictPolicy() {
        let validSource = "- [x] done"
        let (validView, _) = makeEditor(text: validSource)
        let validEnd = (validSource as NSString).length
        validView.setSelectedRange(NSRange(location: validEnd, length: 0))
        validView.insertText("\n", replacementRange: NSRange(location: validEnd, length: 0))
        #expect(validView.string == "- [x] done\n- [ ] ")

        for source in ["* [ ] task", "- [X] task", "- [ ]"] {
            let (textView, _) = makeEditor(text: source)
            let end = (source as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))
            textView.insertText("\n", replacementRange: NSRange(location: end, length: 0))

            let marker = String(source.prefix(1))
            #expect(textView.string == source + "\n" + marker + " ")
        }
    }

    @Test("empty task exits once and blocks TSM marker-only replay")
    func emptyTaskExit() {
        let source = "- [ ] "
        let (textView, coordinator) = makeEditor(text: source)
        textView.setSelectedRange(NSRange(location: 6, length: 0))

        textView.insertText("\n", replacementRange: NSRange(location: 6, length: 0))

        #expect(textView.string == "")
        #expect(coordinator.pendingTSMBlockExitSuppression?.removedPrefix == source)

        // 部分 macOS 输入法只从 TSM 通道回放基础列表前缀 `- `。
        textView.insertText("- ", replacementRange: NSRange(location: 0, length: 0))

        #expect(textView.string == "")
        #expect(coordinator.pendingTSMBlockExitSuppression == nil)
    }

    @Test("upstream defaults retain permissive task syntax and completed strike")
    func upstreamDefaultsRemainAvailable() {
        for source in ["* [ ] task", "- [X] task"] {
            let presentation = resolve(source, configuration: .default)
            #expect(presentation.decorations.contains {
                if case .taskCheckbox = $0.kind { return true }
                return false
            })
        }

        let completed = resolve("- [x] done", configuration: .default)
        #expect(completed.styledRanges.contains { styledRange in
            NSLocationInRange(6, styledRange.range)
                && styledRange.attributes[.strikethroughStyle] != nil
        })
    }

    private func makeEditor(text: String) -> (NativeTextView, NativeTextViewCoordinator) {
        _ = NSApplication.shared
        let configuration = styleSheet.editorConfiguration()
        let textView = NativeTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        textView.isEditable = true
        textView.configuration = configuration
        let coordinator = NativeTextViewCoordinator(
            text: .constant(text),
            fontName: "SF Pro Text",
            fontSize: 14,
            isWikiLinkActive: .constant(false),
            onWikiLinkActivate: nil,
            onInlineSelectionChange: nil
        )
        coordinator.configuration = configuration
        coordinator.textView = textView
        textView.delegate = coordinator
        textView.string = text
        coordinator.lastSyncedText = text
        coordinator.lastComputedStorage = text
        coordinator.previousDisplayLength = (text as NSString).length
        return (textView, coordinator)
    }

    private func resolve(
        _ source: String,
        caret: Int = -1,
        configuration: MarkdownEditorConfiguration? = nil
    ) -> MarkdownPresentation {
        MarkdownPresentationResolver.resolve(
            text: source,
            fontName: fontName,
            fontSize: styleSheet.metrics.bodyFontSize,
            caretLocation: caret,
            wikiLinkIDProvider: { _ in nil },
            scopedRanges: nil,
            precomputedBlocks: nil,
            configuration: configuration ?? styleSheet.editorConfiguration()
        )
    }

    private func effectiveParagraph(
        in ranges: [StyledRange],
        at location: Int
    ) -> NSParagraphStyle? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let paragraph = styledRange.attributes[.paragraphStyle] as? NSParagraphStyle else {
                return result
            }
            return paragraph
        }
    }

    private func hasCollapsedFont(at location: Int, in ranges: [StyledRange]) -> Bool {
        ranges.contains { styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let font = styledRange.attributes[.font] as? NSFont else { return false }
            return font.pointSize == styleSheet.behavior.hiddenMarkerFontSize
        }
    }

    private func effectiveFont(in ranges: [StyledRange], at location: Int) -> NSFont? {
        ranges.reduce(nil) { result, styledRange in
            guard NSLocationInRange(location, styledRange.range),
                  let font = styledRange.attributes[.font] as? NSFont else { return result }
            return font
        }
    }

    private func firstContentX(in source: String) throws -> CGFloat {
        let presentation = resolve(source)
        let paragraph = try #require(effectiveParagraph(
            in: presentation.styledRanges,
            at: 0
        ))
        let baseFont = NSFont(name: fontName, size: styleSheet.metrics.bodyFontSize)
            ?? .systemFont(ofSize: styleSheet.metrics.bodyFontSize)
        let attributed = NSMutableAttributedString(
            string: source,
            attributes: [.font: baseFont]
        )
        for styledRange in presentation.styledRanges {
            for key in [NSAttributedString.Key.font, .kern] {
                if let value = styledRange.attributes[key] {
                    attributed.addAttribute(key, value: value, range: styledRange.range)
                }
            }
        }
        let contentLocation = 6
        let prefix = attributed.attributedSubstring(
            from: NSRange(location: 0, length: contentLocation)
        )
        return paragraph.firstLineHeadIndent + prefix.size().width
    }
}
