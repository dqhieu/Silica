import AppKit
import SwiftUI

/// Shared "open a project" flow used by the welcome window and the menu bar.
struct ProjectOpener {
    let openWindow: OpenWindowAction

    private var store: RecentsStore { .shared }

    /// The Open panel: a folder opens as a project; files open in the project they
    /// belong to, or on their own (see `ExternalOpener`).
    func chooseAndOpen() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = true
        panel.prompt = "Open"
        panel.message = "Choose a project folder or files to open in Silica"
        guard panel.runModal() == .OK else { return }
        ExternalOpener.shared.openWindow = openWindow
        ExternalOpener.shared.open(panel.urls)
    }

    func open(url: URL) {
        do {
            let project = try store.register(url)
            openWindow(id: WindowID.workspace, value: project.id)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// From the recents: a project in its window, a file as from Finder.
    func open(_ item: RecentItem) {
        do {
            let url = try store.resolveURL(for: item.id)
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
                throw CocoaError(.fileNoSuchFile)
            }
            store.markOpened(item.id)
            if item.isFile {
                ExternalOpener.shared.openWindow = openWindow
                ExternalOpener.shared.open([url])
            } else {
                openWindow(id: WindowID.workspace, value: item.id)
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "“\(item.name)” couldn’t be opened."
            alert.informativeText = "It may have been moved, renamed or deleted."
            alert.addButton(withTitle: "Remove from Recents")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                store.remove(item.id)
            }
        }
    }
}

enum Finder {
    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func copyPath(_ url: URL) {
        copyPath(url.path(percentEncoded: false))
    }

    static func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }
}
