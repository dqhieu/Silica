import Foundation
import Testing

struct TerminalDirectoryTests {
    @Test func followsOnlyProjectFilesWhenEnabled() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let file = root.appending(path: "a file.sh")
        #expect(TerminalDirectory.following(file, in: root, enabled: false) == nil)
        #expect(TerminalDirectory.following(file, in: nil, enabled: true) == nil)
        #expect(TerminalDirectory.following(nil, in: root, enabled: true) == nil)
        #expect(TerminalDirectory.following(URL(string: "untitled:1"), in: root, enabled: true) == nil)
        #expect(TerminalDirectory.following(file, in: root, enabled: true)?.path == root.path)
    }

    @Test func staysInsideProject() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appending(path: UUID().uuidString)
        let root = base.appending(path: "project")
        let nested = root.appending(path: "Bob's scripts")
        let sibling = base.appending(path: "project-old")
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: base) }
        try files.createDirectory(at: sibling, withIntermediateDirectories: true)
        let link = root.appending(path: "outside")
        try files.createSymbolicLink(at: link, withDestinationURL: sibling)

        func follow(_ folder: URL) -> URL? {
            TerminalDirectory.following(folder.appending(path: "test.sh"), in: root, enabled: true)
        }
        #expect(follow(nested)?.path == nested.resolvingSymlinksInPath().path)
        #expect(follow(sibling) == nil)
        #expect(follow(link) == nil)
        #expect(follow(root.appending(path: "gone")) == nil)
    }

    @Test func reusesMatchingShellAndPrefersSelectedTab() {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let other = folder.deletingLastPathComponent()
        let tabs = [folder, other, folder]
        #expect(TerminalDirectory.matchingIndex(in: tabs, selected: 2, for: folder) == 2)
        #expect(TerminalDirectory.matchingIndex(in: tabs, selected: 1, for: folder) == 0)
        #expect(TerminalDirectory.matchingIndex(in: [other], selected: 0, for: folder) == nil)
    }
}
