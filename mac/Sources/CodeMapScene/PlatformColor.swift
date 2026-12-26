import Foundation
import SwiftUI
import RealityKit
import CodeMapCore

// Cross-platform color helpers without importing AppKit or UIKit directly.
// RealityKit exports `SimpleMaterial.Color` (aliased to NSColor on macOS and UIColor on visionOS/iOS).
extension CodeMapCore.RGBColor {
    var swiftUIColor: Color {
        Color(.sRGB, red: Double(r), green: Double(g), blue: Double(b), opacity: 1.0)
    }

    func materialColor(alpha: Float = 1.0) -> SimpleMaterial.Color {
        SimpleMaterial.Color(
            red: CGFloat(r),
            green: CGFloat(g),
            blue: CGFloat(b),
            alpha: CGFloat(alpha)
        )
    }

    func lightColor() -> DirectionalLightComponent.Color {
        DirectionalLightComponent.Color(
            red: CGFloat(r),
            green: CGFloat(g),
            blue: CGFloat(b),
            alpha: 1.0
        )
    }
}

/// Caches RealityKit matte and unlit materials keyed by quantized sRGB hex + opacity.
@MainActor
final class SceneMaterialCache {
    private struct MaterialKey: Hashable {
        let hex: UInt32
        let alphaBucket: UInt8
        let doubleSided: Bool
    }

    private var matteCache: [MaterialKey: PhysicallyBasedMaterial] = [:]
    private var unlitCache: [MaterialKey: UnlitMaterial] = [:]

    func matte(color: CodeMapCore.RGBColor, opacity: Float = 1.0) -> PhysicallyBasedMaterial {
        let clamped = max(0.0, min(1.0, opacity))
        let bucket = UInt8((clamped * 100.0).rounded())
        let key = MaterialKey(hex: color.hexUInt32, alphaBucket: bucket, doubleSided: false)
        if let existing = matteCache[key] {
            return existing
        }

        var mat = PhysicallyBasedMaterial()
        mat.baseColor = .init(tint: color.materialColor(alpha: 1.0))
        mat.roughness = .init(floatLiteral: 0.88)
        mat.metallic = .init(floatLiteral: 0.0)
        mat.specular = .init(floatLiteral: 0.06)
        if bucket < 99 {
            mat.blending = .transparent(opacity: .init(floatLiteral: Float(bucket) / 100.0))
            mat.writesDepth = false
        } else {
            mat.blending = .opaque
            mat.writesDepth = true
        }
        matteCache[key] = mat
        return mat
    }

    func unlit(color: CodeMapCore.RGBColor, opacity: Float = 1.0, doubleSided: Bool = true) -> UnlitMaterial {
        let clamped = max(0.0, min(1.0, opacity))
        let bucket = UInt8((clamped * 100.0).rounded())
        let key = MaterialKey(hex: color.hexUInt32, alphaBucket: bucket, doubleSided: doubleSided)
        if let existing = unlitCache[key] {
            return existing
        }

        var mat = UnlitMaterial(color: color.materialColor(alpha: 1.0), applyPostProcessToneMap: false)
        mat.faceCulling = doubleSided ? .none : .back
        if bucket < 99 {
            mat.blending = .transparent(opacity: .init(floatLiteral: Float(bucket) / 100.0))
            mat.writesDepth = false
        } else {
            mat.blending = .opaque
            mat.writesDepth = true
        }
        unlitCache[key] = mat
        return mat
    }
}
