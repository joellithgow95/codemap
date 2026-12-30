import Foundation
import SwiftUI
import RealityKit
import simd
import CodeMapCore

/// RealityKit 3D Architectural Maquette view for CodeMap.
public struct CityRealityView: View {
    private let input: CitySceneInput
    private let onSelectFile: (String?) -> Void
    private let onFocusFolder: (String) -> Void

    @State private var controller = CitySceneController()
    #if !os(macOS)
    @State private var activeModifiers: EventModifiers = []
    @State private var lastDragTranslation: CGSize?
    @State private var lastMagnification: CGFloat = 1.0
    #endif

    public init(
        input: CitySceneInput,
        onSelectFile: @escaping (String?) -> Void,
        onFocusFolder: @escaping (String) -> Void
    ) {
        self.input = input
        self.onSelectFile = onSelectFile
        self.onFocusFolder = onFocusFolder
    }

    private var palette: ScenePalette {
        ThemePalette.palette(for: input.scheme)
    }

    public var body: some View {
        GeometryReader { proxy in
            ZStack {
                palette.bg.swiftUIColor
                    .ignoresSafeArea()

                realityCanvas
                    .frame(width: proxy.size.width, height: proxy.size.height)

                interactionLayer
                    .frame(width: proxy.size.width, height: proxy.size.height)

                ProjectedLabelsOverlay(
                    labels: controller.projectedLabels,
                    scheme: input.scheme,
                    onFocusFolder: onFocusFolder
                )
                .frame(width: proxy.size.width, height: proxy.size.height)

                if let hovered = controller.hoveredInfo {
                    HoverTooltipOverlay(
                        info: hovered,
                        viewMode: input.viewMode,
                        scheme: input.scheme,
                        viewportSize: proxy.size
                    )
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    .allowsHitTesting(false)
                }

                zoomControlsOverlay
            }
            .onAppear {
                controller.updateViewportSize(proxy.size)
                controller.apply(input: input)
            }
            .onChange(of: proxy.size) { _, newSize in
                controller.updateViewportSize(newSize)
            }
            .onChange(of: input) { _, newInput in
                controller.apply(input: newInput)
            }
            .onDisappear {
                controller.tearDown()
            }
        }
    }

    private var realityCanvas: some View {
        let sceneController = controller
        let initialInput = input

        return RealityView { [sceneController, initialInput] content in
            #if os(macOS)
            content.camera = .virtual
            content.renderingEffects.motionBlur = .disabled
            content.renderingEffects.depthOfField = .disabled
            content.renderingEffects.cameraGrain = .disabled
            content.renderingEffects.dynamicRange = .standard
            #endif
            if sceneController.rootEntity.parent == nil {
                content.add(sceneController.rootEntity)
            }
            sceneController.apply(input: initialInput)
        } update: { _ in
            // Incremental updates are driven cleanly via onChange(of: input) to avoid
            // redundant RealityView body passes during gesture interaction.
        }
        .allowsHitTesting(false)
    }

    /// Platform-appropriate pointer/gesture catcher directly above RealityView.
    /// On macOS, uses `MacSceneInputOverlay` for native scroll-wheel zoom, right-drag pan,
    /// zero-lag hover, and clean single/double click vs orbit disambiguation.
    @ViewBuilder
    private var interactionLayer: some View {
        #if os(macOS)
        MacSceneInputOverlay(
            onHover: { location in
                controller.handleHover(at: location)
            },
            onClick: { location in
                if let fileIndex = controller.hitTestFileIndex(at: location),
                   fileIndex >= 0,
                   fileIndex < input.model.files.count
                {
                    onSelectFile(input.model.files[fileIndex].path)
                } else {
                    onSelectFile(nil)
                }
            },
            onDoubleClick: { location in
                guard let fileIndex = controller.hitTestFileIndex(at: location),
                      fileIndex >= 0,
                      fileIndex < input.model.files.count
                else { return }
                let file = input.model.files[fileIndex]
                if input.viewMode == .graph {
                    onSelectFile(file.path)
                    controller.frameFile(atIndex: fileIndex)
                } else {
                    onFocusFolder(file.dir)
                }
            },
            onOrbit: { dx, dy in
                controller.handleOrbit(deltaX: dx, deltaY: dy)
            },
            onPan: { dx, dy in
                controller.handlePan(deltaX: dx, deltaY: dy)
            },
            onZoom: { factor in
                controller.handleZoom(factor: factor)
            }
        )
        #else
        Color.clear
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case let .active(location):
                    guard lastDragTranslation == nil else { return }
                    controller.handleHover(at: location)
                case .ended:
                    controller.clearHover()
                }
            }
            .onTapGesture(count: 2) { location in
                guard let fileIndex = controller.hitTestFileIndex(at: location),
                      fileIndex >= 0,
                      fileIndex < input.model.files.count
                else { return }
                let file = input.model.files[fileIndex]
                onFocusFolder(file.dir)
            }
            .onTapGesture(count: 1) { location in
                if let fileIndex = controller.hitTestFileIndex(at: location),
                   fileIndex >= 0,
                   fileIndex < input.model.files.count
                {
                    let file = input.model.files[fileIndex]
                    onSelectFile(file.path)
                } else {
                    onSelectFile(nil)
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        controller.clearHover()
                        let prev = lastDragTranslation ?? .zero
                        let dx = Float(value.translation.width - prev.width)
                        let dy = Float(value.translation.height - prev.height)
                        lastDragTranslation = value.translation

                        let isPan = activeModifiers.contains(.shift) || activeModifiers.contains(.option)
                        if isPan {
                            controller.handlePan(deltaX: dx, deltaY: dy)
                        } else {
                            controller.handleOrbit(deltaX: dx, deltaY: dy)
                        }
                    }
                    .onEnded { _ in
                        lastDragTranslation = nil
                    }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        controller.clearHover()
                        let delta = value.magnification / max(0.01, lastMagnification)
                        lastMagnification = value.magnification
                        controller.handleZoom(factor: Float(delta))
                    }
                    .onEnded { _ in
                        lastMagnification = 1.0
                    }
            )
        #endif
    }

    private var zoomControlsOverlay: some View {
        VStack(spacing: 4) {
            zoomButton(systemImage: "plus", accessibilityLabel: "Zoom in") {
                controller.handleZoom(factor: 1.24)
            }
            zoomButton(systemImage: "minus", accessibilityLabel: "Zoom out") {
                controller.handleZoom(factor: 1.0 / 1.24)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }

    private func zoomButton(
        systemImage: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        let isDark = input.scheme == .dark
        let bg = isDark ? Color(white: 0.12, opacity: 0.92) : Color(white: 1.0, opacity: 0.94)
        let fg = isDark ? Color(white: 0.95) : Color(white: 0.08)
        let border = isDark ? Color(white: 0.34) : Color(white: 0.12)

        return Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(fg)
                .frame(width: 26, height: 26)
                .background(bg)
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(border, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

// MARK: - Projected Labels Overlay

private struct ProjectedPinLayoutValueKey: LayoutValueKey {
    static let defaultValue: CGPoint = .zero
}

/// Places each projected label at its exact center `(x, y)` without expanding any child's
/// hit-testing frame to the full viewport (unlike `.position()` inside a `ZStack`).
private struct ProjectedPinLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            let point = subview[ProjectedPinLayoutValueKey.self]
            subview.place(
                at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                anchor: .center,
                proposal: .unspecified
            )
        }
    }
}

private struct DistrictLabelButton: View {
    let text: String
    let path: String
    let isFocused: Bool
    let scheme: ResolvedScheme
    let onFocusFolder: (String) -> Void

    @State private var isHovered = false

    private var palette: ScenePalette {
        ThemePalette.palette(for: scheme)
    }

    var body: some View {
        Button {
            onFocusFolder(path)
        } label: {
            Text(verbatim: text)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .foregroundStyle(foregroundColor)
                .background(backgroundColor, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: isHovered || isFocused ? 1.5 : 1)
                )
                .background(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(shadowColor)
                        .offset(x: isHovered ? 2 : 0, y: isHovered ? 2 : 0)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help("Focus folder \(path)")
    }

    private var foregroundColor: Color {
        if isFocused || isHovered {
            return scheme == .dark ? Color(white: 0.06) : Color(white: 0.06)
        }
        return scheme == .dark ? Color(white: 0.94) : Color(white: 0.08)
    }

    private var backgroundColor: Color {
        if isFocused {
            return palette.districtFocus.swiftUIColor
        }
        if isHovered {
            return palette.beam.swiftUIColor
        }
        return scheme == .dark ? Color(white: 0.11, opacity: 0.90) : Color(white: 0.99, opacity: 0.94)
    }

    private var borderColor: Color {
        if isFocused || isHovered {
            return scheme == .dark ? Color.white : Color.black
        }
        return palette.districtTop.swiftUIColor.opacity(scheme == .dark ? 0.85 : 0.78)
    }

    private var shadowColor: Color {
        scheme == .dark ? palette.beam.swiftUIColor : Color.black
    }
}

private struct ProjectedLabelsOverlay: View {
    let labels: [ProjectedSceneLabel]
    let scheme: ResolvedScheme
    let onFocusFolder: (String) -> Void

    private var palette: ScenePalette {
        ThemePalette.palette(for: scheme)
    }

    var body: some View {
        ProjectedPinLayout {
            ForEach(labels) { item in
                switch item.kind {
                case let .district(path, isFocused, _):
                    DistrictLabelButton(
                        text: item.text,
                        path: path,
                        isFocused: isFocused,
                        scheme: scheme,
                        onFocusFolder: onFocusFolder
                    )
                    .layoutValue(key: ProjectedPinLayoutValueKey.self, value: item.position)

                case .selectedFile:
                    Text(verbatim: item.text)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .foregroundStyle(Color(white: 0.06))
                        .background(palette.beam.swiftUIColor, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(scheme == .dark ? Color.white : Color.black, lineWidth: 1.5)
                        )
                        .allowsHitTesting(false)
                        .layoutValue(key: ProjectedPinLayoutValueKey.self, value: item.position)

                case .spotlitFile:
                    Text(verbatim: item.text)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .foregroundStyle(scheme == .dark ? Color(white: 0.96) : Color(white: 0.08))
                        .background(
                            scheme == .dark ? Color(white: 0.14, opacity: 0.92) : Color(white: 1.0, opacity: 0.94),
                            in: RoundedRectangle(cornerRadius: 3, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(palette.arcOut.swiftUIColor, lineWidth: 1)
                        )
                        .allowsHitTesting(false)
                        .layoutValue(key: ProjectedPinLayoutValueKey.self, value: item.position)
                }
            }
        }
    }
}

// MARK: - Hover Tooltip Overlay

private struct HoverTooltipOverlay: View {
    let info: HoveredTowerInfo
    let viewMode: CodeMapViewMode
    let scheme: ResolvedScheme
    let viewportSize: CGSize

    private var palette: ScenePalette {
        ThemePalette.palette(for: scheme)
    }

    var body: some View {
        let isDark = scheme == .dark
        let bg = isDark ? Color(white: 0.11, opacity: 0.96) : Color(white: 1.0, opacity: 0.97)
        let fg = isDark ? Color(white: 0.96) : Color(white: 0.07)
        let muted = isDark ? Color(white: 0.62) : Color(white: 0.36)
        let border = isDark ? Color(white: 0.94) : Color(white: 0.07)
        let shadow = isDark ? palette.beam.swiftUIColor : Color(white: 0.07)
        let swatchColor: Color = info.deltaStatus.map { palette.deltaColor(for: $0).swiftUIColor }
            ?? palette.stateColor(for: info.state).swiftUIColor
        let statusLabel: String = info.deltaStatus?.rawValue.uppercased()
            ?? info.state.rawValue.uppercased()

        let tooltipWidth: CGFloat = 270
        let tooltipHeight: CGFloat = 68
        let offsetX: CGFloat = (info.screenPoint.x + 16 + tooltipWidth > viewportSize.width - 12)
            ? -(tooltipWidth + 14)
            : 16
        let offsetY: CGFloat = (info.screenPoint.y + 14 + tooltipHeight > viewportSize.height - 84)
            ? -(tooltipHeight + 12)
            : 14
        let clampedX = max(12, min(viewportSize.width - tooltipWidth - 12, info.screenPoint.x + offsetX))
        let clampedY = max(62, min(viewportSize.height - tooltipHeight - 16, info.screenPoint.y + offsetY))

        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: info.path)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(fg)
                .lineLimit(1)
                .truncationMode(.middle)

            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(info.deltaStatus == .deleted ? Color.clear : swatchColor)
                        .frame(width: 8, height: 8)
                        .overlay(
                            RoundedRectangle(cornerRadius: 1.5)
                                .strokeBorder(info.deltaStatus == .deleted ? swatchColor : border, lineWidth: info.deltaStatus == .deleted ? 1.4 : 0.8)
                        )
                    Text(verbatim: statusLabel)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(fg)
                }

                Text(verbatim: info.lang)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(muted)

                if let locA = info.locA, let deltaLoc = info.deltaLoc {
                    let sign = deltaLoc > 0 ? "+\(deltaLoc)" : (deltaLoc < 0 ? "-\(abs(deltaLoc))" : "±0")
                    Text(verbatim: "\(locA)→\(info.loc) (\(sign))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(muted)
                } else {
                    Text(verbatim: "\(info.loc) loc")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(muted)
                }

                if let touches = info.touchingCommitCount {
                    if touches > 0 {
                        Text(verbatim: "\(touches)c")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(muted)
                    }
                } else if info.commitCount > 0 {
                    Text(verbatim: "\(info.commitCount)c")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(muted)
                }
            }

            if let ownershipLine = info.ownershipLine {
                Text(verbatim: ownershipLine)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ownershipLine.contains("EXPOSED") ? palette.offboardingExposed.swiftUIColor : fg)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Text(
                verbatim: viewMode == .graph
                    ? "Click to inspect · Double-click to frame node"
                    : "Click to inspect · Double-click to focus folder"
            )
                .font(.system(size: 9.5))
                .foregroundStyle(muted)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(width: tooltipWidth, alignment: .leading)
        .background(bg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(border, lineWidth: 1.5)
        )
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(shadow)
                .offset(x: 3, y: 3)
        )
        .offset(x: clampedX, y: clampedY)
    }
}
