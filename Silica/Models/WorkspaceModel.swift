import AppKit
import Foundation
import Observation
import SwiftUI

/// State for one window: the open editor tabs and, in a project's window, its explorer
/// tree. A window for single files and quick notes has no project: no tree, no search,
/// no git, and only its files are remembered, in the recents.
@Observable
final class WorkspaceModel {
    /// The project's folder; `nil` in a window without a project.
    let rootURL: URL?
    let root: FileNode?
    var isProject: Bool { rootURL != nil }

    var selection: URL?
    /// The last file asked to be shown in the tree; `revealCount` changes on every
    /// request so the tree scrolls even when the same file is revealed twice.
    private(set) var revealedURL: URL?
    private(set) var revealCount = 0
    private var treeSelection = TreeSelection()
    var isSidebarVisible = true
    /// What the sidebar shows: the file tree, Find in Project or the changed files.
    var sidebarMode: SidebarMode = .explorer
    var isRightSidebarVisible = false
    /// What the right sidebar shows about the file in the focused pane.
    var rightSidebarMode: RightSidebarMode = .info
    /// Goes up when the project is read from disk again, for what the File Info shows
    /// that no open tab keeps track of: a file's tags, or who may write to it.
    private(set) var refreshCount = 0
    let search: ProjectSearchModel
    /// The project's git status: the badges on the tree's rows and the Changes list.
    let git: GitModel
    /// A rename or new file/folder name being typed in the tree.
    var treeEdit: TreeEdit?

    /// Text in the explorer's filter field; the tree shows only matching names.
    var treeFilter = "" {
        didSet { if treeFilter != oldValue { scheduleTreeFilter() } }
    }
    /// Project-relative paths the filtered tree shows; `nil` when not filtering.
    private(set) var treeFilterResult: TreeFilter.Result?
    /// Bumped to put the cursor in the filter field (⌥⌘J).
    var treeFilterFocusRequest = 0
    @ObservationIgnored private var treeFilterItems: [QuickOpenItem]?
    @ObservationIgnored private var treeFilterTask: Task<Void, Never>?
    private(set) var isQuickOpenVisible = false
    let quickOpen: QuickOpenModel
    /// How the editor area is divided into panes. Each pane has its own tabs, and
    /// a text file can have a tab in several of them.
    private(set) var layout = PaneLayout() {
        didSet { scheduleSessionSave() }
    }
    private var paneTabs: [PaneLayout.PaneID: PaneTabs] = [:] {
        didSet {
            scheduleSessionSave()
            // A pane that lost a file's tab has no more use for its editor on it.
            for (url, buffer) in buffers { buffer.keepEditors(in: panes(holding: url)) }
            showPreferredViews()
            if !isProject { watchOpenFiles() }
        }
    }
    /// The pane that menu commands act on and files open in: the one last clicked
    /// or typed in. Starts as the layout's only pane.
    private(set) var focusedPane: PaneLayout.PaneID = 0 {
        didSet { scheduleSessionSave() }
    }
    /// The pane a tab being dragged would move to if dropped now.
    var tabDropPane: PaneLayout.PaneID?
    /// The room the panes and the terminal share, which the view reports: what
    /// there is to split.
    @ObservationIgnored var editorAreaSize: CGSize = .zero
    private(set) var buffers: [URL: EditorBuffer] = [:]

    /// The project's terminals, in the order of their tabs. They keep running while
    /// their card is hidden.
    private(set) var terminals: [TerminalSession] = []
    /// The terminal the card shows: one of `terminals`, as long as there are any.
    private(set) var terminal: TerminalSession?
    private(set) var isTerminalVisible = false

    /// The project's window, to bring forward when a file is opened in it from outside.
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private var isAccessingScope: Bool
    @ObservationIgnored private var watcher: ProjectWatcher?
    /// Without a project, the files `watcher` watches: those open in tabs.
    @ObservationIgnored private var watchedFiles: Set<URL> = []
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?
    @ObservationIgnored private var isRestoringSession = false
    @ObservationIgnored private var sessionSaveTask: Task<Void, Never>?
    @ObservationIgnored private var wikiLinkTask: Task<Void, Never>?
    /// Where the last Save As put its file, for closing a tab that was saved on the way.
    @ObservationIgnored private var savedAsURL: URL?

    /// What the window is called: the project, or the file it shows.
    var name: String { root?.name ?? activeBuffer?.name ?? "Untitled" }

    /// The open files, pane by pane in reading order; one that several panes have
    /// a tab for is here once.
    var openTabs: [URL] {
        var seen = Set<URL>()
        return layout.panes.flatMap { tabs(in: $0) }.filter { seen.insert($0).inserted }
    }

    /// The tab the focused pane shows.
    var activeTab: URL? {
        paneTabs[focusedPane]?.active
    }

    var activeBuffer: EditorBuffer? {
        activeTab.flatMap { buffers[$0] }
    }

    var hasUnsavedChanges: Bool {
        buffers.values.contains { $0.needsSaving }
    }

    /// Opens a project, or with no folder, a window for files on their own.
    init(rootURL: URL?) {
        self.rootURL = rootURL
        self.isAccessingScope = rootURL?.startAccessingSecurityScopedResource() ?? false
        self.root = rootURL.map { FileNode(root: $0) }
        self.quickOpen = QuickOpenModel(rootURL: rootURL)
        self.search = ProjectSearchModel(rootURL: rootURL)
        self.git = GitModel(rootURL: rootURL)
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSession() }
        }
        guard let rootURL, let root else {
            isSidebarVisible = false
            return
        }
        root.isExpanded = true
        root.loadChildrenIfNeeded()
        search.unsavedTexts = { [weak self] in
            guard let self else { return [:] }
            var texts: [URL: String] = [:]
            for (url, buffer) in self.buffers where buffer.isDirty && !buffer.isUntitled {
                texts[url] = buffer.textController?.textView.string
            }
            return texts
        }
        // Keep the tree and open files in step with changes made by other apps.
        watcher = ProjectWatcher(url: rootURL) { [weak self] in
            self?.refresh()
        } onGitChange: { [weak self] in
            self?.git.refresh()
        }
        git.onChange = { [weak self] in
            guard let self else { return }
            self.refreshShownChanges()
            // The button that leaves the Changes list goes away with the repository.
            if !self.git.isRepository, self.sidebarMode == .changes { self.sidebarMode = .explorer }
        }
        git.onFailure = { [weak self] failure in
            self?.present(failure)
        }
        restoreSession()
    }

    func close() {
        saveSession()
        // A video left playing would still be heard with its window gone.
        for buffer in buffers.values { buffer.pausePlayback() }
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
            self.terminationObserver = nil
        }
        replaceTask?.cancel()
        watcher?.stop()
        watcher = nil
        git.stop()
        for terminal in terminals { terminal.close() }
        terminals = []
        terminal = nil
        if isAccessingScope {
            rootURL?.stopAccessingSecurityScopedResource()
            isAccessingScope = false
        }
    }

    // MARK: Explorer

    /// What moved the tree's selection.
    enum SelectionSource {
        /// The arrow keys, or typing a name.
        case keyboard
        case click
        /// Not the list itself: another tab was selected, or a file revealed.
        case elsewhere
    }

    func handleSelectionChange(from source: SelectionSource) {
        guard let url = selection else {
            treeSelection.reset()
            return
        }
        switch treeSelection.select(
            url, withKeyboard: source == .keyboard, expandsFolders: EditorSettings.shared.expandsFoldersWithArrowKeys
        ) {
        case .toggleFolder:
            if let node = node(for: url) { toggleExpansion(of: node) }
        case .openFile:
            // The selection following the active tab isn't a request for the file.
            if source != .elsewhere || url != activeTab { open(url) }
        case .showFile:
            open(url, isPassing: true)
        case nil:
            break
        }
    }

    /// A click on a row of the tree. Most only select it; on the row the arrow keys
    /// went to, which is selected already, it does what selecting it with a click does.
    func treeRowWasClicked(_ url: URL) {
        guard selection == url else { return }
        keepTab(url, in: focusedPane)
        guard treeSelection.passedRow == url else { return }
        let node = url.hasDirectoryPath ? node(for: url) : nil
        let wasExpanded = node?.isExpanded
        // Once the click has been through the list: on the folder's chevron, it has
        // toggled the folder by then.
        DispatchQueue.main.async { [self] in
            guard selection == url else { return }
            switch treeSelection.click(url) {
            case .toggleFolder:
                if let node, node.isExpanded == wasExpanded { toggleExpansion(of: node) }
            case .openFile:
                open(url)
                switch activeBuffer?.content {
                case .text, .pdf: focusPaneContent()
                // Nothing in it that would take the keyboard from the tree.
                default: break
                }
            case .showFile, nil:
                break
            }
        }
    }

    /// Whether the file is on show because the arrow keys reached it in the tree,
    /// which still has the keyboard to go on to the next one. Once the keyboard has
    /// gone elsewhere, what the pane shows takes it as usual.
    func keepsKeyboardInTree(for url: URL) -> Bool {
        treeSelection.passedRow == url && window?.firstResponder is NSTableView
    }

    func toggleExpansion(of node: FileNode) {
        withAnimation(.snappy(duration: 0.2)) { node.isExpanded.toggle() }
    }

    /// Expands or collapses the selected folder; returns `false` if nothing changed.
    func setSelectedFolderExpanded(_ expanded: Bool) -> Bool {
        guard let url = selection, url.hasDirectoryPath, let node = node(for: url),
              node.isExpanded != expanded else { return false }
        toggleExpansion(of: node)
        return true
    }

    func toggleSidebar() {
        guard isProject else { return }
        withAnimation(.snappy) { isSidebarVisible.toggle() }
    }

    // MARK: Right sidebar

    enum RightSidebarMode: String {
        case info
        /// Not "outline", which 0.12.0 saved for every project, as its default: those
        /// start on File Info now, and only an outline picked since is remembered.
        case outline = "pickedOutline"
    }

    func toggleRightSidebar() {
        withAnimation(.snappy) { isRightSidebarVisible.toggle() }
    }

    /// File Info and Outline in the View menu.
    func showRightSidebar(_ mode: RightSidebarMode) {
        if !isRightSidebarVisible { toggleRightSidebar() }
        rightSidebarMode = mode
    }

    /// Goes to something in the outline, in what the focused pane shows of the file:
    /// its text, its preview, or both.
    func goToOutlineItem(_ item: OutlineItem, in buffer: EditorBuffer) {
        guard buffer === activeBuffer, let controller = buffer.textController else { return }
        if buffer.previewFormat == .markdown, viewMode(of: buffer, in: focusedPane) == .preview,
           !showsChanges(buffer, in: focusedPane) {
            // The cursor goes along, for the outline to show where that is, and for
            // the text to be there when it's gone back to.
            controller.restorePosition(cursor: controller.offset(ofLine: item.line), topLine: item.line)
            buffer.preview?.scroll(toLine: item.line)
            return
        }
        showText(of: buffer)
        if buffer.previewFormat == .markdown { buffer.preview?.revealHeading(atLine: item.line) }
        DispatchQueue.main.async { controller.goToSection(atLine: item.line) }
    }

    // MARK: Terminal

    /// ⌃`: shows the terminal and gives it the keyboard. From the terminal, hides it
    /// and goes back to the editor.
    func toggleTerminal() {
        if isTerminalVisible, terminal?.isFocused == true {
            hideTerminal()
        } else {
            showTerminal()
        }
    }

    func showTerminal() {
        if !isTerminalVisible { followActiveFile() }
        let terminal = terminal ?? makeTerminal()
        if !isTerminalVisible {
            withAnimation(.snappy(duration: 0.2)) { isTerminalVisible = true }
        }
        terminal.view.focus()
    }

    /// Hides the card. The shells and whatever runs in them carry on.
    func hideTerminal() {
        guard isTerminalVisible else { return }
        let hadFocus = terminal?.isFocused == true
        withAnimation(.snappy(duration: 0.2)) { isTerminalVisible = false }
        if hadFocus { focusEditor() }
    }

    /// New Terminal (⌃⇧`): another shell, in a tab after the ones there are.
    func newTerminal() {
        makeTerminal()
        showTerminal()
    }

    /// Brings a terminal's tab forward and gives it the keyboard.
    func selectTerminal(_ terminal: TerminalSession) {
        guard terminals.contains(where: { $0 === terminal }) else { return }
        self.terminal = terminal
        showTerminal()
    }

    /// The terminal `offset` tabs along from the one that's showing, going round
    /// from either end to the other.
    func selectTerminal(offsetBy offset: Int) {
        let count = terminals.count
        guard count > 1, let index = terminals.firstIndex(where: { $0 === terminal }) else { return }
        selectTerminal(terminals[((index + offset) % count + count) % count])
    }

    /// Puts a terminal's tab at another place in the row (dragging it there).
    func moveTerminal(_ terminal: TerminalSession, to index: Int) {
        guard let current = terminals.firstIndex(where: { $0 === terminal }) else { return }
        let target = min(max(index, 0), terminals.count - 1)
        guard target != current else { return }
        var moved = terminals
        moved.remove(at: current)
        moved.insert(terminal, at: target)
        terminals = moved
    }

    /// Select Next Tab / Select Previous Tab: through the terminal's tabs when the
    /// terminal has the keyboard and others beside it, and the editor's otherwise.
    func selectTab(offsetBy offset: Int) {
        if terminals.count > 1, isTerminalVisible, terminal?.isFocused == true {
            selectTerminal(offsetBy: offset)
        } else {
            activateTab(offsetBy: offset)
        }
    }

    /// Whether Select Next Tab and Select Previous Tab have another tab to go to.
    var canSelectOtherTab: Bool {
        tabs(in: focusedPane).count > 1 || (terminals.count > 1 && isTerminalVisible && terminal?.isFocused == true)
    }

    /// Ends a terminal's shell and closes its tab: the one that's showing, unless
    /// another is named. Its neighbor takes its place; without one the card goes,
    /// and the next ⌃` starts a new shell.
    func closeTerminal(_ closing: TerminalSession? = nil) {
        guard let closing = closing ?? terminal,
              let index = terminals.firstIndex(where: { $0 === closing }) else { return }
        let hadFocus = closing.isFocused
        terminals.remove(at: index)
        if closing === terminal {
            terminal = terminals.isEmpty ? nil : terminals[min(index, terminals.count - 1)]
            if let terminal {
                if hadFocus { terminal.view.focus() }
            } else {
                withAnimation(.snappy(duration: 0.2)) { isTerminalVisible = false }
                if hadFocus { focusEditor() }
            }
        }
        closing.close()
    }

    /// Starts a terminal in a new last tab, and makes it the one the card shows.
    @discardableResult
    private func makeTerminal() -> TerminalSession {
        let terminal = TerminalSession(directory: terminalDirectory)
        // The shell was exited, with "exit" or ⌃D.
        terminal.onExit = { [weak self, weak terminal] in
            if let terminal { self?.closeTerminal(terminal) }
        }
        // Links to files open here, like Quick Open's results.
        terminal.onOpenFile = { [weak self] url, line in
            self?.open(url, preferSource: line != nil)
            self?.reveal(url)
            if let line { self?.goToLine(line) }
        }
        terminals.append(terminal)
        self.terminal = terminal
        return terminal
    }

    var terminalFile: URL? {
        TerminalDirectory.fileToFollow(active: activeTab, passing: passingTab(in: focusedPane))
    }

    private var followedFolder: URL? {
        TerminalDirectory.following(terminalFile, in: rootURL, enabled: EditorSettings.shared.terminalFollowsFile)
    }

    /// Never type a cd into a shell that may have a command in progress or
    /// a half-written line. Switching tabs also keeps the editor's focus.
    func followActiveFile() {
        guard !isTerminalVisible || terminal?.isFocused != true,
              let folder = followedFolder else { return }
        let selected = terminals.firstIndex { $0 === terminal }
        if let index = TerminalDirectory.tab(
            current: terminals.map(\.shellDirectory), startedIn: terminals.map(\.startingDirectory),
            selected: selected, for: folder
        ) {
            terminal = terminals[index]
        } else {
            makeTerminal()
        }
    }

    private var terminalDirectory: URL {
        if let rootURL { return followedFolder ?? rootURL }
        if let activeTab, !activeTab.isUntitled { return activeTab.deletingLastPathComponent() }
        return URL(filePath: RealHome.path, directoryHint: .isDirectory)
    }

    private func focusEditor() {
        if let textView = activeBuffer?.textController?.textView {
            textView.window?.makeFirstResponder(textView)
        }
    }

    /// Views in the title bar that take drags themselves (a tab, the divider
    /// between two panes). The window server moves the window on any drag there,
    /// whatever gesture or view is under the pointer, so the window stops being
    /// movable while the pointer is over one of them.
    @ObservationIgnored private var windowHolders = Set<String>()

    func setWindowHeld(_ isHeld: Bool, by holder: String) {
        if isHeld { windowHolders.insert(holder) } else { windowHolders.remove(holder) }
        window?.isMovable = windowHolders.isEmpty
    }

    // MARK: Sidebar modes

    enum SidebarMode {
        case explorer, search, changes
    }

    func showExplorer() {
        guard isProject else { return }
        if !isSidebarVisible { toggleSidebar() }
        sidebarMode = .explorer
    }

    /// Source Control: shows the files git reports as changed.
    func showChanges() {
        guard git.isRepository else { return }
        if !isSidebarVisible { toggleSidebar() }
        sidebarMode = .changes
    }

    /// From the Changes list: opens the file showing what changed in it. A deleted
    /// file gets a tab too, with the lines it had.
    func openChanges(_ change: GitChange) {
        let url = url(forRelativePath: change.path)
        // A submodule is listed as a whole; there is no file to compare.
        if Self.isDirectory(url) { return }
        open(url, preferSource: true)
        // A conflict is settled in the editor, where the conflict bar is, so
        // that's what selecting it shows: the text with git's markers.
        if change.status == .conflicted {
            if let buffer = buffers[url] { showText(of: buffer) }
            return
        }
        buffers[url]?.setAuxiliaryPane(focusedPane)
        showChanges(in: url, comparison: change.isStaged ? .staged : .unstaged)
    }

    /// How many edited files in the project aren't saved: a commit takes files as
    /// they are on disk.
    var unsavedFileCount: Int {
        buffers.values.count { $0.isDirty && !$0.isUntitled }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    // MARK: Discarding changes

    /// From the Changes panel: asks, then undoes the unstaged changes. Edited and
    /// deleted files go back to how they are staged or were last committed, for
    /// good; untracked files, which git has no copy of, go to the Trash.
    func discardChanges(_ changes: [GitChange]) {
        let changes = changes.filter { change in
            guard !change.isStaged, change.status.isDiscardable else { return false }
            // A nested repository is listed as one untracked folder; that's more
            // than a file's changes to throw away.
            return change.status != .untracked || !Self.isDirectory(url(forRelativePath: change.path))
        }
        guard !changes.isEmpty, git.activity == nil else { return }
        let untracked = changes.filter { $0.status == .untracked }
        let tracked = changes.filter { $0.status != .untracked }

        let alert = NSAlert()
        alert.alertStyle = .warning
        let name = (changes[0].path as NSString).lastPathComponent
        var details: [String] = []
        if changes.count == 1 {
            alert.messageText = tracked.isEmpty ? "Move “\(name)” to the Trash?" : "Discard the changes in “\(name)”?"
        } else {
            alert.messageText = "Discard the changes in \(changes.count.formatted()) files?"
        }
        if !tracked.isEmpty {
            let files = changes.count == 1 ? "The file goes" : (tracked.count == 1 ? "1 file goes" : "\(tracked.count.formatted()) files go")
            details.append("\(files) back to how \(tracked.count == 1 ? "it was" : "they were") staged or last committed. This can’t be undone.")
        }
        if !untracked.isEmpty {
            let files = changes.count == 1 ? "It isn’t" : (untracked.count == 1 ? "1 file isn’t" : "\(untracked.count.formatted()) files aren’t")
            details.append("\(files) tracked by git, so \(untracked.count == 1 ? "it moves" : "they move") to the Trash.")
        }
        alert.informativeText = details.joined(separator: " ")
        let discard = alert.addButton(withTitle: tracked.isEmpty ? "Move to Trash" : "Discard Changes")
        discard.hasDestructiveAction = true
        // Not what Return does: this is the one thing here that can't be taken back.
        discard.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")

        let proceed: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.discard(tracked: tracked, untracked: untracked)
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: proceed)
        } else {
            proceed(alert.runModal())
        }
    }

    private func discard(tracked: [GitChange], untracked: [GitChange]) {
        // All of it or none: not the untracked files to the Trash and then no
        // room for git to undo the rest, if something began while the sheet was up.
        guard git.isIdle else {
            git.reportBusy()
            return
        }
        var failure: Error?
        for change in untracked {
            let url = url(forRelativePath: change.path)
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            } catch {
                failure = failure ?? error
                continue
            }
            // As when a file is moved to the Trash in the tree: a tab with unsaved
            // edits stays, so nothing typed is lost.
            if buffers[url]?.isDirty != true { closeTab(url) }
            if selection == url { selection = nil }
        }
        if let failure { NSAlert(error: failure).runModal() }
        guard !tracked.isEmpty else {
            refresh()
            return
        }
        git.discard(tracked.map(\.path)) { [weak self] in
            guard let self else { return }
            // Unsaved edits to a file are changes to it too. An open file without
            // any is read again as the tree refreshes.
            for change in tracked {
                if let buffer = self.buffers[self.url(forRelativePath: change.path)], buffer.isDirty {
                    buffer.revertToDisk()
                }
            }
            self.refresh()
        }
    }

    /// Asks before something that can't be taken back, in a sheet on the window.
    /// Return doesn't choose it; it has to be clicked.
    private func confirm(_ title: String, _ text: String, button: String, then proceed: @escaping () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        let action = alert.addButton(withTitle: button)
        action.hasDestructiveAction = true
        action.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        let respond: (NSApplication.ModalResponse) -> Void = { response in
            if response == .alertFirstButtonReturn { proceed() }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }

    /// Lists the commits that changed a file, in the Changes panel's history.
    func showFileHistory(_ url: URL) {
        guard git.isRepository, !url.isUntitled else { return }
        git.historyFile = relativePath(of: url)
        git.isHistoryExpanded = true
        showChanges()
    }

    /// From the bar over a conflicted file: saves it and stages it, which is how
    /// git is told its conflicts are settled.
    func markResolved(_ buffer: EditorBuffer) {
        guard !buffer.isDirty || save(buffer) else { return }
        git.stage([GitChange(path: relativePath(of: buffer.url), status: .conflicted, isStaged: false)])
    }

    /// Stages a file from the Changes list. Staging a file in conflict tells git
    /// the conflict is settled, so one that still has git's markers in it is asked
    /// about first.
    func stage(_ change: GitChange) {
        let url = url(forRelativePath: change.path)
        // What's staged is the file on disk, and so is what's checked for
        // markers: a conflict settled in the tab but not saved yet is saved
        // first, as the conflict bar's own Save and Stage does.
        if change.status == .conflicted, let buffer = buffers[url], buffer.isDirty, !save(buffer) { return }
        guard change.status == .conflicted,
              let data = try? Data(contentsOf: url),
              !ConflictMarkers.regions(in: String(decoding: data, as: UTF8.self) as NSString).isEmpty else {
            git.stage([change])
            return
        }
        confirm(
            "“\(url.lastPathComponent)” still has conflict markers.",
            "Staging it tells git the conflict is settled, and the <<<<<<< and >>>>>>> lines would be committed as they are.",
            button: "Stage Anyway"
        ) { [weak self] in
            self?.git.stage([change])
        }
    }

    /// Whether git has the file down as in conflict.
    func isConflicted(_ buffer: EditorBuffer) -> Bool {
        !buffer.isUntitled && git.snapshot?.files[relativePath(of: buffer.url)] == .conflicted
    }

    /// The same, going by the markers in the text until git has answered: a session
    /// is restored before it has.
    private func mayBeConflicted(_ buffer: EditorBuffer) -> Bool {
        git.snapshot == nil ? !buffer.conflicts.isEmpty : isConflicted(buffer)
    }

    // MARK: Branches

    /// From the branch picker: asks, then deletes a local branch.
    func deleteBranch(_ name: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete the branch “\(name)”?"
        alert.informativeText = "Only the branch here is deleted, not one of its name on a remote. git refuses if it has commits that aren’t merged anywhere, unless you tick the box."
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Delete it even with unmerged commits"
        let delete = alert.addButton(withTitle: "Delete Branch")
        delete.hasDestructiveAction = true
        delete.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        let respond: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.git.deleteBranch(name, force: alert.suppressionButton?.state == .on)
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }

    /// From the branch picker: asks for the new name.
    func renameBranch(_ name: String) {
        let alert = NSAlert()
        alert.messageText = "Rename the branch “\(name)”"
        alert.informativeText = "A branch of this name on a remote keeps its name."
        let field = NSTextField(string: name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let respond: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.git.renameBranch(name, to: field.stringValue)
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }

    /// Amend Last Commit and Undo Last Commit, from the Changes panel. Changing a
    /// commit that has been pushed is asked about first.
    func amendLastCommit() {
        rewritingLastCommit(named: "Amend") { [weak self] in self?.git.amend() }
    }

    func undoLastCommit() {
        rewritingLastCommit(named: "Undo") { [weak self] in self?.git.undoLastCommit() }
    }

    private func rewritingLastCommit(named name: String, _ proceed: @escaping () -> Void) {
        guard git.lastCommitIsPushed else {
            proceed()
            return
        }
        confirm(
            "\(name) a commit that has been pushed?",
            "The remote has this commit. After changing it here, the branch can only be pushed by forcing, which Silica doesn’t do.",
            button: "\(name) Commit", then: proceed
        )
    }

    /// From the Changes panel: asks, then calls off the merge or rebase in progress.
    func abortPendingOperation() {
        guard let pending = git.snapshot?.pending else { return }
        let name = pending.kind.command
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Abort the \(name)?"
        alert.informativeText = "The files go back to how they were before the \(name) began. Conflicts settled since are lost."
        let abort = alert.addButton(withTitle: "Abort \(name.prefix(1).uppercased() + name.dropFirst())")
        abort.hasDestructiveAction = true
        abort.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        let proceed: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.git.abortPending { [weak self] in self?.refresh() }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: proceed)
        } else {
            proceed(alert.runModal())
        }
    }

    /// From the Changes panel: asks, then deletes the stash and the changes in it.
    func dropStash(_ stash: GitStash) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Drop the stash “\(stash.commit.subject)”?"
        alert.informativeText = "The changes in it are deleted. This can’t be undone."
        let drop = alert.addButton(withTitle: "Drop Stash")
        drop.hasDestructiveAction = true
        drop.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        let proceed: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == .alertFirstButtonReturn { self?.git.drop(stash) }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: proceed)
        } else {
            proceed(alert.runModal())
        }
    }

    /// git refused or failed at something the Changes panel asked for.
    private func present(_ failure: GitModel.Failure) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = failure.title
        // The end of what git and its hooks said, which is where the reason is.
        let details = failure.details.isEmpty ? "git gave no reason." : failure.details
        alert.informativeText = details.count > 1_200 ? "…" + details.suffix(1_200) : details
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    /// Whether the tab can switch to its changes: a file git reports as changed.
    func hasChanges(_ buffer: EditorBuffer) -> Bool {
        !buffer.isUntitled && git.snapshot?.files[relativePath(of: buffer.url)] != nil
    }

    /// Show Changes / Hide Changes, for the active tab.
    func toggleChanges() {
        guard let buffer = activeBuffer else { return }
        if showsChanges(buffer, in: focusedPane) {
            buffer.hideChanges()
        } else if hasChanges(buffer) {
            // In this pane, wherever they were showing.
            buffer.setAuxiliaryPane(focusedPane)
            showChanges(in: buffer.url, comparison: .all)
            // Asked for from the tab, the changes take the keyboard, as the editor
            // they replace had it: arrows scroll them, typing goes back to the text.
            buffer.changesPreview?.focus()
        }
    }

    /// Shows a file's changes, or brings them up to date: all of them, or with
    /// `comparison`, only the staged or the unstaged ones.
    private func showChanges(in url: URL, comparison: GitDiff.Request.Comparison) {
        let path = relativePath(of: url)
        let snapshot = git.snapshot
        // What git says of the file for that comparison; a rename is staged.
        let status: GitFileStatus? = switch comparison {
        case .all: snapshot?.files[path]
        case .unstaged: snapshot?.unstaged.first { $0.path == path }?.status
        case .staged: snapshot?.staged.first { $0.path == path }?.status
        }
        buffers[url]?.showChanges(
            path: path, status: status, originalPath: comparison == .unstaged ? nil : snapshot?.renamedFrom[path],
            comparison: comparison
        )
    }

    /// Compares again in the tabs that show their changes: the file or what git
    /// says of it has changed.
    private func refreshShownChanges() {
        // What a commit changed stays as it is.
        for (url, buffer) in buffers where buffer.isShowingChanges && buffer.shownCommit == nil {
            // A file that has come into conflict has no staged or unstaged
            // changes to show, only a conflict to settle, in the editor: as when
            // it's selected in the Changes list.
            if buffer.shownComparison != .all, git.snapshot?.files[relativePath(of: url)] == .conflicted {
                buffer.hideChanges()
                continue
            }
            showChanges(in: url, comparison: buffer.shownComparison)
        }
    }

    /// From the history: opens the file showing what the commit changed in it.
    /// A file that has since been deleted or moved gets a tab too.
    func openChanges(_ file: GitCommitFile, in commit: GitCommit) {
        let url = url(forRelativePath: file.path)
        if Self.isDirectory(url) { return }
        open(url, preferSource: true)
        buffers[url]?.setAuxiliaryPane(focusedPane)
        buffers[url]?.showChanges(
            path: file.path, status: file.status, originalPath: file.originalPath, commit: commit
        )
    }

    /// The file at `path` from the project root, as the tree's rows name it.
    func url(forRelativePath path: String) -> URL {
        guard let rootURL else { return URL(filePath: path, directoryHint: .notDirectory) }
        let rootPath = rootURL.path(percentEncoded: false).trimmingTrailingSlash
        return URL(filePath: rootPath + "/" + path, directoryHint: .notDirectory)
    }

    /// Find in Project: shows the search sidebar and focuses its field.
    func showSearch() {
        guard isProject else { return }
        if !isSidebarVisible { toggleSidebar() }
        sidebarMode = .search
        search.focusRequest += 1
    }

    /// Opens a search result with the match selected.
    func openSearchMatch(_ url: URL, range: NSRange) {
        open(url, preferSource: true)
        guard let buffer = buffers[url] else { return }
        showText(of: buffer)
        // Once the editor for the file is in the window.
        DispatchQueue.main.async {
            buffer.textController?.reveal(range)
        }
    }

    // MARK: Replace in Project

    @ObservationIgnored private var replaceTask: Task<Void, Never>?

    /// Shows Find in Project with its Replace field.
    func showReplace() {
        search.showsReplace = true
        showSearch()
    }

    /// Replaces one match from the search results, in its file's editor, where it can
    /// be undone. The file is opened if it isn't yet, as it is by selecting the match.
    func replaceSearchMatch(_ match: SearchMatch, in url: URL) {
        guard let request = search.replaceListedRequest else { return }
        open(url, preferSource: true)
        guard let buffer = buffers[url], buffer.replaceMatch(at: match.range, request) else {
            // The file has changed since it was searched: look again.
            NSSound.beep()
            search.refresh()
            return
        }
        search.removeReplaced(match, in: url)
        showReplacement(request, at: match.range, in: url)
        search.refresh()
    }

    /// Replaces every match in one file, in its editor too.
    func replaceSearchMatches(in url: URL) {
        guard let request = search.replaceListedRequest else { return }
        open(url, preferSource: true)
        if let first = buffers[url]?.replaceAll(request).first {
            showReplacement(request, at: first, in: url)
        } else {
            NSSound.beep()
        }
        search.refresh()
    }

    /// Selects what a match was replaced with. The editor has focus then, so ⌘Z takes
    /// the replacement back, and not what was typed in the sidebar's fields.
    private func showReplacement(_ request: ProjectReplace.Request, at range: NSRange, in url: URL) {
        openSearchMatch(url, range: NSRange(location: range.location, length: (request.replacement as NSString).length))
    }

    /// Replaces every match in the project, once asked: files open in a tab in their
    /// editors, left unsaved, and the others on disk.
    func replaceAllInProject() {
        guard let root = rootURL, let request = search.replaceAllRequest else { return }
        // What another app has just changed counts, in open files too.
        syncOpenFilesWithDisk()
        search.isReplacing = true
        let overrides = search.unsavedTexts()
        let openFiles = Set(buffers.filter { $0.value.textController != nil }.keys)
        replaceTask = Task { [weak self] in
            // Counted afresh: the results list stops at a number of matches, and may be
            // behind what was typed last.
            let plan = await Task.detached(priority: .userInitiated) {
                ProjectReplace.plan(root: root, request: request, overrides: overrides, openFiles: openFiles)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.search.isReplacing = false
            guard !plan.files.isEmpty else {
                self.search.notice = plan.outsideFileCount == 0
                    ? "Nothing to replace"
                    : "Nothing to replace in the project’s own files"
                self.search.refresh()
                return
            }
            self.confirm(plan.question, plan.explanation(of: request), button: "Replace All") { [weak self] in
                self?.replaceAll(request, in: plan.files)
            }
        }
    }

    private func replaceAll(_ request: ProjectReplace.Request, in files: [ProjectReplace.File]) {
        search.isReplacing = true
        var edited = ProjectReplace.Outcome()
        var closedFiles: [ProjectReplace.File] = []
        for file in files {
            // By what is open now, which can have changed while the question was up.
            if let buffer = buffers[file.url], buffer.textController != nil {
                edited.add(matches: buffer.replaceAll(request).count)
            } else {
                closedFiles.append(file)
            }
        }
        // Not `replaceTask`, which closing the window cancels: the files are all written.
        Task { [weak self, closedFiles] in
            let written = await Task.detached(priority: .userInitiated) {
                ProjectReplace.write(closedFiles, request: request)
            }.value
            guard let self else { return }
            self.search.isReplacing = false
            let fileCount = edited.fileCount + written.fileCount
            self.search.notice = fileCount == 0 ? nil : ProjectReplace.summary(
                matchCount: edited.matchCount + written.matchCount, fileCount: fileCount
            )
            self.refresh()
            guard !written.failures.isEmpty else { return }
            let count = written.failures.count
            var lines = written.failures.prefix(5).map { "\($0.path): \($0.reason)" }
            if count > 5 { lines.append("And \((count - 5).formatted()) more.") }
            self.showAlert(
                count == 1 ? "1 file couldn’t be changed." : "\(count.formatted()) files couldn’t be changed.",
                info: lines.joined(separator: "\n")
            )
        }
    }

    // MARK: Quick Open

    func toggleQuickOpen() {
        guard isProject else { return }
        if isQuickOpenVisible {
            hideQuickOpen()
        } else {
            showQuickOpen(query: "")
        }
    }

    /// Go to Line (⌘L): Quick Open with ":" typed, as in VS Code.
    func showGoToLine() {
        guard activeBuffer?.textController != nil else { return }
        showQuickOpen(query: ":")
    }

    private func showQuickOpen(query: String) {
        quickOpen.prepareForPresentation(activeFile: activeTab, query: query)
        if !isQuickOpenVisible {
            withAnimation(.snappy(duration: 0.18)) { isQuickOpenVisible = true }
        }
    }

    /// Lines in the active file, for the Go to Line prompt.
    var activeLineCount: Int? {
        activeBuffer?.textController?.lineCount
    }

    func goToLineFromQuickOpen(_ line: Int) {
        hideQuickOpen()
        goToLine(line)
    }

    private func goToLine(_ line: Int) {
        guard let buffer = activeBuffer, let controller = buffer.textController else { return }
        showText(of: buffer)
        DispatchQueue.main.async { controller.goToLine(line) }
    }

    func hideQuickOpen() {
        guard isQuickOpenVisible else { return }
        withAnimation(.snappy(duration: 0.18)) { isQuickOpenVisible = false }
        // Give typing focus back to the editor.
        if let textView = activeBuffer?.textController?.textView {
            textView.window?.makeFirstResponder(textView)
        }
    }

    /// Opens a Quick Open result; "name:42" also jumps to line 42.
    func openFromQuickOpen(_ url: URL, line: Int? = nil) {
        hideQuickOpen()
        open(url, preferSource: line != nil)
        reveal(url)
        if let line { goToLine(line) }
    }

    /// Expands the folders above `url` so its row exists, selects it and asks the
    /// tree to scroll to it.
    func reveal(_ url: URL) {
        guard let rootURL, let root else { return }
        let rootComponents = rootURL.standardizedFileURL.pathComponents
        let components = url.standardizedFileURL.pathComponents
        guard components.starts(with: rootComponents) else { return }
        var current = root
        for name in components.dropFirst(rootComponents.count).dropLast() {
            var next = current.children?.first { $0.name == name }
            if next == nil {
                // The folder may have appeared since the tree last read the disk.
                current.reload()
                next = current.children?.first { $0.name == name }
            }
            guard let folder = next, folder.isDirectory else { return }
            if !folder.isExpanded { folder.isExpanded = true }
            current = folder
        }
        if current.children?.contains(where: { $0.url == url }) == false {
            current.reload()
        }
        selection = url
        revealedURL = url
        revealCount += 1
    }

    /// Whether `url` is inside the project folder, where the tree can show it. A
    /// tab can be outside it after Save As.
    func contains(_ url: URL) -> Bool {
        guard let rootURL else { return false }
        return url.isFileURL && url.standardizedFileURL.pathComponents.dropLast()
            .starts(with: rootURL.standardizedFileURL.pathComponents)
    }

    /// Reveal in Explorer, from a tab's menu: `reveal`, after bringing the tree
    /// into view and clearing a filter that hides the file.
    func revealInTree(_ url: URL) {
        // The tree's selection is the active tab, and the tree isn't there to
        // open what's selected in it while the sidebar is hidden.
        activate(url)
        showExplorer()
        if isFilteringTree, treeFilterResult?.visiblePaths.contains(relativePath(of: url)) != true {
            treeFilter = ""
        }
        reveal(url)
    }

    /// Re-reads the tree and checks open files against the disk.
    func refresh() {
        refreshCount &+= 1
        root?.reload()
        FolderIcons.shared.reload()
        syncOpenFilesWithDisk()
        search.refresh()
        git.refresh()
        refreshShownChanges()
        // Files may have come or gone: filter a fresh list.
        treeFilterItems = nil
        if treeFilterResult != nil { scheduleTreeFilter(after: .milliseconds(300)) }
    }

    // MARK: Tree filter

    var isFilteringTree: Bool {
        !treeFilter.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Filter Files (⌥⌘J): shows the explorer and focuses its filter field.
    func focusTreeFilter() {
        guard isProject else { return }
        showExplorer()
        treeFilterFocusRequest += 1
    }

    private func scheduleTreeFilter(after delay: Duration = .milliseconds(120)) {
        treeFilterTask?.cancel()
        let query = treeFilter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, let root = rootURL else {
            treeFilterResult = nil
            return
        }
        let cached = treeFilterItems
        treeFilterTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let (items, result) = await Task.detached(priority: .userInitiated) {
                let items = cached ?? ProjectFileIndex.scan(root: root)
                return (items, TreeFilter.filter(items, by: query))
            }.value
            guard let self, !Task.isCancelled else { return }
            self.treeFilterItems = items
            self.loadFolders(in: result.visiblePaths)
            self.treeFilterResult = result
        }
    }

    /// Reads the folders a filtered tree passes through, without expanding them, so
    /// clearing the filter brings back the tree as it was.
    private func loadFolders(in paths: Set<String>) {
        guard let root else { return }
        for path in paths.sorted(by: { $0.count < $1.count }) {
            var current = root
            for name in path.split(separator: "/") {
                current.loadChildrenIfNeeded()
                guard let next = current.children?.first(where: { $0.name == name }) else { break }
                current = next
            }
            if current.isDirectory { current.loadChildrenIfNeeded() }
        }
    }

    /// Without a project folder to watch, keeps an eye on the open files alone: their
    /// folder may be the home folder, or one as busy. Those just opened, or notes just
    /// saved, go in the recents, where a project's files have their project instead.
    private func watchOpenFiles() {
        let tabs = openTabs.filter { !$0.isUntitled }
        let files = Set(tabs)
        guard files != watchedFiles else { return }
        for file in tabs where !watchedFiles.contains(file) {
            _ = try? RecentsStore.shared.register(file, isFile: true)
        }
        watchedFiles = files
        watcher?.stop()
        watcher = files.isEmpty ? nil : ProjectWatcher(files: Array(files)) { [weak self] in
            self?.refresh()
        }
    }

    private func syncOpenFilesWithDisk() {
        for url in openTabs {
            guard let buffer = buffers[url], buffer.syncWithDisk() else { continue }
            // An image or other non-text file changed: read it again.
            buffers[url] = makeBuffer(for: url)
        }
    }

    func collapseAll() {
        root?.collapseAll()
    }

    func relativePath(of url: URL) -> String {
        let path = url.path(percentEncoded: false)
        guard let rootPath = rootURL?.path(percentEncoded: false).trimmingTrailingSlash else { return path }
        guard path.hasPrefix(rootPath + "/") else { return path }
        return String(path.dropFirst(rootPath.count + 1))
    }

    private func node(for url: URL) -> FileNode? {
        guard let rootURL, let root else { return nil }
        let rootComponents = rootURL.standardizedFileURL.pathComponents
        let components = url.standardizedFileURL.pathComponents
        guard components.starts(with: rootComponents) else { return nil }
        var current = root
        for name in components.dropFirst(rootComponents.count) {
            guard let next = current.children?.first(where: { $0.name == name }) else { return nil }
            current = next
        }
        return current
    }

    // MARK: Tabs

    func tabs(in pane: PaneLayout.PaneID) -> [URL] {
        paneTabs[pane]?.tabs ?? []
    }

    /// The tab a pane shows.
    func activeTab(in pane: PaneLayout.PaneID) -> URL? {
        paneTabs[pane]?.active
    }

    func buffer(in pane: PaneLayout.PaneID) -> EditorBuffer? {
        activeTab(in: pane).flatMap { buffers[$0] }
    }

    /// The panes that have a tab for the file, in reading order.
    func panes(holding url: URL) -> [PaneLayout.PaneID] {
        layout.panes.filter { paneTabs[$0]?.contains(url) == true }
    }

    /// The pane to go by for a file when none is named: the focused one if it has
    /// the file's tab, or else the first that does.
    private func pane(for url: URL) -> PaneLayout.PaneID? {
        paneTabs[focusedPane]?.contains(url) == true ? focusedPane : panes(holding: url).first
    }

    /// Opens a file in the focused pane, whichever other panes have it open. What
    /// has a single view (an image, a PDF, a video) is gone to in the pane it's in.
    ///
    /// Markdown opens as it was last chosen to be shown, unless `preferSource` is
    /// set: something in the text is about to be gone to, or typed.
    ///
    /// A file the arrow keys are passing in the tree (`isPassing`) leaves the keyboard
    /// there, and its tab is the next such file's unless something keeps it.
    func open(_ url: URL, preferSource: Bool = false, isPassing: Bool = false) {
        if buffers[url] == nil {
            let buffer = makeBuffer(for: url)
            buffer.awaitsPreferredView = true
            buffers[url] = buffer
        }
        if preferSource { buffers[url]?.awaitsPreferredView = false }
        if paneTabs[focusedPane]?.contains(url) != true,
           buffers[url]?.allowsSeveralPanes == true || panes(holding: url).isEmpty {
            if isPassing {
                insertPassingTab(url)
            } else {
                paneTabs[focusedPane, default: PaneTabs()].insert(url)
            }
        }
        activate(url, keepsTab: !isPassing, keepsKeyboardInTree: isPassing)
    }

    private func insertPassingTab(_ url: URL) {
        // Edits made in another pane, whose tab has closed since: this one has them now.
        if let last = paneTabs[focusedPane]?.passing, buffers[last]?.needsSaving == true {
            keepTab(last, in: focusedPane)
        }
        guard let replaced = paneTabs[focusedPane, default: PaneTabs()].insertPassing(url),
              panes(holding: replaced).isEmpty else { return }
        buffers[replaced] = nil
    }

    /// The tab a pane reuses for the next file the arrow keys reach in the tree.
    func passingTab(in pane: PaneLayout.PaneID) -> URL? {
        paneTabs[pane]?.passing
    }

    /// The file is wanted: its tab in the pane isn't reused.
    private func keepTab(_ url: URL, in pane: PaneLayout.PaneID) {
        if paneTabs[pane]?.passing == url { paneTabs[pane]?.keep(url) }
    }

    /// A click landed on what the pane shows, under its tabs.
    func paneContentWasClicked(_ pane: PaneLayout.PaneID) {
        if let url = activeTab(in: pane) { keepTab(url, in: pane) }
    }

    /// Gives the tabs that panes show for the first time the last chosen view. Not
    /// before then: a session can bring back many tabs, and each preview is a web view.
    private func showPreferredViews() {
        for pane in layout.panes {
            guard let buffer = buffer(in: pane), buffer.awaitsPreferredView else { continue }
            buffer.awaitsPreferredView = false
            // A conflict is settled in the source, where the conflict bar is.
            let mode = EditorSettings.shared.markdownViewMode
            guard buffer.previewFormat == .markdown, mode != .source,
                  !mayBeConflicted(buffer) else { continue }
            buffer.setAuxiliaryPane(pane)
            buffer.setViewMode(mode)
        }
    }

    private func makeBuffer(for url: URL) -> EditorBuffer {
        let buffer = EditorBuffer(url: url)
        buffer.projectURL = rootURL
        buffer.setIndexContent = { [weak self, weak buffer] path, content, savesFirst in
            guard let self, let buffer else { return }
            // The same save as ⌘S: it asks before writing over a file another app
            // has changed, and says so if it fails. No save, no staging.
            if savesFirst, buffer.isDirty, !self.save(buffer) { return }
            self.git.setIndexContent(of: path, to: content)
        }
        buffer.onEdit = { [weak self, weak buffer] in
            guard let self, let url = buffer?.url else { return }
            for pane in self.panes(holding: url) { self.keepTab(url, in: pane) }
        }
        // Links in a preview open other project files here, like Quick Open.
        buffer.openFile = { [weak self] target in
            self?.open(target)
            self?.reveal(target)
        }
        buffer.openWikiLink = { [weak self, weak buffer] link in
            if let buffer { self?.openWikiLink(link, from: buffer) }
        }
        return buffer
    }

    /// Shows a file's tab in a pane, and goes to that pane: the pane named, or the
    /// focused one if it has the tab, or the first that does.
    func activate(
        _ url: URL, in pane: PaneLayout.PaneID? = nil, keepsTab: Bool = true, keepsKeyboardInTree: Bool = false
    ) {
        guard let pane = pane ?? self.pane(for: url), paneTabs[pane]?.contains(url) == true else { return }
        if keepsTab { keepTab(url, in: pane) }
        if !keepsKeyboardInTree { treeSelection.reset() }
        if paneTabs[pane]?.active != url { paneTabs[pane]?.activate(url) }
        if pane != focusedPane {
            focusedPane = pane
            if !keepsKeyboardInTree { focusPaneContent() }
        }
        noteActiveTab()
    }

    /// The tree's selection and Quick Open's recent files follow the tab the
    /// focused pane shows, and that file's commands go to the editor in this pane.
    private func noteActiveTab() {
        activeBuffer?.setCurrentPane(focusedPane)
        // An untitled file has no row in the tree or place in Quick Open.
        guard let url = activeTab, !url.isUntitled else {
            if selection != nil { selection = nil }
            return
        }
        quickOpen.noteOpened(url)
        if selection != url {
            selection = url
        }
    }

    /// Select Next Tab / Select Previous Tab: the tab `offset` places along the bar from the
    /// active one, going round from either end to the other.
    func activateTab(offsetBy offset: Int) {
        if let url = paneTabs[focusedPane]?.tab(offsetBy: offset) { activate(url, keepsTab: false) }
    }

    /// New File (⌘N): an empty "Untitled-N" tab, saved somewhere only when asked.
    func newUntitledFile() {
        let taken = Set(openTabs.filter(\.isUntitled).map(\.lastPathComponent))
        var number = 1
        while taken.contains("Untitled-\(number)") { number += 1 }
        let buffer = EditorBuffer(untitledName: "Untitled-\(number)")
        buffers[buffer.url] = buffer
        paneTabs[focusedPane, default: PaneTabs()].insert(buffer.url)
        activate(buffer.url)
    }

    /// Puts a tab at another place in its pane's tab bar (dragging it there).
    func moveTab(_ url: URL, to index: Int, in pane: PaneLayout.PaneID) {
        paneTabs[pane]?.move(url, to: index)
    }

    func closeActiveTab() {
        if let activeTab { closeTab(activeTab, in: focusedPane) }
    }

    /// Closes the other tabs of a pane.
    func closeOtherTabs(than url: URL, in pane: PaneLayout.PaneID) {
        for other in tabs(in: pane) where other != url {
            closeTab(other, in: pane)
        }
    }

    /// Closes a file's tab in a pane or, with no pane named, in every pane that
    /// has one (the file is gone). Unsaved edits are asked about when the last of
    /// the file's tabs is closing: until then they're still open in another pane.
    func closeTab(_ url: URL, in pane: PaneLayout.PaneID? = nil) {
        let holders = panes(holding: url)
        guard !holders.isEmpty, pane.map(holders.contains) ?? true else { return }
        var closing = url
        if pane == nil || holders.count == 1, let buffer = buffers[url], buffer.needsSaving {
            savedAsURL = nil
            guard confirmDiscardOrSave(buffer) else { return }
            // Saving an untitled file gave its tab the new file, which is what closes.
            if panes(holding: url).isEmpty, let savedAsURL { closing = savedAsURL }
        }
        for holder in pane.map({ [$0] }) ?? panes(holding: closing) where paneTabs[holder]?.contains(closing) == true {
            removeTab(closing, from: holder)
        }
        if panes(holding: closing).isEmpty { buffers[closing] = nil }
        // Without a project the window is there for its files, and goes with the last.
        // A turn later, as this can be in the middle of an animated change.
        if !isProject, openTabs.isEmpty {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.openTabs.isEmpty else { return }
                self.window?.performClose(nil)
            }
        }
    }

    /// Takes a tab off its pane. A pane left without tabs goes too, unless it's
    /// the only one.
    private func removeTab(_ url: URL, from pane: PaneLayout.PaneID) {
        paneTabs[pane]?.remove(url)
        if layout.isSplit, paneTabs[pane]?.isEmpty != false {
            closePane(pane)
        } else if pane == focusedPane {
            noteActiveTab()
        }
    }

    // MARK: Panes

    /// Whether there is room to divide the pane (the focused one, unless another
    /// is named) with every pane keeping its minimum size.
    func canSplit(_ pane: PaneLayout.PaneID? = nil, along axis: PaneLayout.Axis) -> Bool {
        var divided = layout
        guard divided.split(pane ?? focusedPane, along: axis) != nil else { return false }
        // Before the first layout pass there's no size to go by.
        guard editorAreaSize != .zero else { return true }
        let needed = divided.minimumSize(spacing: WorkspaceLayout.paneSpacing, minimum: WorkspaceLayout.paneMinimumSize)
        // The terminal gives up its height down to its own minimum.
        let terminal = isTerminalVisible ? WorkspaceLayout.terminalHeightRange.lowerBound + WorkspaceLayout.cardInset : 0
        return needed.width <= editorAreaSize.width && needed.height <= editorAreaSize.height - terminal
    }

    /// Split Right / Split Down: divides a pane (the focused one, unless another is
    /// named) and goes to the new one, which shows the same file: the pane's
    /// active tab, or the one named. A file that has a single view (an image, a
    /// PDF, a video) moves there instead when the pane has other tabs to keep, and
    /// otherwise stays, the new pane starting empty.
    func splitPane(_ axis: PaneLayout.Axis, from pane: PaneLayout.PaneID? = nil, showing url: URL? = nil) {
        let source = pane ?? focusedPane
        guard canSplit(source, along: axis) else {
            NSSound.beep()
            return
        }
        withAnimation(WorkspaceLayout.paneAnimation) {
            guard let new = layout.split(source, along: axis) else { return }
            var tabs = paneTabs
            var shown = PaneTabs()
            if let url = url ?? activeTab(in: source), tabs[source]?.contains(url) == true {
                tabs[source]?.keep(url)
                if buffers[url]?.allowsSeveralPanes == true {
                    shown.insert(url)
                } else if self.tabs(in: source).count > 1 {
                    tabs[source]?.remove(url)
                    shown.insert(url)
                    buffers[url]?.movePane(from: source, to: new)
                }
            }
            tabs[new] = shown
            paneTabs = tabs
            focusedPane = new
        }
        noteActiveTab()
        focusPaneContent()
    }

    /// ⌥-click in the tree, Open in New Pane: opens a file in a new pane to the right
    /// of the focused one, which keeps what it shows. Without room for another
    /// pane, or with nothing open to keep, the file opens in the focused pane.
    func openInNewPane(_ url: URL) {
        guard !tabs(in: focusedPane).isEmpty, canSplit(along: .horizontal) else {
            open(url)
            return
        }
        withAnimation(WorkspaceLayout.paneAnimation) {
            guard let new = layout.split(focusedPane, along: .horizontal) else { return }
            paneTabs[new] = PaneTabs()
            focusedPane = new
        }
        // A file that has a single view (an image, a PDF, a video) comes over from
        // the pane it's open in.
        if buffers[url]?.allowsSeveralPanes == false, let holder = panes(holding: url).first {
            moveTab(url, from: holder, toPane: focusedPane)
        } else {
            open(url)
        }
        focusPaneContent()
    }

    /// Close Pane: the pane goes (the focused one, unless another is named) and its
    /// tabs join the pane that takes its room, so no file is closed.
    func closePane(_ pane: PaneLayout.PaneID? = nil) {
        let closing = pane ?? focusedPane
        guard layout.isSplit, layout.contains(closing) else { return }
        let moved = paneTabs[closing] ?? PaneTabs()
        let wasFocused = closing == focusedPane
        withAnimation(WorkspaceLayout.paneAnimation) {
            guard let heir = layout.remove(closing) else { return }
            var tabs = paneTabs
            tabs[closing] = nil
            let kept = tabs[heir] ?? PaneTabs()
            // A file both panes had open keeps the one tab; the others bring their
            // editors along.
            for url in moved.tabs {
                if kept.contains(url) {
                    buffers[url]?.moveAuxiliaryPane(from: closing, to: heir)
                } else {
                    buffers[url]?.movePane(from: closing, to: heir)
                }
            }
            // What was being looked at stays in view.
            let active = wasFocused ? (moved.active ?? kept.active) : kept.active
            tabs[heir] = PaneTabs(tabs: kept.tabs + moved.tabs, active: active, passing: kept.passing)
            paneTabs = tabs
            if wasFocused { focusedPane = heir }
        }
        if tabDropPane == closing { tabDropPane = nil }
        if wasFocused {
            noteActiveTab()
            focusPaneContent()
        }
    }

    /// Close Other Panes: every pane but one goes (the focused one stays, unless
    /// another is named), and their tabs join it, so no file is closed. A file the
    /// pane has open already keeps the one tab.
    func closeOtherPanes(than pane: PaneLayout.PaneID? = nil) {
        let kept = pane ?? focusedPane
        guard layout.isSplit, layout.contains(kept) else { return }
        withAnimation(WorkspaceLayout.paneAnimation) {
            var tabs = paneTabs
            let own = tabs[kept] ?? PaneTabs()
            var joined = own.tabs
            for other in layout.panes where other != kept {
                for url in tabs[other]?.tabs ?? [] {
                    if joined.contains(url) {
                        buffers[url]?.moveAuxiliaryPane(from: other, to: kept)
                    } else {
                        // The first pane to bring a file brings its editor along.
                        buffers[url]?.movePane(from: other, to: kept)
                        joined.append(url)
                    }
                }
                tabs[other] = nil
                layout.remove(other)
            }
            // The pane goes on showing what it showed.
            tabs[kept] = PaneTabs(tabs: joined, active: own.active, passing: own.passing)
            paneTabs = tabs
            focusedPane = kept
        }
        tabDropPane = nil
        noteActiveTab()
        focusPaneContent()
    }

    /// Moves a tab from one pane to the end of another's bar (dragging it there)
    /// and shows it there. A pane left without tabs goes.
    func moveTab(_ url: URL, from source: PaneLayout.PaneID, toPane target: PaneLayout.PaneID) {
        guard source != target, layout.contains(target), paneTabs[source]?.contains(url) == true else { return }
        withAnimation(WorkspaceLayout.paneAnimation) {
            var tabs = paneTabs
            tabs[source]?.remove(url)
            if tabs[target]?.contains(url) == true {
                // The pane has the file open already, and goes on with its own editor.
                tabs[target]?.activate(url)
                buffers[url]?.moveAuxiliaryPane(from: source, to: target)
            } else {
                tabs[target, default: PaneTabs()].insert(url, at: .max)
                buffers[url]?.movePane(from: source, to: target)
            }
            paneTabs = tabs
            focusedPane = target
            if tabs[source]?.isEmpty != false { closePane(source) }
        }
        noteActiveTab()
        focusPaneContent()
    }

    /// Goes to a pane and gives what it shows the keyboard.
    func focusPane(_ pane: PaneLayout.PaneID) {
        guard layout.contains(pane) else { return }
        if pane != focusedPane {
            focusedPane = pane
            noteActiveTab()
        }
        focusPaneContent()
    }

    /// Focus Next Pane / Focus Previous Pane, in reading order and round again.
    func focusPane(offsetBy offset: Int) {
        guard let pane = layout.pane(from: focusedPane, offsetBy: offset), pane != focusedPane else { return }
        focusPane(pane)
    }

    /// A click landed in the pane: it's the focused one now. The click itself
    /// decides what gets the keyboard.
    func paneWasClicked(_ pane: PaneLayout.PaneID) {
        guard layout.contains(pane), pane != focusedPane else { return }
        focusedPane = pane
        noteActiveTab()
    }

    /// Dragging the divider between two panes.
    func setSplitFraction(_ fraction: Double, of split: PaneLayout.SplitID) {
        layout.setFraction(fraction, of: split)
    }

    /// Gives the keyboard to what the focused pane shows. A pane with nothing to
    /// type in takes it away from the others, so keys don't go on editing a pane
    /// that isn't the focused one.
    func focusPaneContent() {
        guard let window else { return }
        if let buffer = activeBuffer {
            if showsChanges(buffer, in: focusedPane), let changes = buffer.changesPreview {
                changes.focus()
                return
            }
            // Beside the preview, the keyboard is the text's.
            if viewMode(of: buffer, in: focusedPane) == .preview {
                if let preview = buffer.preview, preview.webView.window === window {
                    window.makeFirstResponder(preview.webView)
                    return
                }
            } else if let textView = buffer.editor(in: focusedPane)?.textView, textView.window === window {
                window.makeFirstResponder(textView)
                return
            }
            if case .pdf(let file) = buffer.content, !file.isLocked, file.view.window === window {
                window.makeFirstResponder(file.view)
                return
            }
        }
        // A view that isn't in the window yet takes the keyboard when it gets there.
        window.makeFirstResponder(nil)
    }

    // MARK: Preview and changes in a pane

    /// Whether a pane is the one that shows a file's preview or changes. A file
    /// has one view of each, so it's in the pane that asked for it, and any other
    /// pane with the file open shows its text.
    func hostsAuxiliaryView(of buffer: EditorBuffer, in pane: PaneLayout.PaneID) -> Bool {
        let holders = panes(holding: buffer.url)
        if let owner = buffer.auxiliaryPane, holders.contains(owner) { return owner == pane }
        return holders.first == pane
    }

    /// Whether a pane shows a file's text, its preview, or the two together.
    func viewMode(of buffer: EditorBuffer, in pane: PaneLayout.PaneID) -> EditorBuffer.ViewMode {
        hostsAuxiliaryView(of: buffer, in: pane) ? buffer.viewMode : .source
    }

    func showsPreview(_ buffer: EditorBuffer, in pane: PaneLayout.PaneID) -> Bool {
        viewMode(of: buffer, in: pane) != .source
    }

    func showsChanges(_ buffer: EditorBuffer, in pane: PaneLayout.PaneID) -> Bool {
        buffer.isShowingChanges && hostsAuxiliaryView(of: buffer, in: pane)
    }

    /// Switches a pane between a file's source, its preview and both. A preview
    /// that's showing in another pane comes over to this one.
    func setViewMode(_ mode: EditorBuffer.ViewMode, of buffer: EditorBuffer, in pane: PaneLayout.PaneID) {
        if buffer.previewFormat == .markdown {
            EditorSettings.shared.markdownViewMode = mode
        }
        switchView(of: buffer, to: mode, in: pane)
    }

    /// `setViewMode`, without taking it for the user's choice of view for other files.
    private func switchView(of buffer: EditorBuffer, to mode: EditorBuffer.ViewMode, in pane: PaneLayout.PaneID) {
        if mode != .source {
            let wasElsewhere = buffer.isShowingPreview && !hostsAuxiliaryView(of: buffer, in: pane)
            buffer.setAuxiliaryPane(pane)
            // This pane has been showing the text, which stays where it is.
            buffer.setViewMode(mode, keepingPlace: !wasElsewhere)
        } else if hostsAuxiliaryView(of: buffer, in: pane) {
            buffer.setViewMode(.source)
        }
    }

    /// Show Preview / Show Markdown, for the focused pane's tab.
    func togglePreview() {
        guard let buffer = activeBuffer, buffer.previewFormat != nil else { return }
        setViewMode(showsPreview(buffer, in: focusedPane) ? .source : .preview, of: buffer, in: focusedPane)
    }

    /// Editor and Preview Side by Side, for the focused pane's tab. Turned off, it
    /// leaves the text.
    func toggleSideBySidePreview() {
        guard let buffer = activeBuffer, buffer.previewFormat?.allowsSideBySide == true else { return }
        let isSideBySide = viewMode(of: buffer, in: focusedPane) == .sideBySide && !showsChanges(buffer, in: focusedPane)
        setViewMode(isSideBySide ? .source : .sideBySide, of: buffer, in: focusedPane)
    }

    /// Makes the focused pane show a file's text, if it's showing the file's
    /// preview or changes in its place: a line or a match is about to be gone to.
    func showText(of buffer: EditorBuffer) {
        guard hostsAuxiliaryView(of: buffer, in: focusedPane) else { return }
        buffer.hideChanges()
        if buffer.viewMode == .preview { buffer.setViewMode(.source, keepingPlace: false) }
    }

    // MARK: Wikilinks

    /// Follows a `[[wikilink]]` clicked in a file's preview. One that leads nowhere beeps.
    private func openWikiLink(_ link: WikiLink, from buffer: EditorBuffer) {
        wikiLinkTask?.cancel()
        guard !link.path.isEmpty else {
            goToHeading(of: link, in: buffer)
            return
        }
        let document = buffer.url
        let root = rootURL
        // Off the main actor, as it may have to look through the whole project.
        wikiLinkTask = Task { [weak self, weak buffer] in
            let target = await Task.detached(priority: .userInitiated) {
                link.file(from: document, in: root)
            }.value
            // Not if the preview has been left in the meantime.
            guard let self, let buffer, !Task.isCancelled,
                  let pane = layout.panes.first(where: { self.buffer(in: $0) === buffer && self.showsPreview(buffer, in: $0) })
            else { return }
            guard let target else {
                NSSound.beep()
                return
            }
            if target == buffer.url {
                goToHeading(of: link, in: buffer)
            } else {
                openLinkedFile(target, by: link, from: buffer, in: pane)
            }
        }
    }

    /// Scrolls a file's preview to the heading a link names, if it does name one.
    private func goToHeading(of link: WikiLink, in buffer: EditorBuffer) {
        guard let line = headingLine(of: link, in: buffer) else {
            if link.heading != nil { NSSound.beep() }
            return
        }
        buffer.preview?.scroll(toLine: line)
    }

    private func headingLine(of link: WikiLink, in buffer: EditorBuffer) -> Int? {
        guard let heading = link.heading, let text = buffer.textController?.textView.string else { return nil }
        return MarkdownHTMLRenderer.line(ofHeading: heading, in: text)
    }

    /// Opens the file a wikilink led to, in place of the tab the link is in or beside
    /// it, as chosen in Settings.
    private func openLinkedFile(_ target: URL, by link: WikiLink, from source: EditorBuffer, in pane: PaneLayout.PaneID) {
        let settings = EditorSettings.shared
        // As the link's own file is shown: the preview alone, or beside the text.
        let mode = settings.opensWikiLinksInEditor ? .source : viewMode(of: source, in: pane)
        // Gone to if it's there already, and both tabs stay.
        let isNewTab = paneTabs[pane]?.contains(target) != true
        activate(source.url, in: pane)
        open(target, preferSource: true)
        reveal(target)
        if let buffer = buffers[target], buffer.previewFormat == .markdown {
            showLinkedNote(buffer, as: mode, at: headingLine(of: link, in: buffer), in: focusedPane)
        }
        // Unsaved edits aren't asked about for following a link; their tab stays.
        guard !settings.opensWikiLinksInNewTab, isNewTab, activeTab(in: pane) == target,
              !source.needsSaving || panes(holding: source.url).count > 1 else { return }
        closeTab(source.url, in: pane)
    }

    private func showLinkedNote(
        _ buffer: EditorBuffer, as mode: EditorBuffer.ViewMode, at line: Int?, in pane: PaneLayout.PaneID
    ) {
        if hostsAuxiliaryView(of: buffer, in: pane) { buffer.hideChanges() }
        // A conflict is settled in the source, where the conflict bar is.
        guard mode != .source, !mayBeConflicted(buffer) else {
            if hostsAuxiliaryView(of: buffer, in: pane), buffer.isShowingPreview {
                buffer.setViewMode(.source, keepingPlace: line == nil)
            }
            if let line { buffer.textController?.goToLine(line) }
            return
        }
        // A preview starts where the editor is.
        let hadPreview = buffer.isShowingPreview
        if let line, !hadPreview { buffer.textController?.restorePosition(cursor: nil, topLine: line) }
        // One that's there already stays as it is, alone or beside the text.
        if !showsPreview(buffer, in: pane) { switchView(of: buffer, to: mode, in: pane) }
        if let line, hadPreview { buffer.preview?.scroll(toLine: line) }
    }

    // MARK: File operations

    enum TreeEdit: Equatable {
        case rename(URL)
        case create(in: URL, isDirectory: Bool)
    }

    /// Starts naming a new file or folder in the tree: inside the selected folder,
    /// next to the selected file, or at the top of the project.
    func beginNewItem(isDirectory: Bool, in folder: URL? = nil) {
        guard let rootURL, let root else { return }
        let target = folder ?? selection.map { $0.hasDirectoryPath ? $0 : $0.deletingLastPathComponent() } ?? rootURL
        let node = node(for: target) ?? root
        if !node.isExpanded { node.isExpanded = true }
        showExplorer()
        treeEdit = .create(in: node.url, isDirectory: isDirectory)
    }

    func beginRename(_ url: URL) {
        showExplorer()
        treeEdit = .rename(url)
    }

    func cancelTreeEdit() {
        treeEdit = nil
    }

    /// Creates the file or folder named in the tree. A name with slashes creates the
    /// folders in between, as in VS Code.
    func createItem(named rawName: String, in folder: URL, isDirectory: Bool) {
        treeEdit = nil
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let url = Self.normalized(folder.appending(path: name), isDirectory: isDirectory)
        guard !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            showAlert("“\(url.lastPathComponent)” already exists.", info: "Choose a different name.")
            return
        }
        do {
            let fileManager = FileManager.default
            if isDirectory {
                try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: url, options: .withoutOverwriting)
            }
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        refresh()
        reveal(url)
        // It's empty: there's nothing to preview, only text to type.
        if !isDirectory { open(url, preferSource: true) }
    }

    /// Renames in place; open tabs for the item (or anything inside a renamed folder)
    /// follow it, keeping their edits.
    func rename(_ url: URL, to rawName: String) {
        treeEdit = nil
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != url.lastPathComponent else { return }
        guard !name.contains("/"), !name.contains(":") else {
            showAlert("“\(name)” can’t be used as a name.", info: "Names can’t contain “/” or “:”.")
            return
        }
        let isDirectory = url.hasDirectoryPath
        let destination = Self.normalized(url.deletingLastPathComponent().appending(path: name), isDirectory: isDirectory)
        // A case-only change is the same file on a case-insensitive disk.
        let isCaseChange = name.lowercased() == url.lastPathComponent.lowercased()
        guard isCaseChange || !FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) else {
            showAlert("“\(name)” already exists.", info: "Choose a different name.")
            return
        }
        do {
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        retargetBuffers(from: url, to: destination)
        refresh()
        reveal(destination)
    }

    /// Copies the item next to itself as "name copy", like Finder.
    func duplicate(_ url: URL) {
        let isDirectory = url.hasDirectoryPath
        let folder = url.deletingLastPathComponent()
        let ext = isDirectory ? "" : url.pathExtension
        let base = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        var copy: URL
        var number = 1
        repeat {
            let suffix = number == 1 ? " copy" : " copy \(number)"
            let name = base + suffix + (ext.isEmpty ? "" : "." + ext)
            copy = Self.normalized(folder.appending(path: name), isDirectory: isDirectory)
            number += 1
        } while FileManager.default.fileExists(atPath: copy.path(percentEncoded: false))
        do {
            try FileManager.default.copyItem(at: url, to: copy)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        refresh()
        reveal(copy)
    }

    /// Moves the item to the Trash. Unedited tabs for it close; edited ones stay
    /// open, marked as deleted, so nothing typed is lost.
    func moveToTrash(_ url: URL) {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        for tab in openTabs where Self.url(tab, isInside: url) && buffers[tab]?.isDirty != true {
            closeTab(tab)
        }
        if let selection, Self.url(selection, isInside: url) { self.selection = nil }
        refresh()
    }

    /// Save As (⇧⌘S): writes the text to a new file, which takes the tab's place. The
    /// original file keeps what was last saved.
    func saveActiveAs() {
        guard let buffer = activeBuffer, buffer.textController != nil,
              let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let panel = savePanel(for: buffer)
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.save(buffer, as: url)
        }
    }

    /// Starts in the file's folder, or the project for an untitled file. Without a
    /// project, that's wherever the last one was saved.
    private func savePanel(for buffer: EditorBuffer) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.directoryURL = buffer.isUntitled ? rootURL : buffer.url.deletingLastPathComponent()
        panel.nameFieldStringValue = buffer.name
        panel.canCreateDirectories = true
        return panel
    }

    /// The second half of Save As, once a destination is chosen. Returns `true` if
    /// the file was written.
    @discardableResult
    func save(_ buffer: EditorBuffer, as url: URL) -> Bool {
        let destination = Self.normalized(url, isDirectory: false)
        let source = buffer.url
        guard destination != source else {
            return save(buffer)
        }
        do {
            try buffer.write(to: destination)
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
        // A tab already open on the destination now shows stale text; drop it.
        if buffers[destination] != nil {
            buffers[destination] = nil
            for pane in panes(holding: destination) { removeTab(destination, from: pane) }
        }
        buffers[source] = nil
        let saved = makeBuffer(for: destination)
        // Typing goes on where it was, as after any other save.
        if let controller = buffer.textController {
            saved.textController?.restorePosition(cursor: controller.cursorLocation, topLine: controller.savedTopLine)
        }
        buffers[destination] = saved
        let holders = panes(holding: source)
        if holders.isEmpty {
            paneTabs[focusedPane, default: PaneTabs()].insert(destination)
        } else {
            var tabs = paneTabs
            for pane in holders { tabs[pane]?.retarget { $0 == source ? destination : nil } }
            paneTabs = tabs
        }
        savedAsURL = destination
        activate(destination)
        refresh()
        reveal(destination)
        return true
    }

    /// Points tabs at their new location after a rename.
    private func retargetBuffers(from old: URL, to new: URL) {
        let oldPath = old.path(percentEncoded: false).trimmingTrailingSlash
        let newPath = new.path(percentEncoded: false).trimmingTrailingSlash
        func moved(_ url: URL) -> URL? {
            let path = url.path(percentEncoded: false)
            guard path == oldPath || path.hasPrefix(oldPath + "/") else { return nil }
            return Self.normalized(URL(filePath: newPath + path.dropFirst(oldPath.count)), isDirectory: url.hasDirectoryPath)
        }
        for (url, buffer) in buffers {
            guard let target = moved(url) else { continue }
            buffers[url] = nil
            buffers[target] = buffer
            buffer.move(to: target)
        }
        // In one go: a pane whose tabs still had the old name would lose its editors.
        var tabs = paneTabs
        for pane in layout.panes { tabs[pane]?.retarget(moved) }
        paneTabs = tabs
        if let selection, let target = moved(selection) { self.selection = target }
        quickOpen.noteMoved { moved($0) }
    }

    /// The tree's form of a URL: a plain file path, with a trailing slash for folders.
    private static func normalized(_ url: URL, isDirectory: Bool) -> URL {
        // Not `standardizedFileURL`: it turns /private/tmp into /tmp, and the tree keeps
        // paths as listed.
        URL(filePath: url.path(percentEncoded: false).trimmingTrailingSlash,
            directoryHint: isDirectory ? .isDirectory : .notDirectory)
    }

    private static func url(_ url: URL, isInside container: URL) -> Bool {
        let path = url.path(percentEncoded: false).trimmingTrailingSlash
        let containerPath = container.path(percentEncoded: false).trimmingTrailingSlash
        return path == containerPath || path.hasPrefix(containerPath + "/")
    }

    private func showAlert(_ message: String, info: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        alert.runModal()
    }

    // MARK: Session

    /// Reopens the tabs the project had last time, with their cursor and scroll
    /// positions (unless turned off in Settings).
    private func restoreSession() {
        guard EditorSettings.shared.restoresTabs, let rootURL,
              let session = ProjectSessionStore.session(for: rootURL) else { return }
        isRestoringSession = true
        defer { isRestoringSession = false }

        isSidebarVisible = session.isSidebarVisible
        isRightSidebarVisible = session.isRightSidebarVisible ?? false
        rightSidebarMode = session.rightSidebarMode.flatMap(RightSidebarMode.init(rawValue:)) ?? .info
        // The files that are still there, by the path they were saved under.
        var reopened: [String: URL] = [:]
        var order: [URL] = []
        for tab in session.tabs {
            let url = sessionURL(for: tab.path)
            var isDirectory: ObjCBool = false
            guard buffers[url] == nil,
                  FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory),
                  !isDirectory.boolValue else { continue }
            let buffer = makeBuffer(for: url)
            buffer.awaitsPreferredView = true
            buffers[url] = buffer
            reopened[tab.path] = url
            order.append(url)
            buffer.textController?.restorePosition(cursor: tab.cursor, topLine: tab.topLine)
        }

        var layout = PaneLayout()
        var tabs: [PaneLayout.PaneID: PaneTabs] = [:]
        var focused = layout.panes[0]
        if let split = session.split, split.layout.isSplit, split.layout.isConsistent {
            layout = split.layout
            var placed = Set<URL>()
            for pane in split.panes where layout.contains(pane.id) && tabs[pane.id] == nil {
                // Text can be open in several panes; an image, a PDF or a video in one.
                let urls = pane.tabs.compactMap { reopened[$0] }.filter {
                    placed.insert($0).inserted || buffers[$0]?.allowsSeveralPanes == true
                }
                tabs[pane.id] = PaneTabs(
                    tabs: urls, active: pane.activeTab.flatMap { reopened[$0] },
                    passing: pane.passingTab.flatMap { reopened[$0] }
                )
            }
            // A pane none of whose files are left has nothing to come back with.
            for pane in layout.panes where tabs[pane]?.isEmpty != false {
                if layout.remove(pane) != nil { tabs[pane] = nil }
            }
            if layout.contains(split.focused) { focused = split.focused } else { focused = layout.panes[0] }
            // A tab no pane was saved with goes in the focused one.
            let rest = order.filter { !placed.contains($0) }
            if !rest.isEmpty {
                let kept = tabs[focused] ?? PaneTabs()
                tabs[focused] = PaneTabs(tabs: kept.tabs + rest, active: kept.active, passing: kept.passing)
            }
        } else {
            tabs[focused] = PaneTabs(
                tabs: order, active: session.activeTab.map(sessionURL(for:)),
                passing: session.passingTab.map(sessionURL(for:))
            )
        }
        self.layout = layout
        paneTabs = tabs
        focusedPane = focused
        if let active = activeTab {
            activate(active, keepsTab: false)
            reveal(active)
        }
    }

    /// Remembers the open tabs; called on changes (batched), on close and on quit.
    func saveSession() {
        sessionSaveTask?.cancel()
        sessionSaveTask = nil
        guard let rootURL else { return }
        // Untitled tabs have nothing on disk to reopen.
        let tabs = openTabs.filter { !$0.isUntitled }.map { url in
            let controller = buffers[url]?.textController
            return ProjectSession.Tab(
                path: relativePath(of: url),
                cursor: controller?.cursorLocation,
                topLine: controller?.savedTopLine
            )
        }
        func path(_ url: URL?) -> String? {
            url.flatMap { $0.isUntitled ? nil : relativePath(of: $0) }
        }
        // A single pane is saved as the tabs alone, as it was before there were panes.
        let split = layout.isSplit ? ProjectSession.Split(
            layout: layout,
            panes: layout.panes.map { pane in
                .init(
                    id: pane, tabs: self.tabs(in: pane).compactMap { path($0) },
                    activeTab: path(activeTab(in: pane)), passingTab: path(passingTab(in: pane))
                )
            },
            focused: focusedPane
        ) : nil
        let session = ProjectSession(
            tabs: tabs,
            activeTab: path(activeTab),
            passingTab: layout.isSplit ? nil : path(passingTab(in: focusedPane)),
            isSidebarVisible: isSidebarVisible,
            isRightSidebarVisible: isRightSidebarVisible,
            rightSidebarMode: rightSidebarMode.rawValue,
            split: split,
            savedAt: .now
        )
        ProjectSessionStore.save(session, for: rootURL)
    }

    private func scheduleSessionSave() {
        guard isProject, !isRestoringSession else { return }
        sessionSaveTask?.cancel()
        sessionSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveSession()
        }
    }

    /// A saved path: relative to the project, or absolute.
    private func sessionURL(for path: String) -> URL {
        path.hasPrefix("/") ? URL(filePath: path, directoryHint: .notDirectory) : url(forRelativePath: path)
    }

    // MARK: Saving

    func saveActive() {
        guard let buffer = activeBuffer else { return }
        if buffer.isUntitled {
            saveActiveAs()
        } else {
            save(buffer)
        }
    }

    /// Saves every edited file. Untitled ones are left for their own Save, since each
    /// needs a name.
    func saveAll() {
        for buffer in buffers.values where buffer.isDirty && !buffer.isUntitled {
            save(buffer)
        }
    }

    @discardableResult
    private func save(_ buffer: EditorBuffer) -> Bool {
        // Untitled: ask where, in a panel of its own (this runs inside other prompts).
        if buffer.isUntitled {
            let panel = savePanel(for: buffer)
            guard panel.runModal() == .OK, let url = panel.url else { return false }
            return save(buffer, as: url)
        }
        if case .modified = buffer.diskChange(), !confirmOverwrite(buffer) {
            return false
        }
        do {
            try buffer.save()
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    /// The file changed on disk while it had unsaved edits here. Returns `true` to
    /// write Silica's version over it.
    private func confirmOverwrite(_ buffer: EditorBuffer) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(buffer.name)” was changed by another app."
        alert.informativeText = "Saving replaces those changes with yours. Revert discards your unsaved edits and shows the file as it is on disk (you can undo it)."
        alert.addButton(withTitle: "Save Anyway")
        alert.addButton(withTitle: "Revert")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return true
        case .alertSecondButtonReturn:
            buffer.revertToDisk()
            return false
        default:
            return false
        }
    }

    /// Returns `true` if the tab may be closed.
    private func confirmDiscardOrSave(_ buffer: EditorBuffer) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes you made to “\(buffer.name)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        addDontSaveButton(to: alert)
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save(buffer)
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    // MARK: Closing the window

    /// Edited files, in tab order.
    var unsavedBuffers: [EditorBuffer] {
        openTabs.compactMap { buffers[$0] }.filter(\.needsSaving)
    }

    /// Asks, in a sheet on `window`, whether to save edited files before the window
    /// closes or the app quits. `completion(true)` means go ahead: everything was
    /// saved, or the user chose not to save.
    func confirmClosing(in window: NSWindow, completion: @escaping (Bool) -> Void) {
        let unsaved = unsavedBuffers
        guard !unsaved.isEmpty else {
            completion(true)
            return
        }
        hideQuickOpen()

        let alert = NSAlert()
        if unsaved.count == 1 {
            alert.messageText = "Do you want to save the changes you made to “\(unsaved[0].name)”?"
            alert.informativeText = "Your changes will be lost if you don’t save them."
            alert.addButton(withTitle: "Save")
        } else {
            alert.messageText = "Do you want to save the changes you made to \(unsaved.count) files\(isProject ? " in “\(name)”" : "")?"
            let names = unsaved.prefix(5).map(\.name).formatted(.list(type: .and))
            let more = unsaved.count > 5 ? " and \(unsaved.count - 5) more" : ""
            alert.informativeText = "\(names)\(more)\n\nYour changes will be lost if you don’t save them."
            alert.addButton(withTitle: "Save All")
        }
        addDontSaveButton(to: alert)
        alert.addButton(withTitle: "Cancel")

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return completion(true) }
            switch response {
            case .alertFirstButtonReturn:
                // Stop at the first file that fails to save (or whose save is cancelled).
                let saved = unsaved.allSatisfy { !$0.needsSaving || self.save($0) }
                completion(saved)
            case .alertSecondButtonReturn:
                completion(true)
            default:
                completion(false)
            }
        }
    }

    private func addDontSaveButton(to alert: NSAlert) {
        let button = alert.addButton(withTitle: "Don’t Save")
        button.keyEquivalent = "d"
        button.keyEquivalentModifierMask = .command
    }
}
