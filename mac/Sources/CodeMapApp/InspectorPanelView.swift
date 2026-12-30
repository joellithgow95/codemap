import CodeMapCore
import JRLDesktop
import SwiftUI

struct InspectorPanelView: View {
    @Bindable var state: AppState
    @State private var cachedPath: String = ""
    @State private var cachedLines: [AttributedString] = []
    @State private var couplingExpandedOverride: Bool? = nil

    var body: some View {
        if let model = state.model, let file = state.selectedFile {
            VStack(spacing: 0) {
                inspectorHeader(model: model, file: file)
                if let rangeDelta = state.activeRangeDelta,
                   let fileDelta = rangeDelta.fileDelta(at: file.index)
                {
                    Divider().overlay(JRLColor.borderSubtle)
                    rangeDeltaBanner(model: model, file: file, rangeDelta: rangeDelta, fileDelta: fileDelta)
                }
                ownershipBreakdownStrip(model: model, file: file)
                Divider().overlay(JRLColor.borderSubtle)
                blastRadiusBar(model: model, file: file)
                Divider().overlay(JRLColor.borderSubtle)
                coupledFilesSection(model: model, file: file)
                Divider().overlay(JRLColor.borderSubtle)
                tabBar
                Divider().overlay(JRLColor.borderSubtle)
                tabContent(model: model, file: file)
            }
            .frame(width: 430)
            .background(JRLColor.surface)
            .onAppear {
                refreshHighlightCache(for: file)
                state.loadBlameIfNeeded(for: file.path)
            }
            .onChange(of: file.path) { _, _ in
                refreshHighlightCache(for: file)
                state.loadBlameIfNeeded(for: file.path)
            }
            .onChange(of: file.cur?.text) { _, _ in
                refreshHighlightCache(for: file)
            }
        }
    }

    private func refreshHighlightCache(for file: ModelFile) {
        cachedPath = file.path
        if let text = file.cur?.text {
            cachedLines = SyntaxHighlighter.highlightLines(text: text, lang: file.lang)
        } else {
            cachedLines = []
        }
    }

    // MARK: - Header

    private func inspectorHeader(model: CodeMapModel, file: ModelFile) -> some View {
        let fileDelta = state.activeRangeDelta?.fileDelta(at: file.index)
        let statusStyle: (label: String, fill: Color, fg: Color, border: Color)
        if let fileDelta {
            statusStyle = rangeDeltaBadgeStyle(for: fileDelta.status, scheme: state.resolvedScheme)
        } else {
            let fileState = model.stateAt(fileIndex: file.index, commit: state.commitIndex)
            statusStyle = stateBadgeStyle(for: fileState)
        }
        let langColor = ThemePalette.palette(for: state.resolvedScheme)
            .langColor(for: file.lang)
            .displayColor

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: file.name)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(JRLColor.text)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if !file.dir.isEmpty {
                        Button {
                            state.focusFolder(file.dir)
                        } label: {
                            Text(verbatim: file.dir)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(JRLColor.accentText)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        .buttonStyle(.plain)
                        .help("Focus folder \(file.dir)")
                    }
                }

                Spacer()

                JRLIconButton(systemImage: "scope", help: "Frame Selection (⌥⌘F)") {
                    state.frameSelection()
                }
                JRLIconButton(systemImage: "xmark", help: "Close Inspector") {
                    state.selectFile(nil)
                }
            }

            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(langColor)
                        .overlay(Circle().strokeBorder(JRLColor.border.opacity(0.6), lineWidth: 0.75))
                        .frame(width: 7, height: 7)
                    Text(verbatim: file.lang)
                        .font(.system(.caption2, design: .monospaced).weight(.semibold))
                        .foregroundStyle(JRLColor.text)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                        .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                )

                JRLBadge(
                    text: "\(model.locAt(fileIndex: file.index, commit: state.commitIndex)) LOC",
                    fill: JRLColor.bg,
                    foreground: JRLColor.textMuted,
                    border: JRLColor.borderSubtle
                )

                JRLBadge(
                    text: "\(file.events.count) commits",
                    fill: JRLColor.bg,
                    foreground: JRLColor.textMuted,
                    border: JRLColor.borderSubtle
                )

                JRLBadge(
                    text: statusStyle.label,
                    fill: statusStyle.fill,
                    foreground: statusStyle.fg,
                    border: statusStyle.border
                )

                if model.cycles.files.contains(file.path) {
                    let cycleColor = ThemePalette.palette(for: state.resolvedScheme).cycleFill.displayColor
                    Button {
                        state.showCycles = true
                    } label: {
                        JRLBadge(
                            text: "CYCLE",
                            fill: cycleColor,
                            foreground: JRLColor.onAccent,
                            border: JRLColor.border
                        )
                    }
                    .buttonStyle(.plain)
                    .help("This file is part of a circular import cycle — click to highlight cycles")
                }

                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Ownership Breakdown

    @ViewBuilder
    private func ownershipBreakdownStrip(model: CodeMapModel, file: ModelFile) -> some View {
        let ownership = model.ownership(
            forFileIndex: file.index,
            blameOverride: state.blameLines(for: file.path)
        )
        if !ownership.shares.isEmpty {
            let palette = ThemePalette.palette(for: state.resolvedScheme)
            let impact = OwnershipCalculator.offboardingImpact(
                ownership: ownership,
                mutedAuthors: state.mutedAuthors
            )
            let riskPct = Int((ownership.busFactorRisk * 100.0).rounded())
            let unit = ownership.source == .blame ? "L" : "Δ"
            let shown = Array(ownership.shares.prefix(4))

            Divider().overlay(JRLColor.borderSubtle)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(verbatim: "OWNERSHIP")
                        .font(.system(.caption2, design: .monospaced).weight(.bold))
                        .tracking(1.1)
                        .foregroundStyle(JRLColor.accentText)

                    Spacer()

                    JRLBadge(
                        text: ownership.source.rawValue.uppercased(),
                        fill: JRLColor.bg,
                        foreground: JRLColor.textMuted,
                        border: JRLColor.borderSubtle
                    )

                    JRLBadge(
                        text: "RISK \(riskPct)%",
                        fill: JRLColor.bg,
                        foreground: JRLColor.text,
                        border: JRLColor.borderSubtle
                    )

                    if !state.mutedAuthors.isEmpty && impact.exposed {
                        let lostPct = Int((impact.lostShare * 100.0).rounded())
                        JRLBadge(
                            text: "EXPOSED · \(lostPct)%",
                            fill: palette.offboardingExposed.displayColor,
                            foreground: JRLColor.onAccent,
                            border: JRLColor.border
                        )
                    }
                }

                // Proportional author share bar
                GeometryReader { geo in
                    HStack(spacing: 1) {
                        ForEach(ownership.shares, id: \.author) { entry in
                            let color = palette.authorColor(for: model.authorColorIndex(for: entry.author)).displayColor
                            Rectangle()
                                .fill(color)
                                .frame(width: max(2, geo.size.width * CGFloat(entry.share)))
                        }
                    }
                }
                .frame(height: 7)
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .strokeBorder(JRLColor.border, lineWidth: 1)
                )

                // Top contributor rows
                VStack(alignment: .leading, spacing: 2.5) {
                    ForEach(shown, id: \.author) { entry in
                        let color = palette.authorColor(for: model.authorColorIndex(for: entry.author)).displayColor
                        let isMuted = state.mutedAuthors.contains(entry.author)
                        let pct = Int((entry.share * 100.0).rounded())

                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(color)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 1.5)
                                        .strokeBorder(JRLColor.border.opacity(0.6), lineWidth: 0.75)
                                )
                                .frame(width: 8, height: 8)
                            Text(verbatim: entry.author)
                                .font(.system(.caption2, design: .monospaced))
                                .strikethrough(isMuted)
                                .foregroundStyle(isMuted ? JRLColor.danger : JRLColor.text)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer()
                            Text(verbatim: "\(pct)%")
                                .font(.system(.caption2, design: .monospaced).weight(.semibold))
                                .foregroundStyle(JRLColor.text)
                            Text(verbatim: "\(entry.count)\(unit)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(JRLColor.textMuted)
                                .frame(minWidth: 34, alignment: .trailing)
                        }
                    }

                    if ownership.shares.count > shown.count {
                        Text(verbatim: "+\(ownership.shares.count - shown.count) more contributors")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(JRLColor.textMuted)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(JRLColor.bg.opacity(0.5))
        }
    }

    // MARK: - Coupled Files Section

    private func coupledFilesSection(model: CodeMapModel, file: ModelFile) -> some View {
        let coupled = model.temporalCouplings(for: file.path)
        let hiddenCount = coupled.filter { !$0.hasStaticImport }.count
        let isExpanded = couplingExpandedOverride ?? !coupled.isEmpty
        let couplingColor = ThemePalette.palette(for: state.resolvedScheme).arcCoupling.displayColor

        return VStack(spacing: 0) {
            Button {
                couplingExpandedOverride = !isExpanded
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(JRLColor.textMuted)
                        .frame(width: 10)

                    Text(verbatim: "COUPLED FILES (\(coupled.count))")
                        .font(.system(.caption2, design: .monospaced).weight(.bold))
                        .tracking(1.1)
                        .foregroundStyle(JRLColor.accentText)

                    if hiddenCount > 0 {
                        JRLBadge(
                            text: "\(hiddenCount) hidden",
                            fill: couplingColor.opacity(0.15),
                            foreground: couplingColor,
                            border: couplingColor
                        )
                    }

                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(JRLColor.bg.opacity(0.7))

            if isExpanded {
                Divider().overlay(JRLColor.borderSubtle)
                if coupled.isEmpty {
                    Text(verbatim: "No strongly coupled files (≥3 shared commits, ≥40% co-change).")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(JRLColor.textMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(JRLColor.surface)
                } else {
                    let listHeight = min(156, CGFloat(coupled.count) * 30 + 10)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(coupled) { neighbor in
                                let targetDeleted = model.files[neighbor.fileIndex].deleted
                                let jaccardPct = Int((neighbor.jaccard * 100.0).rounded())
                                Button {
                                    state.selectFile(neighbor.path, frame: true)
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(verbatim: neighbor.path)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(targetDeleted ? JRLColor.textMuted : JRLColor.text)
                                            .strikethrough(targetDeleted)
                                            .lineLimit(1)
                                            .truncationMode(.head)

                                        Spacer(minLength: 4)

                                        if !neighbor.hasStaticImport {
                                            JRLBadge(
                                                text: "HIDDEN",
                                                fill: couplingColor.opacity(0.15),
                                                foreground: couplingColor,
                                                border: couplingColor
                                            )
                                        } else {
                                            JRLBadge(
                                                text: "IMPORT",
                                                fill: JRLColor.bg,
                                                foreground: JRLColor.textMuted,
                                                border: JRLColor.borderSubtle
                                            )
                                        }

                                        Text(verbatim: "\(neighbor.sharedCommits)c · \(neighbor.ratioPercent)%")
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundStyle(JRLColor.textMuted)
                                            .fixedSize()
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("\(neighbor.path) — \(neighbor.sharedCommits) shared commits (\(neighbor.ratioPercent)% co-change, \(jaccardPct)% Jaccard)")

                                if neighbor.id != coupled.last?.id {
                                    Divider().overlay(JRLColor.borderSubtle.opacity(0.6))
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(height: listHeight)
                    .background(JRLColor.surface)
                }
            }
        }
    }

    // MARK: - Blast Radius Controls

    private func blastRadiusBar(model: CodeMapModel, file: ModelFile) -> some View {
        let blast = model.computeBlastRadius(from: file.path, maxDepth: state.blastDepth)
        let isActive = state.activeSceneBlastRadius != nil
        let filesLabel = blast.fileCount == 1 ? "file" : "files"
        let districtsLabel = blast.districtCount == 1 ? "district" : "districts"

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                JRLSegmentedChipButton(
                    title: "Blast",
                    isActive: isActive,
                    activeFill: JRLColor.accent
                ) {
                    state.toggleBlastActive()
                }
                .help("Toggle concentric blast-radius tower shading")

                HStack(spacing: 2) {
                    ForEach(BlastRadiusDepth.allCases) { depth in
                        JRLSegmentedChipButton(
                            title: depth.label,
                            isActive: state.blastDepth == depth,
                            activeFill: JRLColor.accent2
                        ) {
                            state.setBlastDepth(depth)
                        }
                        .help("Blast radius depth: \(depth.label)")
                    }
                }

                Spacer()

                Text(verbatim: "Reaches \(blast.fileCount) \(filesLabel) · \(blast.districtCount) \(districtsLabel)")
                    .font(.system(.caption2, design: .monospaced).weight(.medium))
                    .foregroundStyle(JRLColor.textMuted)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(JRLColor.bg.opacity(0.75))
    }

    // MARK: - Range Delta Summary Banner

    private func rangeDeltaBanner(
        model: CodeMapModel,
        file: ModelFile,
        rangeDelta: RangeDelta,
        fileDelta: FileRangeDelta
    ) -> some View {
        let shortA = state.shortLabel(forTimelineIndex: rangeDelta.fromIndex)
        let shortB = state.shortLabel(forTimelineIndex: rangeDelta.toIndex)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(verbatim: "\(shortA) → \(shortB)")
                    .font(.system(.caption, design: .monospaced).weight(.bold))
                    .foregroundStyle(JRLColor.accentText)

                Text(verbatim: "\(fileDelta.locA) → \(fileDelta.locB) LOC (\(formatSignedDelta(fileDelta.deltaLoc)))")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(JRLColor.text)

                Spacer()

                Text(verbatim: "+\(fileDelta.addedLines)")
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .foregroundStyle(JRLColor.focus)
                Text(verbatim: "-\(fileDelta.deletedLines)")
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .foregroundStyle(JRLColor.danger)
            }

            if fileDelta.touchingCommits.isEmpty && !fileDelta.dirtyInWorktree {
                Text(verbatim: "No commits touched this file in range.")
                    .font(.caption2)
                    .foregroundStyle(JRLColor.textMuted)
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(fileDelta.touchingCommits, id: \.self) { idx in
                            let commit = model.commits[idx]
                            let ev = file.events.first(where: { $0.commit == idx })
                            Button {
                                state.inspectorTab = .history
                            } label: {
                                HStack(spacing: 6) {
                                    Text(verbatim: commit.short)
                                        .font(.system(.caption2, design: .monospaced).weight(.bold))
                                        .foregroundStyle(JRLColor.accentText)
                                    Text(verbatim: commit.subject)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(JRLColor.text)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer(minLength: 4)
                                    if let ev {
                                        Text(verbatim: "+\(ev.add) -\(ev.del)")
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundStyle(JRLColor.textMuted)
                                    }
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(JRLColor.surface, in: RoundedRectangle(cornerRadius: 4))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        if fileDelta.dirtyInWorktree {
                            HStack(spacing: 6) {
                                Text(verbatim: "WT")
                                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                                    .foregroundStyle(JRLColor.accentText)
                                Text(verbatim: "Uncommitted (\(file.cur?.status ?? "modified"))")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(JRLColor.text)
                                Spacer()
                                Text(verbatim: "\(file.cur?.dirtyLines.count ?? 0)L")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(JRLColor.textMuted)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(JRLColor.surface, in: RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                            )
                        }
                    }
                }
                .frame(maxHeight: 96)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(JRLColor.accent2.opacity(0.14))
    }
    // MARK: - Tab Bar

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(state.availableInspectorTabs) { tab in
                JRLSegmentedChipButton(
                    title: tab.label,
                    isActive: state.inspectorTab == tab,
                    activeFill: JRLColor.accent
                ) {
                    state.inspectorTab = tab
                }
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(JRLColor.bg.opacity(0.6))
    }

    // MARK: - Tab Content

    @ViewBuilder
    private func tabContent(model: CodeMapModel, file: ModelFile) -> some View {
        switch state.inspectorTab {
        case .read:
            if state.remoteLoadingPaths.contains(file.path) {
                loadingRemoteContent
            } else if let text = file.cur?.text {
                let prPatch = model.document.pull?.patches?[file.path]
                let commitEvent = !state.isWorkingTree
                    ? file.events.first(where: { $0.commit == state.commitIndex })
                    : nil
                let commitPatch = commitEvent?.patch.patch
                let useWholePR = prPatch != nil && (state.markdownDiffScope == .wholePR || commitPatch == nil)
                let activePatch = useWholePR ? prPatch : commitPatch
                let diffLabel: String? = useWholePR
                    ? model.document.pull.map { "WHOLE PR #\($0.number) DIFF" }
                    : state.currentCommit.map { "DIFF IN \($0.short)" }

                MarkdownDiffView(
                    text: text,
                    patch: activePatch,
                    commitLabel: diffLabel,
                    canTogglePRScope: prPatch != nil && commitPatch != nil,
                    isWholePRScope: useWholePR,
                    onTogglePRScope: {
                        state.markdownDiffScope = useWholePR ? .selectedCommit : .wholePR
                    }
                )
            } else {
                emptyContent("Markdown content unavailable for this file.")
            }

        case .code:
            codeTabView(model: model, file: file)

        case .diff:
            diffTabView(model: model, file: file)

        case .history:
            historyTabView(model: model, file: file)

        case .symbols:
            symbolsTabView(model: model, file: file)
        }
    }

    // MARK: - Code Tab

    @ViewBuilder
    private func codeTabView(model: CodeMapModel, file: ModelFile) -> some View {
        if state.remoteLoadingPaths.contains(file.path) {
            loadingRemoteContent
        } else if file.binary {
            emptyContent("Binary file (\(file.cur?.bytes ?? 0) bytes) — source preview unavailable.")
        } else if file.cur?.text == nil {
            emptyContent(
                file.deleted
                    ? "File was deleted before HEAD. Inspect History or Diff to see earlier patches."
                    : "Source text omitted (file exceeds size limit)."
            )
        } else {
            let lines = cachedPath == file.path ? cachedLines : []
            let dirtySet = Set(file.cur?.dirtyLines ?? [])
            let blameLines = state.blameLines(for: file.path)
            let isBlameLoading = state.blameLoadingPaths.contains(file.path)

            VStack(spacing: 0) {
                if isBlameLoading {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(verbatim: "Loading git blame…")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(JRLColor.textMuted)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(JRLColor.bg)
                    Divider().overlay(JRLColor.borderSubtle)
                }

                ScrollViewReader { proxy in
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { idx, attrLine in
                                let lineNum = idx + 1
                                let isDirty = dirtySet.contains(lineNum)
                                let isTarget = state.selectedLineTarget == lineNum
                                let blameIdx: Int? = (blameLines != nil && idx < blameLines!.count)
                                    ? blameLines![idx]
                                    : nil
                                let prevBlameIdx: Int? = (blameLines != nil && idx > 0 && idx - 1 < blameLines!.count)
                                    ? blameLines![idx - 1]
                                    : nil

                                CodeLineRow(
                                    lineNumber: lineNum,
                                    attributedCode: attrLine,
                                    isDirty: isDirty,
                                    isHighlighted: isTarget,
                                    blameCommitIndex: blameIdx,
                                    sameBlameAsPrevious: blameIdx != nil && blameIdx == prevBlameIdx,
                                    commits: model.commits
                                ) { targetCommitIdx in
                                    state.setCommitIndex(targetCommitIdx)
                                }
                                .id(lineNum)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .background(JRLColor.bg)
                    .onChange(of: state.scrollLineTrigger) { _, _ in
                        if let line = state.selectedLineTarget {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                proxy.scrollTo(line, anchor: .center)
                            }
                        }
                    }
                    .onAppear {
                        if let line = state.selectedLineTarget {
                            proxy.scrollTo(line, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Diff Tab

    @ViewBuilder
    private func diffTabView(model: CodeMapModel, file: ModelFile) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if state.isWorkingTree {
                    workingTreeDiffView(model: model, file: file)
                } else if let event = file.events.first(where: { $0.commit == state.commitIndex }) {
                    commitPatchView(event: event)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(
                            verbatim: state.currentCommit.map {
                                "Not modified in commit \($0.short)."
                            } ?? "No diff available."
                        )
                        .font(.callout)
                        .foregroundStyle(JRLColor.textMuted)

                        if let latest = file.events.last {
                            Button("Jump to Last Touch (\(model.commits[latest.commit].short))") {
                                state.setCommitIndex(latest.commit)
                            }
                            .buttonStyle(JRLAction(fill: JRLColor.accent2))
                        }
                    }
                    .padding(16)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(JRLColor.bg)
    }

    @ViewBuilder
    private func workingTreeDiffView(model: CodeMapModel, file: ModelFile) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let cur = file.cur, cur.status != "clean" {
                let style = stateBadgeStyle(for: FileState(rawValue: cur.status) ?? .modified)
                HStack(spacing: 8) {
                    JRLBadge(text: style.label, fill: style.fill, foreground: style.fg, border: style.border)
                    Text(verbatim: cur.dirtyLines.isEmpty ? "Working tree change" : "\(cur.dirtyLines.count) modified lines in working tree")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(JRLColor.text)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)

                if !cur.dirtyLines.isEmpty, let text = cur.text {
                    let allLines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                    let sortedDirty = Array(Set(cur.dirtyLines)).sorted()

                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(sortedDirty, id: \.self) { lineNum in
                            if lineNum >= 1 && lineNum <= allLines.count {
                                Button {
                                    state.jumpToLine(lineNum)
                                } label: {
                                    HStack(spacing: 8) {
                                        Text(verbatim: "\(lineNum)")
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundStyle(JRLColor.textMuted)
                                            .frame(width: 36, alignment: .trailing)
                                        Text(verbatim: "+ \(allLines[lineNum - 1])")
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(JRLColor.focus)
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 2.5)
                                    .background(JRLColor.accent3.opacity(0.20))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: "No uncommitted changes in working tree.")
                        .font(.callout)
                        .foregroundStyle(JRLColor.textMuted)
                    if let latest = file.events.last {
                        Button("Inspect Last Commit (\(model.commits[latest.commit].short))") {
                            state.setCommitIndex(latest.commit)
                        }
                        .buttonStyle(JRLAction(fill: JRLColor.accent2))
                    }
                }
                .padding(16)
            }
        }
    }

    @ViewBuilder
    private func commitPatchView(event: FileEvent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let status = event.patch.status {
                    JRLBadge(
                        text: status.uppercased(),
                        fill: JRLColor.surface,
                        foreground: JRLColor.text,
                        border: JRLColor.border
                    )
                }
                Text(verbatim: "+\(event.add)")
                    .font(.system(.caption, design: .monospaced).weight(.bold))
                    .foregroundStyle(JRLColor.focus)
                Text(verbatim: "-\(event.del)")
                    .font(.system(.caption, design: .monospaced).weight(.bold))
                    .foregroundStyle(JRLColor.danger)
                if let old = event.patch.old, !old.isEmpty {
                    Text(verbatim: "from \(old)")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(JRLColor.textMuted)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            if let patch = event.patch.patch, !patch.isEmpty {
                let patchLines = patch.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                ScrollView(.horizontal, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(patchLines.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(patchForeground(for: line))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 1.5)
                                .background(patchBackground(for: line))
                                .textSelection(.enabled)
                        }
                    }
                }

                if event.patch.truncated == true {
                    Text(verbatim: "Patch truncated to keep map responsive.")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(JRLColor.textMuted)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                }
            } else {
                Text(verbatim: "Patch body omitted (binary or data file).")
                    .font(.caption)
                    .foregroundStyle(JRLColor.textMuted)
                    .padding(.horizontal, 12)
            }
        }
    }

    private func patchForeground(for line: String) -> Color {
        if line.hasPrefix("@@") { return JRLColor.accentText }
        if line.hasPrefix("+") { return JRLColor.focus }
        if line.hasPrefix("-") { return JRLColor.danger }
        return JRLColor.text
    }

    private func patchBackground(for line: String) -> Color {
        if line.hasPrefix("@@") { return JRLColor.surface }
        if line.hasPrefix("+") { return JRLColor.accent2.opacity(0.16) }
        if line.hasPrefix("-") { return JRLColor.danger.opacity(0.14) }
        return Color.clear
    }

    // MARK: - History Tab

    @ViewBuilder
    private func historyTabView(model: CodeMapModel, file: ModelFile) -> some View {
        if file.events.isEmpty {
            emptyContent("No commits recorded for this file in the scanned window.")
        } else {
            let activeRange = state.activeRangeDelta
            let maxRangeCommit = activeRange.map { min($0.toIndex, model.commitCount - 1) } ?? -1
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(Array(file.events.reversed().enumerated()), id: \.offset) { _, event in
                        let commit = model.commits[event.commit]
                        let isCurrent = !state.isWorkingTree && state.commitIndex == event.commit
                        let isInRange = activeRange.map { event.commit > $0.fromIndex && event.commit <= maxRangeCommit } ?? false
                        Button {
                            state.stopPlayback()
                            state.setCommitIndex(event.commit)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    JRLBadge(
                                        text: commit.short,
                                        fill: isCurrent ? JRLColor.accent : (isInRange ? JRLColor.accent2 : JRLColor.bg),
                                        foreground: (isCurrent || isInRange) ? JRLColor.onAccent : JRLColor.accentText,
                                        border: (isCurrent || isInRange) ? JRLColor.border : JRLColor.borderSubtle
                                    )
                                    if isInRange {
                                        JRLBadge(
                                            text: "IN RANGE",
                                            fill: JRLColor.bg,
                                            foreground: JRLColor.accentText,
                                            border: JRLColor.borderSubtle
                                        )
                                    }
                                    Text(verbatim: DateFormatting.shortDate(from: commit.date))
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(JRLColor.textMuted)
                                    Spacer()
                                    if event.add > 0 {
                                        Text(verbatim: "+\(event.add)")
                                            .font(.system(.caption2, design: .monospaced).weight(.semibold))
                                            .foregroundStyle(JRLColor.focus)
                                    }
                                    if event.del > 0 {
                                        Text(verbatim: "-\(event.del)")
                                            .font(.system(.caption2, design: .monospaced).weight(.semibold))
                                            .foregroundStyle(JRLColor.danger)
                                    }
                                }
                                Text(verbatim: commit.subject)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(JRLColor.text)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text(verbatim: commit.author)
                                    .font(.caption2)
                                    .foregroundStyle(JRLColor.textMuted)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                isCurrent
                                    ? JRLColor.accent.opacity(0.12)
                                    : (isInRange ? JRLColor.accent2.opacity(0.12) : JRLColor.surface),
                                in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                                    .strokeBorder(
                                        (isCurrent || isInRange) ? JRLColor.border : JRLColor.borderSubtle,
                                        lineWidth: (isCurrent || isInRange) ? 1.5 : 1
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
            }
            .background(JRLColor.bg)
        }
    }

    // MARK: - Symbols & Imports Tab

    private func symbolsTabView(model: CodeMapModel, file: ModelFile) -> some View {
        let symbols = file.cur?.symbols ?? []
        let outgoing = model.outgoingImports(for: file.path).map { model.files[$0] }
        let incoming = model.incomingImports(for: file.path).map { model.files[$0] }

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Symbols section
                VStack(alignment: .leading, spacing: 6) {
                    sectionHeading("SYMBOLS (\(symbols.count))")
                    if symbols.isEmpty {
                        Text(verbatim: "No symbols extracted for this file.")
                            .font(.caption)
                            .foregroundStyle(JRLColor.textMuted)
                    } else {
                        ForEach(symbols) { symbol in
                            Button {
                                state.jumpToLine(symbol.line)
                            } label: {
                                HStack(spacing: 8) {
                                    JRLBadge(
                                        text: symbol.kind,
                                        fill: JRLColor.bg,
                                        foreground: JRLColor.accentText,
                                        border: JRLColor.borderSubtle
                                    )
                                    Text(verbatim: symbol.parent.map { "\($0).\(symbol.name)" } ?? symbol.name)
                                        .font(.system(.caption, design: .monospaced).weight(.medium))
                                        .foregroundStyle(JRLColor.text)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    Text(verbatim: "L\(symbol.line)")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(JRLColor.textMuted)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(JRLColor.surface, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
                                .overlay(
                                    RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                                        .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Outgoing imports
                VStack(alignment: .leading, spacing: 6) {
                    sectionHeading("IMPORTS (\(outgoing.count))")
                    if outgoing.isEmpty {
                        Text(verbatim: "No internal repository imports.")
                            .font(.caption)
                            .foregroundStyle(JRLColor.textMuted)
                    } else {
                        importChipsList(files: outgoing, badgeColor: JRLColor.focus)
                    }
                }

                // Incoming imports
                VStack(alignment: .leading, spacing: 6) {
                    sectionHeading("IMPORTED BY (\(incoming.count))")
                    if incoming.isEmpty {
                        Text(verbatim: "Not imported by other files in this map.")
                            .font(.caption)
                            .foregroundStyle(JRLColor.textMuted)
                    } else {
                        importChipsList(files: incoming, badgeColor: JRLColor.accentText)
                    }
                }

                // Transitive blast radius breakdown
                let blast = model.computeBlastRadius(from: file.path, maxDepth: state.blastDepth)
                if blast.fileCount > 0 {
                    let palette = ThemePalette.palette(for: state.resolvedScheme)
                    let sortedDownstream = blast.distances.sorted { lhs, rhs in
                        if lhs.value != rhs.value { return lhs.value < rhs.value }
                        return lhs.key < rhs.key
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        sectionHeading("BLAST RADIUS (\(blast.fileCount) · DEPTH \(state.blastDepth.label.uppercased()))")
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(sortedDownstream, id: \.key) { depPath, hop in
                                Button {
                                    state.selectFile(depPath, frame: true)
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(verbatim: "H\(hop)")
                                            .font(.system(.caption2, design: .monospaced).weight(.bold))
                                            .foregroundStyle(hop >= 4 ? JRLColor.text : JRLColor.onAccent)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(
                                                palette.blastColor(forHop: hop).displayColor,
                                                in: RoundedRectangle(cornerRadius: 3)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 3)
                                                    .strokeBorder(JRLColor.border, lineWidth: 0.75)
                                            )
                                        Text(verbatim: depPath)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(JRLColor.text)
                                            .lineLimit(1)
                                            .truncationMode(.head)
                                        Spacer()
                                        Image(systemName: "scope")
                                            .font(.caption2)
                                            .foregroundStyle(JRLColor.textMuted)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(JRLColor.surface, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                                            .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(JRLColor.bg)
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(verbatim: title)
            .font(.system(.caption2, design: .monospaced).weight(.bold))
            .tracking(1.2)
            .foregroundStyle(JRLColor.accentText)
    }

    private func importChipsList(files: [ModelFile], badgeColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(files) { target in
                Button {
                    state.selectFile(target.path, frame: true)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.caption2)
                            .foregroundStyle(badgeColor)
                        Text(verbatim: target.path)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(JRLColor.text)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Spacer()
                        Image(systemName: "scope")
                            .font(.caption2)
                            .foregroundStyle(JRLColor.textMuted)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(JRLColor.surface, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                            .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var loadingRemoteContent: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(verbatim: "Loading file from GitHub…")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(JRLColor.textMuted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(JRLColor.bg)
    }

    private func emptyContent(_ message: String) -> some View {
        VStack {
            Text(verbatim: message)
                .font(.callout)
                .foregroundStyle(JRLColor.textMuted)
                .multilineTextAlignment(.center)
                .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(JRLColor.bg)
    }
}

private struct CodeLineRow: View {
    let lineNumber: Int
    let attributedCode: AttributedString
    let isDirty: Bool
    let isHighlighted: Bool
    let blameCommitIndex: Int?
    let sameBlameAsPrevious: Bool
    let commits: [CommitRecord]
    let onSelectCommit: (Int) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            // Dirty line indicator bar
            Rectangle()
                .fill(isDirty ? JRLColor.accent3 : Color.clear)
                .frame(width: 3, height: 17)

            // Blame gutter
            blameCell
                .frame(width: 64, alignment: .leading)
                .padding(.leading, 4)

            // Line number
            Text(verbatim: "\(lineNumber)")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(JRLColor.textMuted)
                .frame(width: 38, alignment: .trailing)
                .padding(.trailing, 8)

            // Syntax-highlighted code line
            Text(attributedCode)
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 16)
        }
        .padding(.vertical, 0.5)
        .background(rowBackground)
    }

    @ViewBuilder
    private var blameCell: some View {
        if let idx = blameCommitIndex, idx >= 0, idx < commits.count {
            let commit = commits[idx]
            Button {
                onSelectCommit(idx)
            } label: {
                Text(verbatim: sameBlameAsPrevious ? "·" : commit.short)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(sameBlameAsPrevious ? JRLColor.textMuted.opacity(0.4) : JRLColor.focus)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .help("\(commit.short) · \(commit.author) · \(DateFormatting.shortDate(from: commit.date))\n\(commit.subject)")
        } else if blameCommitIndex == -1 {
            Text(verbatim: "—")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(JRLColor.textMuted.opacity(0.4))
                .help("Commit outside scanned history window")
        } else {
            Text(verbatim: "")
        }
    }

    private var rowBackground: Color {
        if isHighlighted { return JRLColor.accent.opacity(0.24) }
        if isDirty { return JRLColor.accent3.opacity(0.18) }
        return Color.clear
    }
}
