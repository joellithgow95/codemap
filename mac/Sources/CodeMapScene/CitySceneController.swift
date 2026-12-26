import Foundation
import SwiftUI
import RealityKit
import simd
import CodeMapCore

/// A 2D screen-space label projected from a 3D district or tower anchor.
struct ProjectedSceneLabel: Identifiable, Equatable {
    enum Kind: Equatable {
        case district(path: String, isFocused: Bool, depth: Int)
        case selectedFile(path: String)
        case spotlitFile(path: String)
    }

    let id: String
    let text: String
    let position: CGPoint
    let kind: Kind
}

/// Live hover state for a tower under the pointer.
struct HoveredTowerInfo: Equatable {
    let fileIndex: Int
    let path: String
    let lang: String
    let loc: Int
    let state: FileState
    let commitCount: Int
    let screenPoint: CGPoint
}

/// Manages the RealityKit entity graph, incremental visual updates, studio lighting,
/// selection pins/arcs, camera rig, and 2D projected label overlay for `CityRealityView`.
@MainActor
@Observable
final class CitySceneController {
    private static let largeRepoEdgeThreshold = 1200
    private static let ghostOpacity: Float = 0.18
    private static let spotlightDimOpacity: Float = 0.28

    // MARK: - Scene Hierarchy

    let rootEntity = Entity()
    let cameraEntity = PerspectiveCamera()
    let cameraRig = CameraRig()

    private let lightsRoot = Entity()
    private let keyLightEntity = DirectionalLight()
    private let fillLightEntity = DirectionalLight()
    private let bounceLightEntity = DirectionalLight()

    private let floorRoot = Entity()
    private var majorGridEntity: ModelEntity?
    private var minorGridEntity: ModelEntity?

    private let districtsRoot = Entity()
    private var topDistrictsEntity: ModelEntity?
    private var subDistrictsEntity: ModelEntity?
    private var focusedDistrictEntity: ModelEntity?

    private let towersRoot = Entity()
    private let selectionRoot = Entity()
    private var beamEntity: ModelEntity?
    private var outgoingArcsEntity: ModelEntity?
    private var incomingArcsEntity: ModelEntity?

    // Shared static unit geometry + material cache
    private let unitBoxMesh: MeshResource
    private let unitEdgeMesh: MeshResource
    private let selectionBeamMesh: MeshResource
    private let materials = SceneMaterialCache()

    // Per-file tower slots
    private struct TowerSlot {
        let fileIndex: Int
        let container: Entity
        let fillEntity: ModelEntity
        var edgeEntity: ModelEntity?
        var worldCenter: SIMD3<Float>
        var footprintW: Float
        var footprintD: Float
        var renderedHeight: Float
        var exists: Bool
        var normalEdgeColor: CodeMapCore.RGBColor
        var normalEdgeOpacity: Float
        var normalEdgeVisible: Bool
    }

    private var towerSlots: [TowerSlot] = []

    // Change tracking to keep updates incremental
    private var lastInput: CitySceneInput?
    private var builtRepoKey: String?
    private var builtFileCount: Int = -1
    private var builtCitySize: Float = -1
    private var currentFocusLayout: FocusLayout?
    private var viewportSize: CGSize = CGSize(width: 960, height: 640)
    private var tweenTask: Task<Void, Never>?

    // Observable 2D overlay state
    private(set) var projectedLabels: [ProjectedSceneLabel] = []
    private(set) var hoveredInfo: HoveredTowerInfo?
    private var hoveredFileIndex: Int?

    init() {
        self.unitBoxMesh = ProceduralMeshes.makeUnitBox()
        self.unitEdgeMesh = ProceduralMeshes.makeUnitBoxEdgeFrame()
        self.selectionBeamMesh = ProceduralMeshes.makeSelectionBeam()

        rootEntity.name = "CodeMapSceneRoot"
        lightsRoot.name = "StudioLights"
        floorRoot.name = "DraftingFloor"
        districtsRoot.name = "DistrictBorders"
        towersRoot.name = "CityTowers"
        selectionRoot.name = "SelectionOverlay"

        rootEntity.addChild(cameraEntity)
        rootEntity.addChild(lightsRoot)
        rootEntity.addChild(floorRoot)
        rootEntity.addChild(districtsRoot)
        rootEntity.addChild(towersRoot)
        rootEntity.addChild(selectionRoot)

        setupStudioLights()
        setupSelectionEntities()
    }

    func tearDown() {
        tweenTask?.cancel()
        tweenTask = nil
        cameraRig.cancelTween()
    }

    // MARK: - Viewport & Camera Interaction

    func updateViewportSize(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        if abs(size.width - viewportSize.width) > 0.5 || abs(size.height - viewportSize.height) > 0.5 {
            viewportSize = size
            refreshProjectedLabels()
        }
    }

    func handleOrbit(deltaX: Float, deltaY: Float) {
        stopCameraTween()
        cameraRig.orbit(deltaX: deltaX, deltaY: deltaY)
        applyCameraTransform()
        refreshProjectedLabels()
    }

    func handlePan(deltaX: Float, deltaY: Float) {
        stopCameraTween()
        cameraRig.pan(deltaX: deltaX, deltaY: deltaY, viewportHeight: Float(viewportSize.height))
        applyCameraTransform()
        refreshProjectedLabels()
    }

    func handleZoom(factor: Float) {
        stopCameraTween()
        cameraRig.zoom(byFactor: factor)
        applyCameraTransform()
        refreshProjectedLabels()
    }

    func resolveFileIndex(from entity: Entity) -> Int? {
        var current: Entity? = entity
        while let node = current {
            if node.name.hasPrefix("file:"),
               let idx = Int(node.name.dropFirst(5))
            {
                return idx
            }
            current = node.parent
        }
        return nil
    }

    /// Analytical ray-AABB picking against all visible tower boxes.
    /// Deterministic across macOS `.virtual` cameras and fast even on multi-thousand-file repos.
    func hitTestFileIndex(at screenPoint: CGPoint) -> Int? {
        guard let ray = cameraRig.ray(at: screenPoint, viewportSize: viewportSize) else {
            return nil
        }

        let invDir = SIMD3<Float>(
            abs(ray.direction.x) > 1e-7 ? 1.0 / ray.direction.x : .greatestFiniteMagnitude,
            abs(ray.direction.y) > 1e-7 ? 1.0 / ray.direction.y : .greatestFiniteMagnitude,
            abs(ray.direction.z) > 1e-7 ? 1.0 / ray.direction.z : .greatestFiniteMagnitude
        )

        var bestIndex: Int?
        var bestT: Float = .greatestFiniteMagnitude

        for slot in towerSlots where slot.exists && slot.renderedHeight > 0.01 {
            let halfW = slot.footprintW * 0.5
            let halfD = slot.footprintD * 0.5
            let boxMin = SIMD3<Float>(slot.worldCenter.x - halfW, 0.0, slot.worldCenter.z - halfD)
            let boxMax = SIMD3<Float>(slot.worldCenter.x + halfW, slot.renderedHeight, slot.worldCenter.z + halfD)

            let t1 = (boxMin - ray.origin) * invDir
            let t2 = (boxMax - ray.origin) * invDir
            let tNearVec = simd_min(t1, t2)
            let tFarVec = simd_max(t1, t2)

            let tNear = max(max(tNearVec.x, tNearVec.y), tNearVec.z)
            let tFar = min(min(tFarVec.x, tFarVec.y), tFarVec.z)

            guard tFar >= max(tNear, 0.0) else { continue }
            let hitT = tNear >= 0.0 ? tNear : tFar
            if hitT < bestT {
                bestT = hitT
                bestIndex = slot.fileIndex
            }
        }

        return bestIndex
    }

    func handleHover(at screenPoint: CGPoint?) {
        guard let screenPoint,
              let input = lastInput
        else {
            clearHover()
            return
        }

        guard let hitIndex = hitTestFileIndex(at: screenPoint),
              hitIndex >= 0,
              hitIndex < input.model.files.count
        else {
            clearHover()
            return
        }

        if hoveredFileIndex != hitIndex {
            restoreHoveredEdge()
            hoveredFileIndex = hitIndex
            applyHoverEdge(forFileIndex: hitIndex, scheme: input.scheme)
        }

        let file = input.model.files[hitIndex]
        let k = max(0, min(input.commitIndex, input.model.commitCount))
        let state = input.model.stateAt(fileIndex: hitIndex, commit: k)
        let loc = input.model.locAt(fileIndex: hitIndex, commit: k)
        hoveredInfo = HoveredTowerInfo(
            fileIndex: hitIndex,
            path: file.path,
            lang: file.lang,
            loc: loc,
            state: state,
            commitCount: file.events.count,
            screenPoint: screenPoint
        )
    }

    func clearHover() {
        if hoveredFileIndex != nil {
            restoreHoveredEdge()
            hoveredFileIndex = nil
        }
        if hoveredInfo != nil {
            hoveredInfo = nil
        }
    }

    private func applyHoverEdge(forFileIndex fileIndex: Int, scheme: ResolvedScheme) {
        guard let slotIdx = slotIndex(forFileIndex: fileIndex) else { return }
        let palette = ThemePalette.palette(for: scheme)
        let edgeEntity: ModelEntity
        if let existing = towerSlots[slotIdx].edgeEntity {
            edgeEntity = existing
            edgeEntity.isEnabled = true
        } else {
            let created = ModelEntity(mesh: unitEdgeMesh, materials: [])
            created.name = "edge:\(fileIndex)"
            towerSlots[slotIdx].container.addChild(created)
            towerSlots[slotIdx].edgeEntity = created
            edgeEntity = created
        }
        edgeEntity.model?.materials = [
            materials.unlit(color: palette.beam, opacity: 1.0, doubleSided: false)
        ]
    }

    private func restoreHoveredEdge() {
        guard let fileIndex = hoveredFileIndex,
              let slotIdx = slotIndex(forFileIndex: fileIndex)
        else { return }
        let slot = towerSlots[slotIdx]
        if slot.normalEdgeVisible {
            slot.edgeEntity?.isEnabled = true
            slot.edgeEntity?.model?.materials = [
                materials.unlit(color: slot.normalEdgeColor, opacity: slot.normalEdgeOpacity, doubleSided: false)
            ]
        } else {
            slot.edgeEntity?.isEnabled = false
        }
    }

    private func slotIndex(forFileIndex index: Int) -> Int? {
        if index >= 0, index < towerSlots.count, towerSlots[index].fileIndex == index {
            return index
        }
        return towerSlots.firstIndex { $0.fileIndex == index }
    }

    // MARK: - Main Input Synchronization

    func apply(input: CitySceneInput) {
        let previous = lastInput
        let palette = ThemePalette.palette(for: input.scheme)

        let repoKey = "\(input.model.document.repo)|\(input.model.document.head)|\(input.model.files.count)|\(input.layout.size)"
        let needsGeometryRebuild = builtRepoKey != repoKey
            || builtFileCount != input.model.files.count
            || abs(builtCitySize - input.layout.size) > 0.01

        let schemeChanged = previous?.scheme != input.scheme
        let focusChanged = needsGeometryRebuild || previous?.focusPath != input.focusPath
        let commitOrVisualChanged = needsGeometryRebuild
            || schemeChanged
            || focusChanged
            || previous?.commitIndex != input.commitIndex
            || previous?.lens != input.lens
            || previous?.selectedPath != input.selectedPath
            || previous?.spotlightPaths != input.spotlightPaths

        let presetChanged = previous != nil && previous?.cameraPreset != input.cameraPreset
        let resetTriggered = previous != nil && previous?.cameraResetTrigger != input.cameraResetTrigger
        let frameSelectionTriggered = previous != nil && previous?.frameSelectionTrigger != input.frameSelectionTrigger

        cameraRig.updateCitySize(input.layout.size)

        if needsGeometryRebuild {
            clearHover()
            rebuildFloor(citySize: input.layout.size, palette: palette)
            rebuildTowers(model: input.model, layout: input.layout)
            builtRepoKey = repoKey
            builtFileCount = input.model.files.count
            builtCitySize = input.layout.size
        } else if schemeChanged {
            updateFloorMaterials(palette: palette)
        }

        if needsGeometryRebuild || schemeChanged {
            updateStudioLights(palette: palette)
        }

        if focusChanged {
            currentFocusLayout = input.layout.computeFocusOffsets(
                model: input.model,
                focusPath: input.focusPath
            )
        }

        if focusChanged || schemeChanged {
            rebuildDistrictOutlines(input: input, palette: palette)
        }

        if commitOrVisualChanged {
            updateTowers(input: input, palette: palette, animate: !needsGeometryRebuild)
            updateSelectionAndArcs(input: input, palette: palette)
        }

        // Camera transitions
        if needsGeometryRebuild {
            cameraRig.snapToFitCity(
                citySize: input.layout.size,
                preset: input.cameraPreset,
                viewportSize: viewportSize
            )
            applyCameraTransform()
        } else if resetTriggered {
            frameWholeCity(input: input, preset: input.cameraPreset)
        } else if frameSelectionTriggered {
            frameSelectionOrFocus(input: input)
        } else if presetChanged {
            cameraRig.animateToPreset(input.cameraPreset, viewportSize: viewportSize)
            startCameraTweenIfNeeded()
        } else if focusChanged && previous != nil {
            frameFocusChange(input: input)
        }

        lastInput = input
        refreshProjectedLabels()
    }

    // MARK: - Studio Lighting Rig

    private func setupStudioLights() {
        // Warm architectural key light from (1.0, 1.8, 1.1)
        keyLightEntity.name = "KeyLight"
        keyLightEntity.position = SIMD3<Float>(1.0, 1.8, 1.1) * 40.0
        keyLightEntity.look(at: .zero, from: keyLightEntity.position, relativeTo: nil)
        lightsRoot.addChild(keyLightEntity)

        // Soft cool fill light from (-1.0, 0.8, -0.8)
        fillLightEntity.name = "FillLight"
        fillLightEntity.position = SIMD3<Float>(-1.0, 0.8, -0.8) * 40.0
        fillLightEntity.look(at: .zero, from: fillLightEntity.position, relativeTo: nil)
        lightsRoot.addChild(fillLightEntity)

        // Subtle overhead/bounce fill so shadowed sides stay legible without bloom
        bounceLightEntity.name = "BounceLight"
        bounceLightEntity.position = SIMD3<Float>(-0.35, 1.4, 0.9) * 35.0
        bounceLightEntity.look(at: .zero, from: bounceLightEntity.position, relativeTo: nil)
        lightsRoot.addChild(bounceLightEntity)
    }

    private func updateStudioLights(palette: ScenePalette) {
        // RealityKit directional intensities are in lux (default ~2145).
        // Tuned so matte Lambert-like blocks show crisp top-vs-side plane contrast with zero bloom.
        let warmKey = CodeMapCore.RGBColor(
            r: min(1.0, palette.keyLight.r * 1.0),
            g: min(1.0, palette.keyLight.g * 0.985),
            b: min(1.0, palette.keyLight.b * 0.96)
        )
        keyLightEntity.light = DirectionalLightComponent(
            color: warmKey.lightColor(),
            intensity: 2400.0 * palette.keyIntensity
        )
        fillLightEntity.light = DirectionalLightComponent(
            color: palette.fillLight.lightColor(),
            intensity: 1450.0 * palette.fillIntensity
        )
        bounceLightEntity.light = DirectionalLightComponent(
            color: palette.hemiGround.lightColor(),
            intensity: 620.0 * palette.hemiIntensity
        )
    }

    // MARK: - Drafting Grid Floor

    private func rebuildFloor(citySize: Float, palette: ScenePalette) {
        floorRoot.children.removeAll()
        let grids = ProceduralMeshes.makeDraftingGrid(citySize: citySize)

        let majorMat = materials.unlit(color: palette.gridMajor, opacity: palette.gridOpacity)
        let minorMat = materials.unlit(color: palette.gridMinor, opacity: palette.gridOpacity)

        let major = ModelEntity(mesh: grids.major, materials: [majorMat])
        major.name = "DraftingGridMajor"
        major.position = SIMD3<Float>(0, -0.02, 0)

        let minor = ModelEntity(mesh: grids.minor, materials: [minorMat])
        minor.name = "DraftingGridMinor"
        minor.position = SIMD3<Float>(0, -0.02, 0)

        floorRoot.addChild(minor)
        floorRoot.addChild(major)
        majorGridEntity = major
        minorGridEntity = minor
    }

    private func updateFloorMaterials(palette: ScenePalette) {
        let majorMat = materials.unlit(color: palette.gridMajor, opacity: palette.gridOpacity)
        let minorMat = materials.unlit(color: palette.gridMinor, opacity: palette.gridOpacity)
        majorGridEntity?.model?.materials = [majorMat]
        minorGridEntity?.model?.materials = [minorMat]
    }

    // MARK: - District Outlines

    private func rebuildDistrictOutlines(input: CitySceneInput, palette: ScenePalette) {
        districtsRoot.children.removeAll()
        topDistrictsEntity = nil
        subDistrictsEntity = nil
        focusedDistrictEntity = nil

        let focus = currentFocusLayout
        let normalizedFocus = input.focusPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        var topRects: [DistrictFocusRect] = []
        var subRects: [DistrictFocusRect] = []
        var focusedRects: [DistrictFocusRect] = []

        for district in input.layout.districts {
            let rect = focus?.districts[district.path] ?? DistrictFocusRect(
                path: district.path,
                x: district.x,
                z: district.z,
                w: district.w,
                d: district.d
            )
            if !normalizedFocus.isEmpty && district.path == normalizedFocus {
                focusedRects.append(rect)
            } else if district.depth == 1 {
                topRects.append(rect)
            } else {
                subRects.append(rect)
            }
        }

        let topWidth = max(0.11, input.layout.size * 0.0022)
        let subWidth = max(0.055, input.layout.size * 0.0011)
        let focusWidth = max(0.16, input.layout.size * 0.0030)

        if let subMesh = ProceduralMeshes.makeDistrictOutlines(rects: subRects, lineWidth: subWidth) {
            let entity = ModelEntity(
                mesh: subMesh,
                materials: [materials.unlit(color: palette.districtSub, opacity: 0.78)]
            )
            entity.position = SIMD3<Float>(0, 0.008, 0)
            districtsRoot.addChild(entity)
            subDistrictsEntity = entity
        }

        if let topMesh = ProceduralMeshes.makeDistrictOutlines(rects: topRects, lineWidth: topWidth) {
            let entity = ModelEntity(
                mesh: topMesh,
                materials: [materials.unlit(color: palette.districtTop, opacity: 0.90)]
            )
            entity.position = SIMD3<Float>(0, 0.010, 0)
            districtsRoot.addChild(entity)
            topDistrictsEntity = entity
        }

        if let focusMesh = ProceduralMeshes.makeDistrictOutlines(rects: focusedRects, lineWidth: focusWidth) {
            let entity = ModelEntity(
                mesh: focusMesh,
                materials: [materials.unlit(color: palette.districtFocus, opacity: 0.98)]
            )
            entity.position = SIMD3<Float>(0, 0.013, 0)
            districtsRoot.addChild(entity)
            focusedDistrictEntity = entity
        }
    }

    // MARK: - Towers & Ink Edges

    private func rebuildTowers(model: CodeMapModel, layout: CityLayout) {
        towersRoot.children.removeAll()
        towerSlots.removeAll(keepingCapacity: true)
        towerSlots.reserveCapacity(layout.footprints.count)

        let collisionShape = ShapeResource.generateBox(size: SIMD3<Float>(1, 1, 1))
            .offsetBy(translation: SIMD3<Float>(0, 0.5, 0))
        let disableQuietEdges = model.files.count > Self.largeRepoEdgeThreshold

        for footprint in layout.footprints {
            let idx = footprint.fileIndex
            guard idx >= 0, idx < model.files.count else { continue }

            let container = Entity()
            container.name = "tower:\(idx)"
            container.position = SIMD3<Float>(footprint.x, 0, footprint.z)
            container.scale = SIMD3<Float>(footprint.w, 0.01, footprint.d)

            let fillEntity = ModelEntity(mesh: unitBoxMesh, materials: [])
            fillEntity.name = "file:\(idx)"
            fillEntity.components.set(CollisionComponent(shapes: [collisionShape]))
            fillEntity.components.set(InputTargetComponent())
            container.addChild(fillEntity)

            var edgeEntity: ModelEntity?
            if !disableQuietEdges {
                let edge = ModelEntity(mesh: unitEdgeMesh, materials: [])
                edge.name = "edge:\(idx)"
                container.addChild(edge)
                edgeEntity = edge
            }

            towersRoot.addChild(container)
            towerSlots.append(
                TowerSlot(
                    fileIndex: idx,
                    container: container,
                    fillEntity: fillEntity,
                    edgeEntity: edgeEntity,
                    worldCenter: SIMD3<Float>(footprint.x, 0, footprint.z),
                    footprintW: footprint.w,
                    footprintD: footprint.d,
                    renderedHeight: 0.0,
                    exists: false,
                    normalEdgeColor: CodeMapCore.RGBColor(hex: 0x111111),
                    normalEdgeOpacity: 0.72,
                    normalEdgeVisible: !disableQuietEdges
                )
            )
        }
    }

    private func updateTowers(input: CitySceneInput, palette: ScenePalette, animate: Bool) {
        let model = input.model
        let layout = input.layout
        let k = max(0, min(input.commitIndex, model.commitCount))
        let focus = currentFocusLayout
        let isLargeRepo = model.files.count > Self.largeRepoEdgeThreshold
        let spotlightSet = input.spotlightPaths
        let hasSpotlight = spotlightSet != nil

        for slotIdx in towerSlots.indices {
            let fileIndex = towerSlots[slotIdx].fileIndex
            guard fileIndex < model.files.count, fileIndex < layout.footprints.count else { continue }

            let file = model.files[fileIndex]
            let fp = layout.footprints[fileIndex]
            let state = model.stateAt(fileIndex: fileIndex, commit: k)
            let exists = model.existsAt(fileIndex: fileIndex, commit: k) || state == .deleted

            towerSlots[slotIdx].exists = exists
            if !exists {
                towerSlots[slotIdx].container.isEnabled = false
                towerSlots[slotIdx].renderedHeight = 0
                continue
            }

            towerSlots[slotIdx].container.isEnabled = true

            let loc: Int
            if state == .deleted {
                let prevIdx = max(0, min(k - 1, file.locAt.count - 1))
                loc = file.locAt.isEmpty ? 1 : max(1, file.locAt[prevIdx])
            } else {
                loc = max(1, model.locAt(fileIndex: fileIndex, commit: k))
            }

            let baseHeight = CityLayout.towerHeight(loc: loc)
            let focusXform = (focus != nil && fileIndex < focus!.files.count)
                ? focus!.files[fileIndex]
                : FileFocusTransform(offsetX: 0, offsetZ: 0, squash: 1.0, ghost: false)

            let finalHeight = max(0.15, baseHeight * focusXform.squash)
            let pos = SIMD3<Float>(fp.x + focusXform.offsetX, 0, fp.z + focusXform.offsetZ)
            let scale = SIMD3<Float>(fp.w, finalHeight, fp.d)
            let targetTransform = Transform(scale: scale, rotation: simd_quatf(angle: 0, axis: [0, 1, 0]), translation: pos)

            towerSlots[slotIdx].worldCenter = pos
            towerSlots[slotIdx].footprintW = fp.w
            towerSlots[slotIdx].footprintD = fp.d
            towerSlots[slotIdx].renderedHeight = finalHeight

            if animate {
                towerSlots[slotIdx].container.move(
                    to: targetTransform,
                    relativeTo: towersRoot,
                    duration: 0.26,
                    timingFunction: .easeOut
                )
            } else {
                towerSlots[slotIdx].container.transform = targetTransform
            }

            // Compute fill color & architectural emphasis
            let fillColor = ThemePalette.lensColor(
                model: model,
                fileIndex: fileIndex,
                commit: k,
                lens: input.lens,
                scheme: input.scheme
            )

            let isSelected = (input.selectedPath == file.path)
            let isSpotlit = spotlightSet?.contains(file.path) ?? false
            let isLit = (input.lens != .change) || (state != .clean) || isSelected || isSpotlit
            let isDimmed = focusXform.ghost || (hasSpotlight && !isSpotlit && !isSelected)

            let focusOpacity: Float = focusXform.ghost ? Self.ghostOpacity : 1.0
            let spotOpacity: Float = (hasSpotlight && !isSpotlit && !isSelected) ? Self.spotlightDimOpacity : 1.0
            let combinedGhost = focusOpacity * spotOpacity
            let fillOpacity: Float = isDimmed ? (0.96 * combinedGhost) : 1.0

            towerSlots[slotIdx].fillEntity.model?.materials = [
                materials.matte(color: fillColor, opacity: fillOpacity)
            ]

            let shouldShowEdge = !isLargeRepo || isLit || isSelected || isSpotlit
            let edgeColor = (isLit || isSpotlit || isSelected) ? palette.activeEdge : palette.cleanEdge
            let edgeOpacity = (isLit || isSpotlit || isSelected ? 1.0 : 0.72) * combinedGhost
            towerSlots[slotIdx].normalEdgeColor = edgeColor
            towerSlots[slotIdx].normalEdgeOpacity = edgeOpacity
            towerSlots[slotIdx].normalEdgeVisible = shouldShowEdge

            let isHovered = (hoveredFileIndex == fileIndex)
            if shouldShowEdge || isHovered {
                let edgeEntity: ModelEntity
                if let existing = towerSlots[slotIdx].edgeEntity {
                    edgeEntity = existing
                    edgeEntity.isEnabled = true
                } else {
                    let created = ModelEntity(mesh: unitEdgeMesh, materials: [])
                    created.name = "edge:\(fileIndex)"
                    towerSlots[slotIdx].container.addChild(created)
                    towerSlots[slotIdx].edgeEntity = created
                    edgeEntity = created
                }

                let finalEdgeColor = isHovered ? palette.beam : edgeColor
                let finalEdgeOpacity = isHovered ? 1.0 : edgeOpacity
                edgeEntity.model?.materials = [
                    materials.unlit(color: finalEdgeColor, opacity: finalEdgeOpacity, doubleSided: false)
                ]
            } else {
                towerSlots[slotIdx].edgeEntity?.isEnabled = false
            }
        }
    }

    // MARK: - Selection Beam & Import Arcs

    private func setupSelectionEntities() {
        let beam = ModelEntity(mesh: selectionBeamMesh, materials: [])
        beam.name = "SelectionBeam"
        beam.isEnabled = false
        selectionRoot.addChild(beam)
        beamEntity = beam

        let outArcs = ModelEntity()
        outArcs.name = "OutgoingImportArcs"
        outArcs.isEnabled = false
        selectionRoot.addChild(outArcs)
        outgoingArcsEntity = outArcs

        let inArcs = ModelEntity()
        inArcs.name = "IncomingImportArcs"
        inArcs.isEnabled = false
        selectionRoot.addChild(inArcs)
        incomingArcsEntity = inArcs
    }

    private func updateSelectionAndArcs(input: CitySceneInput, palette: ScenePalette) {
        let model = input.model

        // 1. Selection vertical coral pin
        let selectedIndex: Int? = input.selectedPath.flatMap { model.byPath[$0] }
        if let idx = selectedIndex,
           let slot = slot(forFileIndex: idx),
           slot.exists
        {
            beamEntity?.isEnabled = true
            beamEntity?.position = SIMD3<Float>(slot.worldCenter.x, slot.renderedHeight, slot.worldCenter.z)
            beamEntity?.model?.materials = [
                materials.unlit(color: palette.beam, opacity: 0.94, doubleSided: false)
            ]
        } else {
            beamEntity?.isEnabled = false
        }

        // 2. Import arcs
        var outgoingPairs: [(start: SIMD3<Float>, end: SIMD3<Float>)] = []
        var incomingPairs: [(start: SIMD3<Float>, end: SIMD3<Float>)] = []

        let spotlitPaths = input.spotlightPaths ?? []
        let activeSinglePath: String?
        if let selectedPath = input.selectedPath {
            activeSinglePath = selectedPath
        } else if spotlitPaths.count == 1 {
            activeSinglePath = spotlitPaths.first
        } else {
            activeSinglePath = nil
        }

        if let path = activeSinglePath,
           let idx = model.byPath[path],
           let originSlot = slot(forFileIndex: idx),
           originSlot.exists
        {
            let fromTop = topAnchor(for: originSlot)
            for targetIdx in model.outgoingImports(for: path) {
                if let targetSlot = slot(forFileIndex: targetIdx), targetSlot.exists {
                    outgoingPairs.append((start: fromTop, end: topAnchor(for: targetSlot)))
                }
            }
            for sourceIdx in model.incomingImports(for: path) {
                if let sourceSlot = slot(forFileIndex: sourceIdx), sourceSlot.exists {
                    incomingPairs.append((start: topAnchor(for: sourceSlot), end: fromTop))
                }
            }
        } else if spotlitPaths.count >= 2 {
            // Guide step spotlights multiple files: show outgoing imports flowing between them.
            for path in spotlitPaths.sorted() {
                guard let idx = model.byPath[path],
                      let originSlot = slot(forFileIndex: idx),
                      originSlot.exists
                else { continue }
                let fromTop = topAnchor(for: originSlot)
                for targetIdx in model.outgoingImports(for: path) {
                    let targetPath = model.files[targetIdx].path
                    guard spotlitPaths.contains(targetPath),
                          let targetSlot = slot(forFileIndex: targetIdx),
                          targetSlot.exists
                    else { continue }
                    outgoingPairs.append((start: fromTop, end: topAnchor(for: targetSlot)))
                }
            }
        }

        let arcRadius = max(0.055, input.layout.size * 0.00125)

        if let outMesh = ProceduralMeshes.makeBezierArcsMesh(arcs: outgoingPairs, radius: arcRadius) {
            outgoingArcsEntity?.model = ModelComponent(
                mesh: outMesh,
                materials: [materials.unlit(color: palette.arcOut, opacity: 0.95, doubleSided: false)]
            )
            outgoingArcsEntity?.isEnabled = true
        } else {
            outgoingArcsEntity?.isEnabled = false
        }

        if let inMesh = ProceduralMeshes.makeBezierArcsMesh(arcs: incomingPairs, radius: arcRadius) {
            incomingArcsEntity?.model = ModelComponent(
                mesh: inMesh,
                materials: [materials.unlit(color: palette.arcIn, opacity: 0.95, doubleSided: false)]
            )
            incomingArcsEntity?.isEnabled = true
        } else {
            incomingArcsEntity?.isEnabled = false
        }
    }

    private func slot(forFileIndex index: Int) -> TowerSlot? {
        if index >= 0, index < towerSlots.count, towerSlots[index].fileIndex == index {
            return towerSlots[index]
        }
        return towerSlots.first { $0.fileIndex == index }
    }

    private func topAnchor(for slot: TowerSlot) -> SIMD3<Float> {
        SIMD3<Float>(slot.worldCenter.x, slot.renderedHeight + 0.15, slot.worldCenter.z)
    }

    // MARK: - Camera Framing & Tween Loop

    private func frameWholeCity(input: CitySceneInput, preset: CameraPreset) {
        let half = input.layout.size * 0.52
        cameraRig.animateToFitBox(
            center: .zero,
            halfWidth: half,
            halfDepth: half,
            maxHeight: max(10.0, input.layout.size * 0.25),
            preset: preset,
            viewportSize: viewportSize
        )
        startCameraTweenIfNeeded()
    }

    private func frameSelectionOrFocus(input: CitySceneInput) {
        if let selectedPath = input.selectedPath,
           let idx = input.model.byPath[selectedPath],
           let slot = slot(forFileIndex: idx),
           slot.exists
        {
            let fp = input.layout.footprints[idx]
            let center = SIMD3<Float>(slot.worldCenter.x, slot.renderedHeight * 0.5, slot.worldCenter.z)
            cameraRig.animateToFitBox(
                center: center,
                halfWidth: max(4.5, fp.w * 2.4),
                halfDepth: max(4.5, fp.d * 2.4),
                maxHeight: max(6.0, slot.renderedHeight * 1.4),
                viewportSize: viewportSize
            )
            startCameraTweenIfNeeded()
            return
        }

        frameFocusChange(input: input)
    }

    private func frameFocusChange(input: CitySceneInput) {
        let normalizedFocus = input.focusPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !normalizedFocus.isEmpty,
           let district = input.layout.districtByPath[normalizedFocus]
        {
            let rect = currentFocusLayout?.districts[normalizedFocus] ?? DistrictFocusRect(
                path: district.path,
                x: district.x,
                z: district.z,
                w: district.w,
                d: district.d
            )
            cameraRig.animateToFitBox(
                center: SIMD3<Float>(rect.x, 1.5, rect.z),
                halfWidth: max(5.0, rect.w * 0.62),
                halfDepth: max(5.0, rect.d * 0.62),
                maxHeight: max(8.0, min(input.layout.size * 0.25, max(rect.w, rect.d) * 0.5)),
                viewportSize: viewportSize
            )
            startCameraTweenIfNeeded()
        } else {
            frameWholeCity(input: input, preset: input.cameraPreset)
        }
    }

    private func applyCameraTransform() {
        cameraRig.apply(to: cameraEntity)
    }

    private func startCameraTweenIfNeeded() {
        guard cameraRig.isAnimating else { return }
        tweenTask?.cancel()
        tweenTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.cameraRig.isAnimating {
                self.cameraRig.step(now: ContinuousClock.now)
                self.applyCameraTransform()
                self.refreshProjectedLabels()
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func stopCameraTween() {
        tweenTask?.cancel()
        tweenTask = nil
        cameraRig.cancelTween()
    }

    // MARK: - Projected 2D Labels

    func refreshProjectedLabels() {
        guard let input = lastInput,
              viewportSize.width > 40,
              viewportSize.height > 40
        else {
            projectedLabels = []
            return
        }

        let marginX: CGFloat = 44
        let marginTop: CGFloat = 34
        let marginBottom: CGFloat = 42
        let maxX = viewportSize.width - marginX
        let maxY = viewportSize.height - marginBottom

        var result: [ProjectedSceneLabel] = []
        var occupied: [CGRect] = []

        func tryAccept(id: String, text: String, screenPoint: CGPoint, kind: ProjectedSceneLabel.Kind, priority: Bool = false) {
            guard screenPoint.x >= marginX,
                  screenPoint.x <= maxX,
                  screenPoint.y >= marginTop,
                  screenPoint.y <= maxY
            else { return }

            let estWidth = CGFloat(text.count) * 6.8 + 18.0
            let estHeight: CGFloat = 22.0
            let rect = CGRect(
                x: screenPoint.x - estWidth * 0.5 - 4,
                y: screenPoint.y - estHeight * 0.5 - 3,
                width: estWidth + 8,
                height: estHeight + 6
            )
            if !priority && occupied.contains(where: { $0.intersects(rect) }) {
                return
            }
            occupied.append(rect)
            result.append(ProjectedSceneLabel(id: id, text: text, position: screenPoint, kind: kind))
        }

        // 1. Selected file pill (highest priority)
        if let selectedPath = input.selectedPath,
           let idx = input.model.byPath[selectedPath],
           let slot = slot(forFileIndex: idx),
           slot.exists
        {
            let anchor = SIMD3<Float>(slot.worldCenter.x, slot.renderedHeight + 1.35, slot.worldCenter.z)
            if let screenPt = cameraRig.project(anchor, viewportSize: viewportSize) {
                tryAccept(
                    id: "sel:\(selectedPath)",
                    text: selectedPath,
                    screenPoint: screenPt,
                    kind: .selectedFile(path: selectedPath),
                    priority: true
                )
            }
        }

        // 2. Guide spotlit file pills (excluding selected file)
        if let spotlit = input.spotlightPaths, !spotlit.isEmpty {
            let cameraPos = cameraRig.cameraPosition
            var spotCandidates: [(path: String, name: String, pt: CGPoint, dist2: Float)] = []
            for path in spotlit where path != input.selectedPath {
                guard let idx = input.model.byPath[path],
                      let slot = slot(forFileIndex: idx),
                      slot.exists
                else { continue }
                let anchor = SIMD3<Float>(slot.worldCenter.x, slot.renderedHeight + 1.2, slot.worldCenter.z)
                if let screenPt = cameraRig.project(anchor, viewportSize: viewportSize) {
                    let dist2 = simd_distance_squared(anchor, cameraPos)
                    spotCandidates.append((path, input.model.files[idx].name, screenPt, dist2))
                }
            }
            spotCandidates.sort { $0.dist2 < $1.dist2 }
            for cand in spotCandidates.prefix(12) {
                tryAccept(
                    id: "spot:\(cand.path)",
                    text: cand.name,
                    screenPoint: cand.pt,
                    kind: .spotlitFile(path: cand.path)
                )
            }
        }

        // 3. Clickable district labels (top-level when unfocused, or focused + immediate children).
        // Ordered deterministically by district footprint area (not camera distance) and anchored
        // at each district's center so labels never randomly pop in/out as you orbit the camera.
        let normalizedFocus = input.focusPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let focusDepth = normalizedFocus.isEmpty ? 0 : normalizedFocus.split(separator: "/").count

        var districtCandidates: [(district: DistrictBox, rect: DistrictFocusRect, pt: CGPoint, area: Float, isFocused: Bool)] = []
        for district in input.layout.districts {
            let show: Bool
            let isFocused = !normalizedFocus.isEmpty && district.path == normalizedFocus
            if normalizedFocus.isEmpty {
                show = (district.depth == 1)
            } else {
                let isDirectChild = district.path.hasPrefix("\(normalizedFocus)/") && district.depth == focusDepth + 1
                show = isFocused || isDirectChild
            }
            guard show else { continue }

            let rect = currentFocusLayout?.districts[district.path] ?? DistrictFocusRect(
                path: district.path,
                x: district.x,
                z: district.z,
                w: district.w,
                d: district.d
            )
            // Anchor at the district center for 360° orbit stability; lift focused label slightly.
            let anchor = SIMD3<Float>(rect.x, isFocused ? 0.55 : 0.35, rect.z)
            if let screenPt = cameraRig.project(anchor, viewportSize: viewportSize) {
                districtCandidates.append((district, rect, screenPt, rect.w * rect.d, isFocused))
            }
        }

        districtCandidates.sort { lhs, rhs in
            if lhs.isFocused != rhs.isFocused { return lhs.isFocused }
            if abs(lhs.area - rhs.area) > 0.01 { return lhs.area > rhs.area }
            return lhs.district.path < rhs.district.path
        }

        // Keep all immediate child district labels visible (using gentle vertical nudging when
        // two labels would directly collide instead of dropping them mid-orbit).
        for cand in districtCandidates.prefix(64) {
            let label = cand.district.depth == 1 ? "/\(cand.district.name)" : cand.district.name
            let estWidth = CGFloat(label.count) * 6.8 + 16.0
            let estHeight: CGFloat = 21.0

            var placedPt = cand.pt
            let nudgeSteps: [CGFloat] = [0, -22, 22, -44, 44]
            var accepted = false
            for dy in nudgeSteps {
                let candidatePt = CGPoint(x: cand.pt.x, y: cand.pt.y + dy)
                guard candidatePt.x >= marginX,
                      candidatePt.x <= maxX,
                      candidatePt.y >= marginTop,
                      candidatePt.y <= maxY
                else { continue }
                let rect = CGRect(
                    x: candidatePt.x - estWidth * 0.5,
                    y: candidatePt.y - estHeight * 0.5,
                    width: estWidth,
                    height: estHeight
                )
                if cand.isFocused || !occupied.contains(where: { $0.intersects(rect) }) {
                    placedPt = candidatePt
                    occupied.append(rect)
                    accepted = true
                    break
                }
            }

            if accepted {
                result.append(
                    ProjectedSceneLabel(
                        id: "dir:\(cand.district.path)",
                        text: label,
                        position: placedPt,
                        kind: .district(path: cand.district.path, isFocused: cand.isFocused, depth: cand.district.depth)
                    )
                )
            }
        }

        projectedLabels = result
    }
}
