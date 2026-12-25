import SwiftUI

/// The right sidebar: a header on the title bar row, then the outline of the file in
/// the focused pane, or what there is to know about the file.
struct RightSidebar: View {
    let workspace: WorkspaceModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .frame(height: WorkspaceLayout.titleBarHeight)
                .padding(.leading, 12)
                // Leaves the last button where it is over the editor while the
                // sidebar is hidden, so that the same place shows and hides it.
                .padding(.trailing, WorkspaceLayout.cardInset + 4)
                .zIndex(1)

            Group {
                switch workspace.rightSidebarMode {
                case .outline:
                    if let buffer = workspace.activeBuffer, buffer.textController != nil {
                        OutlineView(buffer: buffer, workspace: workspace)
                            // Each file starts from its own items, not the last file's.
                            .id(ObjectIdentifier(buffer))
                    } else {
                        SidebarMessage(workspace.activeBuffer == nil ? "No File Open" : "No Outline")
                    }
                case .info:
                    if let buffer = workspace.activeBuffer {
                        FileInfoView(buffer: buffer, workspace: workspace)
                            .id(ObjectIdentifier(buffer))
                    } else {
                        SidebarMessage("No File Open")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text(workspace.rightSidebarMode == .outline ? "Outline" : "File Info")
                .font(.headline)
                .lineLimit(1)
            Spacer(minLength: 8)
            modeButton(.outline, "list.bullet.indent", "Outline")
            modeButton(.info, "info.circle", "File Info")
            RightSidebarToggleButton(workspace: workspace)
        }
        .buttonStyle(.titleBarIcon)
        .foregroundStyle(.secondary)
    }

    private func modeButton(_ mode: WorkspaceModel.RightSidebarMode, _ symbol: String, _ title: String) -> some View {
        let isOn = workspace.rightSidebarMode == mode
        return Button {
            workspace.showRightSidebar(mode)
        } label: {
            Image(systemName: symbol)
                .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Said in the middle of the sidebar when there's nothing to list.
private struct SidebarMessage: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: EditorSettings.shared.sidebarFontSize))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Outline

/// The headings, types and functions of a file, inside one another. A click goes to
/// one; the one the cursor is in is highlighted.
private struct OutlineView: View {
    let buffer: EditorBuffer
    let workspace: WorkspaceModel

    /// `nil` until the text has been read once.
    @State private var items: [OutlineItem]?

    /// What the outline depends on.
    private struct Source: Equatable {
        var revision: Int
        var language: SyntaxLanguage?
    }

    var body: some View {
        Group {
            if let items, !items.isEmpty {
                list(items)
            } else if items != nil {
                SidebarMessage(buffer.language?.hasOutline == true ? "Nothing to Outline" : "No Outline for This Kind of File")
            } else {
                Color.clear
            }
        }
        .task(id: Source(revision: buffer.textRevision, language: buffer.language)) { await read() }
    }

    private func read() async {
        guard let language = buffer.language, language.hasOutline else {
            items = []
            return
        }
        // Once typing pauses, but right away for a file that was just opened.
        if items != nil { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled, let storage = buffer.textController?.textView.textStorage else { return }
        // A copy: the storage's own string changes with the text.
        let text = (storage.string as NSString).copy() as! NSString
        let found = await Task.detached(priority: .userInitiated) {
            Outline.items(from: language == .markdown
                ? MarkdownOutline.entries(in: text as String)
                : OutlineScanner.entries(in: text, language: language))
        }.value
        guard !Task.isCancelled, items != found else { return }
        items = found
    }

    private func list(_ items: [OutlineItem]) -> some View {
        let visible = Outline.visible(items, collapsed: buffer.collapsedOutlineItems)
        let current = Outline.item(atLine: buffer.cursor.line, in: visible)?.id
        // Without anything to open, the titles don't need room for a chevron.
        let hasChevrons = items.contains { $0.hasChildren }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(visible) { item in
                        OutlineRow(
                            item: item, isCurrent: item.id == current, hasChevrons: hasChevrons,
                            isCollapsed: buffer.collapsedOutlineItems.contains(item.id)
                        ) {
                            workspace.goToOutlineItem(item, in: buffer)
                        } toggle: {
                            withAnimation(.snappy(duration: 0.2)) { toggle(item) }
                        }
                        .contextMenu {
                            Button("Expand All") { buffer.collapsedOutlineItems = [] }
                                .disabled(buffer.collapsedOutlineItems.isEmpty)
                            Button("Collapse All") {
                                buffer.collapsedOutlineItems = Set(items.lazy.filter(\.hasChildren).map(\.id))
                            }
                            .disabled(!hasChevrons)
                        }
                    }
                }
                .padding(.horizontal, WorkspaceLayout.cardInset)
                .padding(.bottom, WorkspaceLayout.cardInset)
            }
            .scrollIndicators(.never)
            // Follows the cursor, moving only when its row is out of view.
            .onChange(of: current, initial: true) { _, current in
                if let current { proxy.scrollTo(current) }
            }
        }
    }

    private func toggle(_ item: OutlineItem) {
        if buffer.collapsedOutlineItems.remove(item.id) == nil {
            buffer.collapsedOutlineItems.insert(item.id)
        }
    }
}

private struct OutlineRow: View {
    let item: OutlineItem
    let isCurrent: Bool
    let hasChevrons: Bool
    let isCollapsed: Bool
    let open: () -> Void
    let toggle: () -> Void

    @State private var isHovering = false

    private var fontSize: CGFloat { EditorSettings.shared.sidebarFontSize }

    var body: some View {
        HStack(spacing: 4) {
            if hasChevrons { chevron }
            Button(action: open) {
                HStack(spacing: 5) {
                    if let symbol = item.kind.symbol {
                        Image(systemName: symbol)
                            .foregroundStyle(item.kind.color)
                            .frame(width: EditorSettings.shared.sidebarIconWidth)
                            .accessibilityHidden(true)
                    }
                    Text(item.title)
                        .fontWeight(item.kind == .mark ? .semibold : .regular)
                        .foregroundStyle(item.kind == .mark ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(item.title)
        }
        .font(.system(size: fontSize))
        .padding(.leading, 4 + CGFloat(item.depth) * 12)
        .padding(.trailing, 6)
        // As high as the rows of the file tree.
        .frame(height: fontSize + 11)
        .background(
            Color.primary.opacity(isCurrent ? 0.1 : isHovering ? 0.05 : 0),
            in: .rect(cornerRadius: 6, style: .continuous)
        )
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    @ViewBuilder
    private var chevron: some View {
        if item.hasChildren {
            Button(action: toggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .frame(width: 12, height: 16)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isCollapsed ? "Expand \(item.title)" : "Collapse \(item.title)")
        } else {
            Color.clear.frame(width: 12, height: 16)
        }
    }
}

private extension OutlineItem.Kind {
    /// `nil` for a heading, whose place in the list says enough.
    var symbol: String? {
        switch self {
        case .heading: nil
        case .mark: "bookmark"
        case .namespace: "n.square"
        case .class: "c.square"
        case .struct: "s.square"
        case .enum: "e.square"
        case .interface: "i.square"
        case .extension: "x.square"
        case .function: "f.square"
        case .property: "p.square"
        case .key: "curlybraces"
        case .rule: "number"
        case .target: "target"
        case .table: "tablecells"
        case .file: "doc"
        }
    }

    var color: Color {
        switch self {
        case .class, .struct, .enum, .interface, .extension, .namespace: .purple
        case .function: .blue
        case .property: .teal
        case .heading, .mark, .key, .rule, .target, .table, .file: .secondary
        }
    }
}

// MARK: - File Info

/// What the file system knows about a file, and how much there is in it.
private struct FileInfoView: View {
    let buffer: EditorBuffer
    let workspace: WorkspaceModel

    @State private var info: FileInfo?
    @State private var counts: TextCounts?
    @State private var selectionCounts: TextCounts?

    private struct FileKey: Equatable {
        var url: URL
        var diskRevision: Int
        var refreshCount: Int
    }

    /// The selection is known by where its cursor is and how long it is.
    private struct SelectionKey: Equatable {
        var revision: Int
        var cursor: EditorBuffer.CursorStatus
    }

    var body: some View {
        ScrollView {
            // One grid, so that the values of all the sections line up.
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                fileSection
                if buffer.textController != nil {
                    textSection
                } else {
                    mediaSection
                }
            }
            .font(.system(size: EditorSettings.shared.sidebarFontSize))
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .task(id: FileKey(url: buffer.url, diskRevision: buffer.diskRevision, refreshCount: workspace.refreshCount)) {
            guard !buffer.isUntitled else { return }
            let url = buffer.url
            // Off the main actor: the file may be on a slow disk or a server.
            let read = await Task.detached(priority: .userInitiated) { FileInfo(url: url) }.value
            if !Task.isCancelled { info = read }
        }
        .task(id: buffer.textRevision) {
            if counts != nil { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled, let text = buffer.textController?.textView.string else { return }
            if let counted = await Self.count((text as NSString).copy() as! NSString) { counts = counted }
        }
        .task(id: SelectionKey(revision: buffer.textRevision, cursor: buffer.cursor)) {
            guard buffer.cursor.selectedLength > 0 else {
                selectionCounts = nil
                return
            }
            // Not for every step of a selection being dragged out.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let textView = buffer.textController?.textView else { return }
            let text = textView.string as NSString
            let range = NSIntersectionRange(textView.selectedRange(), NSRange(location: 0, length: text.length))
            if let counted = await Self.count(text.substring(with: range) as NSString) { selectionCounts = counted }
        }
    }

    /// `nil` if the task asking is cancelled before it's done.
    private static func count(_ text: NSString) async -> TextCounts? {
        let count = Task.detached(priority: .userInitiated) { TextCounts(text) }
        let result = await withTaskCancellationHandler { await count.value } onCancel: { count.cancel() }
        return Task.isCancelled ? nil : result
    }

    // MARK: File

    private var fileSection: some View {
        InfoSection("File", isFirst: true) {
            InfoRow("Name", buffer.name)
            if buffer.isUntitled {
                InfoRow("Where", "Not saved yet")
            } else if let info {
                InfoRow("Kind", info.kind)
                InfoRow("Size", info.size.map { size in
                    size < 1000 ? "\(size) bytes" : "\(size.formatted(.byteCount(style: .file))) (\(size.formatted()) bytes)"
                })
                InfoRow("Created", info.created?.formatted(date: .abbreviated, time: .shortened))
                InfoRow("Modified", info.modified?.formatted(date: .abbreviated, time: .shortened))
                if !info.tags.isEmpty {
                    GridRow(alignment: .firstTextBaseline) {
                        InfoLabel("Tags")
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(info.tags, id: \.self) { FinderTag(name: $0) }
                        }
                    }
                }
                InfoRow("Permissions", info.permissions.map { "\(FileInfo.symbolic($0)) (\(String($0, radix: 8)))" })
                InfoRow("Owner", info.owner.map { owner in info.group.map { "\(owner) (\($0))" } ?? owner })
                InfoRow("Path", buffer.url.path(percentEncoded: false))
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    HStack(spacing: 0) {
                        Button { Finder.copyPath(buffer.url) } label: { Image(systemName: "doc.on.doc") }
                            .help("Copy Path")
                            .accessibilityLabel("Copy Path")
                        Button { Finder.reveal(buffer.url) } label: { Image(systemName: "folder") }
                            .help("Show in Finder")
                            .accessibilityLabel("Show in Finder")
                    }
                    .buttonStyle(.statusBarIcon)
                    .foregroundStyle(.secondary)
                    // The icons line up with the text, not the fill around them.
                    .padding(.leading, -5)
                }
            } else if buffer.isMissingOnDisk {
                InfoRow("Where", "Deleted from disk")
            }
        }
    }

    // MARK: Contents

    private var textSection: some View {
        InfoSection("Text") {
            InfoRow("Language", buffer.language?.displayName ?? "Plain Text")
            InfoRow("Encoding", buffer.encodingName)
            InfoRow("Line Endings", buffer.lineEndingName)
            InfoRow("Indentation", buffer.indentation.usesTabs ? "Tabs" : "\(buffer.indentation.width) spaces")
            InfoRow("Lines", counted(\.lines))
            InfoRow("Words", counted(\.words))
            InfoRow("Characters", counted(\.characters))
            InfoRow("Cursor", "Line \(buffer.cursor.line.formatted()), Column \(buffer.cursor.column.formatted())")
        }
    }

    /// The count, with the selection's before it when there is one.
    private func counted(_ count: KeyPath<TextCounts, Int>) -> String? {
        guard let counts else { return nil }
        let all = counts[keyPath: count].formatted()
        guard buffer.cursor.selectedLength > 0, let selectionCounts else { return all }
        return "\(selectionCounts[keyPath: count].formatted()) of \(all) selected"
    }

    @ViewBuilder
    private var mediaSection: some View {
        switch buffer.content {
        case .image(let file):
            InfoSection("Image") {
                InfoRow("Dimensions", dimensions(file.pixelSize))
                InfoRow("Format", file.format)
                InfoRow("Frames", file.animation?.frameCount.formatted())
            }
        case .pdf(let file):
            if !file.isLocked {
                InfoSection("PDF") { InfoRow("Pages", file.pageCount.formatted()) }
            }
        case .video(let file):
            if case .ready = file.state {
                InfoSection("Video") {
                    InfoRow("Dimensions", file.pixelSize.map(dimensions))
                    InfoRow("Duration", file.duration.map {
                        Duration.seconds($0.rounded()).formatted(.time(pattern: $0 >= 3600 ? .hourMinuteSecond : .minuteSecond))
                    })
                }
            }
        case .text, .binary, .tooLarge, .unreadable:
            EmptyView()
        }
    }

    private func dimensions(_ size: CGSize) -> String {
        "\(Int(size.width)) × \(Int(size.height)) px"
    }
}

/// A title and the rows under it, in the grid of `FileInfoView`.
private struct InfoSection<Rows: View>: View {
    let title: String
    let isFirst: Bool
    let rows: Rows

    init(_ title: String, isFirst: Bool = false, @ViewBuilder rows: () -> Rows) {
        self.title = title
        self.isFirst = isFirst
        self.rows = rows()
    }

    var body: some View {
        // Outside a row, so it takes the whole width of the grid.
        Text(title)
            .fontWeight(.semibold)
            .foregroundStyle(.secondary)
            .padding(.top, isFirst ? 0 : 12)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
        rows
    }
}

/// A label and its value; no row at all without a value.
private struct InfoRow: View {
    let label: String
    let value: String?

    init(_ label: String, _ value: String?) {
        self.label = label
        self.value = value
    }

    var body: some View {
        if let value {
            GridRow {
                InfoLabel(label)
                Text(value)
                    .monospacedDigit()
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct InfoLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .gridColumnAlignment(.trailing)
    }
}

/// A tag as Finder shows it: with its color, if it's one of those named after theirs.
private struct FinderTag: View {
    let name: String

    var body: some View {
        HStack(spacing: 5) {
            if let color {
                Circle().fill(color).frame(width: 8, height: 8)
            } else {
                Circle().strokeBorder(.secondary, lineWidth: 1).frame(width: 8, height: 8)
            }
            Text(name).lineLimit(1)
        }
    }

    private var color: Color? {
        let workspace = NSWorkspace.shared
        guard let index = workspace.fileLabels.firstIndex(of: name), index > 0,
              workspace.fileLabelColors.indices.contains(index) else { return nil }
        return Color(nsColor: workspace.fileLabelColors[index])
    }
}
