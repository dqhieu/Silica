import Foundation

/// A project terminal can follow files inside the project, including when
/// the project itself was opened through a symbolic link.
nonisolated enum TerminalDirectory {
    static func following(_ file: URL?, in project: URL?, enabled: Bool) -> URL? {
        guard enabled, let project, let file, file.isFileURL else { return nil }
        let root = project.resolvingSymlinksInPath()
        let folder = file.deletingLastPathComponent().resolvingSymlinksInPath()
        guard folder.pathComponents.starts(with: root.pathComponents),
              (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        return folder
    }

    /// Keep the selected tab when several shells are in the same folder.
    static func matchingIndex(in directories: [URL], selected: Int?, for folder: URL) -> Int? {
        func matches(_ index: Int) -> Bool {
            directories[index].resolvingSymlinksInPath().path == folder.path
        }
        if let selected, directories.indices.contains(selected), matches(selected) { return selected }
        return directories.indices.first(where: matches)
    }
}
