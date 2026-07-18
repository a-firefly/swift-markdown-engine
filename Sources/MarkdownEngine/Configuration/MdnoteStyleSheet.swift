import AppKit
import Foundation

/// mdnote 的语义颜色。颜色与字体指标分离，因此切换主题不需要重新解析 Markdown。
public struct MdnoteTheme: Sendable {
    public var bodyText: NSColor
    public var secondaryText: NSColor
    public var syntaxMarker: NSColor
    public var headingText: NSColor
    public var headingMarker: NSColor
    public var linkText: NSColor
    public var inlineCodeText: NSColor
    public var inlineCodeBackground: NSColor
    public var codeBlockText: NSColor
    public var codeBlockBackground: NSColor
    public var blockquoteText: NSColor
    public var blockquoteBar: NSColor
    public var tableText: NSColor
    public var tableHeaderText: NSColor
    public var tableBorder: NSColor
    public var tableHeaderBackground: NSColor
    public var horizontalRule: NSColor
    public var taskUncheckedBorder: NSColor
    public var taskCheckedFill: NSColor
    public var taskCheckedMark: NSColor
    public var selectionAccent: NSColor

    public init(
        bodyText: NSColor = .labelColor,
        secondaryText: NSColor = .secondaryLabelColor,
        syntaxMarker: NSColor = .secondaryLabelColor,
        headingText: NSColor = .labelColor,
        headingMarker: NSColor = .secondaryLabelColor,
        linkText: NSColor = .linkColor,
        inlineCodeText: NSColor = .labelColor,
        inlineCodeBackground: NSColor = .quaternaryLabelColor,
        codeBlockText: NSColor = .labelColor,
        codeBlockBackground: NSColor = .textBackgroundColor,
        blockquoteText: NSColor = .secondaryLabelColor,
        blockquoteBar: NSColor = .separatorColor,
        tableText: NSColor = .labelColor,
        tableHeaderText: NSColor = .labelColor,
        tableBorder: NSColor = .separatorColor,
        tableHeaderBackground: NSColor = .quaternaryLabelColor,
        horizontalRule: NSColor = .separatorColor,
        taskUncheckedBorder: NSColor = .secondaryLabelColor,
        taskCheckedFill: NSColor = .systemGreen,
        taskCheckedMark: NSColor = .white,
        selectionAccent: NSColor = .controlAccentColor
    ) {
        self.bodyText = bodyText
        self.secondaryText = secondaryText
        self.syntaxMarker = syntaxMarker
        self.headingText = headingText
        self.headingMarker = headingMarker
        self.linkText = linkText
        self.inlineCodeText = inlineCodeText
        self.inlineCodeBackground = inlineCodeBackground
        self.codeBlockText = codeBlockText
        self.codeBlockBackground = codeBlockBackground
        self.blockquoteText = blockquoteText
        self.blockquoteBar = blockquoteBar
        self.tableText = tableText
        self.tableHeaderText = tableHeaderText
        self.tableBorder = tableBorder
        self.tableHeaderBackground = tableHeaderBackground
        self.horizontalRule = horizontalRule
        self.taskUncheckedBorder = taskUncheckedBorder
        self.taskCheckedFill = taskCheckedFill
        self.taskCheckedMark = taskCheckedMark
        self.selectionAccent = selectionAccent
    }

    public static let `default` = MdnoteTheme()

    var editorTheme: MarkdownEditorTheme {
        MarkdownEditorTheme(
            bodyText: bodyText,
            headingText: headingText,
            mutedText: syntaxMarker,
            headingMarker: headingMarker,
            link: linkText,
            linkDestinationText: secondaryText.withAlphaComponent(0.5),
            strikethroughText: secondaryText,
            strikethroughColor: secondaryText
        )
    }
}

/// mdnote 的排版指标，使用绝对 point 值保持 TextKit 1 版本的视觉规格。
public struct MdnoteMetrics: Sendable {
    public var bodyFontSize: CGFloat
    public var bodyLineHeight: CGFloat
    public var inlineCodeFontSize: CGFloat
    public var codeBlockFontSize: CGFloat
    public var codeBlockLineHeight: CGFloat
    public var codeBlockParagraphSpacing: CGFloat
    public var codeBlockHorizontalIndent: CGFloat
    public var headingFontSizes: [CGFloat]
    public var headingLineHeights: [CGFloat]
    public var headingTopSpacingEm: [CGFloat]
    public var paragraphSpacingFactor: CGFloat
    public var unorderedListMinimumIndentSpaces: Int
    public var orderedListMinimumIndentSpaces: Int
    public var unorderedListBulletFontSize: CGFloat
    public var taskCheckboxSize: CGFloat
    public var taskCheckboxContentGap: CGFloat
    public var tableCellHorizontalPadding: CGFloat
    public var tableCellVerticalPadding: CGFloat
    public var tableBorderWidth: CGFloat
    public var tableMinimumColumnContentWidth: CGFloat
    public var tableParagraphSpacingFactor: CGFloat
    public var horizontalRuleThickness: CGFloat
    public var horizontalRuleHorizontalInset: CGFloat

    public init(
        bodyFontSize: CGFloat = 15,
        bodyLineHeight: CGFloat = 27,
        inlineCodeFontSize: CGFloat = 14,
        codeBlockFontSize: CGFloat = 14,
        codeBlockLineHeight: CGFloat = 27,
        codeBlockParagraphSpacing: CGFloat = 2,
        codeBlockHorizontalIndent: CGFloat = 12,
        headingFontSizes: [CGFloat] = [34, 28, 24, 20, 18, 16],
        headingLineHeights: [CGFloat] = [68, 56, 48, 40, 36, 32],
        headingTopSpacingEm: [CGFloat] = [0, 0, 0, 0, 0, 0],
        paragraphSpacingFactor: CGFloat = 0,
        unorderedListMinimumIndentSpaces: Int = 2,
        orderedListMinimumIndentSpaces: Int = 2,
        unorderedListBulletFontSize: CGFloat = 30,
        taskCheckboxSize: CGFloat = 14,
        taskCheckboxContentGap: CGFloat = 6,
        tableCellHorizontalPadding: CGFloat = 12,
        tableCellVerticalPadding: CGFloat = 6,
        tableBorderWidth: CGFloat = 1,
        tableMinimumColumnContentWidth: CGFloat = 16,
        tableParagraphSpacingFactor: CGFloat = 0.5,
        horizontalRuleThickness: CGFloat = 1,
        horizontalRuleHorizontalInset: CGFloat = 0
    ) {
        self.bodyFontSize = bodyFontSize
        self.bodyLineHeight = bodyLineHeight
        self.inlineCodeFontSize = inlineCodeFontSize
        self.codeBlockFontSize = codeBlockFontSize
        self.codeBlockLineHeight = codeBlockLineHeight
        self.codeBlockParagraphSpacing = codeBlockParagraphSpacing
        self.codeBlockHorizontalIndent = codeBlockHorizontalIndent
        self.headingFontSizes = headingFontSizes
        self.headingLineHeights = headingLineHeights
        self.headingTopSpacingEm = headingTopSpacingEm
        self.paragraphSpacingFactor = paragraphSpacingFactor
        self.unorderedListMinimumIndentSpaces = unorderedListMinimumIndentSpaces
        self.orderedListMinimumIndentSpaces = orderedListMinimumIndentSpaces
        self.unorderedListBulletFontSize = unorderedListBulletFontSize
        self.taskCheckboxSize = taskCheckboxSize
        self.taskCheckboxContentGap = taskCheckboxContentGap
        self.tableCellHorizontalPadding = tableCellHorizontalPadding
        self.tableCellVerticalPadding = tableCellVerticalPadding
        self.tableBorderWidth = tableBorderWidth
        self.tableMinimumColumnContentWidth = tableMinimumColumnContentWidth
        self.tableParagraphSpacingFactor = tableParagraphSpacingFactor
        self.horizontalRuleThickness = horizontalRuleThickness
        self.horizontalRuleHorizontalInset = horizontalRuleHorizontalInset
    }

    public static let `default` = MdnoteMetrics()
}

/// mdnote 首批迁移所需的编辑行为。后续输入能力继续在此扩展，而不是散落到应用层。
public struct MdnoteBehavior: Sendable {
    public var hiddenMarkerFontSize: CGFloat
    public var inlineCodeMarkerAlpha: CGFloat
    public var autoClosePairsEnabled: Bool
    public var spellChecking: SpellCheckingPolicy
    public var rawSourceMode: Bool
    public var caretHeightPolicy: CaretHeightPolicy
    public var textVerticalAlignment: TextVerticalAlignment

    public init(
        hiddenMarkerFontSize: CGFloat = 0.1,
        inlineCodeMarkerAlpha: CGFloat = 0,
        autoClosePairsEnabled: Bool = false,
        spellChecking: SpellCheckingPolicy = SpellCheckingPolicy(
            continuousSpellChecking: false,
            grammarChecking: false,
            automaticSpellingCorrection: false
        ),
        rawSourceMode: Bool = false,
        caretHeightPolicy: CaretHeightPolicy = .fontSize,
        textVerticalAlignment: TextVerticalAlignment = .centered
    ) {
        self.hiddenMarkerFontSize = hiddenMarkerFontSize
        self.inlineCodeMarkerAlpha = inlineCodeMarkerAlpha
        self.autoClosePairsEnabled = autoClosePairsEnabled
        self.spellChecking = spellChecking
        self.rawSourceMode = rawSourceMode
        self.caretHeightPolicy = caretHeightPolicy
        self.textVerticalAlignment = textVerticalAlignment
    }

    public static let `default` = MdnoteBehavior()
}

/// mdnote 可控的 Presentation 配置入口。
public struct MdnoteStyleSheet: Sendable {
    public var theme: MdnoteTheme
    public var metrics: MdnoteMetrics
    public var behavior: MdnoteBehavior

    public init(
        theme: MdnoteTheme = .default,
        metrics: MdnoteMetrics = .default,
        behavior: MdnoteBehavior = .default
    ) {
        self.theme = theme
        self.metrics = metrics
        self.behavior = behavior
    }

    public static let `default` = MdnoteStyleSheet()

    public func editorConfiguration(
        services: MarkdownEditorServices = .default,
        useSyntaxHighlighterCodeBlockBackground: Bool = false,
        extensions: [any MarkdownExtension] = []
    ) -> MarkdownEditorConfiguration {
        MarkdownEditorConfiguration(
            theme: theme.editorTheme,
            services: services,
            markers: MarkerStyle(
                hiddenMarkerFontSize: behavior.hiddenMarkerFontSize,
                inlineCodeMarkerAlpha: behavior.inlineCodeMarkerAlpha
            ),
            codeBlock: CodeBlockStyle(
                fontSize: metrics.codeBlockFontSize,
                lineHeight: metrics.codeBlockLineHeight,
                foregroundColor: theme.codeBlockText,
                backgroundColor: useSyntaxHighlighterCodeBlockBackground
                    ? nil
                    : theme.codeBlockBackground,
                paragraphSpacing: metrics.codeBlockParagraphSpacing,
                horizontalIndent: metrics.codeBlockHorizontalIndent
            ),
            inlineCode: InlineCodeStyle(
                fontSize: metrics.inlineCodeFontSize,
                foregroundColor: theme.inlineCodeText,
                backgroundColor: theme.inlineCodeBackground
            ),
            lists: ListStyle(
                autoClosePairsEnabled: behavior.autoClosePairsEnabled,
                indentPolicy: .spaces(2),
                lineHeight: metrics.bodyLineHeight,
                unorderedIndentation: .sourceWhitespace(
                    minimumSpaces: metrics.unorderedListMinimumIndentSpaces
                ),
                orderedIndentation: .sourceWhitespace(
                    minimumSpaces: metrics.orderedListMinimumIndentSpaces
                ),
                taskList: TaskListStyle(
                    markerPolicy: .dashOnly,
                    acceptsUppercaseX: false,
                    requiresTrailingWhitespace: true,
                    strikethroughCompletedItems: false,
                    checkboxSize: metrics.taskCheckboxSize,
                    checkboxContentGap: metrics.taskCheckboxContentGap,
                    checkboxPalette: TaskCheckboxPalette(
                        uncheckedBorder: theme.taskUncheckedBorder,
                        checkedFill: theme.taskCheckedFill,
                        checkedMark: theme.taskCheckedMark
                    )
                ),
                bulletFontSize: metrics.unorderedListBulletFontSize
            ),
            headings: HeadingStyle(
                fontSizes: metrics.headingFontSizes,
                lineHeights: metrics.headingLineHeights,
                topSpacingEm: metrics.headingTopSpacingEm
            ),
            horizontalRule: HorizontalRuleStyle(
                color: theme.horizontalRule,
                markerColor: theme.syntaxMarker,
                lineHeight: metrics.bodyLineHeight,
                thickness: metrics.horizontalRuleThickness,
                horizontalInset: metrics.horizontalRuleHorizontalInset
            ),
            blockquote: BlockquoteStyle(
                lineHeight: metrics.bodyLineHeight,
                textColor: theme.blockquoteText,
                barColor: theme.blockquoteBar,
                italicizesText: true
            ),
            table: TableStyle(
                textColor: theme.tableText,
                headerTextColor: theme.tableHeaderText,
                borderColor: theme.tableBorder,
                headerBackgroundColor: theme.tableHeaderBackground,
                cellHorizontalPadding: metrics.tableCellHorizontalPadding,
                cellVerticalPadding: metrics.tableCellVerticalPadding,
                borderWidth: metrics.tableBorderWidth,
                minimumColumnContentWidth: metrics.tableMinimumColumnContentWidth,
                paragraphSpacingFactor: metrics.tableParagraphSpacingFactor
            ),
            link: LinkStyle(
                activeLinkAlpha: 1,
                activeDestinationFontSize: 12,
                underlinesInactiveLinks: false
            ),
            paragraph: ParagraphStyle(
                spacingFactor: metrics.paragraphSpacingFactor,
                lineHeightExtraSpacing: 0,
                lineHeight: metrics.bodyLineHeight
            ),
            caret: CaretStyle(heightPolicy: behavior.caretHeightPolicy),
            textVerticalAlignment: behavior.textVerticalAlignment,
            spellChecking: behavior.spellChecking,
            rawSourceMode: behavior.rawSourceMode,
            extensions: extensions
        )
    }
}
