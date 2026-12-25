import Foundation

/// Something a file is made of, as the Outline lists it: a heading, a type, a function.
nonisolated struct OutlineItem: Identifiable, Equatable, Sendable {
    enum Kind: Sendable {
        case heading
        /// A `// MARK:` or `#pragma mark` comment.
        case mark
        case namespace, `class`, `struct`, `enum`, interface, `extension`
        case function, property
        /// A key of a data file, or a section of a settings file.
        case key
        /// What a style sheet's rule applies to.
        case rule
        /// A makefile's target, or a stage of a Dockerfile.
        case target
        /// A table, view or other object an SQL script creates.
        case table
        /// A file changed in a diff.
        case file

        /// Whether what's directly inside it are its members, rather than code that runs.
        var hasMembers: Bool {
            switch self {
            case .namespace, .class, .struct, .enum, .interface, .extension: true
            default: false
            }
        }
    }

    /// The titles from the top level down to the item, so that it's still known for
    /// the same one once the text around it has changed.
    let id: String
    let title: String
    let kind: Kind
    /// The 1-based line it's on.
    let line: Int
    /// How many items it's inside of.
    let depth: Int
    var hasChildren = false
}

/// An item as it's found in the text, before it has its place among the others.
nonisolated struct OutlineEntry: Equatable, Sendable {
    var title: String
    var kind: OutlineItem.Kind
    /// 1-based.
    var line: Int
    /// An entry is inside the last one before it with a lower level. Levels can
    /// have gaps: a heading's number and a line's indentation both do.
    var level: Int
}

nonisolated enum Outline {
    /// Above this many UTF-16 units there's no outline, as there's no highlighting.
    static let maxLength = 2_000_000

    static func items(from entries: [OutlineEntry]) -> [OutlineItem] {
        var items: [OutlineItem] = []
        items.reserveCapacity(entries.count)
        var open: [(index: Int, level: Int)] = []
        var timesUsed: [String: Int] = [:]
        for entry in entries {
            while let last = open.last, last.level >= entry.level { open.removeLast() }
            if let parent = open.last { items[parent.index].hasChildren = true }
            let path = (open.last.map { items[$0.index].id + "\u{1F}" } ?? "") + entry.title
            let count = timesUsed[path, default: 0]
            timesUsed[path] = count + 1
            open.append((items.count, entry.level))
            items.append(OutlineItem(
                id: count == 0 ? path : "\(path)\u{1E}\(count)",
                title: entry.title, kind: entry.kind, line: entry.line, depth: open.count - 1
            ))
        }
        return items
    }

    /// The items that aren't inside a collapsed one.
    static func visible(_ items: [OutlineItem], collapsed: Set<String>) -> [OutlineItem] {
        guard !collapsed.isEmpty else { return items }
        var closedDepth: Int?
        return items.filter { item in
            if let depth = closedDepth, item.depth > depth { return false }
            closedDepth = item.hasChildren && collapsed.contains(item.id) ? item.depth : nil
            return true
        }
    }

    /// The item that `line` is in, or for one inside a collapsed item, that item.
    static func item(atLine line: Int, in visible: [OutlineItem]) -> OutlineItem? {
        var low = 0
        var high = visible.count
        while low < high {
            let mid = (low + high) / 2
            if visible[mid].line <= line { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? visible[low - 1] : nil
    }
}

extension SyntaxLanguage {
    /// Whether the Outline knows what to look for in the language.
    nonisolated var hasOutline: Bool { self != .xml }
}
