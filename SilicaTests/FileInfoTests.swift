import Foundation
import Testing

struct FileInfoTests {
    @Test func permissionsReadAsInTheTerminal() {
        #expect(FileInfo.symbolic(0o644) == "rw-r--r--")
        #expect(FileInfo.symbolic(0o755) == "rwxr-xr-x")
        #expect(FileInfo.symbolic(0o000) == "---------")
        #expect(FileInfo.symbolic(0o4755) == "rwsr-xr-x")
        #expect(FileInfo.symbolic(0o1666) == "rw-rw-rwT")
    }

    @Test func countsWhatAReaderSees() throws {
        let counts = try #require(TextCounts("Hello, big world!\r\n👩‍👩‍👧 é\r\n" as NSString))
        #expect(counts.lines == 3)
        #expect(counts.characters == 22)
        #expect(try #require(TextCounts("one two  three-four" as NSString)).words == 4)
        #expect(try #require(TextCounts("" as NSString)) == TextCounts("" as NSString))
        #expect(TextCounts("" as NSString)?.lines == 1)
    }

    @Test func readsAFileThroughALink() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "FileInfoTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.txt")
        let link = folder.appending(path: "b.txt")
        try Data("12345".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path(percentEncoded: false))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let info = try #require(FileInfo(url: link))
        #expect(info.size == 5)
        #expect(info.permissions == 0o600)
        #expect(info.owner == NSUserName())
        #expect(FileInfo(url: folder.appending(path: "none")) == nil)
    }
}
