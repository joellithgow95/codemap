import CodeMapCore
import CodeMapScene
import JRLDesktop
import SwiftUI
import UniformTypeIdentifiers

struct MainWorkspaceView: View {
    @Bindable var state: AppState
    @State private var isDropTargeted = false

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                FolderTreeSidebar(state: state)

                Divider().overlay(JRLColor.borderSubtle)

                centerStage

                if state.selectedFile != nil {
                    Divider().overlay(JRLColor.borderSubtle)
                    InspectorPanelView(state: state)
                }
            }

            if isDropTargeted {
                dropOverlay
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            FolderDropHandler.handle(providers: providers) { url in
                state.openDroppedFileURLs([url])
            }
        }
        .sheet(isPresented: $state.isSearchPresented) {
            FileSearchSheet(state: state)
        }
    }

    private var centerStage: some View {
        ZStack {
            if let input = state.sceneInput {
                CityRealityView(
                    input: input,
                    onSelectFile: { path in
                        state.selectFile(path)
                    },
                    onFocusFolder: { folderPath in
                        state.focusFolder(folderPath)
                    }
                )
                .ignoresSafeArea(.container, edges: .vertical)
            } else {
                JRLGrid()
            }
        }
        .overlay(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                topToolbar
                if state.showCycles {
                    cyclesFloatingPanel
                }
            }
            .padding(.top, 12)
            .padding(.horizontal, 14)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if state.activeGuide != nil {
                    HStack {
                        GuideBarView(state: state)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                }

                TimelineBarView(state: state)
                    .padding(.leading, 14)
                    .padding(.trailing, 52)
                    .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in
            handleCanvasKeyPress(press)
        }
    }

    // MARK: - Top Floating Toolbar

    private var topToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // View Modes (City / Graph / Strata)
                HStack(spacing: 3) {
                    ForEach(Array(CodeMapViewMode.allCases.enumerated()), id: \.element.id) { idx, mode in
                        JRLSegmentedChipButton(
                            title: mode.label.capitalized,
                            isActive: state.viewMode == mode,
                            activeFill: JRLColor.accent2
                        ) {
                            state.setViewMode(mode)
                        }
                        .help("\(mode.hint) (\(idx + 1))")
                    }
                }

                toolbarDivider

                // Lenses
                HStack(spacing: 3) {
                    ForEach(CodeMapLens.allCases) { lens in
                        JRLSegmentedChipButton(
                            title: lens.label.capitalized,
                            isActive: state.lens == lens,
                            activeFill: JRLColor.accent
                        ) {
                            state.lens = lens
                        }
                        .help(lens.hint)
                    }
                }

                toolbarDivider

                // Camera presets
                HStack(spacing: 3) {
                    ForEach(CameraPreset.allCases) { preset in
                        JRLSegmentedChipButton(
                            title: preset.label,
                            isActive: state.cameraPreset == preset,
                            activeFill: JRLColor.accent2
                        ) {
                            state.setCameraPreset(preset)
                        }
                    }

                    JRLIconButton(
                        systemImage: "scope",
                        help: "Frame Selection (⌥⌘F)",
                        isDisabled: state.selectedPath == nil
                    ) {
                        state.frameSelection()
                    }

                    JRLIconButton(
                        systemImage: "arrow.counterclockwise",
                        help: "Reset Camera (⌘0)"
                    ) {
                        state.resetCamera()
                    }
                }

                toolbarDivider

                // Temporal coupling bridges toggle
                JRLSegmentedChipButton(
                    title: "Bridges",
                    isActive: state.showTemporalCoupling,
                    activeFill: JRLColor.accent3
                ) {
                    state.showTemporalCoupling.toggle()
                }
                .help("Show temporal coupling (co-change) bridges for the selected file (B)")

                toolbarDivider

                // Appearance toggle
                HStack(spacing: 3) {
                    JRLSegmentedChipButton(
                        title: "Auto",
                        isActive: state.schemeMode == .system,
                        activeFill: JRLColor.accent3
                    ) { state.schemeMode = .system }

                    JRLSegmentedChipButton(
                        title: "Light",
                        isActive: state.schemeMode == .light,
                        activeFill: JRLColor.accent3
                    ) { state.schemeMode = .light }

                    JRLSegmentedChipButton(
                        title: "Dark",
                        isActive: state.schemeMode == .dark,
                        activeFill: JRLColor.accent3
                    ) { state.schemeMode = .dark }
                }

                toolbarDivider

                // Guides launcher (when the repo has .codemap/guides/*.yaml)
                if !state.guides.isEmpty {
                    Menu {
                        ForEach(state.guides) { entry in
                            Button {
                                if entry.isValid {
                                    state.startGuide(entry.id)
                                }
                            } label: {
                                Text(verbatim: "\(entry.title) (\(entry.stepCount) steps)")
                            }
                            .disabled(!entry.isValid)
                        }
                        if state.activeGuide != nil {
                            Divider()
                            Button("Close Active Guide") {
                                state.closeGuide()
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "map")
                                .font(.caption.weight(.semibold))
                            Text(verbatim: "Guides")
                                .font(.system(.caption, design: .monospaced).weight(.semibold))
                            Text(verbatim: "\(state.guides.count)")
                                .font(.system(.caption2, design: .monospaced).weight(.bold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(
                                    state.activeGuide != nil ? JRLColor.surface : JRLColor.accent,
                                    in: RoundedRectangle(cornerRadius: 3)
                                )
                                .foregroundStyle(state.activeGuide != nil ? JRLColor.text : JRLColor.onAccent)
                        }
                        .foregroundStyle(state.activeGuide != nil ? JRLColor.onAccent : JRLColor.text)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            state.activeGuide != nil ? JRLColor.accent : JRLColor.bg,
                            in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius - 1)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius - 1)
                                .strokeBorder(
                                    state.activeGuide != nil ? JRLColor.border : JRLColor.borderSubtle,
                                    lineWidth: state.activeGuide != nil ? 1.5 : 1
                                )
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Codebase walkthrough guides (.codemap/guides/)")

                    toolbarDivider
                }

                // Circular import cycles toggle
                cyclesToolbarButton

                toolbarDivider

                // Quick file search
                Button {
                    state.isSearchPresented = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                            .font(.caption.weight(.semibold))
                        Text(verbatim: "Find")
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                        Text(verbatim: "⌘F")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(JRLColor.textMuted)
                    }
                    .foregroundStyle(JRLColor.text)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius - 1))
                    .overlay(
                        RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius - 1)
                            .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("Find File (⌘F or /)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .fixedSize(horizontal: false, vertical: true)
        .jrlPanel(JRLColor.surface.opacity(0.95), depth: 2)
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(JRLColor.borderSubtle)
            .frame(width: 1, height: 18)
    }

    private var cyclesToolbarButton: some View {
        let cycles = state.importCycles
        let cycleColor = ThemePalette.palette(for: state.resolvedScheme).cycleFill.displayColor
        let hasCycles = !cycles.isEmpty
        return Button {
            state.toggleCycles()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
                    .font(.caption.weight(.semibold))
                Text(verbatim: "Cycles")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                Text(verbatim: "\(cycles.groups.count)")
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        state.showCycles
                            ? JRLColor.surface
                            : (hasCycles ? cycleColor : JRLColor.surface),
                        in: RoundedRectangle(cornerRadius: 3)
                    )
                    .foregroundStyle(
                        state.showCycles
                            ? JRLColor.text
                            : (hasCycles ? JRLColor.onAccent : JRLColor.textMuted)
                    )
            }
            .foregroundStyle(state.showCycles ? JRLColor.onAccent : JRLColor.text)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                state.showCycles ? cycleColor : JRLColor.bg,
                in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius - 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius - 1)
                    .strokeBorder(
                        state.showCycles ? JRLColor.border : JRLColor.borderSubtle,
                        lineWidth: state.showCycles ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .help(
            hasCycles
                ? "Highlight circular import cycles (\(cycles.groups.count) cycles · \(cycles.files.count) files) [C]"
                : "No circular import cycles detected [C]"
        )
    }

    private var cyclesFloatingPanel: some View {
        let cycles = state.importCycles
        let cycleColor = ThemePalette.palette(for: state.resolvedScheme).cycleFill.displayColor

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(
                    verbatim: cycles.isEmpty
                        ? "CYCLES · NONE"
                        : "CYCLES · \(cycles.groups.count) (\(cycles.files.count) FILES)"
                )
                .font(.system(.caption2, design: .monospaced).weight(.bold))
                .tracking(1.0)
                .foregroundStyle(cycleColor)

                Spacer()

                JRLIconButton(systemImage: "xmark", help: "Hide import cycles") {
                    state.showCycles = false
                }
            }

            Divider().overlay(JRLColor.borderSubtle)

            if cycles.isEmpty {
                Text(verbatim: "No circular import cycles detected.")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(JRLColor.textMuted)
                    .padding(.vertical, 4)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(cycles.groups.enumerated()), id: \.offset) { idx, group in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(
                                    verbatim: group.count == 1
                                        ? "SELF-LOOP #\(idx + 1)"
                                        : "CYCLE #\(idx + 1) · \(group.count) files"
                                )
                                .font(.system(.caption2, design: .monospaced).weight(.bold))
                                .foregroundStyle(cycleColor)

                                ForEach(group, id: \.self) { path in
                                    let isSelected = state.selectedPath == path
                                    Button {
                                        state.selectFile(path, frame: true)
                                    } label: {
                                        HStack(spacing: 6) {
                                            Rectangle()
                                                .fill(cycleColor)
                                                .frame(width: 6, height: 6)
                                                .overlay(Rectangle().strokeBorder(JRLColor.border, lineWidth: 0.6))
                                            Text(verbatim: path)
                                                .font(.system(.caption, design: .monospaced))
                                                .foregroundStyle(JRLColor.text)
                                                .lineLimit(1)
                                                .truncationMode(.head)
                                            Spacer()
                                        }
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(
                                            isSelected ? JRLColor.accent.opacity(0.18) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 3)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 200)
            }
        }
        .padding(10)
        .frame(width: 290, alignment: .leading)
        .jrlPanel(JRLColor.surface.opacity(0.96), depth: 2, border: cycleColor)
    }

    private var dropOverlay: some View {
        ZStack {
            JRLColor.bg.opacity(0.65)
                .ignoresSafeArea()
            VStack(spacing: 10) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.largeTitle)
                    .foregroundStyle(JRLColor.focus)
                Text(verbatim: "Drop folder to open repository")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(JRLColor.text)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .jrlPanel(JRLColor.surface, depth: 3, border: JRLColor.focus)
        }
        .allowsHitTesting(false)
    }

    private func handleCanvasKeyPress(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isEmpty else { return .ignored }
        switch press.characters {
        case "1":
            state.setViewMode(.city)
            return .handled
        case "2":
            state.setViewMode(.graph)
            return .handled
        case "3":
            state.setViewMode(.strata)
            return .handled
        case "5":
            state.lens = .ownership
            return .handled
        case "6":
            state.lens = .busFactor
            return .handled
        case "l", "L":
            state.cycleLens()
            return .handled
        case "b", "B":
            state.showTemporalCoupling.toggle()
            return .handled
        case "c", "C":
            state.toggleCycles()
            return .handled
        case "p", "P":
            state.toggleCompareBase()
            return .handled
        case "/":
            state.isSearchPresented = true
            return .handled
        case "[":
            if state.activeGuide != nil {
                state.stepGuide(-1)
                return .handled
            }
            return .ignored
        case "]":
            if state.activeGuide != nil {
                state.stepGuide(1)
                return .handled
            }
            return .ignored
        default:
            return .ignored
        }
    }
}
