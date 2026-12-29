import Foundation

/// Finds the project a file from outside (Finder, the Open panel, the terminal)
/// belongs to, by where it is on disk.
nonisolated enum ProjectLocator {
    /// The folder to open a project window on for a file no open project contains:
    /// the nearest git repository around it, or the deepest recent project inside that
    /// repository. `nil` when it isn't in one: the file opens on its own.
    ///
    /// A recent project outside a repository, or around it, doesn't count. Up to 0.12.0
    /// a file opened on its own made its folder one, so Downloads or the home folder
    /// may well be listed, and would claim every file below them.
    static func projectFolder(for url: URL, recents: [URL], home: URL) -> URL? {
        guard let repository = repository(around: url, home: home) else { return nil }
        let depth = components(repository).count
        return recents
            .filter { components($0).count >= depth && relativeComponents(of: url, in: $0) != nil }
            .max { components($0).count < components($1).count } ?? repository
    }

    /// The nearest folder above `url` with a `.git` in it. The home folder and those
    /// above it are left out: a repository there is for dotfiles, not a project.
    private static func repository(around url: URL, home: URL) -> URL? {
        let home = components(home)
        var candidate = url.deletingLastPathComponent()
        while components(candidate).count > home.count || !components(candidate).starts(with: home) {
            guard components(candidate).count > 1 else { return nil }
            let git = candidate.appending(path: ".git").path(percentEncoded: false)
            if FileManager.default.fileExists(atPath: git) { return candidate }
            candidate = candidate.deletingLastPathComponent()
        }
        return nil
    }

    static func components(_ url: URL) -> [String] {
        url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    }

    /// Path components of `url` below `root`, or `nil` if it isn't inside it.
    static func relativeComponents(of url: URL, in root: URL) -> [String]? {
        let rootComponents = components(root)
        let urlComponents = components(url)
        guard urlComponents.count > rootComponents.count, urlComponents.starts(with: rootComponents) else { return nil }
        return Array(urlComponents.dropFirst(rootComponents.count))
    }
}
