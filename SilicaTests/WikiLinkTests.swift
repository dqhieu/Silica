import Foundation
import Testing

struct WikiLinkTests {
    @Test(arguments: [
        ("note", "note", nil, "note"),
        ("note.md", "note.md", nil, "note.md"),
        (" folder/My note ", "folder/My note", nil, "folder/My note"),
        ("note|the text", "note", nil, "the text"),
        ("note|", "note", nil, "note"),
        ("note#Heading", "note", "Heading", "note#Heading"),
        ("note#Chapter#Section|here", "note", "Section", "here"),
        ("note#^block", "note", nil, "note#^block"),
        ("#Heading", "", "Heading", "Heading"),
    ] as [(String, String, String?, String)])
    func readsWhatsBetweenTheBrackets(content: String, path: String, heading: String?, label: String) throws {
        let link = try #require(WikiLink(content))
        #expect(link.path == path)
        #expect(link.heading == heading)
        #expect(link.label == label)
    }

    @Test(arguments: ["", "  ", "#", "|text", "#^block"])
    func namesNothing(content: String) {
        #expect(WikiLink(content) == nil)
    }

    @Test func splitsTextAtItsLinks() throws {
        let a = try #require(WikiLink("a")), b = try #require(WikiLink("b|B"))
        #expect(WikiLink.pieces(of: "See [[a]] and [[b|B]].") == [.text("See "), .link(a), .text(" and "), .link(b), .text(".")])
        #expect(WikiLink.pieces(of: "[[a]][[b|B]]") == [.link(a), .link(b)])
        #expect(WikiLink.pieces(of: "[[[a]]]") == [.text("["), .link(a), .text("]")])
        #expect(WikiLink.pieces(of: "[[ no, [[a]]") == [.text("[[ no, "), .link(a)])
    }

    @Test(arguments: ["plain", "[[]]", "[[open", "close]]", "[[a]b]]", "![[image.png]]", "[a]"])
    func leavesOtherTextAlone(text: String) {
        #expect(WikiLink.pieces(of: text) == [.text(text)])
    }

    @Test(arguments: ["note", "a & b/c+d=100%?", "../ghi/Ünï", "note#Q&A: what's #1?", "#Only a heading"])
    func survivesItsURL(content: String) throws {
        let link = try #require(WikiLink(content))
        let url = try #require(link.url.flatMap { URL(string: $0.absoluteString) })
        let read = try #require(WikiLink(url: url))
        #expect(read.path == link.path)
        #expect(read.heading == link.heading)
    }

    // MARK: Finding the file

    /// The project-relative path of the file a link in `document` leads to.
    private func find(
        _ content: String, from document: String = "index.md", among files: [String], inProject: Bool = true
    ) throws -> String? {
        // By its real path, as the project's files are listed: /var is a link to /private/var.
        let temporary = try #require(URL.temporaryDirectory.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
        let root = URL(filePath: temporary).appending(path: "WikiLinkTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for file in files + [document] {
            let url = root.appending(path: file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let link = try #require(WikiLink(content))
        let found = link.file(from: root.appending(path: document), in: inProject ? root : nil)
        return found.map { String($0.path(percentEncoded: false).dropFirst(root.path(percentEncoded: false).count)) }
    }

    @Test func withoutAProjectOnlyThePathFromTheDocumentCounts() throws {
        #expect(try find("note", among: ["note.md"], inProject: false) == "note.md")
        #expect(try find("../note", from: "a/b.md", among: ["note.md", "a/b.md"], inProject: false) == "note.md")
        #expect(try find("note", among: ["a/note.md"], inProject: false) == nil)
        #expect(try find("/note", among: ["note.md"], inProject: false) == nil)
    }

    @Test func findsAFileWithOrWithoutItsExtension() throws {
        #expect(try find("note.md", among: ["note.md"]) == "note.md")
        #expect(try find("note", among: ["note.md"]) == "note.md")
        #expect(try find("v1.2 plan", among: ["v1.2 plan.markdown"]) == "v1.2 plan.markdown")
        #expect(try find("data.csv", among: ["data.csv"]) == "data.csv")
        #expect(try find("data", among: ["data.csv"]) == nil)
        #expect(try find("missing", among: ["note.md"]) == nil)
    }

    @Test func aFolderOfTheSameNameIsNoFile() throws {
        #expect(try find("note", among: ["note/other.md", "note.md"]) == "note.md")
    }

    @Test func givesTheNameAsItIsOnDisk() throws {
        #expect(try find("notes/my NOTE", among: ["Notes/My note.md"]) == "Notes/My note.md")
    }

    @Test func seesThroughTypographicPunctuation() throws {
        #expect(try find("Bob’s “to do” – 1…", among: ["Bob's \"to do\" -- 1....md"]) == "Bob's \"to do\" -- 1....md")
        #expect(try find("Bob's", among: ["Bob’s.md"]) == "Bob’s.md")
    }

    @Test func looksInTheDocumentsFolderThenTheProjectsThenAnywhere() throws {
        let files = ["note.md", "a/note.md", "b/c/note.md"]
        #expect(try find("note", from: "a/index.md", among: files) == "a/note.md")
        #expect(try find("/note", from: "a/index.md", among: files) == "note.md")
        #expect(try find("../note", from: "a/index.md", among: files) == "note.md")
        #expect(try find("note", from: "d/index.md", among: files) == "note.md")
        #expect(try find("c/note", from: "a/index.md", among: files) == "b/c/note.md")
        #expect(try find("deep", from: "a/index.md", among: ["x/y/z/deep.md", "x/y/deep.md"]) == "x/y/deep.md")
    }
}
