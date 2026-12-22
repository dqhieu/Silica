import Foundation
import Testing

private let folder = URL(filePath: "/project/Sources", directoryHint: .isDirectory)
private let file = URL(filePath: "/project/README.md", directoryHint: .notDirectory)

@Suite("File tree selection")
struct TreeSelectionTests {
    @Test func arrowKeysPassOverFolders() {
        var selection = TreeSelection()
        #expect(selection.select(folder, withKeyboard: true, expandsFolders: false) == nil)
        #expect(selection.passedRow == folder)
    }

    @Test func arrowKeysShowFilesWithoutTheKeyboard() {
        var selection = TreeSelection()
        #expect(selection.select(file, withKeyboard: true, expandsFolders: false) == .showFile)
        #expect(selection.passedRow == file)
    }

    @Test(arguments: [false, true])
    func clicksActOnTheRow(expandsFolders: Bool) {
        var selection = TreeSelection()
        #expect(selection.select(folder, withKeyboard: false, expandsFolders: expandsFolders) == .toggleFolder)
        #expect(selection.select(file, withKeyboard: false, expandsFolders: expandsFolders) == .openFile)
        #expect(selection.passedRow == nil)
    }

    @Test func theSettingMakesArrowKeysActLikeClicks() {
        var selection = TreeSelection()
        #expect(selection.select(folder, withKeyboard: true, expandsFolders: true) == .toggleFolder)
        #expect(selection.select(file, withKeyboard: true, expandsFolders: true) == .openFile)
        #expect(selection.passedRow == nil)
    }

    /// The row is selected already, so the click doesn't change the selection.
    @Test func clickingARowTheArrowKeysReachedActsOnItOnce() {
        var selection = TreeSelection()
        _ = selection.select(folder, withKeyboard: true, expandsFolders: false)
        #expect(selection.click(folder) == .toggleFolder)
        #expect(selection.click(folder) == nil)
        _ = selection.select(file, withKeyboard: true, expandsFolders: false)
        #expect(selection.click(file) == .openFile)
        #expect(selection.click(file) == nil)
    }

    @Test func clickingAnotherRowIsLeftToSelectingIt() {
        var selection = TreeSelection()
        _ = selection.select(folder, withKeyboard: true, expandsFolders: false)
        #expect(selection.click(file) == nil)
        #expect(selection.passedRow == folder)
    }

    /// Going to a folder with a click after the arrow keys, or opening a file from
    /// somewhere else, leaves nothing for a later click to do.
    @Test func aPassedRowIsForgotten() {
        var selection = TreeSelection()
        _ = selection.select(folder, withKeyboard: true, expandsFolders: false)
        _ = selection.select(file, withKeyboard: false, expandsFolders: false)
        #expect(selection.click(folder) == nil)
        _ = selection.select(file, withKeyboard: true, expandsFolders: false)
        selection.reset()
        #expect(selection.click(file) == nil)
    }
}
