import Foundation
import Observation

/// A project that was opened, or a file opened on its own.
struct RecentItem: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var path: String
    var bookmark: Data
    var lastOpened: Date
    /// Not saved with the item: files have a list of their own there.
    var isFile = false

    private enum CodingKeys: CodingKey {
        case id, name, path, bookmark, lastOpened
    }

    /// Path with the user's real home directory abbreviated to `~`.
    var displayPath: String {
        let home = RealHome.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

enum RecentItemError: LocalizedError {
    case notFound

    var errorDescription: String? {
        "This project is no longer in the recents."
    }
}

/// Persists the projects the user has opened, and the files opened without one, as
/// security-scoped bookmarks, so the sandboxed app can reopen them across launches.
@Observable
final class RecentsStore {
    static let shared = RecentsStore()

    /// Projects and files together, the last opened first.
    private(set) var items: [RecentItem] = []
    var projects: [RecentItem] { items.filter { !$0.isFile } }

    private let defaults: UserDefaults
    private static let projectsKey = "RecentProjects"
    /// Apart from the projects: up to 0.12.0 everything listed there opens as a folder.
    private static let filesKey = "RecentFiles"
    /// How many are kept of each, so that a run of files doesn't push the projects out.
    static let maxCount = 15

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    /// Adds (or bumps) a project, or a file on its own, that the user just opened.
    @discardableResult
    func register(_ url: URL, isFile: Bool = false) throws -> RecentItem {
        let bookmark = try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let path = url.standardizedFileURL.path(percentEncoded: false).trimmingTrailingSlash

        var entry: RecentItem
        if let index = items.firstIndex(where: { $0.path == path && $0.isFile == isFile }) {
            entry = items.remove(at: index)
            entry.bookmark = bookmark
            entry.name = url.lastPathComponent
            entry.lastOpened = .now
        } else {
            entry = RecentItem(id: UUID(), name: url.lastPathComponent, path: path, bookmark: bookmark, lastOpened: .now, isFile: isFile)
        }
        items.insert(entry, at: 0)
        let excess = items.filter { $0.isFile == isFile }.dropFirst(Self.maxCount).map(\.id)
        items.removeAll { excess.contains($0.id) }
        save()
        return entry
    }

    func markOpened(_ id: RecentItem.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var entry = items.remove(at: index)
        entry.lastOpened = .now
        items.insert(entry, at: 0)
        save()
    }

    func remove(_ id: RecentItem.ID) {
        items.removeAll { $0.id == id }
        save()
    }

    func clear() {
        items.removeAll()
        save()
    }

    /// Resolves the bookmark to a URL. The caller is responsible for
    /// starting/stopping security-scoped access.
    func resolveURL(for id: RecentItem.ID) throws -> URL {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            throw RecentItemError.notFound
        }
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: items[index].bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        if isStale {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if let fresh = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
                items[index].bookmark = fresh
                items[index].path = url.standardizedFileURL.path(percentEncoded: false).trimmingTrailingSlash
                items[index].name = url.lastPathComponent
                save()
            }
        }
        return url
    }

    private func load() {
        func decoded(_ key: String) -> [RecentItem] {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([RecentItem].self, from: $0) } ?? []
        }
        let files = decoded(Self.filesKey).map { file in
            var file = file
            file.isFile = true
            return file
        }
        items = (decoded(Self.projectsKey) + files).sorted { $0.lastOpened > $1.lastOpened }
    }

    private func save() {
        for (key, list) in [(Self.projectsKey, projects), (Self.filesKey, items.filter(\.isFile))] {
            guard let data = try? JSONEncoder().encode(list) else { continue }
            defaults.set(data, forKey: key)
        }
    }
}

enum RealHome {
    /// The user's home directory (not the sandbox container).
    static let path: String = {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return String(cString: dir)
        }
        return NSHomeDirectory()
    }()
}

nonisolated extension String {
    var trimmingTrailingSlash: String {
        count > 1 && hasSuffix("/") ? String(dropLast()) : self
    }
}
