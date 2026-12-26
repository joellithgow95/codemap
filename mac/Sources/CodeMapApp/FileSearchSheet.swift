import CodeMapCore
import JRLDesktop
import SwiftUI

struct FileSearchSheet: View {
    @Bindable var state: AppState
    @FocusState private var isSearchFieldFocused: Bool

    var body: some View {
        let results = matchedFiles()

        VStack(spacing: 0) {
            // Search input header
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(JRLColor.accentText)

                TextField("Find file by name or path…", text: $state.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(.body, design: .monospaced))
                    .focused($isSearchFieldFocused)
                    .onSubmit {
                        if let first = results.first {
                            pick(first)
                        }
                    }

                if !state.searchQuery.isEmpty {
                    Button {
                        state.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(JRLColor.textMuted)
                    }
                    .buttonStyle(.plain)
                }

                Button("Esc") {
                    dismiss()
                }
                .buttonStyle(.plain)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(JRLColor.textMuted)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                )
            }
            .padding(14)
            .background(JRLColor.surface)

            Divider().overlay(JRLColor.border)

            if results.isEmpty {
                VStack(spacing: 6) {
                    Text(verbatim: "No matching files")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(JRLColor.textMuted)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
                .background(JRLColor.bg)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        let palette = ThemePalette.palette(for: state.resolvedScheme)
                        ForEach(results) { file in
                            let langColor = palette.langColor(for: file.lang).displayColor
                            Button {
                                pick(file)
                            } label: {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(langColor)
                                        .overlay(Circle().strokeBorder(JRLColor.border.opacity(0.6), lineWidth: 0.75))
                                        .frame(width: 8, height: 8)

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(verbatim: file.name)
                                            .font(.system(.callout, design: .monospaced).weight(.semibold))
                                            .foregroundStyle(JRLColor.text)
                                        if !file.dir.isEmpty {
                                            Text(verbatim: file.dir)
                                                .font(.system(.caption2, design: .monospaced))
                                                .foregroundStyle(JRLColor.textMuted)
                                                .lineLimit(1)
                                                .truncationMode(.head)
                                        }
                                    }

                                    Spacer()

                                    Text(verbatim: "\(file.maxLoc) LOC")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(JRLColor.textMuted)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(
                                    JRLColor.surface,
                                    in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                                        .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                }
                .background(JRLColor.bg)
            }
        }
        .frame(width: 540, height: 420)
        .onAppear {
            isSearchFieldFocused = true
        }
        .onExitCommand {
            dismiss()
        }
    }

    private func matchedFiles() -> [ModelFile] {
        guard let model = state.model else { return [] }
        let query = state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty {
            return Array(model.files.prefix(60))
        }

        let scored: [(ModelFile, Int)] = model.files.compactMap { file in
            let lowerName = file.name.lowercased()
            let lowerPath = file.path.lowercased()
            if lowerName == query { return (file, 0) }
            if lowerName.hasPrefix(query) { return (file, 1) }
            if lowerName.contains(query) { return (file, 2) }
            if lowerPath.contains(query) { return (file, 3) }
            return nil
        }

        return scored
            .sorted { a, b in
                if a.1 != b.1 { return a.1 < b.1 }
                return a.0.path < b.0.path
            }
            .prefix(60)
            .map(\.0)
    }

    private func pick(_ file: ModelFile) {
        state.selectFile(file.path, frame: true)
        dismiss()
    }

    private func dismiss() {
        state.isSearchPresented = false
        state.searchQuery = ""
    }
}
