import CodeMapCore
import JRLDesktop
import SwiftUI

struct FolderTreeSidebar: View {
    @Bindable var state: AppState
    @State private var expandedFolders: Set<String> = []
    @State private var isGuidesExpanded = true
    @State private var guideErrorAlert: ParsedGuideEntry?

    var body: some View {
        VStack(spacing: 0) {
            repoHeader
            Divider().overlay(JRLColor.borderSubtle)
            breadcrumbsBar
            Divider().overlay(JRLColor.borderSubtle)
            filterControls
            Divider().overlay(JRLColor.borderSubtle)
            treeScrollView
            if !state.guides.isEmpty {
                Divider().overlay(JRLColor.borderSubtle)
                guidesSection
            }
        }
        .frame(width: 272)
        .background(JRLColor.surface)
        .onChange(of: state.repoDisplayName) { _, _ in
            seedExpandedTopFolders()
        }
        .onAppear {
            seedExpandedTopFolders()
        }
        .alert(
            "Invalid Guide",
            isPresented: Binding(
                get: { guideErrorAlert != nil },
                set: { if !$0 { guideErrorAlert = nil } }
            )
        ) {
            Button("OK", role: .cancel) { guideErrorAlert = nil }
        } message: {
            Text(verbatim: guideErrorAlert?.parseResult.errors.joined(separator: "\n") ?? "")
        }
    }

    private func seedExpandedTopFolders() {
        guard let model = state.model else { return }
        expandedFolders = Set(model.tree.children.map(\.path))
    }

    private func toggleExpand(_ path: String) {
        if expandedFolders.contains(path) {
            expandedFolders.remove(path)
        } else {
            expandedFolders.insert(path)
        }
    }

    // MARK: - Repo Header

    private var repoHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(verbatim: state.repoDisplayName)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(JRLColor.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                JRLIconButton(systemImage: "folder", help: "Open Local Repository (⌘O)") {
                    state.presentOpenPanel()
                }
                JRLIconButton(systemImage: "globe", help: "Open GitHub Repo or PR (⇧⌘O)") {
                    state.presentGitHubSheet(prefillCurrentRepo: state.isRemoteGitHubRepo)
                }
                JRLIconButton(systemImage: "arrow.clockwise", help: "Rescan Repository (⌘R)") {
                    state.rescanCurrentRepository()
                }
            }

            if let doc = state.model?.document {
                HStack(spacing: 6) {
                    if !doc.branch.isEmpty {
                        JRLBadge(
                            text: doc.branch,
                            fill: JRLColor.accent2,
                            foreground: JRLColor.onAccent,
                            border: JRLColor.border
                        )
                    }
                    if !doc.head.isEmpty {
                        Text(verbatim: doc.head)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(JRLColor.textMuted)
                    }
                    Spacer()
                    if state.repoURL != nil {
                        Button {
                            state.toggleLiveWatching()
                        } label: {
                            HStack(spacing: 4) {
                                if state.isBackgroundRescanning {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Circle()
                                        .fill(state.isLiveWatching ? JRLColor.accent2 : JRLColor.textMuted.opacity(0.45))
                                        .frame(width: 6, height: 6)
                                }
                                Text(verbatim: state.isLiveWatching ? "LIVE" : "PAUSED")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(state.isLiveWatching ? JRLColor.focus : JRLColor.textMuted)
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .help(state.isLiveWatching ? "Live repo watching active (click to pause)" : "Live repo watching paused (click to resume)")
                    } else {
                        Text(verbatim: "\(doc.files.count) files")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(JRLColor.textMuted)
                    }
                }

                if let pull = doc.pull {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.pull")
                            .font(.caption2)
                            .foregroundStyle(JRLColor.accentText)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: pull.title)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(JRLColor.text)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            if let head = pull.head, let base = pull.base {
                                Text(verbatim: "\(head) → \(base)")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(JRLColor.textMuted)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer()
                        Button("PRs") {
                            state.presentGitHubSheet(prefillCurrentRepo: true)
                            state.fetchOpenPulls(for: state.githubSpecInput)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(JRLColor.accentText)
                        .help("Switch to another open pull request")
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                            .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                    )
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Breadcrumbs

    private var breadcrumbsBar: some View {
        let segments = state.focusPath.isEmpty
            ? [String]()
            : state.focusPath.split(separator: "/").map(String.init)

        return HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    Button {
                        state.focusFolder("")
                    } label: {
                        Text(verbatim: "/")
                            .font(.system(.caption, design: .monospaced).weight(.bold))
                            .foregroundStyle(state.focusPath.isEmpty ? JRLColor.onAccent : JRLColor.text)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                state.focusPath.isEmpty ? JRLColor.accent : JRLColor.bg,
                                in: RoundedRectangle(cornerRadius: 4)
                            )
                    }
                    .buttonStyle(.plain)

                    ForEach(Array(segments.enumerated()), id: \.offset) { idx, part in
                        Text(verbatim: "›")
                            .font(.caption)
                            .foregroundStyle(JRLColor.textMuted)
                        let path = segments.prefix(idx + 1).joined(separator: "/")
                        let isCurrent = idx == segments.count - 1
                        Button {
                            state.focusFolder(path)
                        } label: {
                            Text(verbatim: part)
                                .font(.system(.caption, design: .monospaced).weight(isCurrent ? .bold : .regular))
                                .foregroundStyle(isCurrent ? JRLColor.onAccent : JRLColor.text)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(
                                    isCurrent ? JRLColor.accent : JRLColor.bg,
                                    in: RoundedRectangle(cornerRadius: 4)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !state.focusPath.isEmpty {
                JRLIconButton(systemImage: "arrow.up", help: "Focus Parent Folder (⌘↑)") {
                    state.focusParentFolder()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(JRLColor.bg.opacity(0.6))
    }

    // MARK: - Filter Controls

    private var filterControls: some View {
        let rangeDelta = state.activeRangeDelta
        return VStack(spacing: 6) {
            HStack(spacing: 4) {
                let changedCount = changedFileIndices(rangeDelta: rangeDelta).count
                let totalCount: Int = {
                    if let rangeDelta {
                        return rangeDelta.files.filter { $0.status != .absent }.count
                    }
                    return state.model?.files.count ?? 0
                }()

                JRLSegmentedChipButton(
                    title: "Changed (\(changedCount))",
                    isActive: state.changedOnlyTree,
                    activeFill: JRLColor.accent3
                ) {
                    state.changedOnlyTree = true
                }

                JRLSegmentedChipButton(
                    title: "All (\(totalCount))",
                    isActive: !state.changedOnlyTree,
                    activeFill: JRLColor.accent2
                ) {
                    state.changedOnlyTree = false
                }
                Spacer()
            }

            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.caption)
                    .foregroundStyle(JRLColor.textMuted)
                TextField("Filter tree…", text: $state.treeFilterQuery)
                    .textFieldStyle(.plain)
                    .font(.system(.caption, design: .monospaced))
                if !state.treeFilterQuery.isEmpty {
                    Button {
                        state.treeFilterQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(JRLColor.textMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                    .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    // MARK: - Flattened File Tree

    private func changedFileIndices(rangeDelta: RangeDelta? = nil) -> Set<Int> {
        guard let model = state.model else { return [] }
        if let rangeDelta {
            var result = Set<Int>()
            for fd in rangeDelta.files where fd.status.isChanged {
                result.insert(fd.fileIndex)
            }
            return result
        }
        let k = state.commitIndex
        var result = Set<Int>()
        for file in model.files {
            let st = model.stateAt(fileIndex: file.index, commit: k)
            if st != .clean && st != .gone {
                result.insert(file.index)
            }
        }
        return result
    }

    private func flattenRows(
        model: CodeMapModel,
        rangeDelta: RangeDelta?,
        visibleIndices: Set<Int>,
        forceExpand: Bool
    ) -> [FlatTreeRow] {
        let k = state.commitIndex

        func analyze(_ dir: DirectoryNode) -> (hasVisible: Bool, counts: FolderCounts) {
            var hasVisible = false
            var counts = FolderCounts()
            for idx in dir.fileIndices {
                if visibleIndices.contains(idx) { hasVisible = true }
                if let rangeDelta, let fd = rangeDelta.fileDelta(at: idx) {
                    switch fd.status {
                    case .added: counts.added += 1
                    case .grew, .shrank, .modified: counts.modified += 1
                    case .deleted: counts.deleted += 1
                    case .unchanged, .absent: break
                    }
                } else {
                    switch model.stateAt(fileIndex: idx, commit: k) {
                    case .added, .untracked: counts.added += 1
                    case .modified, .staged: counts.modified += 1
                    case .deleted: counts.deleted += 1
                    case .clean, .gone: break
                    }
                }
            }
            for child in dir.children {
                let sub = analyze(child)
                if sub.hasVisible { hasVisible = true }
                counts.added += sub.counts.added
                counts.modified += sub.counts.modified
                counts.deleted += sub.counts.deleted
            }
            return (hasVisible, counts)
        }

        var rows: [FlatTreeRow] = []

        func appendChildren(of dir: DirectoryNode) {
            for child in dir.children {
                let info = analyze(child)
                guard info.hasVisible else { continue }
                let isExpanded = forceExpand || expandedFolders.contains(child.path)
                rows.append(.folder(child, info.counts, isExpanded: isExpanded))
                if isExpanded {
                    appendChildren(of: child)
                }
            }
            for fileIdx in dir.fileIndices where visibleIndices.contains(fileIdx) {
                rows.append(.file(model.files[fileIdx], depth: dir.depth))
            }
        }

        appendChildren(of: model.tree)
        return rows
    }

    private var treeScrollView: some View {
        Group {
            if let model = state.model {
                let rangeDelta = state.activeRangeDelta
                let changedSet = changedFileIndices(rangeDelta: rangeDelta)
                let query = state.treeFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let visibleFiles = visibleFileIndices(
                    model: model,
                    rangeDelta: rangeDelta,
                    changedSet: changedSet,
                    query: query
                )
                let rows = flattenRows(
                    model: model,
                    rangeDelta: rangeDelta,
                    visibleIndices: visibleFiles,
                    forceExpand: !query.isEmpty || state.changedOnlyTree
                )

                if rows.isEmpty {
                    VStack(spacing: 8) {
                        Text(
                            verbatim: state.changedOnlyTree && query.isEmpty
                                ? (rangeDelta != nil ? "No changed files in range" : "No changed files at this step")
                                : "No files match filter"
                        )
                        .font(.caption)
                        .foregroundStyle(JRLColor.textMuted)
                        if state.changedOnlyTree {
                            Button("Show All Files") {
                                state.changedOnlyTree = false
                            }
                            .buttonStyle(JRLAction(fill: JRLColor.accent2))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(16)
                } else {
                    let palette = ThemePalette.palette(for: state.resolvedScheme)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(rows) { row in
                                switch row {
                                case .folder(let dir, let counts, let isExpanded):
                                    folderRow(dir: dir, counts: counts, isExpanded: isExpanded)
                                case .file(let file, let depth):
                                    fileRow(
                                        file: file,
                                        depth: depth,
                                        model: model,
                                        rangeDelta: rangeDelta,
                                        palette: palette
                                    )
                                }
                            }
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 6)
                    }
                }
            } else {
                Spacer()
            }
        }
    }

    private func folderRow(dir: DirectoryNode, counts: FolderCounts, isExpanded: Bool) -> some View {
        let isFocused = state.focusPath == dir.path

        return HStack(spacing: 4) {
            Button {
                toggleExpand(dir.path)
            } label: {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(JRLColor.textMuted)
                    .frame(width: 14, height: 18)
            }
            .buttonStyle(.plain)

            Button {
                state.focusFolder(dir.path)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isFocused ? "folder.fill" : "folder")
                        .font(.caption)
                        .foregroundStyle(isFocused ? JRLColor.onAccent : JRLColor.accentText)
                    Text(verbatim: dir.name)
                        .font(.system(.caption, design: .monospaced).weight(isFocused ? .bold : .medium))
                        .foregroundStyle(isFocused ? JRLColor.onAccent : JRLColor.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    countBadges(counts, isFocused: isFocused)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(
                    isFocused ? JRLColor.accent : Color.clear,
                    in: RoundedRectangle(cornerRadius: 4)
                )
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, CGFloat(max(0, dir.depth - 1)) * 12)
    }

    private func fileRow(
        file: ModelFile,
        depth: Int,
        model: CodeMapModel,
        rangeDelta: RangeDelta?,
        palette: ScenePalette
    ) -> some View {
        let isSelected = state.selectedPath == file.path
        let fileDelta = rangeDelta?.fileDelta(at: file.index)
        let dotColor: Color
        let isDeletedGhost: Bool
        if let fileDelta {
            dotColor = palette.deltaColor(for: fileDelta.status).displayColor
            isDeletedGhost = fileDelta.status == .deleted
        } else {
            let fileState = model.stateAt(fileIndex: file.index, commit: state.commitIndex)
            dotColor = palette.stateColor(for: fileState).displayColor
            isDeletedGhost = false
        }

        return Button {
            state.selectFile(file.path, frame: true)
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(isDeletedGhost ? Color.clear : dotColor)
                    .overlay(
                        Circle().strokeBorder(
                            isDeletedGhost ? dotColor : JRLColor.border.opacity(0.6),
                            lineWidth: isDeletedGhost ? 1.4 : 0.75
                        )
                    )
                    .frame(width: 7, height: 7)
                Text(verbatim: file.name)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(isSelected ? JRLColor.onAccent : JRLColor.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                fileMetric(file: file, model: model, fileDelta: fileDelta, isSelected: isSelected)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                isSelected ? JRLColor.accent : Color.clear,
                in: RoundedRectangle(cornerRadius: 4)
            )
        }
        .buttonStyle(.plain)
        .padding(.leading, CGFloat(depth) * 12 + 14)
    }

    @ViewBuilder
    private func countBadges(_ counts: FolderCounts, isFocused: Bool) -> some View {
        HStack(spacing: 3) {
            if counts.added > 0 {
                Text(verbatim: "+\(counts.added)")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isFocused ? JRLColor.onAccent : JRLColor.focus)
            }
            if counts.modified > 0 {
                Text(verbatim: "~\(counts.modified)")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isFocused ? JRLColor.onAccent : JRLColor.textMuted)
            }
            if counts.deleted > 0 {
                Text(verbatim: "-\(counts.deleted)")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isFocused ? JRLColor.onAccent : JRLColor.danger)
            }
        }
    }

    @ViewBuilder
    private func fileMetric(
        file: ModelFile,
        model: CodeMapModel,
        fileDelta: FileRangeDelta?,
        isSelected: Bool
    ) -> some View {
        if let fileDelta {
            if fileDelta.addedLines > 0 || fileDelta.deletedLines > 0 {
                HStack(spacing: 3) {
                    if fileDelta.addedLines > 0 {
                        Text(verbatim: "+\(fileDelta.addedLines)")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(isSelected ? JRLColor.onAccent : JRLColor.focus)
                    }
                    if fileDelta.deletedLines > 0 {
                        Text(verbatim: "-\(fileDelta.deletedLines)")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(isSelected ? JRLColor.onAccent : JRLColor.danger)
                    }
                }
            } else if fileDelta.deltaLoc != 0 {
                Text(verbatim: formatSignedDelta(fileDelta.deltaLoc))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(
                        isSelected
                            ? JRLColor.onAccent
                            : (fileDelta.deltaLoc > 0 ? JRLColor.focus : JRLColor.danger)
                    )
            } else if fileDelta.dirtyInWorktree {
                Text(verbatim: "WT")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isSelected ? JRLColor.onAccent : JRLColor.accentText)
            } else {
                Text(verbatim: "\(fileDelta.locB)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(isSelected ? JRLColor.onAccent.opacity(0.85) : JRLColor.textMuted)
            }
        } else if !state.isWorkingTree, let event = file.events.first(where: { $0.commit == state.commitIndex }) {
            HStack(spacing: 3) {
                if event.add > 0 {
                    Text(verbatim: "+\(event.add)")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(isSelected ? JRLColor.onAccent : JRLColor.focus)
                }
                if event.del > 0 {
                    Text(verbatim: "-\(event.del)")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(isSelected ? JRLColor.onAccent : JRLColor.danger)
                }
            }
        } else {
            let loc = model.locAt(fileIndex: file.index, commit: state.commitIndex)
            Text(verbatim: "\(loc)")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(isSelected ? JRLColor.onAccent.opacity(0.85) : JRLColor.textMuted)
        }
    }

    private func visibleFileIndices(
        model: CodeMapModel,
        rangeDelta: RangeDelta?,
        changedSet: Set<Int>,
        query: String
    ) -> Set<Int> {
        var result = Set<Int>()
        for file in model.files {
            if let rangeDelta, let fd = rangeDelta.fileDelta(at: file.index), fd.status == .absent {
                continue
            }
            if state.changedOnlyTree && !changedSet.contains(file.index) {
                continue
            }
            if !query.isEmpty && !file.path.lowercased().contains(query) {
                continue
            }
            result.insert(file.index)
        }
        return result
    }

    // MARK: - Guides Section

    private var guidesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                isGuidesExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isGuidesExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(JRLColor.textMuted)
                    Text(verbatim: "GUIDES")
                        .font(.system(.caption2, design: .monospaced).weight(.bold))
                        .tracking(1.2)
                        .foregroundStyle(JRLColor.accentText)
                    JRLBadge(
                        text: "\(state.guides.count)",
                        fill: JRLColor.bg,
                        foreground: JRLColor.textMuted,
                        border: JRLColor.borderSubtle
                    )
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            if isGuidesExpanded {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(state.guides) { entry in
                            GuideListRow(
                                entry: entry,
                                isActive: state.activeGuideID == entry.id
                            ) {
                                if entry.isValid {
                                    state.startGuide(entry.id)
                                } else {
                                    guideErrorAlert = entry
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 155)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(JRLColor.bg.opacity(0.45))
    }
}

private struct FolderCounts {
    var added: Int = 0
    var modified: Int = 0
    var deleted: Int = 0
}

private enum FlatTreeRow: Identifiable {
    case folder(DirectoryNode, FolderCounts, isExpanded: Bool)
    case file(ModelFile, depth: Int)

    var id: String {
        switch self {
        case .folder(let dir, _, _): return "dir:\(dir.path)"
        case .file(let file, _): return "file:\(file.path)"
        }
    }
}

private struct GuideListRow: View {
    let entry: ParsedGuideEntry
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: entry.isValid ? "map" : "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(
                        isActive ? JRLColor.onAccent : (entry.isValid ? JRLColor.accentText : JRLColor.danger)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: entry.title)
                        .font(.caption.weight(isActive ? .bold : .medium))
                        .foregroundStyle(isActive ? JRLColor.onAccent : JRLColor.text)
                        .lineLimit(1)
                    if entry.isPRComment, let author = entry.author {
                        Text(verbatim: "PR comment · @\(author)")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(isActive ? JRLColor.onAccent.opacity(0.85) : JRLColor.textMuted)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if entry.isValid {
                    if entry.problemCount > 0 {
                        Image(systemName: "exclamationmark.circle")
                            .font(.caption2)
                            .foregroundStyle(isActive ? JRLColor.onAccent : JRLColor.danger)
                    }
                    JRLBadge(
                        text: "\(entry.stepCount)s",
                        fill: isActive ? JRLColor.surface : JRLColor.bg,
                        foreground: JRLColor.textMuted,
                        border: JRLColor.borderSubtle
                    )
                } else {
                    JRLBadge(
                        text: "ERR",
                        fill: JRLColor.danger.opacity(0.15),
                        foreground: JRLColor.danger,
                        border: JRLColor.danger
                    )
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                isActive ? JRLColor.accent : JRLColor.surface,
                in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                    .strokeBorder(isActive ? JRLColor.border : JRLColor.borderSubtle, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
