import Foundation
import SwiftUI
import RealityKit
import simd
import CodeMapCore

/// A 2D screen-space label projected from a 3D district, tower, graph node, or strata column anchor.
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

/// Live hover state for a tower, graph node, or strata column under the pointer.
struct HoveredTowerInfo: Equatable {
    let fileIndex: Int
    let path: String
    let lang: String
    let loc: Int
    let state: FileState
    let commitCount: Int
    let ownershipLine: String?
    let deltaStatus: RangeDeltaStatus?
    let locA: Int?
    let deltaLoc: Int?
    let touchingCommitCount: Int?
    let screenPoint: CGPoint
}

/// Manages the RealityKit entity graph, incremental visual updates, studio lighting,
/// City/Graph/Strata renderers, selection pins/arcs, camera rig, and 2D projected labels.
@MainActor
@Observable
final class CitySceneController {
    private static let largeRepoEdgeThreshold = 1200
    private static let maxStrataQuietEdgeSlabs = 1500
    private static let ghostOpacity: Float = 0.18
    private static let spotlightDimOpacity: Float = 0.28
    private static let overlayDimOpacity: Float = 0.32
    private static let offboardingDimOpacity: Float = 0.22
    private static let maxBlastArcs = 240
    private static let maxCycleArcs = 300
    private static let deletedGhostHeight: Float = 0.45
    private static let deletedGhostFillOpacity: Float = 0.16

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

    private let graphRoot = Entity()
    private let graphNodesRoot = Entity()
    private let graphEdgesRoot = Entity()

    private let strataRoot = Entity()
    private let strataSlabsRoot = Entity()
    private let strataEdgesRoot = Entity()
    private var strataHoverEntity: ModelEntity?

    private let selectionRoot = Entity()
    private var beamEntity: ModelEntity?
    private var outgoingArcsEntity: ModelEntity?
    private var incomingArcsEntity: ModelEntity?
    private var couplingArcsEntity: ModelEntity?
    private var blastArcsEntities: [ModelEntity] = []
    private var cycleArcsEntity: ModelEntity?

    // Shared static unit geometry + material cache
    private let unitBoxMesh: MeshResource
    private let unitEdgeMesh: MeshResource
    private let unitOctahedronMesh: MeshResource
    private let unitOctahedronEdgeMesh: MeshResource
    private let selectionBeamMesh: MeshResource
    private let materials = SceneMaterialCache()

    // Per-file tower slots (City view)
    private struct TowerSlot {
        let fileIndex: Int
        let container: Entity
        let fillEntity: ModelEntity
        var capEntity: ModelEntity?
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

    // Per-file node slots (Graph view)
    private struct GraphNodeSlot {
        let fileIndex: Int
        let container: Entity
        let fillEntity: ModelEntity
        var edgeEntity: ModelEntity?
        var worldPos: SIMD3<Float>
        var radius: Float
        var exists: Bool
        var lit: Bool
        var ghost: Bool
        var normalEdgeColor: CodeMapCore.RGBColor
        var normalEdgeOpacity: Float
        var normalEdgeVisible: Bool
    }

    // Per-file column bounds (Strata view)
    private struct StrataColumnSlot {
        let fileIndex: Int
        var worldCenter: SIMD3<Float>
        var footprintW: Float
        var footprintD: Float
        var renderedHeight: Float
        var exists: Bool
    }

    private var towerSlots: [TowerSlot] = []
    private var graphSlots: [GraphNodeSlot] = []
    private var strataSlots: [StrataColumnSlot] = []
    private var graphNodesBuilt = false

    // Cached layouts when not precomputed in CitySceneInput
    private var cachedGraphLayout: GraphLayout?
    private var cachedStrataLayout: StrataLayout?

    // Change tracking to keep updates incremental and preserve camera on live rescans
    private var lastInput: CitySceneInput?
    private var builtRepoIdentity: String?
    private var builtGeometryKey: String?
    private var activeRangeDelta: RangeDelta?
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
        self.unitOctahedronMesh = ProceduralMeshes.makeUnitOctahedron()
        self.unitOctahedronEdgeMesh = ProceduralMeshes.makeUnitOctahedronEdgeFrame()
        self.selectionBeamMesh = ProceduralMeshes.makeSelectionBeam()

        rootEntity.name = "CodeMapSceneRoot"
        lightsRoot.name = "StudioLights"
        floorRoot.name = "DraftingFloor"
        districtsRoot.name = "DistrictBorders"
        towersRoot.name = "CityTowers"
        graphRoot.name = "ImportGraph"
        graphNodesRoot.name = "GraphNodes"
        graphEdgesRoot.name = "GraphEdges"
        strataRoot.name = "CommitStrata"
        strataSlabsRoot.name = "StrataSlabs"
        strataEdgesRoot.name = "StrataEdges"
        selectionRoot.name = "SelectionOverlay"

        graphRoot.addChild(graphNodesRoot)
        graphRoot.addChild(graphEdgesRoot)
        graphRoot.isEnabled = false

        strataRoot.addChild(strataSlabsRoot)
        strataRoot.addChild(strataEdgesRoot)
        let hoverBox = ModelEntity(mesh: unitEdgeMesh, materials: [])
        hoverBox.name = "StrataHoverOutline"
        hoverBox.isEnabled = false
        strataRoot.addChild(hoverBox)
        strataHoverEntity = hoverBox
        strataRoot.isEnabled = false

        rootEntity.addChild(cameraEntity)
        rootEntity.addChild(lightsRoot)
        rootEntity.addChild(floorRoot)
        rootEntity.addChild(districtsRoot)
        rootEntity.addChild(towersRoot)
        rootEntity.addChild(graphRoot)
        rootEntity.addChild(strataRoot)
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

    func frameFile(atIndex fileIndex: Int) {
        guard let input = lastInput,
              fileIndex >= 0,
              fileIndex < input.model.files.count
        else { return }
        frameSingleFile(fileIndex: fileIndex, input: input)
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

    /// Analytical ray picking across City towers (AABB), Graph nodes (sphere), and Strata columns (AABB).
    func hitTestFileIndex(at screenPoint: CGPoint) -> Int? {
        guard let input = lastInput,
              let ray = cameraRig.ray(at: screenPoint, viewportSize: viewportSize)
        else {
            return nil
        }

        switch input.viewMode {
        case .city:
            return hitTestAABBs(
                ray: ray,
                items: towerSlots.lazy.filter { $0.exists && $0.renderedHeight > 0.01 }.map { slot in
                    (
                        fileIndex: slot.fileIndex,
                        center: slot.worldCenter,
                        w: slot.footprintW,
                        d: slot.footprintD,
                        h: slot.renderedHeight
                    )
                }
            )

        case .strata:
            return hitTestAABBs(
                ray: ray,
                items: strataSlots.lazy.filter { $0.exists && $0.renderedHeight > 0.01 }.map { slot in
                    (
                        fileIndex: slot.fileIndex,
                        center: slot.worldCenter,
                        w: slot.footprintW,
                        d: slot.footprintD,
                        h: slot.renderedHeight
                    )
                }
            )

        case .graph:
            var bestIndex: Int?
            var bestT: Float = .greatestFiniteMagnitude
            for slot in graphSlots where slot.exists && slot.radius > 0.01 {
                let oc = ray.origin - slot.worldPos
                let r = slot.radius * 1.18
                let b = simd_dot(oc, ray.direction)
                let c = simd_dot(oc, oc) - r * r
                let disc = b * b - c
                guard disc >= 0 else { continue }
                let sqrtD = sqrt(disc)
                var hitT = -b - sqrtD
                if hitT < 0 { hitT = -b + sqrtD }
                guard hitT >= 0 else { continue }
                if hitT < bestT {
                    bestT = hitT
                    bestIndex = slot.fileIndex
                }
            }
            return bestIndex
        }
    }

    private func hitTestAABBs<S: Sequence>(
        ray: (origin: SIMD3<Float>, direction: SIMD3<Float>),
        items: S
    ) -> Int? where S.Element == (fileIndex: Int, center: SIMD3<Float>, w: Float, d: Float, h: Float) {
        let invDir = SIMD3<Float>(
            abs(ray.direction.x) > 1e-7 ? 1.0 / ray.direction.x : .greatestFiniteMagnitude,
            abs(ray.direction.y) > 1e-7 ? 1.0 / ray.direction.y : .greatestFiniteMagnitude,
            abs(ray.direction.z) > 1e-7 ? 1.0 / ray.direction.z : .greatestFiniteMagnitude
        )

        var bestIndex: Int?
        var bestT: Float = .greatestFiniteMagnitude

        for item in items {
            let halfW = item.w * 0.5
            let halfD = item.d * 0.5
            let boxMin = SIMD3<Float>(item.center.x - halfW, 0.0, item.center.z - halfD)
            let boxMax = SIMD3<Float>(item.center.x + halfW, item.h, item.center.z + halfD)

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
                bestIndex = item.fileIndex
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
            applyHoverEdge(forFileIndex: hitIndex, viewMode: input.viewMode, scheme: input.scheme)
        }

        let file = input.model.files[hitIndex]
        let k = max(0, min(input.commitIndex, input.model.commitCount))
        let state = input.model.stateAt(fileIndex: hitIndex, commit: k)
        let fd = activeRangeDelta?.fileDelta(at: hitIndex)
        let loc = fd?.locB ?? input.model.locAt(fileIndex: hitIndex, commit: k)
        let ownershipLine: String?
        switch input.lens {
        case .ownership:
            if let primary = file.ownership.primaryAuthor {
                let pct = Int((file.ownership.topShare * 100.0).rounded())
                if !input.mutedAuthors.isEmpty {
                    let impact = input.model.offboardingImpact(fileIndex: hitIndex, mutedAuthors: input.mutedAuthors)
                    if impact.exposed {
                        let lostPct = Int((impact.lostShare * 100.0).rounded())
                        ownershipLine = "\(primary) (\(pct)%) · EXPOSED (\(lostPct)% lost)"
                    } else {
                        ownershipLine = "\(primary) (\(pct)% · \(file.ownership.source.rawValue))"
                    }
                } else {
                    ownershipLine = "\(primary) (\(pct)% · \(file.ownership.source.rawValue))"
                }
            } else {
                ownershipLine = nil
            }
        case .busFactor:
            let riskPct = Int((file.ownership.busFactorRisk * 100.0).rounded())
            if let primary = file.ownership.primaryAuthor {
                let pct = Int((file.ownership.topShare * 100.0).rounded())
                ownershipLine = "Risk \(riskPct)% · \(primary) (\(pct)%)"
            } else {
                ownershipLine = "Risk \(riskPct)%"
            }
        default:
            ownershipLine = nil
        }
        hoveredInfo = HoveredTowerInfo(
            fileIndex: hitIndex,
            path: file.path,
            lang: file.lang,
            loc: loc,
            state: state,
            commitCount: file.events.count,
            ownershipLine: ownershipLine,
            deltaStatus: fd?.status,
            locA: fd?.locA,
            deltaLoc: fd?.deltaLoc,
            touchingCommitCount: fd?.touchingCommits.count,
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

    private func applyHoverEdge(forFileIndex fileIndex: Int, viewMode: CodeMapViewMode, scheme: ResolvedScheme) {
        let palette = ThemePalette.palette(for: scheme)
        switch viewMode {
        case .city:
            guard let slotIdx = towerSlotIndex(forFileIndex: fileIndex) else { return }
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

        case .graph:
            guard let slotIdx = graphSlotIndex(forFileIndex: fileIndex) else { return }
            let edgeEntity: ModelEntity
            if let existing = graphSlots[slotIdx].edgeEntity {
                edgeEntity = existing
                edgeEntity.isEnabled = true
            } else {
                let created = ModelEntity(mesh: unitOctahedronEdgeMesh, materials: [])
                created.name = "gedge:\(fileIndex)"
                graphSlots[slotIdx].container.addChild(created)
                graphSlots[slotIdx].edgeEntity = created
                edgeEntity = created
            }
            edgeEntity.model?.materials = [
                materials.unlit(color: palette.beam, opacity: 1.0, doubleSided: false)
            ]

        case .strata:
            guard let slot = strataSlot(forFileIndex: fileIndex), slot.exists, slot.renderedHeight > 0.01 else {
                strataHoverEntity?.isEnabled = false
                return
            }
            strataHoverEntity?.position = SIMD3<Float>(slot.worldCenter.x, 0, slot.worldCenter.z)
            strataHoverEntity?.scale = SIMD3<Float>(slot.footprintW * 1.04, slot.renderedHeight, slot.footprintD * 1.04)
            strataHoverEntity?.model?.materials = [
                materials.unlit(color: palette.beam, opacity: 1.0, doubleSided: false)
            ]
            strataHoverEntity?.isEnabled = true
        }
    }

    private func restoreHoveredEdge() {
        strataHoverEntity?.isEnabled = false
        guard let fileIndex = hoveredFileIndex else { return }
        if let slotIdx = towerSlotIndex(forFileIndex: fileIndex) {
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
        if let slotIdx = graphSlotIndex(forFileIndex: fileIndex) {
            let slot = graphSlots[slotIdx]
            if slot.normalEdgeVisible {
                slot.edgeEntity?.isEnabled = true
                slot.edgeEntity?.model?.materials = [
                    materials.unlit(color: slot.normalEdgeColor, opacity: slot.normalEdgeOpacity, doubleSided: false)
                ]
            } else {
                slot.edgeEntity?.isEnabled = false
            }
        }
    }

    private func towerSlotIndex(forFileIndex index: Int) -> Int? {
        if index >= 0, index < towerSlots.count, towerSlots[index].fileIndex == index {
            return index
        }
        return towerSlots.firstIndex { $0.fileIndex == index }
    }

    private func graphSlotIndex(forFileIndex index: Int) -> Int? {
        if index >= 0, index < graphSlots.count, graphSlots[index].fileIndex == index {
            return index
        }
        return graphSlots.firstIndex { $0.fileIndex == index }
    }

    private func strataSlot(forFileIndex index: Int) -> StrataColumnSlot? {
        if index >= 0, index < strataSlots.count, strataSlots[index].fileIndex == index {
            return strataSlots[index]
        }
        return strataSlots.first { $0.fileIndex == index }
    }

    private func resolvedGraphLayout(for input: CitySceneInput) -> GraphLayout {
        if let provided = input.graphLayout {
            return provided
        }
        if let cached = cachedGraphLayout, cached.positions.count == input.model.files.count {
            return cached
        }
        let computed = CityLayout.computeGraph(model: input.model, cityLayout: input.layout)
        cachedGraphLayout = computed
        return computed
    }

    private func resolvedStrataLayout(for input: CitySceneInput) -> StrataLayout {
        if let provided = input.strataLayout {
            return provided
        }
        if let cached = cachedStrataLayout, cached.columns.count == input.model.files.count {
            return cached
        }
        let computed = StrataLayout.compute(model: input.model)
        cachedStrataLayout = computed
        return computed
    }

    // MARK: - Main Input Synchronization

    func apply(input: CitySceneInput) {
        let previous = lastInput
        let palette = ThemePalette.palette(for: input.scheme)

        let repoIdentityChanged = builtRepoIdentity != input.repositoryID
        let geometryKey = "\(input.repositoryID)|\(input.model.document.head)|\(input.model.files.count)|\(input.model.commitCount)|\(input.layout.size)"
        let needsGeometryRebuild = repoIdentityChanged
            || builtGeometryKey != geometryKey
            || builtFileCount != input.model.files.count
            || abs(builtCitySize - input.layout.size) > 0.01

        let viewModeChanged = previous != nil && previous?.viewMode != input.viewMode
        let schemeChanged = previous?.scheme != input.scheme
        let focusChanged = needsGeometryRebuild || viewModeChanged || previous?.focusPath != input.focusPath
        let commitOrVisualChanged = needsGeometryRebuild
            || viewModeChanged
            || schemeChanged
            || focusChanged
            || previous?.commitIndex != input.commitIndex
            || previous?.compareBaseIndex != input.compareBaseIndex
            || previous?.lens != input.lens
            || previous?.selectedPath != input.selectedPath
            || previous?.spotlightPaths != input.spotlightPaths
            || previous?.model != input.model
            || previous?.blastRadius != input.blastRadius
            || previous?.showCycles != input.showCycles
            || previous?.mutedAuthors != input.mutedAuthors
        let couplingToggleChanged = previous?.showTemporalCoupling != input.showTemporalCoupling

        let presetChanged = previous != nil && previous?.cameraPreset != input.cameraPreset
        let resetTriggered = previous != nil && previous?.cameraResetTrigger != input.cameraResetTrigger
        let frameSelectionTriggered = previous != nil && previous?.frameSelectionTrigger != input.frameSelectionTrigger

        cameraRig.updateCitySize(input.layout.size)

        if needsGeometryRebuild {
            clearHover()
            cachedGraphLayout = input.graphLayout
            cachedStrataLayout = input.strataLayout
            rebuildFloor(citySize: input.layout.size, palette: palette)
            rebuildTowers(model: input.model, layout: input.layout)
            graphNodesRoot.children.removeAll()
            graphEdgesRoot.children.removeAll()
            graphSlots.removeAll(keepingCapacity: true)
            graphNodesBuilt = false
            strataSlabsRoot.children.removeAll()
            strataEdgesRoot.children.removeAll()
            strataSlots.removeAll(keepingCapacity: true)

            builtRepoIdentity = input.repositoryID
            builtGeometryKey = geometryKey
            builtFileCount = input.model.files.count
            builtCitySize = input.layout.size
        } else if schemeChanged {
            updateFloorMaterials(palette: palette)
        }

        if needsGeometryRebuild || schemeChanged {
            updateStudioLights(palette: palette)
        }

        // Toggle active view root hierarchy (matching web/src/main.js setView).
        let mode = input.viewMode
        towersRoot.isEnabled = (mode == .city)
        graphRoot.isEnabled = (mode == .graph)
        strataRoot.isEnabled = (mode == .strata)
        floorRoot.isEnabled = (mode != .graph)
        districtsRoot.isEnabled = (mode != .graph)

        if viewModeChanged {
            clearHover()
        }

        // Ensure Graph node entities exist before entering Graph view.
        let graphLayout = (mode == .graph || focusChanged) ? resolvedGraphLayout(for: input) : nil
        if mode == .graph && !graphNodesBuilt, let graphLayout {
            rebuildGraphNodes(model: input.model, graphLayout: graphLayout)
            graphNodesBuilt = true
        }

        if focusChanged {
            currentFocusLayout = input.layout.computeFocusOffsets(
                model: input.model,
                focusPath: input.focusPath,
                viewMode: mode,
                graphLayout: graphLayout
            )
        }

        if focusChanged || schemeChanged {
            rebuildDistrictOutlines(input: input, palette: palette)
        }

        if commitOrVisualChanged {
            switch mode {
            case .city:
                updateTowers(input: input, palette: palette, animate: !needsGeometryRebuild && !viewModeChanged)
            case .graph:
                if let graphLayout {
                    updateGraph(input: input, graphLayout: graphLayout, palette: palette)
                }
            case .strata:
                let strataLayout = resolvedStrataLayout(for: input)
                updateStrata(input: input, strataLayout: strataLayout, palette: palette)
            }
            updateSelectionAndArcs(input: input, palette: palette)
        } else if couplingToggleChanged {
            updateSelectionAndArcs(input: input, palette: palette)
        }

        // Camera transitions: NEVER reset camera when the same repo rescans live!
        if previous == nil || repoIdentityChanged {
            snapCameraForActiveView(input: input)
        } else if resetTriggered {
            frameWholeActiveView(input: input, preset: input.cameraPreset)
        } else if viewModeChanged {
            frameFocusOrWholeView(input: input)
        } else if frameSelectionTriggered {
            frameSelectionOrFocus(input: input)
        } else if presetChanged {
            cameraRig.animateToPreset(input.cameraPreset, viewportSize: viewportSize)
            startCameraTweenIfNeeded()
        } else if focusChanged && previous != nil && !needsGeometryRebuild {
            frameFocusOrWholeView(input: input)
        }

        lastInput = input
        refreshProjectedLabels()
    }

    // MARK: - Studio Lighting Rig

    private func setupStudioLights() {
        keyLightEntity.name = "KeyLight"
        keyLightEntity.position = SIMD3<Float>(1.0, 1.8, 1.1) * 40.0
        keyLightEntity.look(at: .zero, from: keyLightEntity.position, relativeTo: nil)
        lightsRoot.addChild(keyLightEntity)

        fillLightEntity.name = "FillLight"
        fillLightEntity.position = SIMD3<Float>(-1.0, 0.8, -0.8) * 40.0
        fillLightEntity.look(at: .zero, from: fillLightEntity.position, relativeTo: nil)
        lightsRoot.addChild(fillLightEntity)

        bounceLightEntity.name = "BounceLight"
        bounceLightEntity.position = SIMD3<Float>(-0.35, 1.4, 0.9) * 35.0
        bounceLightEntity.look(at: .zero, from: bounceLightEntity.position, relativeTo: nil)
        lightsRoot.addChild(bounceLightEntity)
    }

    private func updateStudioLights(palette: ScenePalette) {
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

    // MARK: - City View (Towers & Ink Edges)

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
                    capEntity: nil,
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
        let rangeDelta: RangeDelta? = input.compareBaseIndex.map {
            model.computeRangeDelta(from: $0, to: k)
        }
        activeRangeDelta = rangeDelta

        let focus = currentFocusLayout
        let isLargeRepo = model.files.count > Self.largeRepoEdgeThreshold
        let spotlightSet = input.spotlightPaths
        let hasSpotlight = spotlightSet != nil
        let blast = input.blastRadius
        let showCycles = input.showCycles
        let cyclicFiles = model.cycles.files
        let hasAnalysisOverlay = showCycles || (blast != nil)
        let offboardingActive = input.lens == .ownership && !input.mutedAuthors.isEmpty

        for slotIdx in towerSlots.indices {
            let fileIndex = towerSlots[slotIdx].fileIndex
            guard fileIndex < model.files.count, fileIndex < layout.footprints.count else { continue }

            let file = model.files[fileIndex]
            let fp = layout.footprints[fileIndex]
            let focusXform = (focus != nil && fileIndex < focus!.files.count)
                ? focus!.files[fileIndex]
                : FileFocusTransform(offsetX: 0, offsetZ: 0, squash: 1.0, ghost: false)
            let isSelected = (input.selectedPath == file.path)
            let isSpotlit = spotlightSet?.contains(file.path) ?? false
            let focusOpacity: Float = focusXform.ghost ? Self.ghostOpacity : 1.0
            let spotOpacity: Float = (hasSpotlight && !isSpotlit && !isSelected) ? Self.spotlightDimOpacity : 1.0
            let combinedGhost = focusOpacity * spotOpacity

            if let rangeDelta, let fd = rangeDelta.fileDelta(at: fileIndex) {
                let exists = fd.status != .absent
                towerSlots[slotIdx].exists = exists
                if !exists {
                    towerSlots[slotIdx].container.isEnabled = false
                    towerSlots[slotIdx].capEntity?.isEnabled = false
                    towerSlots[slotIdx].renderedHeight = 0
                    continue
                }

                towerSlots[slotIdx].container.isEnabled = true

                let isDeletedGhost = (fd.status == .deleted)
                let baseHeight: Float = isDeletedGhost
                    ? Self.deletedGhostHeight
                    : CityLayout.towerHeight(loc: max(1, fd.locB))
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

                let isChangeLens = (input.lens == .change)
                let fillColor: CodeMapCore.RGBColor
                if isChangeLens || isDeletedGhost {
                    fillColor = palette.deltaColor(for: fd.status)
                } else {
                    fillColor = ThemePalette.lensColor(
                        model: model,
                        fileIndex: fileIndex,
                        commit: rangeDelta.toIndex,
                        lens: input.lens,
                        scheme: input.scheme
                    )
                }

                let isLit = !isChangeLens || fd.status.isChanged || isSelected || isSpotlit
                let isDimmed = focusXform.ghost || (hasSpotlight && !isSpotlit && !isSelected)
                let fillOpacity: Float = isDeletedGhost
                    ? (Self.deletedGhostFillOpacity * combinedGhost)
                    : (isDimmed ? (0.96 * combinedGhost) : 1.0)

                towerSlots[slotIdx].fillEntity.model?.materials = [
                    materials.matte(color: fillColor, opacity: fillOpacity)
                ]

                let showCap = isChangeLens && (fd.status == .grew || fd.status == .shrank)
                if showCap {
                    let hA = CityLayout.towerHeight(loc: max(1, fd.locA))
                    let hB = baseHeight
                    let rawFrac: Float = fd.status == .grew
                        ? (hB - hA) / max(0.01, hB)
                        : (hA - hB) / max(0.01, max(hA, hB))
                    let capFrac = min(0.45, max(0.14, rawFrac))
                    let capEntity: ModelEntity
                    if let existing = towerSlots[slotIdx].capEntity {
                        capEntity = existing
                        capEntity.isEnabled = true
                    } else {
                        let created = ModelEntity(mesh: unitBoxMesh, materials: [])
                        created.name = "cap:\(fileIndex)"
                        towerSlots[slotIdx].container.addChild(created)
                        towerSlots[slotIdx].capEntity = created
                        capEntity = created
                    }
                    capEntity.position = SIMD3<Float>(0, 1.0 - capFrac, 0)
                    capEntity.scale = SIMD3<Float>(1.008, capFrac + 0.002, 1.008)
                    let capColor = fd.status == .grew ? palette.deltaCapGrew : palette.deltaCapShrank
                    capEntity.model?.materials = [
                        materials.matte(color: capColor, opacity: fillOpacity)
                    ]
                } else {
                    towerSlots[slotIdx].capEntity?.isEnabled = false
                }

                let shouldShowEdge = isDeletedGhost || !isLargeRepo || isLit || isSelected || isSpotlit
                let edgeColor = isDeletedGhost
                    ? palette.deltaColor(for: .deleted)
                    : ((isLit || isSpotlit || isSelected) ? palette.activeEdge : palette.cleanEdge)
                let edgeOpacity = (isDeletedGhost || isLit || isSpotlit || isSelected ? 1.0 : 0.72) * combinedGhost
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
                continue
            }

            // Single-commit mode
            towerSlots[slotIdx].capEntity?.isEnabled = false
            let state = model.stateAt(fileIndex: fileIndex, commit: k)
            let exists = model.existsAt(fileIndex: fileIndex, commit: k) || state == .deleted

            towerSlots[slotIdx].exists = exists
            if !exists {
                towerSlots[slotIdx].container.isEnabled = false
                towerSlots[slotIdx].renderedHeight = 0
                continue
            }

            towerSlots[slotIdx].container.isEnabled = true

            let loc = effectiveLOC(model: model, file: file, state: state, commit: k)
            let baseHeight = CityLayout.towerHeight(loc: loc)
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
            let isCyclic = showCycles && cyclicFiles.contains(file.path)
            let blastHop = blast?.distances[file.path]
            let isBlastOrigin = (blast != nil) && isSelected
            let isOverlayHit = isCyclic || (blastHop != nil) || isBlastOrigin
            let offboardingImpact = offboardingActive
                ? model.offboardingImpact(fileIndex: fileIndex, mutedAuthors: input.mutedAuthors)
                : .none

            let fillColor: CodeMapCore.RGBColor
            if isCyclic {
                fillColor = palette.cycleFill
            } else if let hop = blastHop {
                fillColor = palette.blastColor(forHop: hop)
            } else {
                fillColor = ThemePalette.lensColor(
                    model: model,
                    fileIndex: fileIndex,
                    commit: k,
                    lens: input.lens,
                    scheme: input.scheme,
                    mutedAuthors: input.mutedAuthors
                )
            }

            let offboardDim = offboardingActive && !offboardingImpact.exposed && !isSelected && !isOverlayHit
            let isLit: Bool
            if offboardingActive {
                isLit = offboardingImpact.exposed || isSelected || isSpotlit || isOverlayHit
            } else {
                isLit = (input.lens != .change) || (state != .clean) || isSelected || isSpotlit || isOverlayHit
            }
            let isOverlayMuted = hasAnalysisOverlay && !isOverlayHit && !isSelected
            let isDimmed = focusXform.ghost || (hasSpotlight && !isSpotlit && !isSelected) || isOverlayMuted || offboardDim

            let overlayOpacity: Float = isOverlayMuted ? Self.overlayDimOpacity : 1.0
            let offboardOpacity: Float = offboardDim ? Self.offboardingDimOpacity : 1.0
            let combinedGhost = focusOpacity * spotOpacity * overlayOpacity * offboardOpacity
            let fillOpacity: Float = isDimmed ? (0.96 * combinedGhost) : 1.0

            towerSlots[slotIdx].fillEntity.model?.materials = [
                materials.matte(color: fillColor, opacity: fillOpacity)
            ]

            let shouldShowEdge = !isLargeRepo || isLit || isSelected || isSpotlit || isOverlayHit
            let edgeColor: CodeMapCore.RGBColor
            if isCyclic {
                edgeColor = palette.cycleEdge
            } else {
                edgeColor = (isLit || isSpotlit || isSelected || isOverlayHit) ? palette.activeEdge : palette.cleanEdge
            }
            let edgeOpacity = (isLit || isSpotlit || isSelected || isOverlayHit ? 1.0 : 0.72) * combinedGhost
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

    // MARK: - Graph View (Force-Directed Octahedron Nodes + Batched Directional Edges)

    private func rebuildGraphNodes(model: CodeMapModel, graphLayout: GraphLayout) {
        graphNodesRoot.children.removeAll()
        graphSlots.removeAll(keepingCapacity: true)
        graphSlots.reserveCapacity(model.files.count)

        let disableQuietEdges = model.files.count > Self.largeRepoEdgeThreshold

        for pos in graphLayout.positions {
            let idx = pos.fileIndex
            guard idx >= 0, idx < model.files.count else { continue }

            let worldPos = SIMD3<Float>(pos.x, pos.y, pos.z)
            let container = Entity()
            container.name = "gnode:\(idx)"
            container.position = worldPos
            container.scale = SIMD3<Float>(repeating: 0.6)

            let fillEntity = ModelEntity(mesh: unitOctahedronMesh, materials: [])
            fillEntity.name = "file:\(idx)"
            container.addChild(fillEntity)

            var edgeEntity: ModelEntity?
            if !disableQuietEdges {
                let edge = ModelEntity(mesh: unitOctahedronEdgeMesh, materials: [])
                edge.name = "gedge:\(idx)"
                container.addChild(edge)
                edgeEntity = edge
            }

            graphNodesRoot.addChild(container)
            graphSlots.append(
                GraphNodeSlot(
                    fileIndex: idx,
                    container: container,
                    fillEntity: fillEntity,
                    edgeEntity: edgeEntity,
                    worldPos: worldPos,
                    radius: 0.6,
                    exists: false,
                    lit: false,
                    ghost: false,
                    normalEdgeColor: CodeMapCore.RGBColor(hex: 0x111111),
                    normalEdgeOpacity: 0.72,
                    normalEdgeVisible: !disableQuietEdges
                )
            )
        }
    }

    private func updateGraph(
        input: CitySceneInput,
        graphLayout: GraphLayout,
        palette: ScenePalette
    ) {
        let model = input.model
        let k = max(0, min(input.commitIndex, model.commitCount))
        let focus = currentFocusLayout
        let isLargeRepo = model.files.count > Self.largeRepoEdgeThreshold
        let spotlightSet = input.spotlightPaths
        let hasSpotlight = spotlightSet != nil

        for slotIdx in graphSlots.indices {
            let fileIndex = graphSlots[slotIdx].fileIndex
            guard fileIndex < model.files.count,
                  let graphPos = graphLayout.position(forFileIndex: fileIndex)
            else { continue }

            let file = model.files[fileIndex]
            let state = model.stateAt(fileIndex: fileIndex, commit: k)
            let exists = model.existsAt(fileIndex: fileIndex, commit: k) || state == .deleted

            graphSlots[slotIdx].exists = exists
            if !exists {
                graphSlots[slotIdx].container.isEnabled = false
                graphSlots[slotIdx].radius = 0
                graphSlots[slotIdx].lit = false
                continue
            }

            graphSlots[slotIdx].container.isEnabled = true

            let loc = effectiveLOC(model: model, file: file, state: state, commit: k)
            let radius = CityLayout.nodeRadius(loc: loc)
            let worldPos = SIMD3<Float>(graphPos.x, graphPos.y, graphPos.z)

            let focusXform = (focus != nil && fileIndex < focus!.files.count)
                ? focus!.files[fileIndex]
                : FileFocusTransform(offsetX: 0, offsetZ: 0, squash: 1.0, ghost: false)

            let isSelected = (input.selectedPath == file.path)
            let isSpotlit = spotlightSet?.contains(file.path) ?? false
            let isLit = (input.lens != .change) || (state != .clean) || isSelected || isSpotlit
            let isDimmed = focusXform.ghost || (hasSpotlight && !isSpotlit && !isSelected)

            graphSlots[slotIdx].worldPos = worldPos
            graphSlots[slotIdx].radius = radius
            graphSlots[slotIdx].lit = isLit
            graphSlots[slotIdx].ghost = isDimmed
            graphSlots[slotIdx].container.position = worldPos
            graphSlots[slotIdx].container.scale = SIMD3<Float>(repeating: radius)

            let fillColor = ThemePalette.lensColor(
                model: model,
                fileIndex: fileIndex,
                commit: k,
                lens: input.lens,
                scheme: input.scheme
            )

            let focusOpacity: Float = focusXform.ghost ? Self.ghostOpacity : 1.0
            let spotOpacity: Float = (hasSpotlight && !isSpotlit && !isSelected) ? Self.spotlightDimOpacity : 1.0
            let combinedGhost = focusOpacity * spotOpacity
            let fillOpacity: Float = isDimmed ? (0.96 * combinedGhost) : 1.0

            graphSlots[slotIdx].fillEntity.model?.materials = [
                materials.matte(color: fillColor, opacity: fillOpacity)
            ]

            let shouldShowEdge = !isLargeRepo || isLit || isSelected || isSpotlit
            let edgeColor = (isLit || isSpotlit || isSelected) ? palette.activeEdge : palette.cleanEdge
            let edgeOpacity = (isLit || isSpotlit || isSelected ? 1.0 : 0.72) * combinedGhost
            graphSlots[slotIdx].normalEdgeColor = edgeColor
            graphSlots[slotIdx].normalEdgeOpacity = edgeOpacity
            graphSlots[slotIdx].normalEdgeVisible = shouldShowEdge

            let isHovered = (hoveredFileIndex == fileIndex)
            if shouldShowEdge || isHovered {
                let edgeEntity: ModelEntity
                if let existing = graphSlots[slotIdx].edgeEntity {
                    edgeEntity = existing
                    edgeEntity.isEnabled = true
                } else {
                    let created = ModelEntity(mesh: unitOctahedronEdgeMesh, materials: [])
                    created.name = "gedge:\(fileIndex)"
                    graphSlots[slotIdx].container.addChild(created)
                    graphSlots[slotIdx].edgeEntity = created
                    edgeEntity = created
                }

                let finalEdgeColor = isHovered ? palette.beam : edgeColor
                let finalEdgeOpacity = isHovered ? 1.0 : edgeOpacity
                edgeEntity.model?.materials = [
                    materials.unlit(color: finalEdgeColor, opacity: finalEdgeOpacity, doubleSided: false)
                ]
            } else {
                graphSlots[slotIdx].edgeEntity?.isEnabled = false
            }
        }

        rebuildGraphEdges(input: input, graphLayout: graphLayout, palette: palette)
    }

    private func rebuildGraphEdges(
        input: CitySceneInput,
        graphLayout: GraphLayout,
        palette: ScenePalette
    ) {
        graphEdgesRoot.children.removeAll()
        guard !graphLayout.edges.isEmpty else { return }

        var hotFromSegs: [(SIMD3<Float>, SIMD3<Float>)] = []
        var hotToSegs: [(SIMD3<Float>, SIMD3<Float>)] = []
        var quietFromSegs: [(SIMD3<Float>, SIMD3<Float>)] = []
        var quietToSegs: [(SIMD3<Float>, SIMD3<Float>)] = []
        var dimmedSegs: [(SIMD3<Float>, SIMD3<Float>)] = []

        for edge in graphLayout.edges {
            guard edge.from < graphSlots.count, edge.to < graphSlots.count else { continue }
            let a = graphSlots[edge.from]
            let b = graphSlots[edge.to]
            guard a.exists && b.exists else { continue }

            let mid = (a.worldPos + b.worldPos) * 0.5
            let dim = a.ghost || b.ghost
            if dim {
                dimmedSegs.append((a.worldPos, b.worldPos))
            } else if a.lit && b.lit && input.lens == .change {
                hotFromSegs.append((a.worldPos, mid))
                hotToSegs.append((mid, b.worldPos))
            } else {
                quietFromSegs.append((a.worldPos, mid))
                quietToSegs.append((mid, b.worldPos))
            }
        }

        let baseRadius = max(0.032, min(0.085, input.layout.size * 0.0009))
        let hotRadius = baseRadius * 1.35

        func addEdgeBatch(
            name: String,
            segments: [(SIMD3<Float>, SIMD3<Float>)],
            radius: Float,
            color: CodeMapCore.RGBColor,
            opacity: Float
        ) {
            guard let mesh = ProceduralMeshes.makeLineSegmentsMesh(segments: segments, radius: radius, name: name) else {
                return
            }
            let entity = ModelEntity(
                mesh: mesh,
                materials: [materials.unlit(color: color, opacity: opacity, doubleSided: false)]
            )
            entity.name = name
            graphEdgesRoot.addChild(entity)
        }

        // Dimmed edges blend toward the scene background so they recede in both Light and Dark themes.
        let dimmedColor = CodeMapCore.RGBColor.lerp(palette.bg, palette.graphEdgeQuiet, t: Self.ghostOpacity)
        addEdgeBatch(name: "GraphEdgesDimmed", segments: dimmedSegs, radius: baseRadius * 0.85, color: dimmedColor, opacity: 0.55)
        addEdgeBatch(name: "GraphEdgesQuietFrom", segments: quietFromSegs, radius: baseRadius, color: palette.graphEdgeQuiet, opacity: 0.72)
        addEdgeBatch(name: "GraphEdgesQuietTo", segments: quietToSegs, radius: baseRadius, color: palette.graphEdgeQuietTo, opacity: 0.78)
        addEdgeBatch(name: "GraphEdgesHotFrom", segments: hotFromSegs, radius: hotRadius, color: palette.graphEdgeHot, opacity: 0.92)
        addEdgeBatch(name: "GraphEdgesHotTo", segments: hotToSegs, radius: hotRadius, color: palette.graphEdgeHotTo, opacity: 0.95)
    }

    // MARK: - Strata View (Batched Commit-Layered Slabs)

    private struct StrataBucketKey: Hashable {
        let colorHex: UInt32
        let opacityBucket: UInt8
    }

    private func updateStrata(
        input: CitySceneInput,
        strataLayout: StrataLayout,
        palette: ScenePalette
    ) {
        strataSlabsRoot.children.removeAll()
        strataEdgesRoot.children.removeAll()
        strataSlots.removeAll(keepingCapacity: true)
        strataSlots.reserveCapacity(input.model.files.count)

        let model = input.model
        let layout = input.layout
        let k = max(0, min(input.commitIndex, model.commitCount))
        let cutoff = min(k, max(0, model.commitCount - 1))
        let focus = currentFocusLayout
        let spotlightSet = input.spotlightPaths
        let hasSpotlight = spotlightSet != nil

        // Quantize commit color stops to keep batched draw calls low on deep histories.
        let maxColorBuckets = 32
        let commitCount = max(1, model.commitCount)

        var slabBatches: [StrataBucketKey: (color: CodeMapCore.RGBColor, opacity: Float, boxes: [(center: SIMD3<Float>, size: SIMD3<Float>)])] = [:]
        var hotEdgeBoxes: [(center: SIMD3<Float>, size: SIMD3<Float>)] = []
        var quietEdgeBoxes: [(center: SIMD3<Float>, size: SIMD3<Float>)] = []

        for fileIndex in 0..<model.files.count {
            guard fileIndex < layout.footprints.count else { continue }
            let file = model.files[fileIndex]
            let fp = layout.footprints[fileIndex]
            let focusXform = (focus != nil && fileIndex < focus!.files.count)
                ? focus!.files[fileIndex]
                : FileFocusTransform(offsetX: 0, offsetZ: 0, squash: 1.0, ghost: false)

            let column = strataLayout.column(forFileIndex: fileIndex)
            let visibleSlabs = column?.visibleSlabs(atCommit: k, commitCount: model.commitCount) ?? []
            let baseHeight = column?.visibleHeight(atCommit: k, commitCount: model.commitCount) ?? 0
            let renderedHeight = baseHeight * focusXform.squash
            let worldCenter = SIMD3<Float>(fp.x + focusXform.offsetX, 0, fp.z + focusXform.offsetZ)

            strataSlots.append(
                StrataColumnSlot(
                    fileIndex: fileIndex,
                    worldCenter: worldCenter,
                    footprintW: fp.w,
                    footprintD: fp.d,
                    renderedHeight: renderedHeight,
                    exists: !visibleSlabs.isEmpty
                )
            )

            guard !visibleSlabs.isEmpty else { continue }

            let isSelected = (input.selectedPath == file.path)
            let isSpotlit = spotlightSet?.contains(file.path) ?? false
            let focusOpacity: Float = focusXform.ghost ? Self.ghostOpacity : 1.0
            let spotOpacity: Float = (hasSpotlight && !isSpotlit && !isSelected) ? Self.spotlightDimOpacity : 1.0
            let combinedGhost = focusOpacity * spotOpacity

            for slab in visibleSlabs {
                let isHot = (slab.commitIndex == k) || (k >= model.commitCount && slab.commitIndex == cutoff && file.cur?.status != "clean")
                let color: CodeMapCore.RGBColor
                if isHot || commitCount <= maxColorBuckets {
                    color = ThemePalette.commitColor(index: slab.commitIndex, commitCount: commitCount)
                } else {
                    let bucketIdx = (slab.commitIndex * (maxColorBuckets - 1)) / max(1, commitCount - 1)
                    color = ThemePalette.commitColor(index: bucketIdx, commitCount: maxColorBuckets)
                }

                let rawOpacity: Float = (isHot ? 0.96 : 0.88) * combinedGhost
                let quantizedOpacity = (rawOpacity * 20.0).rounded() / 20.0
                let bucketKey = StrataBucketKey(
                    colorHex: color.hexUInt32,
                    opacityBucket: UInt8(max(0, min(100, (quantizedOpacity * 100.0).rounded())))
                )

                let slabH = max(0.04, slab.height * focusXform.squash)
                let centerY = (slab.y * focusXform.squash) + slabH * 0.5
                let box = (
                    center: SIMD3<Float>(worldCenter.x, centerY, worldCenter.z),
                    size: SIMD3<Float>(fp.w, slabH, fp.d)
                )

                if var existing = slabBatches[bucketKey] {
                    existing.boxes.append(box)
                    slabBatches[bucketKey] = existing
                } else {
                    slabBatches[bucketKey] = (color: color, opacity: quantizedOpacity, boxes: [box])
                }

                if isHot || isSelected || isSpotlit {
                    hotEdgeBoxes.append(box)
                } else if quietEdgeBoxes.count < Self.maxStrataQuietEdgeSlabs {
                    quietEdgeBoxes.append(box)
                }
            }
        }

        for (key, batch) in slabBatches {
            guard let mesh = ProceduralMeshes.makeBatchedBoxesMesh(boxes: batch.boxes) else { continue }
            let mat = materials.matte(color: batch.color, opacity: batch.opacity)
            let entity = ModelEntity(mesh: mesh, materials: [mat])
            entity.name = "StrataBatch:\(key.colorHex):\(key.opacityBucket)"
            strataSlabsRoot.addChild(entity)
        }

        let edgeThickness = max(0.018, min(0.055, input.layout.size * 0.00075))
        if let quietMesh = ProceduralMeshes.makeBatchedBoxEdgesMesh(
            boxes: quietEdgeBoxes,
            thickness: edgeThickness,
            name: "StrataQuietEdges"
        ) {
            let entity = ModelEntity(
                mesh: quietMesh,
                materials: [materials.unlit(color: palette.cleanEdge, opacity: 0.68, doubleSided: false)]
            )
            strataEdgesRoot.addChild(entity)
        }
        if let hotMesh = ProceduralMeshes.makeBatchedBoxEdgesMesh(
            boxes: hotEdgeBoxes,
            thickness: edgeThickness * 1.25,
            name: "StrataHotEdges"
        ) {
            let entity = ModelEntity(
                mesh: hotMesh,
                materials: [materials.unlit(color: palette.activeEdge, opacity: 0.98, doubleSided: false)]
            )
            strataEdgesRoot.addChild(entity)
        }
    }

    // MARK: - Selection Beam & Import Arcs (All Views)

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

        let couplingArcs = ModelEntity()
        couplingArcs.name = "TemporalCouplingArcs"
        couplingArcs.isEnabled = false
        selectionRoot.addChild(couplingArcs)
        couplingArcsEntity = couplingArcs

        blastArcsEntities = (1...4).map { hop in
            let entity = ModelEntity()
            entity.name = "BlastArcsHop\(hop)"
            entity.isEnabled = false
            selectionRoot.addChild(entity)
            return entity
        }

        let cycleArcs = ModelEntity()
        cycleArcs.name = "CycleImportArcs"
        cycleArcs.isEnabled = false
        selectionRoot.addChild(cycleArcs)
        cycleArcsEntity = cycleArcs
    }

    private func updateSelectionAndArcs(input: CitySceneInput, palette: ScenePalette) {
        let model = input.model
        let mode = input.viewMode

        // 1. Selection vertical coral pin
        if let selectedPath = input.selectedPath,
           let idx = model.byPath[selectedPath],
           let anchor = activeAnchor(forFileIndex: idx, viewMode: mode)
        {
            beamEntity?.isEnabled = true
            beamEntity?.position = anchor.beamOrigin
            beamEntity?.model?.materials = [
                materials.unlit(color: palette.beam, opacity: 0.94, doubleSided: false)
            ]
        } else {
            beamEntity?.isEnabled = false
        }

        // 2. Import & temporal coupling arcs
        var outgoingPairs: [(start: SIMD3<Float>, end: SIMD3<Float>)] = []
        var incomingPairs: [(start: SIMD3<Float>, end: SIMD3<Float>)] = []
        var couplingPairs: [(start: SIMD3<Float>, end: SIMD3<Float>)] = []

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
           let originAnchor = activeAnchor(forFileIndex: idx, viewMode: mode)
        {
            for targetIdx in model.outgoingImports(for: path) {
                if let targetAnchor = activeAnchor(forFileIndex: targetIdx, viewMode: mode) {
                    outgoingPairs.append((start: originAnchor.arcPoint, end: targetAnchor.arcPoint))
                }
            }
            for sourceIdx in model.incomingImports(for: path) {
                if let sourceAnchor = activeAnchor(forFileIndex: sourceIdx, viewMode: mode) {
                    incomingPairs.append((start: sourceAnchor.arcPoint, end: originAnchor.arcPoint))
                }
            }
            if input.showTemporalCoupling {
                for neighbor in model.temporalCouplings(for: path) {
                    if let targetAnchor = activeAnchor(forFileIndex: neighbor.fileIndex, viewMode: mode) {
                        couplingPairs.append((start: originAnchor.arcPoint, end: targetAnchor.arcPoint))
                    }
                }
            }
        } else if spotlitPaths.count >= 2 {
            for path in spotlitPaths.sorted() {
                guard let idx = model.byPath[path],
                      let originAnchor = activeAnchor(forFileIndex: idx, viewMode: mode)
                else { continue }
                for targetIdx in model.outgoingImports(for: path) {
                    let targetPath = model.files[targetIdx].path
                    guard spotlitPaths.contains(targetPath),
                          let targetAnchor = activeAnchor(forFileIndex: targetIdx, viewMode: mode)
                    else { continue }
                    outgoingPairs.append((start: originAnchor.arcPoint, end: targetAnchor.arcPoint))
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

        // Transitive blast-radius arcs (grouped by hop tier 1..4 for concentric coloring & opacity tapering)
        if let blast = input.blastRadius {
            incomingArcsEntity?.isEnabled = false
            var buckets: [[(start: SIMD3<Float>, end: SIMD3<Float>)]] = [[], [], [], []]
            var drawn = 0
            for edge in blast.edges {
                if drawn >= Self.maxBlastArcs { break }
                guard let fromIdx = model.byPath[edge.from],
                      let toIdx = model.byPath[edge.to],
                      let fromAnchor = activeAnchor(forFileIndex: fromIdx, viewMode: mode),
                      let toAnchor = activeAnchor(forFileIndex: toIdx, viewMode: mode)
                else { continue }
                let bucket = max(0, min(edge.depth - 1, buckets.count - 1))
                buckets[bucket].append((start: fromAnchor.arcPoint, end: toAnchor.arcPoint))
                drawn += 1
            }

            let hopOpacities: [Float] = [0.95, 0.80, 0.65, 0.50]
            for (idx, entity) in blastArcsEntities.enumerated() {
                if let mesh = ProceduralMeshes.makeBezierArcsMesh(arcs: buckets[idx], radius: arcRadius) {
                    entity.model = ModelComponent(
                        mesh: mesh,
                        materials: [
                            materials.unlit(
                                color: palette.blastArcColor(forHop: idx + 1),
                                opacity: hopOpacities[idx],
                                doubleSided: false
                            )
                        ]
                    )
                    entity.isEnabled = true
                } else {
                    entity.isEnabled = false
                }
            }
        } else {
            for entity in blastArcsEntities {
                entity.isEnabled = false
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

        // Bold coral circular import arcs when Cycles mode is active
        if input.showCycles, !model.cycles.edges.isEmpty {
            var cyclePairs: [(start: SIMD3<Float>, end: SIMD3<Float>)] = []
            var selfLoops: [SIMD3<Float>] = []
            var drawn = 0
            for edge in model.cycles.edges {
                if drawn >= Self.maxCycleArcs { break }
                guard let fromIdx = model.byPath[edge.from],
                      let toIdx = model.byPath[edge.to],
                      let fromAnchor = activeAnchor(forFileIndex: fromIdx, viewMode: mode),
                      let toAnchor = activeAnchor(forFileIndex: toIdx, viewMode: mode)
                else { continue }
                if fromIdx == toIdx {
                    selfLoops.append(fromAnchor.arcPoint)
                } else {
                    cyclePairs.append((start: fromAnchor.arcPoint, end: toAnchor.arcPoint))
                }
                drawn += 1
            }

            if let cycleMesh = ProceduralMeshes.makeBezierArcsMesh(
                arcs: cyclePairs,
                selfLoops: selfLoops,
                radius: arcRadius * 1.15
            ) {
                cycleArcsEntity?.model = ModelComponent(
                    mesh: cycleMesh,
                    materials: [materials.unlit(color: palette.cycleArc, opacity: 0.96, doubleSided: false)]
                )
                cycleArcsEntity?.isEnabled = true
            } else {
                cycleArcsEntity?.isEnabled = false
            }
        } else {
            cycleArcsEntity?.isEnabled = false
        }

        if let couplingMesh = ProceduralMeshes.makeDashedBezierArcsMesh(arcs: couplingPairs, radius: arcRadius * 0.92) {
            couplingArcsEntity?.model = ModelComponent(
                mesh: couplingMesh,
                materials: [materials.unlit(color: palette.arcCoupling, opacity: 0.95, doubleSided: false)]
            )
            couplingArcsEntity?.isEnabled = true
        } else {
            couplingArcsEntity?.isEnabled = false
        }
    }

    private struct FileAnchor {
        let beamOrigin: SIMD3<Float>
        let arcPoint: SIMD3<Float>
        let labelPoint: SIMD3<Float>
        let center: SIMD3<Float>
        let halfW: Float
        let halfD: Float
        let height: Float
    }

    private func activeAnchor(forFileIndex index: Int, viewMode: CodeMapViewMode) -> FileAnchor? {
        switch viewMode {
        case .city:
            guard let slot = towerSlot(forFileIndex: index), slot.exists else { return nil }
            let top = SIMD3<Float>(slot.worldCenter.x, slot.renderedHeight, slot.worldCenter.z)
            return FileAnchor(
                beamOrigin: top,
                arcPoint: SIMD3<Float>(top.x, top.y + 0.15, top.z),
                labelPoint: SIMD3<Float>(top.x, top.y + 1.35, top.z),
                center: SIMD3<Float>(slot.worldCenter.x, slot.renderedHeight * 0.5, slot.worldCenter.z),
                halfW: max(4.5, slot.footprintW * 2.4),
                halfD: max(4.5, slot.footprintD * 2.4),
                height: max(6.0, slot.renderedHeight * 1.4)
            )

        case .graph:
            guard let slot = graphSlot(forFileIndex: index), slot.exists else { return nil }
            return FileAnchor(
                beamOrigin: slot.worldPos,
                arcPoint: slot.worldPos,
                labelPoint: SIMD3<Float>(slot.worldPos.x, slot.worldPos.y + slot.radius + 1.15, slot.worldPos.z),
                center: slot.worldPos,
                halfW: max(5.0, slot.radius * 4.0),
                halfD: max(5.0, slot.radius * 4.0),
                height: max(5.0, slot.radius * 4.0)
            )

        case .strata:
            guard let slot = strataSlot(forFileIndex: index), slot.exists else { return nil }
            let top = SIMD3<Float>(slot.worldCenter.x, slot.renderedHeight, slot.worldCenter.z)
            return FileAnchor(
                beamOrigin: top,
                arcPoint: SIMD3<Float>(top.x, top.y + 0.15, top.z),
                labelPoint: SIMD3<Float>(top.x, top.y + 1.35, top.z),
                center: SIMD3<Float>(slot.worldCenter.x, slot.renderedHeight * 0.5, slot.worldCenter.z),
                halfW: max(4.5, slot.footprintW * 2.4),
                halfD: max(4.5, slot.footprintD * 2.4),
                height: max(6.0, slot.renderedHeight * 1.4)
            )
        }
    }

    private func towerSlot(forFileIndex index: Int) -> TowerSlot? {
        guard let i = towerSlotIndex(forFileIndex: index) else { return nil }
        return towerSlots[i]
    }

    private func graphSlot(forFileIndex index: Int) -> GraphNodeSlot? {
        guard let i = graphSlotIndex(forFileIndex: index) else { return nil }
        return graphSlots[i]
    }

    private func effectiveLOC(model: CodeMapModel, file: ModelFile, state: FileState, commit k: Int) -> Int {
        if state == .deleted {
            let prevIdx = max(0, min(k - 1, file.locAt.count - 1))
            return file.locAt.isEmpty ? 1 : max(1, file.locAt[prevIdx])
        }
        return max(1, model.locAt(fileIndex: file.index, commit: k))
    }

    // MARK: - Camera Framing & Tween Loop

    private func snapCameraForActiveView(input: CitySceneInput) {
        if input.viewMode == .graph {
            let graphLayout = resolvedGraphLayout(for: input)
            let bounds = graphLayout.bounds()
            cameraRig.snapToFitCity(
                citySize: max(input.layout.size, max(bounds.halfWidth, bounds.halfDepth) * 2.0),
                preset: input.cameraPreset,
                viewportSize: viewportSize
            )
            cameraRig.animateToFitBox(
                center: SIMD3<Float>(bounds.centerX, bounds.centerY, bounds.centerZ),
                halfWidth: bounds.halfWidth,
                halfDepth: bounds.halfDepth,
                maxHeight: bounds.halfHeight * 2.0,
                preset: input.cameraPreset,
                viewportSize: viewportSize,
                duration: .milliseconds(1)
            )
            cameraRig.step(now: ContinuousClock.now + .milliseconds(10))
            applyCameraTransform()
        } else {
            cameraRig.snapToFitCity(
                citySize: input.layout.size,
                preset: input.cameraPreset,
                viewportSize: viewportSize
            )
            applyCameraTransform()
        }
    }

    private func frameWholeActiveView(input: CitySceneInput, preset: CameraPreset) {
        switch input.viewMode {
        case .graph:
            let graphLayout = resolvedGraphLayout(for: input)
            let visibleIndices = graphSlots.filter(\.exists).map(\.fileIndex)
            let bounds = graphLayout.bounds(forFileIndices: visibleIndices.isEmpty ? nil : visibleIndices)
            cameraRig.animateToFitBox(
                center: SIMD3<Float>(bounds.centerX, bounds.centerY, bounds.centerZ),
                halfWidth: bounds.halfWidth,
                halfDepth: bounds.halfDepth,
                maxHeight: bounds.halfHeight * 2.0,
                preset: preset,
                viewportSize: viewportSize
            )
            startCameraTweenIfNeeded()

        case .strata:
            let half = input.layout.size * 0.52
            let maxH = max(10.0, strataSlots.map(\.renderedHeight).max() ?? (input.layout.size * 0.25))
            cameraRig.animateToFitBox(
                center: SIMD3<Float>(0, maxH * 0.22, 0),
                halfWidth: half,
                halfDepth: half,
                maxHeight: maxH,
                preset: preset,
                viewportSize: viewportSize
            )
            startCameraTweenIfNeeded()

        case .city:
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
    }

    private func frameSingleFile(fileIndex: Int, input: CitySceneInput) {
        guard let anchor = activeAnchor(forFileIndex: fileIndex, viewMode: input.viewMode) else {
            frameFocusOrWholeView(input: input)
            return
        }
        cameraRig.animateToFitBox(
            center: anchor.center,
            halfWidth: anchor.halfW,
            halfDepth: anchor.halfD,
            maxHeight: anchor.height,
            viewportSize: viewportSize
        )
        startCameraTweenIfNeeded()
    }

    private func frameSelectionOrFocus(input: CitySceneInput) {
        if let selectedPath = input.selectedPath,
           let idx = input.model.byPath[selectedPath]
        {
            frameSingleFile(fileIndex: idx, input: input)
            return
        }
        frameFocusOrWholeView(input: input)
    }

    private func frameFocusOrWholeView(input: CitySceneInput) {
        let normalizedFocus = input.focusPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        if input.viewMode == .graph {
            let graphLayout = resolvedGraphLayout(for: input)
            let scopedIndices: [Int]
            if normalizedFocus.isEmpty {
                scopedIndices = graphSlots.filter(\.exists).map(\.fileIndex)
            } else {
                scopedIndices = graphSlots.filter { slot in
                    guard slot.exists, slot.fileIndex < input.model.files.count else { return false }
                    let p = input.model.files[slot.fileIndex].path
                    return p == normalizedFocus || p.hasPrefix("\(normalizedFocus)/")
                }.map(\.fileIndex)
            }
            let bounds = graphLayout.bounds(forFileIndices: scopedIndices.isEmpty ? nil : scopedIndices)
            cameraRig.animateToFitBox(
                center: SIMD3<Float>(bounds.centerX, bounds.centerY, bounds.centerZ),
                halfWidth: bounds.halfWidth,
                halfDepth: bounds.halfDepth,
                maxHeight: bounds.halfHeight * 2.0,
                viewportSize: viewportSize
            )
            startCameraTweenIfNeeded()
            return
        }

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
            frameWholeActiveView(input: input, preset: input.cameraPreset)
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

        let mode = input.viewMode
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

        // 1. Selected file pill (highest priority, all 3 views)
        if let selectedPath = input.selectedPath,
           let idx = input.model.byPath[selectedPath],
           let anchor = activeAnchor(forFileIndex: idx, viewMode: mode)
        {
            if let screenPt = cameraRig.project(anchor.labelPoint, viewportSize: viewportSize) {
                tryAccept(
                    id: "sel:\(selectedPath)",
                    text: selectedPath,
                    screenPoint: screenPt,
                    kind: .selectedFile(path: selectedPath),
                    priority: true
                )
            }
        }

        // 2. Guide spotlit file pills (all 3 views, excluding selected file)
        if let spotlit = input.spotlightPaths, !spotlit.isEmpty {
            let cameraPos = cameraRig.cameraPosition
            var spotCandidates: [(path: String, name: String, pt: CGPoint, dist2: Float)] = []
            for path in spotlit where path != input.selectedPath {
                guard let idx = input.model.byPath[path],
                      let anchor = activeAnchor(forFileIndex: idx, viewMode: mode)
                else { continue }
                if let screenPt = cameraRig.project(anchor.labelPoint, viewportSize: viewportSize) {
                    let dist2 = simd_distance_squared(anchor.labelPoint, cameraPos)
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

        // 3. Clickable district labels (City and Strata views only; hidden in Graph view).
        if mode != .graph {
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
        }

        projectedLabels = result
    }
}
