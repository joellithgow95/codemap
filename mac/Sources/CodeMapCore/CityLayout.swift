import Foundation

public struct TowerFootprint: Sendable, Equatable, Hashable {
    public let fileIndex: Int
    public let x: Float
    public let z: Float
    public let w: Float
    public let d: Float

    public init(fileIndex: Int, x: Float, z: Float, w: Float, d: Float) {
        self.fileIndex = fileIndex
        self.x = x
        self.z = z
        self.w = w
        self.d = d
    }
}

public struct DistrictBox: Sendable, Equatable, Hashable, Identifiable {
    public let path: String
    public let name: String
    public let depth: Int
    public let x: Float
    public let z: Float
    public let w: Float
    public let d: Float

    public var id: String { path }

    public init(path: String, name: String, depth: Int, x: Float, z: Float, w: Float, d: Float) {
        self.path = path
        self.name = name
        self.depth = depth
        self.x = x
        self.z = z
        self.w = w
        self.d = d
    }
}

public struct GraphNodePosition: Sendable, Equatable, Hashable {
    public let fileIndex: Int
    public let x: Float
    public let y: Float
    public let z: Float

    public init(fileIndex: Int, x: Float, y: Float, z: Float) {
        self.fileIndex = fileIndex
        self.x = x
        self.y = y
        self.z = z
    }
}

public struct GraphEdge: Sendable, Equatable, Hashable {
    public let from: Int
    public let to: Int

    public init(from: Int, to: Int) {
        self.from = from
        self.to = to
    }
}

public struct GraphBounds: Sendable, Equatable {
    public let minX: Float
    public let maxX: Float
    public let minY: Float
    public let maxY: Float
    public let minZ: Float
    public let maxZ: Float

    public var centerX: Float { (minX + maxX) * 0.5 }
    public var centerY: Float { (minY + maxY) * 0.5 }
    public var centerZ: Float { (minZ + maxZ) * 0.5 }
    public var halfWidth: Float { max(2.0, (maxX - minX) * 0.5) }
    public var halfHeight: Float { max(2.0, (maxY - minY) * 0.5) }
    public var halfDepth: Float { max(2.0, (maxZ - minZ) * 0.5) }

    public init(minX: Float, maxX: Float, minY: Float, maxY: Float, minZ: Float, maxZ: Float) {
        self.minX = minX
        self.maxX = maxX
        self.minY = minY
        self.maxY = maxY
        self.minZ = minZ
        self.maxZ = maxZ
    }
}

public struct GraphLayout: Sendable, Equatable {
    public let positions: [GraphNodePosition]
    public let edges: [GraphEdge]

    public init(positions: [GraphNodePosition], edges: [GraphEdge]) {
        self.positions = positions
        self.edges = edges
    }

    public func position(forFileIndex index: Int) -> GraphNodePosition? {
        guard index >= 0, index < positions.count else { return nil }
        return positions[index]
    }

    public func bounds(forFileIndices indices: [Int]? = nil, padding: Float = 2.0) -> GraphBounds {
        let targets: [GraphNodePosition]
        if let indices, !indices.isEmpty {
            let filtered = indices.compactMap { position(forFileIndex: $0) }
            targets = filtered.isEmpty ? positions : filtered
        } else {
            targets = positions
        }
        guard let first = targets.first else {
            return GraphBounds(minX: -6, maxX: 6, minY: 6, maxY: 18, minZ: -6, maxZ: 6)
        }
        var minX = first.x, maxX = first.x
        var minY = first.y, maxY = first.y
        var minZ = first.z, maxZ = first.z
        for p in targets {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
            if p.z < minZ { minZ = p.z }
            if p.z > maxZ { maxZ = p.z }
        }
        return GraphBounds(
            minX: minX - padding,
            maxX: maxX + padding,
            minY: minY - padding,
            maxY: maxY + padding,
            minZ: minZ - padding,
            maxZ: maxZ + padding
        )
    }
}

public struct FileFocusTransform: Sendable, Equatable, Hashable {
    public let offsetX: Float
    public let offsetZ: Float
    public let squash: Float
    public let ghost: Bool

    public init(offsetX: Float, offsetZ: Float, squash: Float, ghost: Bool) {
        self.offsetX = offsetX
        self.offsetZ = offsetZ
        self.squash = squash
        self.ghost = ghost
    }
}

public struct DistrictFocusRect: Sendable, Equatable, Hashable {
    public let path: String
    public let x: Float
    public let z: Float
    public let w: Float
    public let d: Float

    public init(path: String, x: Float, z: Float, w: Float, d: Float) {
        self.path = path
        self.x = x
        self.z = z
        self.w = w
        self.d = d
    }
}

public struct FocusLayout: Sendable, Equatable {
    public let focusPath: String
    public let files: [FileFocusTransform]
    public let districts: [String: DistrictFocusRect]

    public init(
        focusPath: String,
        files: [FileFocusTransform],
        districts: [String: DistrictFocusRect]
    ) {
        self.focusPath = focusPath
        self.files = files
        self.districts = districts
    }
}

public struct CityLayout: Sendable, Equatable {
    public static let ghostHeight: Float = 0.3

    public let footprints: [TowerFootprint]
    public let districts: [DistrictBox]
    public let districtByPath: [String: DistrictBox]
    public let size: Float

    public init(
        footprints: [TowerFootprint],
        districts: [DistrictBox],
        size: Float
    ) {
        self.footprints = footprints
        self.districts = districts
        var map: [String: DistrictBox] = [:]
        map.reserveCapacity(districts.count)
        for d in districts {
            map[d.path] = d
        }
        self.districtByPath = map
        self.size = size
    }

    public static func towerHeight(loc: Int) -> Float {
        0.4 + pow(Float(max(0, loc)), 0.72) * 0.16
    }

    public static func nodeRadius(loc: Int) -> Float {
        0.6 + sqrt(Float(max(0, loc))) * 0.09
    }

    private static func fileWeight(_ file: ModelFile) -> Double {
        pow(Double(max(file.maxLoc, 8)), 0.7)
    }

    /// Faithfully ports `layoutCity` from `web/src/data.js`.
    public static func compute(model: CodeMapModel) -> CityLayout {
        let files = model.files
        var footprints = [TowerFootprint](
            repeating: TowerFootprint(fileIndex: 0, x: 0, z: 0, w: 0.5, d: 0.5),
            count: files.count
        )
        var districts: [DistrictBox] = []

        func subtreeWeight(_ node: DirectoryNode) -> Double {
            var sum = 0.0
            for idx in node.fileIndices {
                sum += fileWeight(files[idx])
            }
            for child in node.children {
                sum += subtreeWeight(child)
            }
            return sum
        }

        enum Item {
            case file(Int, Double)
            case dir(DirectoryNode, Double)

            var weight: Double {
                switch self {
                case .file(_, let w), .dir(_, let w): return w
                }
            }
        }

        func place(
            node: DirectoryNode,
            path: String,
            x: Double,
            z: Double,
            w: Double,
            d: Double,
            depth: Int
        ) {
            var items: [Item] = []
            items.reserveCapacity(node.fileIndices.count + node.children.count)
            for idx in node.fileIndices {
                items.append(.file(idx, fileWeight(files[idx])))
            }
            for child in node.children {
                items.append(.dir(child, subtreeWeight(child)))
            }
            items.sort { $0.weight > $1.weight }

            let sum = items.reduce(0.0) { $0 + $1.weight }
            let safeSum = sum > 0 ? sum : 1.0

            if !path.isEmpty {
                districts.append(
                    DistrictBox(
                        path: path,
                        name: node.name,
                        depth: depth,
                        x: Float(x + w / 2.0),
                        z: Float(z + d / 2.0),
                        w: Float(w),
                        d: Float(d)
                    )
                )
            }

            let pad = min(1.1, min(w, d) * 0.08)
            slice(
                items: items,
                sum: safeSum,
                x: x + pad,
                z: z + pad,
                w: max(0.0, w - pad * 2.0),
                d: max(0.0, d - pad * 2.0),
                depth: depth,
                path: path
            )
        }

        func slice(
            items: [Item],
            sum: Double,
            x: Double,
            z: Double,
            w: Double,
            d: Double,
            depth: Int,
            path: String
        ) {
            guard !items.isEmpty else { return }
            if items.count == 1 {
                cell(item: items[0], x: x, z: z, w: w, d: d, depth: depth, path: path)
                return
            }
            let half = sum / 2.0
            var acc = 0.0
            var split = 0
            while split < items.count - 1 && acc + items[split].weight <= half {
                acc += items[split].weight
                split += 1
            }
            split = max(1, split)
            let left = Array(items[..<split])
            let right = Array(items[split...])
            let leftSum = left.reduce(0.0) { $0 + $1.weight }
            let ratio = sum > 0 ? leftSum / sum : 0.5
            if w >= d {
                slice(items: left, sum: leftSum, x: x, z: z, w: w * ratio, d: d, depth: depth, path: path)
                slice(
                    items: right,
                    sum: sum - leftSum,
                    x: x + w * ratio,
                    z: z,
                    w: w * (1.0 - ratio),
                    d: d,
                    depth: depth,
                    path: path
                )
            } else {
                slice(items: left, sum: leftSum, x: x, z: z, w: w, d: d * ratio, depth: depth, path: path)
                slice(
                    items: right,
                    sum: sum - leftSum,
                    x: x,
                    z: z + d * ratio,
                    w: w,
                    d: d * (1.0 - ratio),
                    depth: depth,
                    path: path
                )
            }
        }

        func cell(
            item: Item,
            x: Double,
            z: Double,
            w: Double,
            d: Double,
            depth: Int,
            path: String
        ) {
            switch item {
            case .file(let idx, _):
                footprints[idx] = TowerFootprint(
                    fileIndex: idx,
                    x: Float(x + w / 2.0),
                    z: Float(z + d / 2.0),
                    w: Float(max(0.5, w * 0.78)),
                    d: Float(max(0.5, d * 0.78))
                )
            case .dir(let child, _):
                let nextPath = path.isEmpty ? child.name : "\(path)/\(child.name)"
                place(node: child, path: nextPath, x: x, z: z, w: w, d: d, depth: depth + 1)
            }
        }

        let rootWeight = subtreeWeight(model.tree)
        let side = max(48.0, sqrt(rootWeight) * 2.4)
        place(node: model.tree, path: "", x: -side / 2.0, z: -side / 2.0, w: side, d: side, depth: 0)
        return CityLayout(footprints: footprints, districts: districts, size: Float(side))
    }

    /// Faithfully ports `layoutGraph` from `web/src/data.js`.
    public static func computeGraph(model: CodeMapModel, cityLayout: CityLayout) -> GraphLayout {
        var seed: Int64 = 7
        func rand() -> Double {
            seed = (seed * 16807) % 2_147_483_647
            return Double(seed) / 2_147_483_647.0 - 0.5
        }

        let n = model.files.count
        var x = [Double](repeating: 0, count: n)
        var y = [Double](repeating: 0, count: n)
        var z = [Double](repeating: 0, count: n)
        var vx = [Double](repeating: 0, count: n)
        var vy = [Double](repeating: 0, count: n)
        var vz = [Double](repeating: 0, count: n)

        for i in 0..<n {
            let fp = cityLayout.footprints[i]
            x[i] = Double(fp.x) * 0.8 + rand() * 4.0
            y[i] = rand() * 20.0
            z[i] = Double(fp.z) * 0.8 + rand() * 4.0
        }

        var edges: [GraphEdge] = []
        var degree = [Int](repeating: 0, count: n)
        for file in model.files {
            for target in model.outgoingImports(for: file.path) {
                edges.append(GraphEdge(from: file.index, to: target))
                degree[file.index] += 1
                degree[target] += 1
            }
        }

        // Cap iterations slightly for massive repos while matching exact 400 iterations for typical repos.
        let iterations = n > 1000 ? 60 : 400
        for iter in 0..<iterations {
            let cool = 1.0 - Double(iter) / Double(iterations)
            if n <= 1500 {
                for i in 0..<n {
                    for j in (i + 1)..<n {
                        let dx = x[i] - x[j]
                        let dy = y[i] - y[j]
                        let dz = z[i] - z[j]
                        let d2 = dx * dx + dy * dy + dz * dz + 0.5
                        let force = 60.0 / d2
                        let d = sqrt(d2)
                        let fx = (dx / d) * force
                        let fy = (dy / d) * force
                        let fz = (dz / d) * force
                        vx[i] += fx
                        vy[i] += fy
                        vz[i] += fz
                        vx[j] -= fx
                        vy[j] -= fy
                        vz[j] -= fz
                    }
                }
            }
            for edge in edges {
                let a = edge.from
                let b = edge.to
                let dx = x[b] - x[a]
                let dy = y[b] - y[a]
                let dz = z[b] - z[a]
                let d = sqrt(dx * dx + dy * dy + dz * dz) + 0.01
                let pull = (d - 7.0) * 0.04
                let px = (dx / d) * pull
                let py = (dy / d) * pull
                let pz = (dz / d) * pull
                vx[a] += px
                vy[a] += py
                vz[a] += pz
                vx[b] -= px
                vy[b] -= py
                vz[b] -= pz
            }
            for i in 0..<n {
                let pullCenter = degree[i] == 0 ? 0.05 : 0.004
                vx[i] -= x[i] * pullCenter
                vy[i] -= y[i] * 0.01
                vz[i] -= z[i] * pullCenter
                x[i] += vx[i] * 0.5 * cool
                y[i] += vy[i] * 0.5 * cool
                z[i] += vz[i] * 0.5 * cool
                vx[i] *= 0.6
                vy[i] *= 0.6
                vz[i] *= 0.6
            }
        }

        let positions = (0..<n).map { i in
            GraphNodePosition(fileIndex: i, x: Float(x[i]), y: Float(y[i] + 12.0), z: Float(z[i]))
        }
        return GraphLayout(positions: positions, edges: edges)
    }

    public func computeFocusOffsets(
        model: CodeMapModel,
        focusPath: String,
        viewMode: CodeMapViewMode = .city,
        graphLayout: GraphLayout? = nil
    ) -> FocusLayout {
        CodeMapCore.computeFocusOffsets(
            model: model,
            layout: self,
            focusPath: focusPath,
            viewMode: viewMode,
            graphLayout: graphLayout
        )
    }
}

/// Faithfully ports `computeFocus`, `blockRect`, `shiftOf`, and `districtTarget` from `web/src/main.js`.
public func computeFocusOffsets(
    model: CodeMapModel,
    layout: CityLayout,
    focusPath: String,
    viewMode: CodeMapViewMode = .city,
    graphLayout: GraphLayout? = nil
) -> FocusLayout {
    struct Rect {
        let minX: Float
        let maxX: Float
        let minZ: Float
        let maxZ: Float
    }

    let normalizedFocus = focusPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let focused = normalizedFocus.isEmpty ? nil : layout.districtByPath[normalizedFocus]
    let eps: Float = 1e-6

    func rectOf(_ d: DistrictBox) -> Rect {
        Rect(minX: d.x - d.w / 2, maxX: d.x + d.w / 2, minZ: d.z - d.d / 2, maxZ: d.z + d.d / 2)
    }

    func focusGap(_ d: DistrictBox) -> Float {
        max(4, min(layout.size * 0.15, max(d.w, d.d) * 0.4))
    }

    func inFocus(_ path: String) -> Bool {
        normalizedFocus.isEmpty || path == normalizedFocus || path.hasPrefix("\(normalizedFocus)/")
    }

    let focusParts = normalizedFocus.isEmpty ? [String]() : normalizedFocus.split(separator: "/").map(String.init)

    func blockRect(_ path: String) -> Rect {
        let parts = path.split(separator: "/").map(String.init)
        var i = 0
        while i < focusParts.count && i < parts.count && parts[i] == focusParts[i] {
            i += 1
        }
        let block = parts.prefix(min(i + 1, parts.count)).joined(separator: "/")
        if let d = layout.districtByPath[block] {
            return rectOf(d)
        }
        if let idx = model.byPath[block], idx < layout.footprints.count {
            let f = layout.footprints[idx]
            return Rect(minX: f.x - f.w / 2, maxX: f.x + f.w / 2, minZ: f.z - f.d / 2, maxZ: f.z + f.d / 2)
        }
        return Rect(minX: 0, maxX: 0, minZ: 0, maxZ: 0)
    }

    func shiftOf(_ r: Rect, box: Rect, gap: Float) -> (Float, Float) {
        let dx: Float = r.minX >= box.maxX - eps ? gap : (r.maxX <= box.minX + eps ? -gap : 0)
        let dz: Float = r.minZ >= box.maxZ - eps ? gap : (r.maxZ <= box.minZ + eps ? -gap : 0)
        return (dx, dz)
    }

    var near = Set<Int>()
    if viewMode == .graph, focused != nil {
        if let edges = graphLayout?.edges {
            for edge in edges {
                if inFocus(model.files[edge.from].path) { near.insert(edge.to) }
                if inFocus(model.files[edge.to].path) { near.insert(edge.from) }
            }
        } else {
            for file in model.files where inFocus(file.path) {
                for target in model.outgoingImports(for: file.path) { near.insert(target) }
                for source in model.incomingImports(for: file.path) { near.insert(source) }
            }
        }
    }

    var fileTransforms: [FileFocusTransform] = []
    fileTransforms.reserveCapacity(model.files.count)

    let focusedBox = focused.map(rectOf)
    let gap = focused.map(focusGap) ?? 0

    for file in model.files {
        let inside = inFocus(file.path)
        let ghost = !inside && !near.contains(file.index)
        let squash: Float = inside ? 1.0 : CityLayout.ghostHeight
        let offset: (Float, Float)
        if inside || focusedBox == nil {
            offset = (0, 0)
        } else if let box = focusedBox {
            offset = shiftOf(blockRect(file.path), box: box, gap: gap)
        } else {
            offset = (0, 0)
        }
        fileTransforms.append(
            FileFocusTransform(offsetX: offset.0, offsetZ: offset.1, squash: squash, ghost: ghost)
        )
    }

    var districtRects: [String: DistrictFocusRect] = [:]
    districtRects.reserveCapacity(layout.districts.count)
    for d in layout.districts {
        guard let box = focusedBox, !inFocus(d.path) else {
            districtRects[d.path] = DistrictFocusRect(path: d.path, x: d.x, z: d.z, w: d.w, d: d.d)
            continue
        }
        if normalizedFocus.hasPrefix("\(d.path)/") {
            let r = rectOf(d)
            let minX = r.minX - (r.minX < box.minX - eps ? gap : 0)
            let maxX = r.maxX + (r.maxX > box.maxX + eps ? gap : 0)
            let minZ = r.minZ - (r.minZ < box.minZ - eps ? gap : 0)
            let maxZ = r.maxZ + (r.maxZ > box.maxZ + eps ? gap : 0)
            districtRects[d.path] = DistrictFocusRect(
                path: d.path,
                x: (minX + maxX) / 2,
                z: (minZ + maxZ) / 2,
                w: maxX - minX,
                d: maxZ - minZ
            )
        } else {
            let s = shiftOf(blockRect(d.path), box: box, gap: gap)
            districtRects[d.path] = DistrictFocusRect(
                path: d.path,
                x: d.x + s.0,
                z: d.z + s.1,
                w: d.w,
                d: d.d
            )
        }
    }

    return FocusLayout(focusPath: normalizedFocus, files: fileTransforms, districts: districtRects)
}
