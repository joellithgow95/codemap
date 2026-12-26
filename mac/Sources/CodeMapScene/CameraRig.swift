import Foundation
import RealityKit
import simd
import CodeMapCore

/// Deterministic orbit/pan/zoom camera rig driving a RealityKit `PerspectiveCamera`.
@MainActor
final class CameraRig {
    static let minPitch: Float = 0.08
    static let maxPitch: Float = 1.54
    static let fovDegrees: Float = 55.0

    struct State: Equatable {
        var target: SIMD3<Float>
        var yaw: Float
        var pitch: Float
        var distance: Float
    }

    private struct Tween {
        let start: State
        let end: State
        let startTime: ContinuousClock.Instant
        let duration: Duration
    }

    private(set) var state: State
    private(set) var citySize: Float = 48.0
    private var tween: Tween?

    var isAnimating: Bool {
        tween != nil
    }

    init(citySize: Float = 48.0) {
        self.citySize = max(16.0, citySize)
        self.state = State(
            target: .zero,
            yaw: 0.72,
            pitch: 0.62,
            distance: max(24.0, citySize * 1.15)
        )
    }

    func updateCitySize(_ size: Float) {
        self.citySize = max(16.0, size)
    }

    static func angles(for preset: CameraPreset, currentYaw: Float) -> (yaw: Float, pitch: Float) {
        switch preset {
        case .iso:
            return (0.72, 0.62)
        case .top:
            // Keep north upright (+Z downward) for crisp plan reading.
            return (0.0, 1.52)
        case .front:
            return (0.0, 0.34)
        case .side:
            return (.pi * 0.5, 0.34)
        }
    }

    func cancelTween() {
        tween = nil
    }

    func snapToFitCity(
        citySize: Float,
        preset: CameraPreset,
        viewportSize: CGSize
    ) {
        self.citySize = max(16.0, citySize)
        let angles = Self.angles(for: preset, currentYaw: state.yaw)
        let half = citySize * 0.52
        let fitted = fitDistance(
            halfWidth: half,
            halfDepth: half,
            maxHeight: max(10.0, citySize * 0.25),
            pitch: angles.pitch,
            viewportSize: viewportSize
        )
        tween = nil
        state = State(
            target: SIMD3<Float>(0, 0, 0),
            yaw: angles.yaw,
            pitch: angles.pitch,
            distance: fitted
        )
    }

    func animateToPreset(
        _ preset: CameraPreset,
        viewportSize: CGSize,
        duration: Duration = .milliseconds(460)
    ) {
        let angles = Self.angles(for: preset, currentYaw: state.yaw)
        let targetState = State(
            target: state.target,
            yaw: angles.yaw,
            pitch: angles.pitch,
            distance: clampDistance(state.distance)
        )
        startTween(to: targetState, duration: duration)
    }

    func animateToFitBox(
        center: SIMD3<Float>,
        halfWidth: Float,
        halfDepth: Float,
        maxHeight: Float,
        preset: CameraPreset? = nil,
        viewportSize: CGSize,
        duration: Duration = .milliseconds(480)
    ) {
        let yaw: Float
        let pitch: Float
        if let preset {
            let angles = Self.angles(for: preset, currentYaw: state.yaw)
            yaw = angles.yaw
            pitch = angles.pitch
        } else {
            yaw = state.yaw
            pitch = state.pitch
        }
        let dist = fitDistance(
            halfWidth: halfWidth,
            halfDepth: halfDepth,
            maxHeight: maxHeight,
            pitch: pitch,
            viewportSize: viewportSize
        )
        startTween(
            to: State(target: center, yaw: yaw, pitch: pitch, distance: dist),
            duration: duration
        )
    }

    func orbit(deltaX: Float, deltaY: Float) {
        cancelTween()
        state.yaw -= deltaX * 0.0072
        state.pitch = Self.clamp(state.pitch + deltaY * 0.0072, min: Self.minPitch, max: Self.maxPitch)
    }

    func pan(deltaX: Float, deltaY: Float, viewportHeight: Float) {
        cancelTween()
        let safeHeight = max(200.0, viewportHeight)
        let fovRad = Self.fovDegrees * .pi / 180.0
        let worldPerPixel = (2.0 * state.distance * tan(fovRad * 0.5)) / safeHeight

        let right = SIMD3<Float>(cos(state.yaw), 0, -sin(state.yaw))
        let forward = SIMD3<Float>(-sin(state.yaw), 0, -cos(state.yaw))

        // Dragging right moves the world right (target moves left along -right).
        state.target -= right * (deltaX * worldPerPixel)
        // Dragging down moves the world down (target moves along +forward / camera-forward on ground).
        let pitchScale = 1.0 / max(0.32, sin(state.pitch))
        state.target += forward * (deltaY * worldPerPixel * min(2.4, pitchScale))

        let limit = citySize * 1.4
        state.target.x = Self.clamp(state.target.x, min: -limit, max: limit)
        state.target.z = Self.clamp(state.target.z, min: -limit, max: limit)
    }

    func zoom(byFactor factor: Float) {
        cancelTween()
        guard factor > 0.01 else { return }
        state.distance = clampDistance(state.distance / factor)
    }

    func step(now: ContinuousClock.Instant) {
        guard let tween else { return }
        let elapsed = tween.startTime.duration(to: now)
        let elapsedSeconds = Self.seconds(elapsed)
        let totalSeconds = max(0.001, Self.seconds(tween.duration))
        let rawT = min(1.0, max(0.0, elapsedSeconds / totalSeconds))
        let eased = Float(1.0 - pow(1.0 - rawT, 3.0))

        let shortestYawDelta = Self.shortestAngleDelta(from: tween.start.yaw, to: tween.end.yaw)
        state = State(
            target: simd_mix(tween.start.target, tween.end.target, SIMD3<Float>(repeating: eased)),
            yaw: tween.start.yaw + shortestYawDelta * eased,
            pitch: tween.start.pitch + (tween.end.pitch - tween.start.pitch) * eased,
            distance: tween.start.distance + (tween.end.distance - tween.start.distance) * eased
        )

        if rawT >= 1.0 {
            state = tween.end
            self.tween = nil
        }
    }

    // MARK: - Camera Transform & Exact Projection

    var cameraPosition: SIMD3<Float> {
        let cosPitch = cos(state.pitch)
        let dir = SIMD3<Float>(
            sin(state.yaw) * cosPitch,
            sin(state.pitch),
            cos(state.yaw) * cosPitch
        )
        return state.target + dir * state.distance
    }

    var cameraMatrix: simd_float4x4 {
        let eye = cameraPosition
        let forward = simd_normalize(state.target - eye) // -Z in camera local space
        let worldUp = SIMD3<Float>(0, 1, 0)
        let right = simd_normalize(simd_cross(forward, worldUp))
        let up = simd_cross(right, forward)

        return simd_float4x4(columns: (
            SIMD4<Float>(right.x, right.y, right.z, 0),
            SIMD4<Float>(up.x, up.y, up.z, 0),
            SIMD4<Float>(-forward.x, -forward.y, -forward.z, 0),
            SIMD4<Float>(eye.x, eye.y, eye.z, 1)
        ))
    }

    func apply(to camera: PerspectiveCamera) {
        camera.transform = Transform(matrix: cameraMatrix)
        camera.camera.fieldOfViewInDegrees = Self.fovDegrees
        camera.camera.near = max(0.1, citySize * 0.002)
        camera.camera.far = max(600.0, citySize * 12.0)
    }

    /// Projects a 3D world point into SwiftUI view coordinates (origin top-left).
    /// Returns `nil` when the point lies behind the camera or outside the viewport.
    func project(_ worldPoint: SIMD3<Float>, viewportSize: CGSize) -> CGPoint? {
        let w = Float(viewportSize.width)
        let h = Float(viewportSize.height)
        guard w > 1, h > 1 else { return nil }

        let viewMatrix = simd_inverse(cameraMatrix)
        let viewPos = viewMatrix * SIMD4<Float>(worldPoint.x, worldPoint.y, worldPoint.z, 1.0)
        // Camera looks along -Z in right-handed view space.
        guard viewPos.z < -0.1 else { return nil }

        let tanHalfFovY = tan(Self.fovDegrees * .pi / 360.0)
        let aspect = w / h
        let ndcX = (viewPos.x / (-viewPos.z)) / (tanHalfFovY * aspect)
        let ndcY = (viewPos.y / (-viewPos.z)) / tanHalfFovY

        guard abs(ndcX) <= 1.05, abs(ndcY) <= 1.05 else { return nil }

        let screenX = CGFloat((ndcX + 1.0) * 0.5 * w)
        let screenY = CGFloat((1.0 - ndcY) * 0.5 * h)
        return CGPoint(x: screenX, y: screenY)
    }

    /// Computes a normalized world-space picking ray through a SwiftUI view coordinate (origin top-left).
    /// Exact mathematical inverse of `project(_:viewportSize:)`.
    func ray(at screenPoint: CGPoint, viewportSize: CGSize) -> (origin: SIMD3<Float>, direction: SIMD3<Float>)? {
        let w = Float(viewportSize.width)
        let h = Float(viewportSize.height)
        guard w > 1, h > 1 else { return nil }

        let ndcX = (Float(screenPoint.x) / w) * 2.0 - 1.0
        let ndcY = 1.0 - (Float(screenPoint.y) / h) * 2.0
        let tanHalfFovY = tan(Self.fovDegrees * .pi / 360.0)
        let aspect = w / h

        let viewDir = simd_normalize(SIMD3<Float>(
            ndcX * tanHalfFovY * aspect,
            ndcY * tanHalfFovY,
            -1.0
        ))
        let cam = cameraMatrix
        let origin = SIMD3<Float>(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)
        let worldDir4 = cam * SIMD4<Float>(viewDir.x, viewDir.y, viewDir.z, 0.0)
        let direction = simd_normalize(SIMD3<Float>(worldDir4.x, worldDir4.y, worldDir4.z))
        return (origin, direction)
    }

    // MARK: - Helpers

    private func startTween(to targetState: State, duration: Duration) {
        tween = Tween(
            start: state,
            end: targetState,
            startTime: ContinuousClock.now,
            duration: duration
        )
    }

    private func clampDistance(_ d: Float) -> Float {
        let minDist = max(4.0, citySize * 0.08)
        let maxDist = max(120.0, citySize * 4.5)
        return Self.clamp(d, min: minDist, max: maxDist)
    }

    private func fitDistance(
        halfWidth: Float,
        halfDepth: Float,
        maxHeight: Float,
        pitch: Float,
        viewportSize: CGSize
    ) -> Float {
        let radius = max(3.5, hypot(max(halfWidth, halfDepth), maxHeight * 0.45))
        let aspect = viewportSize.height > 1 ? Float(viewportSize.width / viewportSize.height) : 1.5
        let halfFovY = Self.fovDegrees * .pi / 360.0
        let tanY = tan(halfFovY)
        let tanX = tanY * max(0.6, aspect)
        let limitingTan = min(tanX, tanY)
        let pitchMargin: Float = pitch > 1.3 ? 1.18 : 1.12
        let dist = (radius * pitchMargin) / max(0.2, limitingTan)
        return clampDistance(dist)
    }

    private static func shortestAngleDelta(from a: Float, to b: Float) -> Float {
        var delta = (b - a).truncatingRemainder(dividingBy: .pi * 2)
        if delta > .pi { delta -= .pi * 2 }
        if delta < -.pi { delta += .pi * 2 }
        return delta
    }

    private static func clamp(_ value: Float, min lo: Float, max hi: Float) -> Float {
        Swift.max(lo, Swift.min(hi, value))
    }

    private static func seconds(_ duration: Duration) -> Double {
        let comps = duration.components
        return Double(comps.seconds) + Double(comps.attoseconds) * 1e-18
    }
}
