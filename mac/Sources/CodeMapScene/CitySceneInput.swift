import Foundation
import CodeMapCore

/// Immutable snapshot of application state rendered by `CityRealityView`.
public struct CitySceneInput: Equatable, Sendable {
    public var repositoryID: String
    public var model: CodeMapModel
    public var layout: CityLayout
    public var graphLayout: GraphLayout?
    public var strataLayout: StrataLayout?
    public var viewMode: CodeMapViewMode
    public var commitIndex: Int
    public var compareBaseIndex: Int?
    public var lens: CodeMapLens
    public var focusPath: String
    public var selectedPath: String?
    public var spotlightPaths: Set<String>?
    public var blastRadius: BlastRadiusResult?
    public var showCycles: Bool
    public var mutedAuthors: Set<String>
    public var scheme: ResolvedScheme
    public var cameraPreset: CameraPreset
    public var showTemporalCoupling: Bool
    public var cameraResetTrigger: Int
    public var frameSelectionTrigger: Int

    public init(
        repositoryID: String = "",
        model: CodeMapModel,
        layout: CityLayout,
        graphLayout: GraphLayout? = nil,
        strataLayout: StrataLayout? = nil,
        viewMode: CodeMapViewMode = .city,
        commitIndex: Int,
        compareBaseIndex: Int? = nil,
        lens: CodeMapLens,
        focusPath: String,
        selectedPath: String?,
        spotlightPaths: Set<String>?,
        blastRadius: BlastRadiusResult? = nil,
        showCycles: Bool = false,
        mutedAuthors: Set<String> = [],
        scheme: ResolvedScheme,
        cameraPreset: CameraPreset,
        showTemporalCoupling: Bool = true,
        cameraResetTrigger: Int = 0,
        frameSelectionTrigger: Int = 0
    ) {
        self.repositoryID = repositoryID.isEmpty
            ? "\(model.document.source ?? "local")|\(model.document.owner ?? "")|\(model.document.repo)"
            : repositoryID
        self.model = model
        self.layout = layout
        self.graphLayout = graphLayout
        self.strataLayout = strataLayout
        self.viewMode = viewMode
        self.commitIndex = commitIndex
        self.compareBaseIndex = compareBaseIndex
        self.lens = lens
        self.focusPath = focusPath
        self.selectedPath = selectedPath
        self.spotlightPaths = spotlightPaths
        self.blastRadius = blastRadius
        self.showCycles = showCycles
        self.mutedAuthors = mutedAuthors
        self.scheme = scheme
        self.cameraPreset = cameraPreset
        self.showTemporalCoupling = showTemporalCoupling
        self.cameraResetTrigger = cameraResetTrigger
        self.frameSelectionTrigger = frameSelectionTrigger
    }
}
