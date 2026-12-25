import SwiftUI

/// Find in Project in the sidebar: a search field, then matches grouped by file.
/// Selecting a match opens the file with the match selected. The arrow beside the
/// field shows another one, for what to replace the matches with.
struct ProjectSearchView: View {
    let workspace: WorkspaceModel
    @Bindable var model: ProjectSearchModel
    private enum Field { case query, replacement }
    @FocusState private var focusedField: Field?
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 2) {
                replaceToggle
                VStack(spacing: 6) {
                    field
                    if model.showsReplace { replaceField }
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            summary
                .padding(.horizontal, 14)
            results
        }
        .padding(.top, 2)
        .onAppear { focusedField = .query }
        .onChange(of: model.focusRequest) { focusedField = .query }
    }

    private var replaceToggle: some View {
        Button {
            model.showsReplace.toggle()
            // On to what's missing: something to search for comes first.
            focusedField = model.showsReplace && !model.query.isEmpty ? .replacement : .query
        } label: {
            Image(systemName: "chevron.right")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(model.showsReplace ? 90 : 0))
                .frame(width: 14, height: 28)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hint(model.showsReplace ? "Hide Replace" : "Show Replace")
        .accessibilityLabel(model.showsReplace ? "Hide Replace" : "Show Replace")
    }

    private var replaceField: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.2.squarepath")
                .foregroundStyle(.secondary)
                // As wide as the search field's, so the text of the two lines up.
                .font(.system(size: 11))
                .frame(width: 14)
            TextField("Replace", text: $model.replacement)
                .textFieldStyle(.plain)
                .focused($focusedField, equals: .replacement)
                .onSubmit { workspace.replaceAllInProject() }
                .onKeyPress(.escape) {
                    model.showsReplace = false
                    focusedField = .query
                    return .handled
                }
                .frame(minHeight: 18)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.07)))
    }

    private var field: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .frame(width: 14)
            TextField("Search", text: $model.query)
                .textFieldStyle(.plain)
                .focused($focusedField, equals: .query)
                .onKeyPress(.escape) {
                    if model.query.isEmpty { workspace.showExplorer() } else { model.query = "" }
                    return .handled
                }
            Button {
                model.isCaseSensitive.toggle()
            } label: {
                Text("Aa")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(model.isCaseSensitive ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: 24, height: 18)
                    .background {
                        if model.isCaseSensitive {
                            RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.18))
                        }
                    }
            }
            .buttonStyle(.plain)
            .hint(model.isCaseSensitive ? "Match Case: On" : "Match Case: Off")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.07)))
    }

    /// What was found, and the button that replaces all of it.
    @ViewBuilder
    private var summary: some View {
        if model.showsReplace, !model.query.isEmpty {
            HStack(spacing: 6) {
                status
                Spacer(minLength: 0)
                Button("Replace All") { workspace.replaceAllInProject() }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(model.replaceAllRequest == nil)
                    .hint("Replace every match in the project")
            }
        } else {
            status
        }
    }

    @ViewBuilder
    private var status: some View {
        if model.isReplacing || model.isSearching && model.notice == nil {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(model.isReplacing ? "Replacing…" : "Searching…")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if !model.query.isEmpty {
            Group {
                if let notice = model.notice {
                    Text(notice)
                } else if model.matchCount == 0 {
                    Text("No results")
                } else {
                    let found = "\(ProjectReplace.results(model.matchCount)) in \(ProjectReplace.fileCount(model.results.count))"
                    Text(found + (model.isTruncated ? " (first \(ProjectSearch.maxMatches.formatted()) shown)" : ""))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var results: some View {
        List(selection: $selection) {
            ForEach(model.results) { file in
                FileHeaderRow(file: file, isCollapsed: model.collapsedFiles.contains(file.url), replace: model.showsReplace ? {
                    selection = nil
                    workspace.replaceSearchMatches(in: file.url)
                } : nil) {
                    if model.collapsedFiles.contains(file.url) {
                        model.collapsedFiles.remove(file.url)
                    } else {
                        model.collapsedFiles.insert(file.url)
                    }
                }
                .tag(file.id)
                if !model.collapsedFiles.contains(file.url) {
                    ForEach(file.matches) { match in
                        MatchRow(match: match, replace: model.showsReplace ? {
                            // The next match takes this one's place in the list, and
                            // wouldn't open when clicked if it were selected already.
                            selection = nil
                            workspace.replaceSearchMatch(match, in: file.url)
                        } : nil)
                            .tag(match.id)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.never)
        .environment(\.sidebarRowSize, .small)
        .environment(\.defaultMinListRowHeight, EditorSettings.shared.sidebarFontSize + 11)
        .onChange(of: selection) { _, id in
            guard let id else { return }
            for file in model.results {
                if let match = file.matches.first(where: { $0.id == id }) {
                    workspace.openSearchMatch(file.url, range: match.range)
                    return
                }
            }
        }
    }
}

private struct FileHeaderRow: View {
    let file: SearchFileResult
    let isCollapsed: Bool
    /// `nil` while the Replace field is hidden.
    let replace: (() -> Void)?
    let toggle: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: toggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .frame(width: 12, height: 16)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .hint(isCollapsed ? "Show Matches" : "Hide Matches")
            FileIcon(url: file.url, width: EditorSettings.shared.sidebarIconWidth)
                .padding(.trailing, 2)
            Text(file.url.lastPathComponent)
                .lineLimit(1)
                .layoutPriority(1)
            let folder = (file.path as NSString).deletingLastPathComponent
            if !folder.isEmpty {
                Text(folder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 4)
            Text(file.matches.count.formatted())
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(.primary.opacity(0.08)))
            if let replace {
                ReplaceButton(title: "Replace All in “\(file.url.lastPathComponent)”", isHovered: isHovered, action: replace)
            }
        }
        .font(.system(size: EditorSettings.shared.sidebarFontSize))
        .contentShape(.rect)
        .onHover { isHovered = $0 }
    }
}

/// Replaces a row's matches. Always there, faint until the pointer is on the row, as
/// the buttons in the Changes list are, so the keyboard and VoiceOver can reach it.
private struct ReplaceButton: View {
    let title: String
    let isHovered: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.2.squarepath")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 18, height: 16)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isHovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
        .hint(title)
        .accessibilityLabel(title)
    }
}

private struct MatchRow: View {
    let match: SearchMatch
    /// `nil` while the Replace field is hidden.
    let replace: (() -> Void)?
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Text(highlighted)
                .lineLimit(1)
                .truncationMode(.tail)
                // A point larger than the file names, as `.callout` is at the default size.
                .font(.system(size: EditorSettings.shared.sidebarFontSize + 1))
                .hint("Line \(match.line)")
            if let replace {
                Spacer(minLength: 4)
                ReplaceButton(title: "Replace on Line \(match.line)", isHovered: isHovered, action: replace)
            }
        }
        .padding(.leading, 32)
        .contentShape(.rect)
        .onHover { isHovered = $0 }
    }

    /// The line with the match in bold on a soft accent background.
    private var highlighted: AttributedString {
        let preview = match.preview as NSString
        let range = match.previewRange
        guard range.location >= 0, NSMaxRange(range) <= preview.length else { return AttributedString(match.preview) }
        var result = AttributedString(preview.substring(to: range.location))
        result.foregroundColor = .secondary
        var hit = AttributedString(preview.substring(with: range))
        hit.inlinePresentationIntent = .stronglyEmphasized
        hit.backgroundColor = Color.accentColor.opacity(0.25)
        var rest = AttributedString(preview.substring(from: NSMaxRange(range)))
        rest.foregroundColor = .secondary
        result.append(hit)
        result.append(rest)
        return result
    }
}
