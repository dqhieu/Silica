import Foundation

/// What selecting a row in the explorer tree does. The arrow keys pass over rows on
/// the way to another one, so they leave folders as they are and the keyboard in the
/// tree; a click is meant for the row it lands on.
struct TreeSelection {
    enum Action: Equatable {
        /// Expands the folder, or collapses it if it's expanded.
        case toggleFolder
        /// Opens the file, which takes the keyboard.
        case openFile
        /// Opens the file, with the keyboard left in the tree.
        case showFile
    }

    /// The selected row, if the keyboard only passed over it: a click on it still
    /// has something to do, though the selection doesn't change.
    private(set) var passedRow: URL?

    /// The tree's selection moved to `url`. With `expandsFolders` (a setting) the
    /// keyboard does what a click does.
    mutating func select(_ url: URL, withKeyboard: Bool, expandsFolders: Bool) -> Action? {
        guard withKeyboard, !expandsFolders else {
            passedRow = nil
            return Self.clickAction(for: url)
        }
        passedRow = url
        return url.hasDirectoryPath ? nil : .showFile
    }

    /// The row for `url` was clicked. Returns `nil` where the click does nothing
    /// beyond selecting the row, which `select` answers for.
    mutating func click(_ url: URL) -> Action? {
        guard passedRow == url else { return nil }
        passedRow = nil
        return Self.clickAction(for: url)
    }

    /// The row was acted on in another way, or something else was opened.
    mutating func reset() {
        passedRow = nil
    }

    private static func clickAction(for url: URL) -> Action {
        url.hasDirectoryPath ? .toggleFolder : .openFile
    }
}
