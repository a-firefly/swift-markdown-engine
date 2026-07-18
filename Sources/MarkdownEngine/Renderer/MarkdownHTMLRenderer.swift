//
//  MarkdownHTMLRenderer.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 09.07.26.
//
//  A clean Markdown → HTML fragment renderer. The editor's NSTextStorage holds
//  RAW markdown styled in place (syntax markers merely colored, thematic breaks
//  drawn by a layout fragment, tables as image attachments), so the default copy
//  serializes junk. This walks the semantic `DocumentAST` and emits a clean HTML
//  fragment — a sequence of block elements, no <html>/<body> wrapper — that the
//  copy override wraps and places on the pasteboard.
//

import Foundation

public enum MarkdownHTMLRenderer {

    /// Render `markdown` to an HTML fragment (block elements joined by newlines).
    /// `extensions` render their spans (e.g. `<mark>` for highlight); an
    /// unregistered extension's syntax stays literal text.
    public static func html(from markdown: String, extensions: [any MarkdownExtension] = []) -> String {
        let ns = markdown as NSString
        let env = Env(registry: ExtensionRegistry(extensions: extensions),
                      byID: {
                          var out: [String: any MarkdownExtension] = [:]
                          for ext in extensions { out[ext.id] = ext }
                          return out
                      }())
        let blocks = DocumentAST.parse(markdown, registry: env.registry)
        let pieces = blocks.compactMap { block(for: $0, ns: ns, env: env) }
        return pieces.joined(separator: "\n")
    }

    /// Extension lookup threaded through the render walk.
    private struct Env {
        let registry: ExtensionRegistry
        let byID: [String: any MarkdownExtension]
        static let empty = Env(registry: .empty, byID: [:])
    }

    // MARK: - Blocks

    private static func block(for node: BlockNode, ns: NSString, env: Env) -> String? {
        switch node {
        case .heading(let level, _, _, let inlines):
            let l = min(max(level, 1), 6)
            return "<h\(l)>\(renderInlines(inlines, ns: ns, env: env))</h\(l)>"

        case .paragraph(_, let inlines):
            return "<p>\(renderInlines(inlines, ns: ns, env: env))</p>"

        case .blockquote(_, let lines, _):
            return renderBlockquote(lines: lines, ns: ns, env: env)

        case .list(_, let items):
            return renderList(items: items, ns: ns, env: env)

        case .codeBlock(let node):
            return renderCodeBlock(node, ns: ns)

        case .blockLatex(let range):
            return "<pre>\(escape(ns.substring(with: range).trimmingCharacters(in: .newlines)))</pre>"

        case .table(let node):
            return renderTable(node, ns: ns)

        case .thematicBreak:
            return "<hr>"

        case .blank:
            return nil

        case .ext(let node):
            guard let ext = env.byID[node.extensionID] else {
                return "<p>\(escape(ns.substring(with: node.range).trimmingCharacters(in: .newlines)))</p>"
            }
            // Content lines are separate lines of one block — keep them as
            // <br> breaks so multi-line bodies don't collapse to one line.
            let inner = renderInlines(node.inlines, ns: ns, env: env)
                .trimmingCharacters(in: .newlines)
                .replacingOccurrences(of: "\n", with: "<br>\n")
            return ext.html(childrenHTML: inner)
        }
    }

    /// Render only the AST-projected content ranges; source marker parsing is
    /// owned by DocumentAST and is not repeated in the HTML renderer.
    private static func renderBlockquote(
        lines: [BlockquoteLine],
        ns: NSString,
        env: Env
    ) -> String {
        let stripped = lines
            .map { ns.substring(with: $0.contentRange) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let inlines = InlineParser.parse(stripped, registry: env.registry)
        return "<blockquote>\(renderInlines(inlines, ns: stripped as NSString, env: env))</blockquote>"
    }

    /// Emit `<ul>`/`<ol>` groups, switching container when ordered-ness flips.
    /// Nesting is flattened to a single level for v1 (see deviations).
    private static func renderList(items: [ListItem], ns: NSString, env: Env) -> String {
        var out: [String] = []
        var currentOrdered: Bool?
        var buffer: [String] = []

        func flush() {
            guard let ordered = currentOrdered, !buffer.isEmpty else { return }
            let tag = ordered ? "ol" : "ul"
            out.append("<\(tag)>\n" + buffer.joined(separator: "\n") + "\n</\(tag)>")
            buffer.removeAll()
        }

        for item in items {
            if currentOrdered != item.ordered {
                flush()
                currentOrdered = item.ordered
            }
            buffer.append(listItem(item, ns: ns, env: env))
        }
        flush()
        return out.joined(separator: "\n")
    }

    private static func listItem(_ item: ListItem, ns: NSString, env: Env) -> String {
        let content = renderInlines(item.inlines, ns: ns, env: env)
        if item.checkbox != nil {
            // GFM task markup so markdown consumers (Obsidian etc.) restore
            // `- [ ]` on paste. Rich targets get this stripped to a plain
            // bullet by the pasteboard writer (user's call).
            let box = item.checked
                ? "<input type=\"checkbox\" checked disabled> "
                : "<input type=\"checkbox\" disabled> "
            return "<li>\(box)\(content)</li>"
        }
        return "<li>\(content)</li>"
    }

    /// Fenced code consumes the AST-projected body and info string; export does
    /// not split or identify fence lines again.
    private static func renderCodeBlock(_ node: CodeBlockNode, ns: NSString) -> String {
        var bodyRange = node.contentRange
        // The line terminator immediately before a closing fence separates the
        // delimiter from the body. Remove exactly one terminator, preserving
        // deliberate blank lines inside the code.
        if node.closingLineRange != nil, bodyRange.length > 0 {
            let last = ns.character(at: NSMaxRange(bodyRange) - 1)
            if last == 0x0A {
                bodyRange.length -= 1
                if bodyRange.length > 0,
                   ns.character(at: NSMaxRange(bodyRange) - 1) == 0x0D {
                    bodyRange.length -= 1
                }
            } else if last == 0x0D {
                bodyRange.length -= 1
            }
        }
        let escaped = escape(ns.substring(with: bodyRange))
        if let language = node.language, !language.isEmpty {
            return "<pre><code class=\"language-\(escape(language))\">\(escaped)</code></pre>"
        }
        return "<pre><code>\(escaped)</code></pre>"
    }

    /// Table rows and cells come directly from DocumentAST; export does not
    /// split the source or infer separator alignment a second time.
    private static func renderTable(_ node: TableNode, ns: NSString) -> String {
        let columnCount = max(node.header.cells.count, node.alignments.count)
        guard columnCount > 0 else {
            return "<pre>\(escape(ns.substring(with: node.range).trimmingCharacters(in: .newlines)))</pre>"
        }

        func cells(_ row: TableRowNode) -> [String] {
            var values = row.cells.prefix(columnCount).map { ns.substring(with: $0.range) }
            if values.count < columnCount {
                values.append(contentsOf: repeatElement("", count: columnCount - values.count))
            }
            return values
        }

        let head = cells(node.header).map { "<th>\(escape($0))</th>" }.joined()
        let body = node.rows.map { row in
            "<tr>" + cells(row).map { "<td>\(escape($0))</td>" }.joined() + "</tr>"
        }.joined()
        return "<table><thead><tr>\(head)</tr></thead><tbody>\(body)</tbody></table>"
    }

    // MARK: - Inlines

    private static func renderInlines(_ nodes: [InlineNode], ns: NSString, env: Env) -> String {
        var out = ""
        for node in nodes { out += renderInline(node, ns: ns, env: env) }
        return out
    }

    private static func renderInline(_ node: InlineNode, ns: NSString, env: Env) -> String {
        switch node {
        case .text(let r):
            return escape(ns.substring(with: r))

        case .code(_, let content):
            return "<code>\(escape(ns.substring(with: content)))</code>"

        case .emphasis(let kind, _, _, let children):
            let inner = renderInlines(children, ns: ns, env: env)
            switch kind {
            case .italic:     return "<em>\(inner)</em>"
            case .bold:       return "<strong>\(inner)</strong>"
            case .boldItalic: return "<strong><em>\(inner)</em></strong>"
            }

        case .link(_, _, let url, _, let children):
            return "<a href=\"\(escape(ns.substring(with: url)))\">\(renderInlines(children, ns: ns, env: env))</a>"

        case .image(_, let alt, let url, _):
            return "<img src=\"\(escape(ns.substring(with: url)))\" alt=\"\(escape(ns.substring(with: alt)))\">"

        case .wikiLink(_, let name, _, _):
            return escape(ns.substring(with: name))

        case .imageEmbed(_, let target, _):
            let t = escape(ns.substring(with: target))
            return "<img src=\"\(t)\" alt=\"\(t)\">"

        case .ext(let node):
            guard let ext = env.byID[node.extensionID] else {
                return escape(ns.substring(with: node.range))   // unknown id → literal
            }
            let inner = node.children.isEmpty
                ? escape(ns.substring(with: node.contentRange))
                : renderInlines(node.children, ns: ns, env: env)
            return ext.html(childrenHTML: inner)

        case .inlineLatex(let range, _, _):
            return escape(ns.substring(with: range))

        case .escape(_, let character, _):
            return escape(ns.substring(with: character))
        }
    }

    // MARK: - Escaping

    private static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(ch)
            }
        }
        return out
    }
}
