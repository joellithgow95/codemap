import CodeMapCore
import Foundation
import Testing

@Suite("CityLayout & Focus Push-Apart")
struct CityLayoutTests {
    private func sampleModel() -> CodeMapModel {
        let files = [
            FileRecord(path: "README.md", lang: "markdown", loc: 30, bytes: 600, text: "# Hi"),
            FileRecord(path: "app/core/engine.swift", lang: "swift", loc: 120, bytes: 3000, text: "struct Engine {}"),
            FileRecord(path: "app/core/model.swift", lang: "swift", loc: 80, bytes: 2000, text: "struct Model {}"),
            FileRecord(path: "app/ui/view.swift", lang: "swift", loc: 90, bytes: 2200, text: "struct View {}", imports: ["app/core/model.swift"]),
            FileRecord(path: "tools/scan.py", lang: "python", loc: 150, bytes: 3500, text: "def scan(): pass"),
        ]
        let doc = MapDocument(
            repo: "city-test",
            head: "1234567",
            branch: "main",
            generated: "2026-01-01T00:00:00Z",
            commits: [],
            files: files
        )
        return CodeMapModel(document: doc)
    }

    @Test("Places every file with valid footprints inside its enclosing districts")
    func treemapPlacementAndContainment() {
        let model = sampleModel()
        let layout = CityLayout.compute(model: model)

        #expect(layout.footprints.count == model.files.count)
        #expect(layout.size >= 48)
        #expect(layout.districtByPath["app"] != nil)
        #expect(layout.districtByPath["app/core"] != nil)
        #expect(layout.districtByPath["app/ui"] != nil)
        #expect(layout.districtByPath["tools"] != nil)

        for fp in layout.footprints {
            #expect(fp.w >= 0.5)
            #expect(fp.d >= 0.5)
            let file = model.files[fp.fileIndex]
            if !file.dir.isEmpty, let district = layout.districtByPath[file.dir] {
                let minX = district.x - district.w / 2 - 0.01
                let maxX = district.x + district.w / 2 + 0.01
                let minZ = district.z - district.d / 2 - 0.01
                let maxZ = district.z + district.d / 2 + 0.01
                #expect(fp.x >= minX && fp.x <= maxX)
                #expect(fp.z >= minZ && fp.z <= maxZ)
            }
        }
    }

    @Test("Tower height matches canonical formula")
    func towerHeightFormula() {
        let h = CityLayout.towerHeight(loc: 100)
        let expected: Float = 0.4 + pow(100.0, 0.72) * 0.16
        #expect(abs(h - expected) < 0.0001)
    }

    @Test("Focus push-apart shifts siblings away and ghosts outside files")
    func focusPushApart() {
        let model = sampleModel()
        let layout = CityLayout.compute(model: model)
        let focus = computeFocusOffsets(model: model, layout: layout, focusPath: "app/core")

        let engineIdx = model.byPath["app/core/engine.swift"]!
        let modelIdx = model.byPath["app/core/model.swift"]!
        let uiIdx = model.byPath["app/ui/view.swift"]!
        let scanIdx = model.byPath["tools/scan.py"]!

        // Inside focused folder: unghosted, full height, zero offset.
        #expect(focus.files[engineIdx].ghost == false)
        #expect(focus.files[engineIdx].squash == 1.0)
        #expect(focus.files[engineIdx].offsetX == 0 && focus.files[engineIdx].offsetZ == 0)
        #expect(focus.files[modelIdx].ghost == false)

        // Outside focused folder: ghosted, squashed, and pushed away from app/core.
        #expect(focus.files[uiIdx].ghost == true)
        #expect(focus.files[uiIdx].squash == CityLayout.ghostHeight)
        #expect(focus.files[uiIdx].offsetX != 0 || focus.files[uiIdx].offsetZ != 0)
        #expect(focus.files[scanIdx].ghost == true)
        #expect(focus.files[scanIdx].offsetX != 0 || focus.files[scanIdx].offsetZ != 0)

        // Ancestor district `app` stretches larger than its base dimensions.
        let baseApp = layout.districtByPath["app"]!
        let stretchedApp = focus.districts["app"]!
        #expect(stretchedApp.w >= baseApp.w && stretchedApp.d >= baseApp.d)
        #expect(stretchedApp.w > baseApp.w || stretchedApp.d > baseApp.d)

        // In Graph mode, direct importer `app/ui/view.swift` stays non-ghosted.
        let graphFocus = computeFocusOffsets(model: model, layout: layout, focusPath: "app/core", viewMode: .graph)
        #expect(graphFocus.files[uiIdx].ghost == false)
        #expect(graphFocus.files[scanIdx].ghost == true)
    }
}
