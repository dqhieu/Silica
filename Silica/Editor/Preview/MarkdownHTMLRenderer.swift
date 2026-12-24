import Foundation
import Markdown

/// Turns Markdown (GitHub flavored: tables, task lists, strikethrough) into HTML for
/// the preview.
///
/// Compared with swift-markdown's own `HTMLFormatter`, this escapes code, keeps
/// inline formatting in headings, gives headings `id`s for `#anchor` links, colors
/// fenced code with Silica's syntax highlighter, and tags each block with
/// `data-line` (its 1-based source line) so the preview can scroll to, and report,
/// a position in the source. Mermaid sequence diagrams are drawn (see `SequenceDiagram`),
/// and `[[wikilinks]]` are links (see `WikiLink`).
nonisolated struct MarkdownHTMLRenderer: MarkupWalker {
    private(set) var result = ""
    private var usedAnchors: [String: Int] = [:]
    private var tableAlignments: [Table.ColumnAlignment?] = []
    private var inTableHead = false
    private var column = 0
    private var isInLink = false
    /// Lines with a `\[[`, which is there to be read, not followed. The parsed text no
    /// longer has the backslash.
    private var linesWithEscapedBrackets: Set<Int> = []

    static func render(_ markdown: String) -> String {
        var renderer = MarkdownHTMLRenderer()
        if markdown.contains("\\[") {
            let lines = markdown.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
            for (index, line) in lines.enumerated() where line.contains("\\[[") || line.contains("[\\[") {
                renderer.linesWithEscapedBrackets.insert(index + 1)
            }
        }
        renderer.visit(Document(parsing: markdown))
        return renderer.result
    }

    /// The 1-based source line of the first heading called `title`, as far as their
    /// anchors tell them apart.
    static func line(ofHeading title: String, in markdown: String) -> Int? {
        let wanted = slug(of: title)
        func line(in markup: Markup) -> Int? {
            for child in markup.children {
                if let heading = child as? Heading {
                    if slug(of: heading.plainText) == wanted { return heading.range?.lowerBound.line }
                } else if child is BlockMarkup, let line = line(in: child) {
                    return line
                }
            }
            return nil
        }
        return wanted.isEmpty ? nil : line(in: Document(parsing: markdown))
    }

    // MARK: Blocks

    mutating func visitParagraph(_ paragraph: Paragraph) {
        result += "<p\(line(paragraph))>"
        descendInto(paragraph)
        result += "</p>\n"
    }

    mutating func visitHeading(_ heading: Heading) {
        let tag = "h\(heading.level)"
        result += "<\(tag) id=\"\(anchor(for: heading.plainText))\"\(line(heading))>"
        descendInto(heading)
        result += "</\(tag)>\n"
    }

    mutating func visitBlockQuote(_ blockQuote: BlockQuote) {
        result += "<blockquote\(line(blockQuote))>\n"
        descendInto(blockQuote)
        result += "</blockquote>\n"
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) {
        // One that can't be drawn, as when it's half typed, shows as code.
        if SequenceDiagram.isCandidate(codeBlock.code, fenceName: codeBlock.language),
           let diagram = SequenceDiagram(codeBlock.code) {
            result += "<div class=\"diagram\"\(line(codeBlock)) style=\"--natural-width: \(diagram.width)px\">\(diagram.svg)</div>\n"
            return
        }
        let language = codeBlock.language.flatMap(SyntaxLanguage.init(fenceName:))
        let languageClass = codeBlock.language.map { " class=\"language-\(Self.escape($0))\"" } ?? ""
        result += "<pre\(line(codeBlock))><code\(languageClass)>"
        result += Self.highlight(codeBlock.code, language: language)
        result += "</code></pre>\n"
    }

    mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) {
        result += "<hr\(line(thematicBreak)) />\n"
    }

    mutating func visitHTMLBlock(_ html: HTMLBlock) {
        // Shown as written, like GitHub; the preview doesn't run scripts.
        result += html.rawHTML
    }

    mutating func visitOrderedList(_ orderedList: OrderedList) {
        let start = orderedList.startIndex == 1 ? "" : " start=\"\(orderedList.startIndex)\""
        result += "<ol\(start)\(line(orderedList))>\n"
        descendInto(orderedList)
        result += "</ol>\n"
    }

    mutating func visitUnorderedList(_ unorderedList: UnorderedList) {
        result += "<ul\(line(unorderedList))>\n"
        descendInto(unorderedList)
        result += "</ul>\n"
    }

    mutating func visitListItem(_ listItem: ListItem) {
        if let checkbox = listItem.checkbox {
            result += "<li class=\"task\"\(line(listItem))><input type=\"checkbox\" disabled"
            result += checkbox == .checked ? " checked" : ""
            result += " /> "
        } else {
            result += "<li\(line(listItem))>"
        }
        descendInto(listItem)
        result += "</li>\n"
    }

    // MARK: Tables

    mutating func visitTable(_ table: Table) {
        tableAlignments = table.columnAlignments
        result += "<table\(line(table))>\n"
        descendInto(table)
        result += "</table>\n"
    }

    mutating func visitTableHead(_ head: Table.Head) {
        inTableHead = true
        column = 0
        result += "<thead><tr>"
        descendInto(head)
        result += "</tr></thead>\n"
        inTableHead = false
    }

    mutating func visitTableBody(_ body: Table.Body) {
        guard !body.isEmpty else { return }
        result += "<tbody>\n"
        descendInto(body)
        result += "</tbody>\n"
    }

    mutating func visitTableRow(_ row: Table.Row) {
        column = 0
        result += "<tr\(line(row))>"
        descendInto(row)
        result += "</tr>\n"
    }

    mutating func visitTableCell(_ cell: Table.Cell) {
        guard cell.colspan > 0, cell.rowspan > 0 else { return }
        let tag = inTableHead ? "th" : "td"
        var attributes = ""
        if column < tableAlignments.count, let alignment = tableAlignments[column] {
            let value = switch alignment {
            case .left: "left"
            case .center: "center"
            case .right: "right"
            }
            attributes += " style=\"text-align: \(value)\""
        }
        if cell.colspan > 1 { attributes += " colspan=\"\(cell.colspan)\"" }
        if cell.rowspan > 1 { attributes += " rowspan=\"\(cell.rowspan)\"" }
        result += "<\(tag)\(attributes)>"
        descendInto(cell)
        result += "</\(tag)>"
        column += Int(cell.colspan)
    }

    // MARK: Inlines

    mutating func visitText(_ text: Text) {
        guard !isInLink, text.string.contains("[["),
              text.range.map({ !linesWithEscapedBrackets.contains($0.lowerBound.line) }) ?? true else {
            result += Self.escape(text.string)
            return
        }
        for piece in WikiLink.pieces(of: text.string) {
            switch piece {
            case .text(let string):
                result += Self.escape(string)
            case .link(let link):
                result += "<a href=\"\(Self.escape(link.url?.absoluteString ?? ""))\">\(Self.escape(link.label))</a>"
            }
        }
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) {
        result += "<em>"
        descendInto(emphasis)
        result += "</em>"
    }

    mutating func visitStrong(_ strong: Strong) {
        result += "<strong>"
        descendInto(strong)
        result += "</strong>"
    }

    mutating func visitStrikethrough(_ strikethrough: Strikethrough) {
        result += "<del>"
        descendInto(strikethrough)
        result += "</del>"
    }

    mutating func visitInlineCode(_ inlineCode: InlineCode) {
        result += "<code>\(Self.escape(inlineCode.code))</code>"
    }

    mutating func visitLink(_ link: Link) {
        result += "<a href=\"\(Self.escape(link.destination ?? ""))\""
        if let title = link.title, !title.isEmpty { result += " title=\"\(Self.escape(title))\"" }
        result += ">"
        isInLink = true
        descendInto(link)
        isInLink = false
        result += "</a>"
    }

    mutating func visitImage(_ image: Image) {
        result += "<img src=\"\(Self.escape(image.source ?? ""))\" alt=\"\(Self.escape(image.plainText))\""
        if let title = image.title, !title.isEmpty { result += " title=\"\(Self.escape(title))\"" }
        result += " />"
    }

    mutating func visitInlineHTML(_ inlineHTML: InlineHTML) {
        result += inlineHTML.rawHTML
    }

    mutating func visitLineBreak(_ lineBreak: LineBreak) {
        result += "<br />\n"
    }

    mutating func visitSoftBreak(_ softBreak: SoftBreak) {
        result += "\n"
    }

    // MARK: Helpers

    private func line(_ markup: Markup) -> String {
        markup.range.map { " data-line=\"\($0.lowerBound.line)\"" } ?? ""
    }

    /// GitHub-style heading anchors, with -1, -2… added to repeats.
    private mutating func anchor(for title: String) -> String {
        let slug = Self.slug(of: title)
        let count = usedAnchors[slug, default: 0]
        usedAnchors[slug] = count + 1
        return Self.escape(count == 0 ? slug : "\(slug)-\(count)")
    }

    /// Lowercase, spaces to dashes, punctuation dropped.
    private static func slug(of title: String) -> String {
        String(title.lowercased().compactMap { character -> Character? in
            if character.isLetter || character.isNumber || character == "-" || character == "_" { return character }
            return character == " " ? "-" : nil
        })
    }

    static func escape(_ text: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"": escaped += "&quot;"
            default: escaped.append(character)
            }
        }
        return escaped
    }

    /// Wraps highlighted ranges in `<span class="tok-…">`, letting later tokens win
    /// where they overlap, as the editor does.
    private static func highlight(_ code: String, language: SyntaxLanguage?) -> String {
        guard let language else { return escape(code) }
        let text = code as NSString
        var kinds = [TokenKind?](repeating: nil, count: text.length)
        for token in language.tokenizer.tokenize(text) where NSMaxRange(token.range) <= text.length {
            for index in token.range.location..<NSMaxRange(token.range) { kinds[index] = token.kind }
        }
        var html = ""
        var start = 0
        while start < text.length {
            var end = start + 1
            while end < text.length, kinds[end] == kinds[start] { end += 1 }
            let piece = escape(text.substring(with: NSRange(location: start, length: end - start)))
            if let kind = kinds[start] {
                html += "<span class=\"tok-\(kind)\">\(piece)</span>"
            } else {
                html += piece
            }
            start = end
        }
        return html
    }
}
