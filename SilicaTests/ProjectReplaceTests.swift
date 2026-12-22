import Foundation
import Testing

private func request(_ query: String, _ replacement: String, caseSensitive: Bool = false) -> ProjectReplace.Request {
    .init(query: SearchQuery(text: query, isCaseSensitive: caseSensitive), replacement: replacement)
}

private func replacing(_ request: ProjectReplace.Request, in text: String) -> String {
    request.applied(to: text as NSString, at: request.ranges(in: text as NSString))
}

@Suite("Replacing in text")
struct ReplaceInTextTests {
    @Test func replacesEveryMatch() {
        #expect(replacing(request("foo", "quux"), in: "foo Foo\r\nfoobar") == "quux quux\r\nquuxbar")
        #expect(replacing(request("foo", "quux", caseSensitive: true), in: "foo Foo") == "quux Foo")
        #expect(replacing(request("foo", ""), in: "a foo b") == "a  b")
        #expect(replacing(request("foo", "x"), in: "bar") == "bar")
    }

    @Test func whatIsPutInIsNotSearchedAgain() {
        #expect(replacing(request("a", "aa"), in: "aba") == "aabaa")
        #expect(replacing(request("aa", "a"), in: "aaaaa") == "aaa")
    }

    @Test func theReplacementIsPlainText() {
        #expect(replacing(request("a.b", "$0\\1"), in: "a.b axb") == "$0\\1 axb")
    }

    @Test func textOutsideTheBasicPlaneStaysWhole() {
        #expect(replacing(request("🙂", "🙃"), in: "é🙂 日本🙂") == "é🙃 日本🙃")
    }

    @Test func matchesThatAreTheReplacementAlreadyDoNotCount() {
        let request = request("foo", "Foo")
        #expect(request.ranges(in: "foo Foo FOO") == [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)])
    }

    @Test func aMatchIsCheckedWhereItWas() {
        let query = SearchQuery(text: "foo", isCaseSensitive: false)
        #expect(query.matches(at: NSRange(location: 2, length: 3), in: "a Foo"))
        #expect(!query.matches(at: NSRange(location: 1, length: 3), in: "a Foo"))
        #expect(!query.matches(at: NSRange(location: 4, length: 3), in: "a Foo"))
    }
}

@Suite("Replacing in files")
final class ReplaceInFilesTests {
    let folder: URL
    let root: URL

    init() throws {
        // By its real path, /private/var and not /var, as the index lists the files.
        let temporary = FileManager.default.temporaryDirectory
        let path = try temporary.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath
        folder = URL(filePath: path ?? temporary.path(percentEncoded: false), directoryHint: .isDirectory)
            .appending(path: "ProjectReplaceTests-\(UUID().uuidString)")
        root = folder.appending(path: "project")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The file as the project's index names it.
    private func url(_ path: String) -> URL {
        URL(filePath: root.path(percentEncoded: false) + "/" + path, directoryHint: .notDirectory)
    }

    private func write(_ data: Data, to path: String) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url(path))
    }

    private func write(_ text: String, to path: String) throws {
        try write(Data(text.utf8), to: path)
    }

    private func text(_ path: String) throws -> String {
        try String(contentsOf: url(path), encoding: .utf8)
    }

    private func plan(_ request: ProjectReplace.Request, overrides: [URL: String] = [:], open: Set<URL> = []) -> ProjectReplace.Plan {
        ProjectReplace.plan(root: root, request: request, overrides: overrides, openFiles: open)
    }

    @Test func changesTheFilesSearchFinds() throws {
        try write("foo\nfoo", to: "a.txt")
        try write("a foo", to: "sub/b.txt")
        try write("none", to: "c.txt")
        try write("ignored.txt\n", to: ".gitignore")
        try write("foo", to: "ignored.txt")
        try write(Data([0x66, 0x6F, 0x6F, 0x00]), to: "binary")

        let request = request("foo", "bar")
        let plan = plan(request)
        #expect(plan.files.map(\.path) == ["a.txt", "sub/b.txt"])
        #expect(plan.matchCount == 3)

        let outcome = ProjectReplace.write(plan.files, request: request)
        #expect(outcome.matchCount == 3)
        #expect(outcome.fileCount == 2)
        #expect(outcome.failures.isEmpty)
        #expect(try text("a.txt") == "bar\nbar")
        #expect(try text("sub/b.txt") == "a bar")
        #expect(try text("ignored.txt") == "foo")
        #expect(try Data(contentsOf: url("binary")) == Data([0x66, 0x6F, 0x6F, 0x00]))
    }

    @Test func countsPastWhatTheResultsListShows() throws {
        let count = ProjectSearch.maxMatches + 50
        try write(String(repeating: "foo ", count: count), to: "a.txt")
        try write("foo", to: "b.txt")
        #expect(ProjectSearch.run(root: root, query: SearchQuery(text: "foo", isCaseSensitive: false), overrides: [:]).isTruncated)
        #expect(plan(request("foo", "bar")).matchCount == count + 1)
    }

    @Test func countsUnsavedText() throws {
        try write("foo", to: "a.txt")
        try write("none", to: "b.txt")
        let plan = plan(request("foo", "bar"), overrides: [url("a.txt"): "none", url("b.txt"): "foo foo"], open: [url("a.txt"), url("b.txt")])
        #expect(plan.files.map(\.path) == ["b.txt"])
        #expect(plan.files.first?.isOpen == true)
        #expect(plan.matchCount == 2)
    }

    @Test func aLinkedFileIsChangedOnceAndStaysALink() throws {
        try write("a", to: "z.txt")
        try FileManager.default.createSymbolicLink(at: url("link.txt"), withDestinationURL: url("z.txt"))

        // Whichever of the two is open is the one to change.
        #expect(plan(request("a", "aa"), open: [url("z.txt")]).files.map(\.url) == [url("z.txt")])
        // By its text there: edited, it may have no match left, or other ones.
        #expect(plan(request("a", "aa"), overrides: [url("z.txt"): "b"], open: [url("z.txt")]).files.isEmpty)
        #expect(plan(request("a", "aa"), overrides: [url("z.txt"): "a a"], open: [url("z.txt")]).matchCount == 2)
        let request = request("a", "aa")
        let plan = plan(request)
        #expect(plan.files.map(\.path) == ["link.txt"])
        #expect(ProjectReplace.write(plan.files, request: request).matchCount == 1)
        #expect(try text("z.txt") == "aa")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: url("link.txt").path(percentEncoded: false)).hasSuffix("z.txt"))
    }

    @Test func aLinkOutOfTheProjectIsLeftAlone() throws {
        let outside = folder.appending(path: "outside.txt")
        try Data("foo".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: url("link.txt"), withDestinationURL: outside)
        let plan = plan(request("foo", "bar"))
        #expect(plan.files.isEmpty)
        #expect(plan.outsideFileCount == 1)
    }

    @Test func nothingButTheMatchesChanges() throws {
        let byteOrderMark = Data([0xEF, 0xBB, 0xBF])
        try write(byteOrderMark + Data("foo\r\n".utf8), to: "bom.txt")
        // "café foo", in Latin 1.
        try write(Data([0x63, 0x61, 0x66, 0xE9, 0x20]) + Data("foo".utf8), to: "latin.txt")
        try write("#!/bin/sh\nfoo", to: "run.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url("run.sh").path(percentEncoded: false))

        let request = request("foo", "bar")
        #expect(ProjectReplace.write(plan(request).files, request: request).fileCount == 3)
        #expect(try Data(contentsOf: url("bom.txt")) == byteOrderMark + Data("bar\r\n".utf8))
        #expect(try Data(contentsOf: url("latin.txt")) == Data([0x63, 0x61, 0x66, 0xE9, 0x20]) + Data("bar".utf8))
        #expect(try FileManager.default.attributesOfItem(atPath: url("run.sh").path(percentEncoded: false))[.posixPermissions] as? Int == 0o755)
    }

    @Test func aFileThatCannotBeChangedIsReportedAndTheRestAreChanged() throws {
        try write("foo", to: "a.txt")
        try write(Data([0x63, 0x61, 0x66, 0xE9, 0x20]) + Data("foo".utf8), to: "latin.txt")
        try write("foo", to: "locked.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url("locked.txt").path(percentEncoded: false))
        try write("foo", to: "z.txt")

        let request = request("foo", "日本")
        let outcome = ProjectReplace.write(plan(request).files, request: request)
        #expect(outcome.failures.map(\.path) == ["latin.txt", "locked.txt"])
        #expect(outcome.fileCount == 2)
        #expect(try text("a.txt") == "日本")
        #expect(try text("z.txt") == "日本")
        #expect(try text("locked.txt") == "foo")
        #expect(try Data(contentsOf: url("latin.txt")).count == 8)
    }

    @Test func aFileChangedSinceTheCountIsReadAgain() throws {
        try write("foo", to: "a.txt")
        try write("foo", to: "b.txt")
        let request = request("foo", "bar")
        let files = plan(request).files
        try write("new foo foo", to: "a.txt")
        try write("gone", to: "b.txt")
        let outcome = ProjectReplace.write(files, request: request)
        #expect(outcome.matchCount == 2)
        #expect(outcome.fileCount == 1)
        #expect(try text("a.txt") == "new bar bar")
        #expect(try text("b.txt") == "gone")
    }

    @Test func theQuestionSaysWhatCannotBeUndone() throws {
        try write("foo", to: "a.txt")
        try write("foo foo", to: "b.txt")
        let request = request("foo", "bar")
        let closed = plan(request)
        #expect(closed.question == "Replace 3 results in 2 files?")
        #expect(closed.explanation(of: request) == "“foo” will become “bar”. 2 files will be changed on disk. Silica can’t undo that.")
        let open = plan(request, open: [url("a.txt"), url("b.txt")])
        #expect(!open.explanation(of: request).contains("on disk"))
    }
}
