import Foundation

/// Replacing what Find in Project finds, in every file at once. Files open in a tab
/// are changed in their editors, by the workspace; this counts what there is to
/// change, and writes the files that aren't open.
nonisolated enum ProjectReplace {
    struct Request: Equatable, Sendable {
        let query: SearchQuery
        let replacement: String

        /// The matches to change in `text`: not those that read like the replacement
        /// already, as "foo" does when any "Foo" is to become "foo".
        func ranges(in text: NSString) -> [NSRange] {
            query.ranges(in: text).filter { !text.substring(with: $0).utf16.elementsEqual(replacement.utf16) }
        }

        func applied(to text: NSString, at ranges: [NSRange]) -> String {
            let result = NSMutableString()
            var end = 0
            for range in ranges {
                result.append(text.substring(with: NSRange(location: end, length: range.location - end)))
                result.append(replacement)
                end = NSMaxRange(range)
            }
            result.append(text.substring(from: end))
            return result as String
        }
    }

    // MARK: Planning

    struct File: Sendable {
        let url: URL
        /// Path from the project root.
        let path: String
        let matchCount: Int
        let isOpen: Bool
    }

    /// What replacing everything would change, to ask about first.
    struct Plan: Sendable {
        var files: [File] = []
        /// Files with matches that are links to somewhere outside the project.
        var outsideFileCount = 0

        var matchCount: Int { files.reduce(0) { $0 + $1.matchCount } }

        var question: String {
            "Replace \(ProjectReplace.results(matchCount)) in \(ProjectReplace.fileCount(files.count))?"
        }

        /// What becomes of the matches, and which of it can be undone.
        func explanation(of request: Request) -> String {
            let query = "“\(ProjectReplace.shortened(request.query.text))”"
            var sentences = [
                request.replacement.isEmpty
                    ? "\(query) will be removed, as the Replace field is empty."
                    : "\(query) will become “\(ProjectReplace.shortened(request.replacement))”.",
            ]
            let open = files.count { $0.isOpen }
            let closed = files.count - open
            if open > 0 {
                sentences.append(open == 1
                    ? "1 file is open in a tab: it’s changed there and left unsaved."
                    : "\(open.formatted()) files are open in tabs: they’re changed there and left unsaved.")
            }
            if closed > 0 {
                let files = "\(open > 0 ? "The other " : "")\(ProjectReplace.fileCount(closed))"
                sentences.append("\(files) will be changed on disk. Silica can’t undo that.")
            }
            if outsideFileCount > 0 {
                sentences.append(outsideFileCount == 1
                    ? "1 link to a file outside the project is left alone."
                    : "\(outsideFileCount.formatted()) links to files outside the project are left alone.")
            }
            return sentences.joined(separator: " ")
        }
    }

    /// What was done, for the line above the results.
    static func summary(matchCount: Int, fileCount: Int) -> String {
        "Replaced \(results(matchCount)) in \(self.fileCount(fileCount))"
    }

    static func results(_ count: Int) -> String {
        count == 1 ? "1 result" : "\(count.formatted()) results"
    }

    static func fileCount(_ count: Int) -> String {
        count == 1 ? "1 file" : "\(count.formatted()) files"
    }

    /// Enough of a long text to tell which it is.
    private static func shortened(_ text: String) -> String {
        text.count > 60 ? text.prefix(60) + "…" : text
    }

    /// Finds everything there is to change, however much of it the results list shows.
    /// `overrides` has the text of edited files, `openFiles` every file whose text is
    /// open in a tab.
    static func plan(root: URL, request: Request, overrides: [URL: String], openFiles: Set<URL>) -> Plan {
        var plan = Plan()
        let rootPath = targetPath(of: root).trimmingTrailingSlash
        // By the file a link leads to: a file that is also linked to from elsewhere in
        // the project is found twice, but may only be changed once, and in its tab if
        // it's open under either name.
        let openTargets = Dictionary(openFiles.map { (targetPath(of: $0), $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        for item in ProjectFileIndex.scan(root: root) {
            guard let found = overrides[item.url] ?? ProjectSearch.readText(item.url) else { continue }
            var count = request.ranges(in: found as NSString).count
            guard count > 0 else { continue }
            let target = targetPath(of: item.url)
            guard target.hasPrefix(rootPath + "/") else {
                plan.outsideFileCount += 1
                continue
            }
            guard seen.insert(target).inserted else { continue }
            let openURL = openTargets[target]
            if let openURL, openURL != item.url, let text = overrides[openURL] {
                count = request.ranges(in: text as NSString).count
                guard count > 0 else { continue }
            }
            plan.files.append(File(url: openURL ?? item.url, path: item.path, matchCount: count, isOpen: openURL != nil))
        }
        return plan
    }

    private static func targetPath(of url: URL) -> String {
        url.resolvingSymlinksInPath().path(percentEncoded: false)
    }

    // MARK: Writing

    struct Failure: Sendable {
        let path: String
        let reason: String
    }

    struct Outcome: Sendable {
        var matchCount = 0
        var fileCount = 0
        var failures: [Failure] = []

        mutating func add(matches: Int) {
            guard matches > 0 else { return }
            matchCount += matches
            fileCount += 1
        }
    }

    /// Changes files on disk. One that can't be changed is left as it was, and the
    /// others are changed all the same.
    static func write(_ files: [File], request: Request) -> Outcome {
        var outcome = Outcome()
        for file in files {
            do {
                outcome.add(matches: try write(file.url, request: request))
            } catch {
                outcome.failures.append(Failure(path: file.path, reason: error.localizedDescription))
            }
        }
        return outcome
    }

    private enum WriteError: LocalizedError {
        case readOnly
        case notText
        case encoding

        var errorDescription: String? {
            switch self {
            case .readOnly: "The file is read-only."
            case .notText: "The file is no longer text."
            case .encoding: "The file’s text encoding can’t hold the changed text."
            }
        }
    }

    /// Returns how many matches were replaced. They're looked for again: the file may
    /// have changed since it was searched.
    private static func write(_ url: URL, request: Request) throws -> Int {
        // Through a symlink to its target, as saving does.
        let target = url.resolvingSymlinksInPath()
        let data = try Data(contentsOf: target)
        guard !TextFile.looksBinary(data), let (text, encoding) = TextFile.decode(data) else { throw WriteError.notText }
        let ranges = request.ranges(in: text as NSString)
        guard !ranges.isEmpty else { return 0 }
        // An atomic write puts a new file in the old one's place, which works on a
        // read-only file too.
        guard FileManager.default.isWritableFile(atPath: target.path(percentEncoded: false)) else { throw WriteError.readOnly }
        // Only when the encoding gives back the very bytes it was read from: nothing
        // but the matches may change.
        guard TextFile.encode(text, as: encoding, like: data) == data,
              let changed = TextFile.encode(request.applied(to: text as NSString, at: ranges), as: encoding, like: data)
        else { throw WriteError.encoding }
        try changed.write(to: target, options: .atomic)
        return ranges.count
    }
}
