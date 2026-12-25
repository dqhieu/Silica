import Foundation
import Markdown

/// A Markdown file's headings, read by the parser the preview uses, so that the
/// Outline lists the ones the preview shows.
nonisolated enum MarkdownOutline {
    static func entries(in text: String) -> [OutlineEntry] {
        guard text.utf16.count <= Outline.maxLength else { return [] }
        let firstLine = frontMatterEnd(in: text) + 1
        var entries: [OutlineEntry] = []
        func visit(_ markup: Markup) {
            for child in markup.children {
                if let heading = child as? Heading {
                    guard let line = heading.range?.lowerBound.line, line >= firstLine else { continue }
                    let title = OutlineSource.collapsed(plainText(of: heading))
                    guard !title.isEmpty else { continue }
                    entries.append(OutlineEntry(title: title, kind: .heading, line: line, level: heading.level))
                } else if child is BlockMarkup {
                    visit(child)
                }
            }
        }
        visit(Document(parsing: text))
        return entries
    }

    /// `plainText` leaves the backquotes around code.
    private static func plainText(of markup: Markup) -> String {
        switch markup {
        case let text as Text: text.string
        case let code as InlineCode: code.code
        case is SoftBreak, is LineBreak: " "
        case is InlineHTML: ""
        default: markup.children.map(plainText(of:)).joined()
        }
    }

    /// The last line of the properties between two `---` that a file can start with,
    /// or 0. To Markdown the second one makes the line above it a heading.
    private static func frontMatterEnd(in text: String) -> Int {
        guard text.hasPrefix("---") else { return 0 }
        let lines = text.split(maxSplits: 500, omittingEmptySubsequences: false) { $0.isNewline }
        func isFence(_ line: Substring) -> Bool { line.trimmingCharacters(in: .whitespaces) == "---" }
        guard let first = lines.first, isFence(first),
              let end = lines.dropFirst().firstIndex(where: isFence) else { return 0 }
        return end + 1
    }
}
