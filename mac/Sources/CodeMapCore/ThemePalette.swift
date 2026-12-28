import Foundation
import simd

public enum ColorSchemeMode: String, Codable, Sendable, CaseIterable, Hashable {
    case system
    case light
    case dark
}

public enum ResolvedScheme: String, Codable, Sendable, CaseIterable, Hashable {
    case light
    case dark
}

public struct RGBColor: Sendable, Equatable, Hashable {
    public let r: Float
    public let g: Float
    public let b: Float

    public init(r: Float, g: Float, b: Float) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(hex: UInt32) {
        self.r = Float((hex >> 16) & 0xFF) / 255.0
        self.g = Float((hex >> 8) & 0xFF) / 255.0
        self.b = Float(hex & 0xFF) / 255.0
    }

    public var simd3: SIMD3<Float> {
        SIMD3<Float>(r, g, b)
    }

    public var hexUInt32: UInt32 {
        let ri = UInt32(max(0, min(255, Int((r * 255.0).rounded()))))
        let gi = UInt32(max(0, min(255, Int((g * 255.0).rounded()))))
        let bi = UInt32(max(0, min(255, Int((b * 255.0).rounded()))))
        return (ri << 16) | (gi << 8) | bi
    }

    public static func lerp(_ a: RGBColor, _ b: RGBColor, t: Float) -> RGBColor {
        let clamped = max(0, min(1, t))
        return RGBColor(
            r: a.r + (b.r - a.r) * clamped,
            g: a.g + (b.g - a.g) * clamped,
            b: a.b + (b.b - a.b) * clamped
        )
    }

    public static func sampleStops(t: Float, stops: [RGBColor]) -> RGBColor {
        guard !stops.isEmpty else { return RGBColor(r: 0, g: 0, b: 0) }
        if stops.count == 1 { return stops[0] }
        let x = min(0.999, max(0, t)) * Float(stops.count - 1)
        let i = Int(floor(x))
        let frac = x - Float(i)
        let nextIndex = min(i + 1, stops.count - 1)
        return lerp(stops[i], stops[nextIndex], t: frac)
    }
}

public struct ScenePalette: Sendable, Equatable {
    public let bg: RGBColor
    public let fog: RGBColor
    public let gridMajor: RGBColor
    public let gridMinor: RGBColor
    public let gridOpacity: Float
    public let hemiSky: RGBColor
    public let hemiGround: RGBColor
    public let hemiIntensity: Float
    public let keyLight: RGBColor
    public let keyIntensity: Float
    public let fillLight: RGBColor
    public let fillIntensity: Float
    public let cleanFill: RGBColor
    public let cleanEdge: RGBColor
    public let activeEdge: RGBColor
    public let districtTop: RGBColor
    public let districtSub: RGBColor
    public let districtFocus: RGBColor
    public let districtHot: RGBColor
    public let beam: RGBColor
    public let arcOut: RGBColor
    public let arcIn: RGBColor
    public let arcCoupling: RGBColor
    public let blastStops: [RGBColor]
    public let blastArcStops: [RGBColor]
    public let cycleFill: RGBColor
    public let cycleEdge: RGBColor
    public let cycleArc: RGBColor
    public let graphEdgeQuiet: RGBColor
    public let graphEdgeQuietTo: RGBColor
    public let graphEdgeHot: RGBColor
    public let graphEdgeHotTo: RGBColor
    public let stateColors: [FileState: RGBColor]
    public let deltaColors: [RangeDeltaStatus: RGBColor]
    public let deltaCapGrew: RGBColor
    public let deltaCapShrank: RGBColor
    public let churnStops: [RGBColor]
    public let ageStops: [RGBColor]
    public let busFactorStops: [RGBColor]
    public let authorColors: [RGBColor]
    public let authorOverflow: RGBColor
    public let authorUnknown: RGBColor
    public let offboardingExposed: RGBColor
    public let langColors: [String: RGBColor]

    public func stateColor(for state: FileState) -> RGBColor {
        stateColors[state] ?? cleanFill
    }

    public func deltaColor(for status: RangeDeltaStatus) -> RGBColor {
        deltaColors[status] ?? cleanFill
    }

    public func langColor(for lang: String) -> RGBColor {
        langColors[lang] ?? langColors["text"] ?? cleanFill
    }

    public func blastColor(forHop hop: Int) -> RGBColor {
        guard !blastStops.isEmpty else { return arcIn }
        let idx = max(0, min(hop - 1, blastStops.count - 1))
        return blastStops[idx]
    }

    public func blastArcColor(forHop hop: Int) -> RGBColor {
        guard !blastArcStops.isEmpty else { return arcIn }
        let idx = max(0, min(hop - 1, blastArcStops.count - 1))
        return blastArcStops[idx]
    }

    public func authorColor(for colorIndex: Int?) -> RGBColor {
        guard let idx = colorIndex, idx >= 0 else { return authorUnknown }
        return idx < authorColors.count ? authorColors[idx] : authorOverflow
    }
}

/// Canonical Architectural Maquette 3D scene palettes:
/// - Light: Drafting Paper
/// - Dark: Ink Blueprint
/// Kept in lockstep with `web/src/theme.js` and `joellithgow-design-system`.
public enum ThemePalette: Sendable {
    public static let light = ScenePalette(
        bg: RGBColor(hex: 0xF8F8F8),
        fog: RGBColor(hex: 0xF8F8F8),
        gridMajor: RGBColor(hex: 0x9A9A9A),
        gridMinor: RGBColor(hex: 0xDCDCDC),
        gridOpacity: 0.65,
        hemiSky: RGBColor(hex: 0xFFFFFF),
        hemiGround: RGBColor(hex: 0xB8B8B8),
        hemiIntensity: 1.15,
        keyLight: RGBColor(hex: 0xFFFFFF),
        keyIntensity: 0.75,
        fillLight: RGBColor(hex: 0xFFFFFF),
        fillIntensity: 0.35,
        cleanFill: RGBColor(hex: 0xFFFFFF),
        cleanEdge: RGBColor(hex: 0x111111),
        activeEdge: RGBColor(hex: 0x111111),
        districtTop: RGBColor(hex: 0x111111),
        districtSub: RGBColor(hex: 0x9A9A9A),
        districtFocus: RGBColor(hex: 0xFF6B6B),
        districtHot: RGBColor(hex: 0x14706A),
        beam: RGBColor(hex: 0xFF6B6B),
        arcOut: RGBColor(hex: 0x14706A),
        arcIn: RGBColor(hex: 0xB42A2A),
        arcCoupling: RGBColor(hex: 0x9A5600),
        blastStops: [
            RGBColor(hex: 0xFF6B6B),
            RGBColor(hex: 0xF5A07A),
            RGBColor(hex: 0xFFE66D),
            RGBColor(hex: 0xF3ECC8),
        ],
        blastArcStops: [
            RGBColor(hex: 0xB42A2A),
            RGBColor(hex: 0xD96543),
            RGBColor(hex: 0xD49B2A),
            RGBColor(hex: 0x9A8255),
        ],
        cycleFill: RGBColor(hex: 0xC81E1E),
        cycleEdge: RGBColor(hex: 0x111111),
        cycleArc: RGBColor(hex: 0xC81E1E),
        graphEdgeQuiet: RGBColor(r: 0.65, g: 0.65, b: 0.65),
        graphEdgeQuietTo: RGBColor(r: 0.25, g: 0.25, b: 0.25),
        graphEdgeHot: RGBColor(r: 0.95, g: 0.42, b: 0.42),
        graphEdgeHotTo: RGBColor(r: 0.08, g: 0.44, b: 0.42),
        stateColors: [
            .added: RGBColor(hex: 0x4ECDC4),
            .modified: RGBColor(hex: 0xFFE66D),
            .deleted: RGBColor(hex: 0xC81E1E),
            .untracked: RGBColor(hex: 0x4ECDC4),
            .staged: RGBColor(hex: 0x111111),
            .clean: RGBColor(hex: 0xFFFFFF),
            .gone: RGBColor(hex: 0xDCDCDC),
        ],
        deltaColors: [
            .added: RGBColor(hex: 0x4ECDC4),
            .deleted: RGBColor(hex: 0xC81E1E),
            .grew: RGBColor(hex: 0x7BC96F),
            .shrank: RGBColor(hex: 0xF28F52),
            .modified: RGBColor(hex: 0xFFE66D),
            .unchanged: RGBColor(hex: 0xFFFFFF),
            .absent: RGBColor(hex: 0xDCDCDC),
        ],
        deltaCapGrew: RGBColor(hex: 0x14706A),
        deltaCapShrank: RGBColor(hex: 0xC81E1E),
        churnStops: [
            RGBColor(hex: 0xE8E8E8),
            RGBColor(hex: 0x7FE0D9),
            RGBColor(hex: 0xFFE66D),
            RGBColor(hex: 0xFF6B6B),
            RGBColor(hex: 0xB42A2A),
        ],
        ageStops: [
            RGBColor(hex: 0xDCDCDC),
            RGBColor(hex: 0x9A9A9A),
            RGBColor(hex: 0x4ECDC4),
            RGBColor(hex: 0xFFE66D),
            RGBColor(hex: 0xFF6B6B),
        ],
        busFactorStops: [
            RGBColor(hex: 0xE8E8E8),
            RGBColor(hex: 0x7FE0D9),
            RGBColor(hex: 0xFFE66D),
            RGBColor(hex: 0xF28F52),
            RGBColor(hex: 0xC81E1E),
        ],
        authorColors: [
            RGBColor(hex: 0x4ECDC4),
            RGBColor(hex: 0x5C9CE6),
            RGBColor(hex: 0xFFE66D),
            RGBColor(hex: 0xF28F52),
            RGBColor(hex: 0x9B87F5),
            RGBColor(hex: 0x7BC96F),
            RGBColor(hex: 0xD96BB8),
            RGBColor(hex: 0xE07A5F),
            RGBColor(hex: 0x38B2AC),
            RGBColor(hex: 0xD4C259),
            RGBColor(hex: 0x81B29A),
            RGBColor(hex: 0x6C8EAD),
        ],
        authorOverflow: RGBColor(hex: 0xB8B8B8),
        authorUnknown: RGBColor(hex: 0xDCDCDC),
        offboardingExposed: RGBColor(hex: 0xFF6B6B),
        langColors: [
            "python": RGBColor(hex: 0x4ECDC4),
            "javascript": RGBColor(hex: 0xFFE66D),
            "typescript": RGBColor(hex: 0x5C9CE6),
            "swift": RGBColor(hex: 0xFF6B6B),
            "html": RGBColor(hex: 0xF28F52),
            "css": RGBColor(hex: 0xD96BB8),
            "yaml": RGBColor(hex: 0x7BC96F),
            "toml": RGBColor(hex: 0x9B87F5),
            "markdown": RGBColor(hex: 0xDCDCDC),
            "json": RGBColor(hex: 0xD4C259),
            "shell": RGBColor(hex: 0xE05252),
            "sql": RGBColor(hex: 0x38B2AC),
            "text": RGBColor(hex: 0xB8B8B8),
        ]
    )

    public static let dark = ScenePalette(
        bg: RGBColor(hex: 0x111111),
        fog: RGBColor(hex: 0x111111),
        gridMajor: RGBColor(hex: 0x555555),
        gridMinor: RGBColor(hex: 0x2A2A2A),
        gridOpacity: 0.55,
        hemiSky: RGBColor(hex: 0xFFFFFF),
        hemiGround: RGBColor(hex: 0x222222),
        hemiIntensity: 1.05,
        keyLight: RGBColor(hex: 0xFFFFFF),
        keyIntensity: 0.78,
        fillLight: RGBColor(hex: 0xD8E0E8),
        fillIntensity: 0.35,
        cleanFill: RGBColor(hex: 0x1B1B1B),
        cleanEdge: RGBColor(hex: 0x555555),
        activeEdge: RGBColor(hex: 0xF8F8F8),
        districtTop: RGBColor(hex: 0xFF6B6B),
        districtSub: RGBColor(hex: 0x555555),
        districtFocus: RGBColor(hex: 0x4ECDC4),
        districtHot: RGBColor(hex: 0xF8F8F8),
        beam: RGBColor(hex: 0xFF6B6B),
        arcOut: RGBColor(hex: 0x4ECDC4),
        arcIn: RGBColor(hex: 0xFF6B6B),
        arcCoupling: RGBColor(hex: 0xF5B841),
        blastStops: [
            RGBColor(hex: 0xFF6B6B),
            RGBColor(hex: 0xE88B5A),
            RGBColor(hex: 0xD6B85A),
            RGBColor(hex: 0x6E5D3B),
        ],
        blastArcStops: [
            RGBColor(hex: 0xFF6B6B),
            RGBColor(hex: 0xF28F52),
            RGBColor(hex: 0xFFE66D),
            RGBColor(hex: 0xA89658),
        ],
        cycleFill: RGBColor(hex: 0xFF6B6B),
        cycleEdge: RGBColor(hex: 0xF8F8F8),
        cycleArc: RGBColor(hex: 0xFF6B6B),
        graphEdgeQuiet: RGBColor(r: 0.25, g: 0.25, b: 0.25),
        graphEdgeQuietTo: RGBColor(r: 0.45, g: 0.45, b: 0.45),
        graphEdgeHot: RGBColor(r: 1.0, g: 0.42, b: 0.42),
        graphEdgeHotTo: RGBColor(r: 0.31, g: 0.80, b: 0.77),
        stateColors: [
            .added: RGBColor(hex: 0x4ECDC4),
            .modified: RGBColor(hex: 0xFFE66D),
            .deleted: RGBColor(hex: 0xFF6B6B),
            .untracked: RGBColor(hex: 0x4ECDC4),
            .staged: RGBColor(hex: 0xF8F8F8),
            .clean: RGBColor(hex: 0x1B1B1B),
            .gone: RGBColor(hex: 0x111111),
        ],
        deltaColors: [
            .added: RGBColor(hex: 0x4ECDC4),
            .deleted: RGBColor(hex: 0xFF6B6B),
            .grew: RGBColor(hex: 0x7BC96F),
            .shrank: RGBColor(hex: 0xF28F52),
            .modified: RGBColor(hex: 0xFFE66D),
            .unchanged: RGBColor(hex: 0x1B1B1B),
            .absent: RGBColor(hex: 0x111111),
        ],
        deltaCapGrew: RGBColor(hex: 0x4ECDC4),
        deltaCapShrank: RGBColor(hex: 0xFF6B6B),
        churnStops: [
            RGBColor(hex: 0x242424),
            RGBColor(hex: 0x14706A),
            RGBColor(hex: 0x4ECDC4),
            RGBColor(hex: 0xFFE66D),
            RGBColor(hex: 0xFF6B6B),
        ],
        ageStops: [
            RGBColor(hex: 0x222222),
            RGBColor(hex: 0x555555),
            RGBColor(hex: 0x4ECDC4),
            RGBColor(hex: 0xFFE66D),
            RGBColor(hex: 0xFF6B6B),
        ],
        busFactorStops: [
            RGBColor(hex: 0x242424),
            RGBColor(hex: 0x14706A),
            RGBColor(hex: 0xFFE66D),
            RGBColor(hex: 0xF28F52),
            RGBColor(hex: 0xFF6B6B),
        ],
        authorColors: [
            RGBColor(hex: 0x4ECDC4),
            RGBColor(hex: 0x5C9CE6),
            RGBColor(hex: 0xFFE66D),
            RGBColor(hex: 0xF28F52),
            RGBColor(hex: 0x9B87F5),
            RGBColor(hex: 0x7BC96F),
            RGBColor(hex: 0xD96BB8),
            RGBColor(hex: 0xE07A5F),
            RGBColor(hex: 0x38B2AC),
            RGBColor(hex: 0xD4C259),
            RGBColor(hex: 0x81B29A),
            RGBColor(hex: 0x6C8EAD),
        ],
        authorOverflow: RGBColor(hex: 0x5E5E5E),
        authorUnknown: RGBColor(hex: 0x2A2A2A),
        offboardingExposed: RGBColor(hex: 0xFF6B6B),
        langColors: [
            "python": RGBColor(hex: 0x4ECDC4),
            "javascript": RGBColor(hex: 0xFFE66D),
            "typescript": RGBColor(hex: 0x5C9CE6),
            "swift": RGBColor(hex: 0xFF6B6B),
            "html": RGBColor(hex: 0xF28F52),
            "css": RGBColor(hex: 0xD96BB8),
            "yaml": RGBColor(hex: 0x7BC96F),
            "toml": RGBColor(hex: 0x9B87F5),
            "markdown": RGBColor(hex: 0x8A8A8A),
            "json": RGBColor(hex: 0xD4C259),
            "shell": RGBColor(hex: 0xE05252),
            "sql": RGBColor(hex: 0x38B2AC),
            "text": RGBColor(hex: 0x4A4A4A),
        ]
    )

    /// Canonical Strata commit progression palette (`COMMIT_STOPS` in `web/src/main.js`).
    public static let commitStops: [RGBColor] = [
        RGBColor(hex: 0x4ECDC4),
        RGBColor(hex: 0x5C9CE6),
        RGBColor(hex: 0xFFE66D),
        RGBColor(hex: 0xF28F52),
        RGBColor(hex: 0xFF6B6B),
    ]

    public static func commitColor(index: Int, commitCount: Int) -> RGBColor {
        let denom = Float(max(1, commitCount - 1))
        let t = Float(max(0, index)) / denom
        return RGBColor.sampleStops(t: t, stops: commitStops)
    }

    public static func palette(for scheme: ResolvedScheme) -> ScenePalette {
        switch scheme {
        case .light: return light
        case .dark: return dark
        }
    }

    public static func lensColor(
        model: CodeMapModel,
        fileIndex: Int,
        commit k: Int,
        lens: CodeMapLens,
        scheme: ResolvedScheme,
        mutedAuthors: Set<String> = []
    ) -> RGBColor {
        let palette = palette(for: scheme)
        let file = model.files[fileIndex]
        switch lens {
        case .change:
            let state = model.stateAt(fileIndex: fileIndex, commit: k)
            return palette.stateColor(for: state)
        case .language:
            return palette.langColor(for: file.lang)
        case .churn:
            let churn = model.churnAt(fileIndex: fileIndex, commit: k)
            let denom = log1p(Float(max(1, model.maxChurn)))
            let t = denom > 0 ? log1p(Float(max(0, churn))) / denom : 0
            return RGBColor.sampleStops(t: t, stops: palette.churnStops)
        case .age:
            let t = model.ageNormalized(fileIndex: fileIndex, commit: k)
            return RGBColor.sampleStops(t: t, stops: palette.ageStops)
        case .ownership:
            if !mutedAuthors.isEmpty,
               model.offboardingImpact(fileIndex: fileIndex, mutedAuthors: mutedAuthors).exposed
            {
                return palette.offboardingExposed
            }
            return palette.authorColor(for: model.authorColorIndex(for: file.ownership.primaryAuthor))
        case .busFactor:
            return RGBColor.sampleStops(
                t: Float(file.ownership.busFactorRisk),
                stops: palette.busFactorStops
            )
        }
    }
}
