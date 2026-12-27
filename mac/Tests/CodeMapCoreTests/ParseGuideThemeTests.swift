import CodeMapCore
import Foundation
import Testing

@Suite("Parse, Guide, and ThemePalette")
struct ParseGuideThemeTests {
    // MARK: - Parse

    @Test("Detects languages including Swift and special filenames")
    func languageDetection() {
        #expect(Parse.langOf(path: "Sources/App/Main.swift") == "swift")
        #expect(Parse.langOf(path: "scan/scan.py") == "python")
        #expect(Parse.langOf(path: "web/src/main.js") == "javascript")
        #expect(Parse.langOf(path: "web/src/app.tsx") == "typescript")
        #expect(Parse.langOf(path: "Dockerfile") == "shell")
        #expect(Parse.langOf(path: "Makefile") == "shell")
        #expect(Parse.langOf(path: "notes.unknown") == "text")
    }

    @Test("Extracts Swift, Python, and JS/TS symbols")
    func symbolExtraction() {
        let swiftSrc = """
        import Foundation

        public struct Engine: Sendable {
            public func start() {}
        }

        public actor Worker {
            func process() async {}
        }

        public enum Mode { case fast }

        func helper() {}
        """
        let swiftSyms = Parse.extractSymbols(text: swiftSrc, lang: "swift")
        #expect(swiftSyms.contains { $0.name == "Engine" && $0.kind == "struct" })
        #expect(swiftSyms.contains { $0.name == "start" && $0.kind == "method" && $0.parent == "Engine" })
        #expect(swiftSyms.contains { $0.name == "Worker" && $0.kind == "actor" })
        #expect(swiftSyms.contains { $0.name == "process" && $0.parent == "Worker" })
        #expect(swiftSyms.contains { $0.name == "Mode" && $0.kind == "enum" })
        #expect(swiftSyms.contains { $0.name == "helper" && $0.kind == "function" && $0.parent == nil })

        let pySrc = """
        class Scanner:
            def run(self):
                pass

        def build():
            return 1
        """
        let pySyms = Parse.extractSymbols(text: pySrc, lang: "python")
        #expect(pySyms.contains { $0.name == "Scanner" && $0.kind == "class" })
        #expect(pySyms.contains { $0.name == "run" && $0.kind == "method" && $0.parent == "Scanner" })
        #expect(pySyms.contains { $0.name == "build" && $0.kind == "function" })

        let jsSrc = """
        export function loadMap() {}
        export class Viewer {}
        const render = () => {}
        """
        let jsSyms = Parse.extractSymbols(text: jsSrc, lang: "javascript")
        #expect(jsSyms.contains { $0.name == "loadMap" && $0.kind == "function" })
        #expect(jsSyms.contains { $0.name == "Viewer" && $0.kind == "class" })
        #expect(jsSyms.contains { $0.name == "render" && $0.kind == "function" })
    }

    @Test("Resolves intra-repo imports for Swift, Python, and JS")
    func importExtraction() {
        let paths = [
            "Sources/CodeMapCore/MapDocument.swift",
            "Sources/CodeMapData/Scanner.swift",
            "pkg/app.py",
            "pkg/utils.py",
            "web/src/main.js",
            "web/src/data.js",
        ]
        let resolver = Parse.ImportResolver(paths: paths)

        let swiftImports = Parse.extractImports(
            text: "import Foundation\nimport CodeMapCore\n",
            lang: "swift",
            path: "Sources/CodeMapData/Scanner.swift",
            resolver: resolver
        )
        #expect(swiftImports == ["Sources/CodeMapCore/MapDocument.swift"])

        let pyImports = Parse.extractImports(
            text: "from .utils import helper\n",
            lang: "python",
            path: "pkg/app.py",
            resolver: resolver
        )
        #expect(pyImports == ["pkg/utils.py"])

        let jsImports = Parse.extractImports(
            text: "import { buildModel } from './data.js'\n",
            lang: "javascript",
            path: "web/src/main.js",
            resolver: resolver
        )
        #expect(jsImports == ["web/src/data.js"])
    }

    // MARK: - Guide

    @Test("Parses and validates CodeMap's real guides")
    func parsesRealGuides() throws {
        let root = CodeMapCoreTests.repoRootURL()
        let guidesDir = root.appendingPathComponent(".codemap/guides", isDirectory: true)
        let guideFiles = ["architecture-tour.yaml", "pull-request-flow.yaml", "untrusted-data.yaml"]

        for filename in guideFiles {
            let url = guidesDir.appendingPathComponent(filename)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let yaml = try String(contentsOf: url, encoding: .utf8)
            let result = GuideParser.parse(yaml)
            #expect(result.errors.isEmpty, "Errors in \(filename): \(result.errors)")
            let guide = try #require(result.guide)
            #expect(!guide.title.isEmpty)
            #expect(!guide.steps.isEmpty)
        }

        // Validate architecture-tour.yaml against joellithgow95-codemap.json if both exist.
        let archURL = guidesDir.appendingPathComponent("architecture-tour.yaml")
        let demoURL = root.appendingPathComponent("web/public/demo/joellithgow95-codemap.json")
        if FileManager.default.fileExists(atPath: archURL.path),
           FileManager.default.fileExists(atPath: demoURL.path)
        {
            let yaml = try String(contentsOf: archURL, encoding: .utf8)
            let guide = try #require(GuideParser.parse(yaml).guide)
            let doc = try JSONDecoder().decode(MapDocument.self, from: Data(contentsOf: demoURL))
            let model = CodeMapModel(document: doc)
            let validation = GuideParser.validate(guide, against: model)
            #expect(validation.problems.isEmpty, "Unexpected validation problems: \(validation.problems)")
        }
    }

    @Test("Rejects aliases, anchors, oversized input, invalid version, and too many steps")
    func guideSecurityAndValidationLimits() {
        let aliasYAML = """
        version: 1
        title: &t Boom
        steps:
          - title: *t
        """
        let aliasRes = GuideParser.parse(aliasYAML)
        #expect(aliasRes.guide == nil)
        #expect(!aliasRes.errors.isEmpty)

        let badVersion = """
        version: 2
        title: Future
        steps:
          - title: Step 1
        """
        let verRes = GuideParser.parse(badVersion)
        #expect(verRes.guide == nil)
        #expect(verRes.errors.contains { $0.contains("version") })

        let huge = "version: 1\ntitle: Big\nsteps:\n  - title: A\n    note: " + String(repeating: "x", count: 70_000)
        let hugeRes = GuideParser.parse(huge)
        #expect(hugeRes.guide == nil)
        #expect(hugeRes.errors.contains { $0.contains("64 KB") })

        var manySteps = "version: 1\ntitle: Many\nsteps:\n"
        for i in 1...51 {
            manySteps += "  - title: Step \(i)\n"
        }
        let manyRes = GuideParser.parse(manySteps)
        #expect(manyRes.guide == nil)
        #expect(manyRes.errors.contains { $0.contains("at most 50") })
    }

    @Test("Supports inline lists, literal blocks, overlays warning, unresolved anchor warning, and step carry-over")
    func guideFeaturesAndCarryOver() throws {
        let yaml = """
        version: 1
        title: Walkthrough
        steps:
          - title: First
            view: graph
            lens: language
            commit: first
            folder: src
            focus: [src/a.swift#run, src/missing.swift]
            overlays: future
            note: |
              Line one
              Line two
          - title: Second
            focus: src/a.swift
        """
        let parsed = GuideParser.parse(yaml)
        #expect(parsed.errors.isEmpty)
        #expect(parsed.warnings.contains { $0.contains("overlays") })
        let guide = try #require(parsed.guide)
        #expect(guide.steps.count == 2)
        #expect(guide.steps[0].note == "Line one\nLine two")
        #expect(guide.steps[0].focus.count == 2)
        #expect(guide.steps[0].focus[0].symbol == "run")

        let doc = MapDocument(
            repo: "g",
            head: "aaaaaaa",
            branch: "main",
            generated: "2026-01-01T00:00:00Z",
            commits: [
                CommitRecord(sha: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", short: "aaaaaaa", author: "J", date: "2026-01-01", subject: "Init")
            ],
            files: [
                FileRecord(
                    path: "src/a.swift",
                    lang: "swift",
                    loc: 5,
                    bytes: 80,
                    text: "func run() {}",
                    symbols: [SymbolRecord(name: "run", kind: "function", line: 1)]
                )
            ]
        )
        let model = CodeMapModel(document: doc)
        let validation = GuideParser.validate(guide, against: model)
        #expect(validation.resolvedAnchorsByStep[0][0].ok == true)
        #expect(validation.resolvedAnchorsByStep[0][0].line == 1)
        #expect(validation.resolvedAnchorsByStep[0][1].ok == false)
        #expect(validation.problems.count == 1)

        // Step carry-over: view, lens, commit carry over; folder & focus reset.
        let states = GuideParser.effectiveStates(for: guide, in: model)
        #expect(states[0].view == .graph)
        #expect(states[0].lens == .language)
        #expect(states[0].commitIndex == 0)
        #expect(states[0].folder == "src")

        #expect(states[1].view == .graph)
        #expect(states[1].lens == .language)
        #expect(states[1].commitIndex == 0)
        #expect(states[1].folder == "")
        #expect(states[1].focus.count == 1)
    }

    // MARK: - ThemePalette

    @Test("Matches canonical Drafting Paper (light) and Ink Blueprint (dark) hex values")
    func canonicalThemeColors() {
        #expect(ThemePalette.light.bg.hexUInt32 == 0xF8F8F8)
        #expect(ThemePalette.light.cleanFill.hexUInt32 == 0xFFFFFF)
        #expect(ThemePalette.light.cleanEdge.hexUInt32 == 0x111111)
        #expect(ThemePalette.light.beam.hexUInt32 == 0xFF6B6B)
        #expect(ThemePalette.light.arcOut.hexUInt32 == 0x14706A)
        #expect(ThemePalette.light.arcIn.hexUInt32 == 0xB42A2A)
        #expect(ThemePalette.light.arcCoupling.hexUInt32 == 0x9A5600)
        #expect(ThemePalette.light.stateColor(for: .added).hexUInt32 == 0x4ECDC4)
        #expect(ThemePalette.light.stateColor(for: .modified).hexUInt32 == 0xFFE66D)
        #expect(ThemePalette.light.stateColor(for: .deleted).hexUInt32 == 0xC81E1E)
        #expect(ThemePalette.light.langColor(for: "swift").hexUInt32 == 0xFF6B6B)

        #expect(ThemePalette.dark.bg.hexUInt32 == 0x111111)
        #expect(ThemePalette.dark.cleanFill.hexUInt32 == 0x1B1B1B)
        #expect(ThemePalette.dark.districtTop.hexUInt32 == 0xFF6B6B)
        #expect(ThemePalette.dark.arcOut.hexUInt32 == 0x4ECDC4)
        #expect(ThemePalette.dark.arcIn.hexUInt32 == 0xFF6B6B)
        #expect(ThemePalette.dark.arcCoupling.hexUInt32 == 0xF5B841)
        #expect(ThemePalette.dark.stateColor(for: .staged).hexUInt32 == 0xF8F8F8)

        let low = RGBColor.sampleStops(t: 0, stops: ThemePalette.light.churnStops)
        let high = RGBColor.sampleStops(t: 1, stops: ThemePalette.light.churnStops)
        #expect(low.hexUInt32 == 0xE8E8E8)
        #expect(high.hexUInt32 == 0xB42A2A)
    }
}
