import AppKit

/// 直接在 TextKit 的裁剪区绘图，避免 AppKit 为整个高表创建第二份位图。
final class BodyWidthTableImageRepresentation: NSCustomImageRep {
    func drawClipped(in rect: CGRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        let clip = context.boundingBoxOfClipPath
        guard !clip.isEmpty else { return }
        _ = drawingHandler?(clip)
    }
}

extension MarkdownStyler {
    /// 正文宽度不足以容纳列时，返回 nil 以改用逐行纵向展示。
    static func bodyWidthTableColumns(
        naturalWidths: [CGFloat],
        readableWidth: CGFloat,
        availableWidth: CGFloat,
        columnSpacing: CGFloat
    ) -> [CGFloat]? {
        let minimumWidths = naturalWidths.map { min($0, readableWidth) }
        let minimumTotal = minimumWidths.reduce(0, +)
        let contentWidth = availableWidth - CGFloat(naturalWidths.count - 1) * columnSpacing
        guard contentWidth >= minimumTotal else { return nil }

        let naturalTotal = naturalWidths.reduce(0, +)
        let weights = naturalWidths.map { max(1, $0).squareRoot() }
        if contentWidth < naturalTotal {
            // 短列达到自然宽度后停止增长，把剩余宽度留给仍需要折行的列。
            let limits = naturalWidths.indices.map { column in
                (naturalWidths[column] - minimumWidths[column]) / weights[column]
            }
            var remaining = contentWidth - minimumTotal
            var remainingWeight = weights.reduce(0, +)
            var scale = remaining / remainingWeight
            for column in limits.indices.sorted(by: { limits[$0] < limits[$1] }) {
                guard limits[column] < scale, remainingWeight > weights[column] else { break }
                remaining -= naturalWidths[column] - minimumWidths[column]
                remainingWeight -= weights[column]
                scale = remaining / remainingWeight
            }
            return naturalWidths.indices.map { column in
                min(naturalWidths[column], minimumWidths[column] + weights[column] * scale)
            }
        }

        // 内容已有足够空间时保留自然宽度，并把剩余空间按内容宽度的平方根分配给各列。
        let extraPerWeight = (contentWidth - naturalTotal) / weights.reduce(0, +)
        return zip(naturalWidths, weights).map { natural, weight in
            natural + weight * extraPerWeight
        }
    }

    static func tableCellNaturalWidth(_ cell: NSAttributedString) -> CGFloat {
        // 带显式换行的单元格取最长一行，不能把各行宽度加总。
        guard cell.string.contains("\n") else { return ceil(cell.size().width) }
        return ceil(cell.boundingRect(
            with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin]
        ).width)
    }

    static func renderBodyWidthTable(
        table: ParsedTable,
        header: [NSAttributedString],
        rows: [[NSAttributedString]],
        baseFont: NSFont,
        headerTextColor: NSColor,
        separatorColor: NSColor,
        width: CGFloat,
        style: TableStyle
    ) -> NSImage {
        let columnSpacing = 2 * max(0, style.cellHorizontalPadding)
        let rowPadding = max(0, style.cellVerticalPadding)
        let separatorWidth = max(0.5, style.borderWidth)
        let minimumLineHeight = ceil(baseFont.ascender - baseFont.descender + baseFont.leading)
        let readableWidth = ceil(NSAttributedString(
            string: "同宽",
            attributes: [.font: baseFont]
        ).size().width)
        let allRows = [header] + rows
        var naturalWidths = [CGFloat](repeating: 1, count: header.count)
        for row in allRows {
            for (column, cell) in row.enumerated() {
                naturalWidths[column] = max(naturalWidths[column], tableCellNaturalWidth(cell))
            }
        }
        let columnWidths = bodyWidthTableColumns(
            naturalWidths: naturalWidths,
            readableWidth: readableWidth,
            availableWidth: width,
            columnSpacing: columnSpacing
        )

        struct PlacedCell {
            let text: NSAttributedString
            let rect: CGRect
            let bottomThroughCell: CGFloat
        }
        let drawingOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        var cells: [PlacedCell] = []
        var separators: [CGFloat] = []
        var y: CGFloat = 0

        func placeCell(
            _ text: NSAttributedString,
            alignment: NSTextAlignment,
            x: CGFloat,
            y: CGFloat,
            width: CGFloat
        ) -> CGFloat {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = alignment
            // AppKit 按词换行，单个词放不下时在字形簇之间折行。
            paragraph.lineBreakMode = .byWordWrapping
            let formatted = NSMutableAttributedString(attributedString: text)
            let range = NSRange(location: 0, length: formatted.length)
            formatted.addAttribute(.paragraphStyle, value: paragraph, range: range)
            // 行内附件本身不能折行，随可用宽度等比缩放以保留内容。
            text.enumerateAttribute(.attachment, in: range) { value, attachmentRange, _ in
                guard let original = value as? NSTextAttachment, original.bounds.width > width else { return }
                let ratio = width / original.bounds.width
                let attachment = NSTextAttachment()
                attachment.image = original.image
                attachment.bounds = CGRect(
                    x: original.bounds.minX * ratio, y: original.bounds.minY * ratio,
                    width: width, height: original.bounds.height * ratio
                )
                formatted.addAttribute(.attachment, value: attachment, range: attachmentRange)
            }

            let height = max(minimumLineHeight, ceil(formatted.boundingRect(
                with: NSSize(width: width, height: .greatestFiniteMagnitude),
                options: drawingOptions
            ).height))
            let rect = CGRect(x: x, y: y, width: width, height: height)
            let bottomThroughCell = max(cells.last?.bottomThroughCell ?? 0, rect.maxY)
            cells.append(PlacedCell(text: formatted, rect: rect, bottomThroughCell: bottomThroughCell))
            return height
        }

        if let columnWidths {
            let alignments: [NSTextAlignment] = table.alignments.map { alignment in
                switch alignment {
                case .left: return .left
                case .center: return .center
                case .right: return .right
                }
            }
            for (rowIndex, row) in allRows.enumerated() {
                if rowIndex > 0 {
                    separators.append(y + separatorWidth / 2)
                    y += separatorWidth
                }
                var x: CGFloat = 0
                var height = minimumLineHeight
                for (column, text) in row.enumerated() {
                    let cellWidth = columnWidths[column]
                    height = max(height, placeCell(
                        text, alignment: alignments[column], x: x, y: y + rowPadding, width: cellWidth
                    ))
                    x += cellWidth + columnSpacing
                }
                y += height + 2 * rowPadding
            }
        } else {
            let labelFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
            let labels = header.enumerated().map { column, label in
                guard label.length == 0 else { return label }
                return NSAttributedString(
                    string: "第 \(column + 1) 列",
                    attributes: [.font: labelFont, .foregroundColor: headerTextColor]
                )
            }
            for group in 0..<max(1, rows.count) {
                if group > 0 {
                    separators.append(y + separatorWidth / 2)
                    y += separatorWidth
                }
                y += rowPadding
                for (column, label) in labels.enumerated() {
                    if column > 0 { y += rowPadding }
                    y += placeCell(label, alignment: .left, x: 0, y: y, width: width)
                    if !rows.isEmpty {
                        y += placeCell(rows[group][column], alignment: .left, x: 0, y: y, width: width)
                    }
                }
                y += rowPadding
            }
        }

        let size = NSSize(width: width, height: y)
        let placedCells = cells
        let placedSeparators = separators
        let representation = BodyWidthTableImageRepresentation(size: size, flipped: true) { clip in
            let rules = NSBezierPath()
            rules.lineWidth = separatorWidth
            for y in placedSeparators where y >= clip.minY - separatorWidth && y <= clip.maxY + separatorWidth {
                rules.move(to: CGPoint(x: 0, y: y))
                rules.line(to: CGPoint(x: width, y: y))
            }
            separatorColor.setStroke()
            rules.stroke()

            // 同一行内的单元格可能高低不同。累计底边单调递增，可以定位首个可见行。
            var start = 0
            var end = placedCells.count
            while start < end {
                let middle = start + (end - start) / 2
                if placedCells[middle].bottomThroughCell <= clip.minY {
                    start = middle + 1
                } else {
                    end = middle
                }
            }
            for cell in placedCells[start...] {
                if cell.rect.minY >= clip.maxY { break }
                if cell.rect.intersects(clip) {
                    cell.text.draw(with: cell.rect, options: drawingOptions, context: nil)
                }
            }
            return true
        }
        let image = NSImage(size: size)
        image.addRepresentation(representation)
        return image
    }
}
