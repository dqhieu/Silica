import Foundation
import Testing

/// Which project a file opened from outside belongs to, in a home folder made for
/// each test.
final class ProjectLocatorTests {
    private let base: URL
    private let home: URL

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "ProjectLocatorTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        home = base.appending(path: "home", directoryHint: .isDirectory)
        for folder in ["Downloads", "repo/.git", "repo/app/src", "repo/vendor/.git"] {
            try FileManager.default.createDirectory(at: home.appending(path: folder), withIntermediateDirectories: true)
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: base)
    }

    private func folder(for path: String, recents: [String] = []) -> String? {
        let found = ProjectLocator.projectFolder(
            for: home.appending(path: path, directoryHint: .notDirectory),
            recents: recents.map { home.appending(path: $0, directoryHint: .isDirectory) }, home: home
        )
        return found.flatMap { ProjectLocator.relativeComponents(of: $0, in: home)?.joined(separator: "/") }
    }

    @Test func aFileInARepositoryOpensInIt() {
        #expect(folder(for: "repo/app/src/main.swift") == "repo")
        #expect(folder(for: "repo/vendor/lib.c") == "repo/vendor")
    }

    @Test func aFileElsewhereHasNoProject() {
        #expect(folder(for: "Downloads/a.txt") == nil)
        #expect(folder(for: ".zshrc") == nil)
    }

    @Test func aRecentProjectInTheRepositoryIsPreferred() {
        #expect(folder(for: "repo/app/src/main.swift", recents: ["repo", "repo/app"]) == "repo/app")
        #expect(folder(for: "repo/README.md", recents: ["repo/app"]) == "repo")
    }

    @Test func aRecentFolderClaimsNothingOutsideARepository() {
        #expect(folder(for: "Downloads/a.txt", recents: ["Downloads"]) == nil)
        // The home folder, from having opened ~/.zshrc once.
        #expect(folder(for: "repo/app/src/main.swift", recents: ["."]) == "repo")
    }

    @Test func dotfilesInARepositoryAreNotAProject() throws {
        try FileManager.default.createDirectory(at: home.appending(path: ".git"), withIntermediateDirectories: true)
        #expect(folder(for: ".zshrc") == nil)
        #expect(folder(for: "Downloads/a.txt") == nil)
    }
}
