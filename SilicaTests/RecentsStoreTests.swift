import Foundation
import Testing

/// The recents list, saved in defaults of its own for each test.
@MainActor
final class RecentsStoreTests {
    private let suite = "RecentsStoreTests-\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let folder: URL

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        folder = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func project(_ name: String) throws -> URL {
        let url = folder.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func file(_ name: String) throws -> URL {
        let url = folder.appending(path: name, directoryHint: .notDirectory)
        try Data().write(to: url)
        return url
    }

    @Test func listsProjectsAndFilesByWhenTheyWereOpened() throws {
        let store = RecentsStore(defaults: defaults)
        try store.register(project("a"))
        try store.register(file("note.txt"), isFile: true)
        try store.register(project("b"))
        #expect(store.items.map(\.name) == ["b", "note.txt", "a"])
        #expect(store.projects.map(\.name) == ["b", "a"])
        try store.register(file("note.txt"), isFile: true)
        #expect(store.items.map(\.name) == ["note.txt", "b", "a"])

        let reloaded = RecentsStore(defaults: defaults)
        #expect(reloaded.items == store.items)
    }

    @Test func filesDoNotPushProjectsOut() throws {
        let store = RecentsStore(defaults: defaults)
        try store.register(project("a"))
        for number in 0...RecentsStore.maxCount { try store.register(file("\(number).txt"), isFile: true) }
        #expect(store.projects.map(\.name) == ["a"])
        #expect(store.items.count == RecentsStore.maxCount + 1)
        #expect(!store.items.contains { $0.name == "0.txt" })
    }

    /// 0.12.0 opens whatever is under this key as a folder.
    @Test func filesAreSavedApartFromProjects() throws {
        let store = RecentsStore(defaults: defaults)
        try store.register(project("a"))
        try store.register(file("note.txt"), isFile: true)
        let saved = try #require(defaults.data(forKey: "RecentProjects"))
        #expect(try JSONDecoder().decode([RecentItem].self, from: saved).map(\.name) == ["a"])
    }

    @Test func removesAndClears() throws {
        let store = RecentsStore(defaults: defaults)
        try store.register(project("a"))
        let note = try store.register(file("note.txt"), isFile: true)
        store.remove(note.id)
        #expect(store.items.map(\.name) == ["a"])
        store.clear()
        #expect(RecentsStore(defaults: defaults).items.isEmpty)
    }
}
