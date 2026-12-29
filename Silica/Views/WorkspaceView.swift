import AppKit
import SwiftUI

/// Window root for a workspace: resolves the project bookmark, or takes the files a
/// window without a project is for, then shows the editor.
struct WorkspaceWindow: View {
    enum Content {
        case project(RecentItem.ID?)
        case files(UUID?)
    }

    let content: Content

    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.dismiss) private var dismiss
    @State private var workspace: WorkspaceModel?
    @State private var errorMessage: String?

    @MainActor private static var openCount = 0

    var body: some View {
        Group {
            if let workspace {
                WorkspaceView(workspace: workspace)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Can’t Open Project", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Open Project…") { ProjectOpener(openWindow: openWindow).chooseAndOpen() }
                        .glassButtonStyle(prominent: true)
                }
                .frame(minWidth: 500, minHeight: 360)
            } else {
                // Must be a real view: onAppear doesn't fire on an empty Group.
                ProgressView()
                    .frame(minWidth: 500, minHeight: 360)
            }
        }
        .onAppear {
            ExternalOpener.shared.openWindow = openWindow
            Self.openCount += 1
            dismissWindow(id: WindowID.welcome)
            load()
        }
        .onDisappear {
            if let workspace, KeyWorkspace.shared.current === workspace {
                KeyWorkspace.shared.current = nil
            }
            if let workspace { ExternalOpener.shared.workspaceDidClose(workspace) }
            workspace?.close()
            Self.openCount -= 1
            if Self.openCount == 0 {
                openWindow(id: WindowID.welcome)
            }
        }
    }

    private func load() {
        guard workspace == nil else { return }
        let projectID: RecentItem.ID
        switch content {
        case .project(let id?):
            projectID = id
        case .files(let id?):
            workspace = ExternalOpener.shared.makeFileWorkspace(windowID: id)
            if workspace == nil { closeUnused() }
            return
        case .project(nil), .files(nil):
            closeUnused()
            return
        }
        do {
            let url = try RecentsStore.shared.resolveURL(for: projectID)
            let workspace = WorkspaceModel(rootURL: url)
            self.workspace = workspace
            ExternalOpener.shared.workspaceDidOpen(workspace, projectID: projectID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// For e.g. a restored window that never had a project: just closes it, once AppKit
    /// is done showing it. Closing a window while it's still being ordered in can throw
    /// inside AppKit (issue #39, a new window tab).
    private func closeUnused() {
        DispatchQueue.main.async { dismiss() }
    }
}

enum WorkspaceLayout {
    /// Height of the title bar row that holds the traffic lights and the tabs.
    static let titleBarHeight: CGFloat = 36
    /// Room for the traffic lights when the sidebar is hidden.
    static let trafficLightsWidth: CGFloat = 78
    /// The terminal's and the right sidebar's buttons, in the window's other top corner.
    static let trailingButtonsWidth: CGFloat = 52
    /// Smallest corner radius of the editor card; corners near the window's are concentric with it.
    static let cardCornerRadius: CGFloat = 10
    static let cardInset: CGFloat = 6
    /// How much of the sidebar list's built-in top inset to hide.
    static let sidebarListTopTrim: CGFloat = 8
    static let sidebarWidthRange: ClosedRange<Double> = 220...480
    static let rightSidebarWidthRange: ClosedRange<Double> = 220...480
    static let editorMinWidth: CGFloat = 420
    /// Fits the narrowest sidebar beside the narrowest editor, and the right sidebar
    /// too while it's shown. A window without a project has only the latter.
    static func windowMinWidth(isProject: Bool, withRightSidebar: Bool) -> CGFloat {
        (isProject ? sidebarWidthRange.lowerBound : 0) + editorMinWidth + (withRightSidebar ? rightSidebarWidthRange.lowerBound : 0)
    }
    static let terminalHeightRange: ClosedRange<Double> = 100...1200
    /// What the terminal card leaves of the editor card at the least.
    static let minimumEditorHeight: CGFloat = 120
    /// The least a pane of a split editor keeps: its tab row and a few lines under it.
    static let paneMinimumSize = CGSize(width: 220, height: titleBarHeight + minimumEditorHeight)
    /// Between two panes: the card inset side by side, as between the editor and the
    /// terminal. One above another has the lower one's tab row between the cards.
    static let paneSpacing = PaneLayout.Spacing(horizontal: cardInset, vertical: 0)
    /// How panes come, go and change size when one is opened, closed or evened out:
    /// a spring without bounce, so the cards glide to their places.
    static let paneAnimation = Animation.smooth(duration: 0.3)
}

struct WorkspaceView: View {
    @Bindable var workspace: WorkspaceModel
    @AppStorage("sidebarWidth") private var sidebarWidth: Double = 260
    @AppStorage("rightSidebarWidth") private var rightSidebarWidth: Double = 260
    @State private var dragStartWidth: Double?
    @State private var dragStartRightWidth: Double?
    @State private var windowWidth: CGFloat = 0

    var body: some View {
        HStack(spacing: 0) {
            if workspace.isSidebarVisible {
                FileTreeView(workspace: workspace)
                    .frame(width: shownSidebarWidth)
                    .overlay(alignment: .trailing) { resizeHandle }
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            EditorArea(workspace: workspace)
            if workspace.isRightSidebarVisible {
                RightSidebar(workspace: workspace)
                    .frame(width: shownRightSidebarWidth)
                    .overlay(alignment: .leading) { rightResizeHandle }
                    // The outline is read while the sidebar slides in: its rows join in
                    // where the sidebar is by then, not where it's going.
                    .geometryGroup()
                    // Below the title bar row, where the window's buttons are.
                    .padding(.top, WorkspaceLayout.titleBarHeight)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(alignment: .top) {
            TitleBarDoubleClick(workspace: workspace)
                .frame(height: WorkspaceLayout.titleBarHeight)
        }
        // Over the editor's tab row or the right sidebar, whichever is in the corner, so
        // that they stay in place when the sidebar comes and goes.
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 0) {
                TerminalToggleButton(workspace: workspace)
                RightSidebarToggleButton(workspace: workspace)
            }
            .frame(width: WorkspaceLayout.trailingButtonsWidth, height: WorkspaceLayout.titleBarHeight)
            .padding(.trailing, WorkspaceLayout.cardInset + 4)
        }
        .ignoresSafeArea(.container, edges: .top)
        .overlay {
            if workspace.isQuickOpenVisible {
                QuickOpenOverlay(workspace: workspace)
            }
        }
        .frame(
            minWidth: WorkspaceLayout.windowMinWidth(
                isProject: workspace.isProject, withRightSidebar: workspace.isRightSidebarVisible
            ),
            minHeight: 400
        )
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .containerBackground(for: .window) {
            WindowBackgroundView()
        }
        .navigationTitle(workspace.name)
        .background(KeyWindowTracker(workspace: workspace))
        .background(UnsavedChangesGuard(workspace: workspace, hasUnsavedChanges: workspace.hasUnsavedChanges))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            workspace.refresh()
        }
    }

    /// The widest the sidebar can be while the editor keeps its minimum width, and the
    /// right sidebar its own.
    private var widestSidebar: Double {
        widest(
            WorkspaceLayout.sidebarWidthRange,
            beside: workspace.isRightSidebarVisible ? WorkspaceLayout.rightSidebarWidthRange.lowerBound : 0
        )
    }

    private var widestRightSidebar: Double {
        widest(WorkspaceLayout.rightSidebarWidthRange, beside: workspace.isSidebarVisible ? shownSidebarWidth : 0)
    }

    private func widest(_ range: ClosedRange<Double>, beside other: Double) -> Double {
        // Before the first layout pass there's no width to go by.
        guard windowWidth > 0 else { return range.upperBound }
        return min(max(windowWidth - WorkspaceLayout.editorMinWidth - other, range.lowerBound), range.upperBound)
    }

    /// The stored width, narrowed while the window is too small for it. The stored
    /// width is kept, so the sidebar grows back when the window does.
    private var shownSidebarWidth: Double {
        min(max(sidebarWidth, WorkspaceLayout.sidebarWidthRange.lowerBound), widestSidebar)
    }

    private var shownRightSidebarWidth: Double {
        min(max(rightSidebarWidth, WorkspaceLayout.rightSidebarWidthRange.lowerBound), widestRightSidebar)
    }

    /// The same strip on the right sidebar's leading edge.
    private var rightResizeHandle: some View {
        Color.clear
            .frame(width: 8)
            .contentShape(.rect)
            .titleBarControl()
            .offset(x: -4)
            .pointerStyle(.frameResize(position: .leading))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartRightWidth ?? shownRightSidebarWidth
                        dragStartRightWidth = start
                        let proposed = start - value.translation.width
                        rightSidebarWidth = min(max(proposed, WorkspaceLayout.rightSidebarWidthRange.lowerBound), widestRightSidebar)
                    }
                    .onEnded { _ in dragStartRightWidth = nil }
            )
    }

    /// Invisible strip on the sidebar's trailing edge that resizes it.
    private var resizeHandle: some View {
        Color.clear
            .frame(width: 8)
            .contentShape(.rect)
            .titleBarControl()
            .offset(x: 4)
            .pointerStyle(.frameResize(position: .trailing))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartWidth ?? shownSidebarWidth
                        dragStartWidth = start
                        let proposed = start + value.translation.width
                        sidebarWidth = min(max(proposed, WorkspaceLayout.sidebarWidthRange.lowerBound), widestSidebar)
                    }
                    .onEnded { _ in dragStartWidth = nil }
            )
    }
}

struct SidebarToggleButton: View {
    let workspace: WorkspaceModel

    var body: some View {
        Button {
            workspace.toggleSidebar()
        } label: {
            Image(systemName: "sidebar.left")
        }
        // Same icon style as the Collapse and Search buttons in the sidebar header.
        .buttonStyle(.titleBarIcon)
        .foregroundStyle(.secondary)
        .hint(KeybindSettings.shared.help(workspace.isSidebarVisible ? "Hide Left Sidebar" : "Show Left Sidebar", for: .toggleSidebar))
        .accessibilityLabel("Left Sidebar")
    }
}

struct RightSidebarToggleButton: View {
    let workspace: WorkspaceModel

    var body: some View {
        Button {
            workspace.toggleRightSidebar()
        } label: {
            Image(systemName: "sidebar.right")
        }
        .buttonStyle(.titleBarIcon)
        .foregroundStyle(.secondary)
        .hint(KeybindSettings.shared.help(
            workspace.isRightSidebarVisible ? "Hide Right Sidebar" : "Show Right Sidebar", for: .toggleRightSidebar
        ))
        .accessibilityLabel("Right Sidebar")
    }
}

/// A plain icon button for the title bar row that shows a soft rounded fill under
/// the pointer, darker while pressed, like the toolbar buttons of system apps.
struct TitleBarIconButtonStyle: ButtonStyle {
    /// Whether what the button switches to is what's showing: it keeps the fill, which
    /// gets a little darker under the pointer.
    var isOn = false
    /// The size of the button and of the fill under the pointer.
    var size = CGSize(width: 26, height: 22)
    var cornerRadius: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        IconLabel(configuration: configuration, isOn: isOn, size: size, cornerRadius: cornerRadius)
    }

    private struct IconLabel: View {
        let configuration: Configuration
        let isOn: Bool
        let size: CGSize
        let cornerRadius: CGFloat
        @State private var isHovering = false

        private var fillOpacity: Double {
            if configuration.isPressed { return isOn ? 0.17 : 0.14 }
            if isHovering { return isOn ? 0.12 : 0.08 }
            return isOn ? 0.08 : 0
        }

        var body: some View {
            configuration.label
                .frame(width: size.width, height: size.height)
                .background(
                    Color.primary.opacity(fillOpacity),
                    in: .rect(cornerRadius: cornerRadius, style: .continuous)
                )
                .contentShape(.rect(cornerRadius: cornerRadius, style: .continuous))
                .titleBarControl()
                .onHover { isHovering = $0 }
                .animation(.easeOut(duration: 0.12), value: isHovering)
        }
    }
}

extension ButtonStyle where Self == TitleBarIconButtonStyle {
    static var titleBarIcon: TitleBarIconButtonStyle { TitleBarIconButtonStyle() }

    /// The same, for a button that shows whether it's on.
    static func titleBarIcon(isOn: Bool) -> TitleBarIconButtonStyle { TitleBarIconButtonStyle(isOn: isOn) }

    /// The same, at the size of the status bar's text.
    static var statusBarIcon: TitleBarIconButtonStyle {
        TitleBarIconButtonStyle(size: CGSize(width: 22, height: 18), cornerRadius: 5)
    }
}
