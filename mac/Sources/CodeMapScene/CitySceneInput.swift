import Foundation
import CodeMapCore

/// Immutable snapshot of application state rendered by `CityRealityView`.
public struct CitySceneInput: Equatable, Sendable {
    public var model: CodeMapModel
    public var layout: CityLayout
    public var commitIndex: Int
    public var lens: CodeMapLens
    public var focusPath: String
    public var selectedPath: String?
    public var spotlightPaths: Set<String>?
    public var scheme: ResolvedScheme
    public var cameraPreset: CameraPreset
    public var cameraResetTrigger: Int
    public var frameSelectionTrigger: Int

    public init(
        model: CodeMapModel,
        layout: CityLayout,
        commitIndex: Int,
        lens: CodeMapLens,
        focusPath: String,
        selectedPath: String?,
        spotlightPaths: Set<String>?,
        scheme: ResolvedScheme,
        cameraPreset: CameraPreset,
        cameraResetTrigger: Int = 0,
        frameSelectionTrigger: Int = 0
    ) {
        self.model = model
        self.layout = layout
        self.commitIndex = commitIndex
        self.lens = lens
        self.focusPath = focusPath
        self.selectedPath = selectedPath
        self.spotlightPaths = spotlightPaths
        self.scheme = scheme
        self.cameraPreset = cameraPreset
        self.cameraResetTrigger = cameraResetTrigger
        self.frameSelectionTrigger = frameSelectionTrigger
    }
}
