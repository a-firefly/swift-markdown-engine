import AppKit
import Foundation

/// AST 样式解析后的统一输出。Renderer 和 Input 后续只消费该投影，不再各自解析 Markdown。
struct MarkdownPresentation {
    let styledRanges: [StyledRange]
    let decorations: [Decoration]
    let interactionRegions: [InteractionRegion]
    let invalidatedRanges: [NSRange]
}

struct Decoration {
    enum Kind: Equatable {
        case bullet
        case taskCheckbox(isChecked: Bool)
        case horizontalRule
        case blockquote(level: Int)
    }

    let kind: Kind
    let range: NSRange
}

struct InteractionRegion: Equatable {
    enum Kind: Equatable {
        case taskCheckbox(isChecked: Bool)
        case listPrefix
        case link(target: String)
    }

    let kind: Kind
    let range: NSRange
}

enum MarkdownPresentationResolver {
    static func resolve(
        text: String,
        fontName: String,
        fontSize: CGFloat,
        caretLocation: Int,
        selection: NSRange? = nil,
        wikiLinkIDProvider: @escaping (NSRange) -> String?,
        scopedRanges: [NSRange]?,
        precomputedBlocks: [Block]?,
        configuration: MarkdownEditorConfiguration,
        performanceDocumentID: String? = nil,
        includeAutoLinks: Bool = true
    ) -> MarkdownPresentation {
        let styledRanges = MarkdownASTStyler.styleAttributes(
            text: text,
            fontName: fontName,
            fontSize: fontSize,
            caretLocation: caretLocation,
            selection: selection,
            wikiLinkIDProvider: wikiLinkIDProvider,
            scopedRanges: scopedRanges,
            precomputedBlocks: precomputedBlocks,
            configuration: configuration,
            performanceDocumentID: performanceDocumentID,
            includeAutoLinks: includeAutoLinks
        )

        let projectionStartedAt = PerfTrace.timestamp()
        let decorations = styledRanges.compactMap(decoration(from:))
        let interactionRegions = styledRanges.compactMap(interactionRegion(from:))
        let fullRange = NSRange(location: 0, length: (text as NSString).length)
        if let performanceDocumentID {
            PerfTrace.noteLoadStage(
                "样式/Presentation 投影",
                documentID: performanceDocumentID,
                startedAt: projectionStartedAt,
                detail: "ranges=\(styledRanges.count)"
            )
        }

        return MarkdownPresentation(
            styledRanges: styledRanges,
            decorations: decorations,
            interactionRegions: interactionRegions,
            invalidatedRanges: scopedRanges ?? [fullRange]
        )
    }

    private static func decoration(from styledRange: StyledRange) -> Decoration? {
        let (range, attributes) = styledRange
        if let checked = attributes[.taskCheckbox] as? Bool {
            return Decoration(kind: .taskCheckbox(isChecked: checked), range: range)
        }
        if attributes[.bulletMarker] as? Bool == true {
            return Decoration(kind: .bullet, range: range)
        }
        if attributes[.thematicBreak] as? Bool == true {
            return Decoration(kind: .horizontalRule, range: range)
        }
        if let level = attributes[.blockquoteLevel] as? Int {
            return Decoration(kind: .blockquote(level: level), range: range)
        }
        return nil
    }

    private static func interactionRegion(from styledRange: StyledRange) -> InteractionRegion? {
        let (range, attributes) = styledRange
        if let checked = attributes[.taskCheckbox] as? Bool {
            return InteractionRegion(kind: .taskCheckbox(isChecked: checked), range: range)
        }
        if attributes[.markdownListPrefix] as? Bool == true {
            return InteractionRegion(kind: .listPrefix, range: range)
        }
        if let target = attributes[.markdownLinkTarget] as? String {
            return InteractionRegion(kind: .link(target: target), range: range)
        }
        return nil
    }
}
