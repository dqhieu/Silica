import Foundation

/// A `[[wikilink]]` to another file in the project, as notes apps write them:
/// `[[note]]`, `[[folder/note.md]]`, `[[note#Heading]]`, `[[#Heading]]` for a place in
/// the same file, and `[[note|the text to show]]`.
///
/// It names a file, not where the file is, so which one it means is only worked out
/// when it's clicked: see `file(from:in:)`.
nonisolated struct WikiLink: Equatable, Sendable {
    /// The file's name, with or without its extension and the folders above it. Empty
    /// for a link within the file.
    let path: String
    let heading: String?
    /// The text shown for the link.
    let label: String

    /// From what's between the brackets; `nil` if that names nothing.
    init?(_ content: String) {
        let parts = content.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        // "#Chapter#Section" is a heading under another; the last one is where to go.
        let target = parts[0].split(separator: "#", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        path = target[0]
        // "#^id" is a paragraph marked in Obsidian: the link goes to the file.
        heading = target.dropFirst().last.flatMap { $0.isEmpty || $0.hasPrefix("^") ? nil : $0 }
        guard !path.isEmpty || heading != nil else { return nil }
        if parts.count > 1, !parts[1].isEmpty {
            label = parts[1]
        } else {
            label = path.isEmpty ? String(parts[0].drop { $0 == "#" }) : parts[0]
        }
    }

    // MARK: In text

    enum Piece: Equatable {
        case text(String)
        case link(WikiLink)
    }

    /// Splits text at the wikilinks in it. An embed (`![[image.png]]`) isn't one.
    static func pieces(of text: String) -> [Piece] {
        var pieces: [Piece] = []
        var plainStart = text.startIndex
        var searchStart = text.startIndex
        while let close = text.range(of: "]]", range: searchStart..<text.endIndex) {
            defer { searchStart = close.upperBound }
            guard let open = text.range(of: "[[", options: .backwards, range: searchStart..<close.lowerBound) else { continue }
            let content = text[open.upperBound..<close.lowerBound]
            let isEmbed = open.lowerBound > text.startIndex && text[text.index(before: open.lowerBound)] == "!"
            guard !isEmbed, !content.contains(where: { $0 == "[" || $0 == "]" }), let link = WikiLink(String(content)) else { continue }
            if plainStart < open.lowerBound { pieces.append(.text(String(text[plainStart..<open.lowerBound]))) }
            pieces.append(.link(link))
            plainStart = close.upperBound
        }
        if plainStart < text.endIndex { pieces.append(.text(String(text[plainStart...]))) }
        return pieces
    }

    // MARK: As a URL

    /// The preview page's links have URLs of this scheme, which only Silica handles.
    static let scheme = "silica-wikilink"

    var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "path", value: path)]
            + (heading.map { [URLQueryItem(name: "heading", value: $0)] } ?? [])
        return components.url
    }

    init?(url: URL) {
        guard url.scheme == Self.scheme,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        path = items.first { $0.name == "path" }?.value ?? ""
        heading = items.first { $0.name == "heading" }?.value
        label = path
        guard !path.isEmpty || heading != nil else { return nil }
    }

    // MARK: Finding the file

    /// What may be left out of a file's name, the likeliest first; none left out
    /// comes before them all.
    private static let extensions = ["", ".md", ".markdown", ".mdown", ".mdx"]

    /// The file the link in `document` means: by its path from the document's folder,
    /// or else from the project's, or else the one nearest the top of the project whose
    /// path ends that way. Reads the disk, and the whole project if it comes to that.
    /// Without a project, only the path from the document's folder counts.
    func file(from document: URL, in root: URL?) -> URL? {
        let names = path.split(separator: "/").map(String.init).filter { $0 != "." }
        guard let name = names.last, name != ".." else { return nil }
        let folders = names.dropLast()
        let rootPath = root.map { Self.trimmed($0.path(percentEncoded: false)) }
        let documentFolder = Self.trimmed(document.deletingLastPathComponent().path(percentEncoded: false))
        for start in path.hasPrefix("/") ? [rootPath] : [documentFolder, rootPath] {
            guard let start else { continue }
            if let found = Self.file(name, in: folders, from: start) {
                return URL(filePath: found, directoryHint: .notDirectory)
            }
        }
        guard let root, !folders.contains("..") else { return nil }

        let foldedName = Self.folded(name)
        let foldedFolders = folders.map(Self.folded)
        var best: (rank: Int, depth: Int, item: QuickOpenItem)?
        // In order of path, so the first of several as good is always the same one.
        for item in ProjectFileIndex.scan(root: root) {
            let components = item.path.split(separator: "/").map(String.init)
            guard components.count > folders.count, let last = components.last,
                  let rank = Self.rank(of: last, for: name, folded: foldedName),
                  components.dropLast().suffix(folders.count).map(Self.folded) == foldedFolders else { continue }
            if let best, (best.rank, best.depth) <= (rank, components.count) { continue }
            best = (rank, components.count, item)
        }
        return best?.item.url
    }

    /// Goes down from a folder by the names in it, not by putting a path together: on
    /// a disk that ignores case, that would find the file under a name that isn't quite
    /// its own, and open it in a second tab.
    private static func file(_ name: String, in folders: ArraySlice<String>, from start: String) -> String? {
        var folder = start
        for name in folders {
            if name == ".." {
                folder = trimmed((folder as NSString).deletingLastPathComponent)
            } else {
                guard let next = entry(name, extensions: [""], in: folder, isDirectory: true) else { return nil }
                folder = next
            }
        }
        return entry(name, extensions: extensions, in: folder, isDirectory: false)
    }

    private static func entry(_ name: String, extensions: [String], in folder: String, isDirectory: Bool) -> String? {
        let foldedName = folded(name)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
            .compactMap { entry in rank(of: entry, for: name, folded: foldedName, extensions: extensions).map { ($0, entry) } }
            .sorted { $0 < $1 }
            .lazy.map { folder + "/" + $0.1 }
            .first { path in
                var isFolder: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue == isDirectory
            }
    }

    /// How well a file's name fits the one in a link, 0 being best; `nil` if it doesn't.
    private static func rank(
        of candidate: String, for name: String, folded foldedName: String, extensions: [String] = extensions
    ) -> Int? {
        let foldedCandidate = folded(candidate)
        for (index, suffix) in extensions.enumerated() where foldedCandidate == foldedName + suffix {
            return index * 2 + (candidate == name + suffix ? 0 : 1)
        }
        return nil
    }

    /// Case doesn't count, nor does the typographic punctuation that the Markdown
    /// parser puts in the text, the link's name included, for what was typed.
    private static func folded(_ name: String) -> String {
        var name = name.lowercased()
        guard !name.utf8.allSatisfy({ $0 < 0x80 }) else { return name }
        for (typographic, plain) in [("‘", "'"), ("’", "'"), ("“", "\""), ("”", "\""), ("–", "--"), ("—", "---"), ("…", "...")] {
            name = name.replacingOccurrences(of: typographic, with: plain)
        }
        return name
    }

    private static func trimmed(_ path: String) -> String {
        path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
