import Foundation

/// A task-list projection accepted by the active editor dialect.
struct TaskListSemantic {
    let checkboxRange: NSRange
    let syntaxRange: NSRange
    let isChecked: Bool
}

/// Applies dialect policy to the parser's deliberately permissive list AST.
/// Parser ranges stay reusable for CommonMark/GFM clients while mdnote can
/// downgrade unsupported task forms to ordinary list content.
enum TaskListSemantics {
    static func resolve(
        item: ListItem,
        in text: NSString,
        style: TaskListStyle
    ) -> TaskListSemantic? {
        guard let checkbox = item.checkbox,
              NSMaxRange(item.marker) <= text.length,
              NSMaxRange(checkbox) <= text.length else { return nil }

        if style.markerPolicy == .dashOnly,
           text.substring(with: item.marker) != "-" {
            return nil
        }

        let state = text.character(at: checkbox.location + 1)
        guard state == 0x20 || state == 0x78 || (style.acceptsUppercaseX && state == 0x58) else {
            return nil
        }

        if style.requiresTrailingWhitespace {
            let trailingLocation = NSMaxRange(checkbox)
            guard trailingLocation < NSMaxRange(item.range) else { return nil }
            let trailing = text.character(at: trailingLocation)
            guard trailing == 0x20 || trailing == 0x09 else { return nil }
        }

        return TaskListSemantic(
            checkboxRange: checkbox,
            syntaxRange: NSRange(
                location: item.marker.location,
                length: NSMaxRange(checkbox) - item.marker.location
            ),
            isChecked: state == 0x78 || state == 0x58
        )
    }
}
