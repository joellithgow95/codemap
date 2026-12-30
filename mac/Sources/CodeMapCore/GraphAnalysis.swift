import Foundation

public enum BlastRadiusDepth: String, CaseIterable, Identifiable, Sendable, Hashable {
    case one = "1"
    case two = "2"
    case three = "3"
    case all = "all"

    public var id: String { rawValue }

    public var maxHops: Int? {
        switch self {
        case .one: return 1
        case .two: return 2
        case .three: return 3
        case .all: return nil
        }
    }

    public var label: String {
        switch self {
        case .one: return "1"
        case .two: return "2"
        case .three: return "3"
        case .all: return "All"
        }
    }
}

public struct BlastRadiusEdge: Sendable, Equatable, Hashable {
    public let from: String
    public let to: String
    public let depth: Int

    public init(from: String, to: String, depth: Int) {
        self.from = from
        self.to = to
        self.depth = depth
    }
}

public struct BlastRadiusResult: Sendable, Equatable {
    public let origin: String
    public let depth: BlastRadiusDepth
    public let distances: [String: Int]
    public let edges: [BlastRadiusEdge]
    public let fileCount: Int
    public let districtCount: Int
    public let districts: Set<String>

    public init(
        origin: String,
        depth: BlastRadiusDepth,
        distances: [String: Int],
        edges: [BlastRadiusEdge],
        fileCount: Int,
        districtCount: Int,
        districts: Set<String>
    ) {
        self.origin = origin
        self.depth = depth
        self.distances = distances
        self.edges = edges
        self.fileCount = fileCount
        self.districtCount = districtCount
        self.districts = districts
    }

    public static func empty(origin: String, depth: BlastRadiusDepth) -> BlastRadiusResult {
        BlastRadiusResult(
            origin: origin,
            depth: depth,
            distances: [:],
            edges: [],
            fileCount: 0,
            districtCount: 0,
            districts: []
        )
    }
}

public struct CycleEdge: Sendable, Equatable, Hashable {
    public let from: String
    public let to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

public struct ImportCyclesResult: Sendable, Equatable {
    public let files: Set<String>
    public let groups: [[String]]
    public let edges: [CycleEdge]
    public let fileToGroup: [String: Int]

    public var isEmpty: Bool { groups.isEmpty }

    public static let empty = ImportCyclesResult(
        files: [],
        groups: [],
        edges: [],
        fileToGroup: [:]
    )

    public init(
        files: Set<String>,
        groups: [[String]],
        edges: [CycleEdge],
        fileToGroup: [String: Int]
    ) {
        self.files = files
        self.groups = groups
        self.edges = edges
        self.fileToGroup = fileToGroup
    }
}

/// Pure graph analysis algorithms matching `web/src/data.js`:
/// - Bounded BFS blast radius over reverse imports (`importedBy`)
/// - Iterative Tarjan's SCC cycle detection (SCC size > 1 or explicit self-loop `a -> a`)
public enum GraphAnalysis: Sendable {
    public static func computeBlastRadius(
        model: CodeMapModel,
        filePath: String,
        maxDepth: BlastRadiusDepth = .all
    ) -> BlastRadiusResult {
        guard let originIndex = model.byPath[filePath] else {
            return .empty(origin: filePath, depth: maxDepth)
        }

        let maxHops = maxDepth.maxHops
        var distances: [String: Int] = [:]
        var edges: [BlastRadiusEdge] = []
        var districts = Set<String>()

        var visited = Set<Int>([originIndex])
        var queue: [(index: Int, depth: Int)] = [(originIndex, 0)]
        var head = 0

        while head < queue.count {
            let (currentIndex, depth) = queue[head]
            head += 1

            if let maxHops, depth >= maxHops {
                continue
            }

            let currentPath = model.files[currentIndex].path
            let importers = model.incomingImports(for: currentPath)
            for importerIndex in importers {
                guard visited.insert(importerIndex).inserted else { continue }
                let nextDepth = depth + 1
                let importerFile = model.files[importerIndex]
                distances[importerFile.path] = nextDepth
                edges.append(BlastRadiusEdge(from: importerFile.path, to: currentPath, depth: nextDepth))
                if !importerFile.dir.isEmpty {
                    districts.insert(importerFile.dir)
                }
                queue.append((importerIndex, nextDepth))
            }
        }

        return BlastRadiusResult(
            origin: filePath,
            depth: maxDepth,
            distances: distances,
            edges: edges,
            fileCount: distances.count,
            districtCount: districts.count,
            districts: districts
        )
    }

    public static func computeImportCycles(model: CodeMapModel) -> ImportCyclesResult {
        computeImportCycles(files: model.files, byPath: model.byPath)
    }

    internal static func computeImportCycles(
        files: [ModelFile],
        byPath: [String: Int]
    ) -> ImportCyclesResult {
        let n = files.count
        guard n > 0 else { return .empty }

        var adj = [[Int]](repeating: [], count: n)
        var hasSelfLoop = [Bool](repeating: false, count: n)

        for i in 0..<n {
            guard let imports = files[i].cur?.imports, !imports.isEmpty else { continue }
            var seen = Set<Int>()
            var neighbors: [Int] = []
            for targetPath in imports {
                guard let targetIdx = byPath[targetPath] else { continue }
                if targetIdx == i {
                    hasSelfLoop[i] = true
                    continue
                }
                if seen.insert(targetIdx).inserted {
                    neighbors.append(targetIdx)
                }
            }
            neighbors.sort()
            adj[i] = neighbors
        }

        var nextIndex = 0
        var indices = [Int](repeating: -1, count: n)
        var lowlink = [Int](repeating: 0, count: n)
        var onStack = [Bool](repeating: false, count: n)
        var tarjanStack: [Int] = []
        tarjanStack.reserveCapacity(n)

        struct Frame {
            let v: Int
            var edgeIdx: Int
        }
        var callStack: [Frame] = []
        var rawGroups: [[String]] = []

        for start in 0..<n {
            guard indices[start] == -1 else { continue }
            indices[start] = nextIndex
            lowlink[start] = nextIndex
            nextIndex += 1
            tarjanStack.append(start)
            onStack[start] = true
            callStack.append(Frame(v: start, edgeIdx: 0))

            while !callStack.isEmpty {
                let topIdx = callStack.count - 1
                let v = callStack[topIdx].v
                let edgeIdx = callStack[topIdx].edgeIdx

                if edgeIdx < adj[v].count {
                    callStack[topIdx].edgeIdx = edgeIdx + 1
                    let w = adj[v][edgeIdx]
                    if indices[w] == -1 {
                        indices[w] = nextIndex
                        lowlink[w] = nextIndex
                        nextIndex += 1
                        tarjanStack.append(w)
                        onStack[w] = true
                        callStack.append(Frame(v: w, edgeIdx: 0))
                    } else if onStack[w] {
                        if indices[w] < lowlink[v] {
                            lowlink[v] = indices[w]
                        }
                    }
                } else {
                    callStack.removeLast()
                    if let parent = callStack.last?.v {
                        if lowlink[v] < lowlink[parent] {
                            lowlink[parent] = lowlink[v]
                        }
                    }
                    if lowlink[v] == indices[v] {
                        var component: [Int] = []
                        while let w = tarjanStack.popLast() {
                            onStack[w] = false
                            component.append(w)
                            if w == v { break }
                        }
                        if component.count > 1 || (component.count == 1 && hasSelfLoop[component[0]]) {
                            let paths = component.map { files[$0].path }.sorted()
                            rawGroups.append(paths)
                        }
                    }
                }
            }
        }

        let groups = rawGroups.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return (lhs.first ?? "") < (rhs.first ?? "")
        }

        var cyclicFiles = Set<String>()
        var fileToGroup: [String: Int] = [:]
        for (groupIdx, group) in groups.enumerated() {
            for path in group {
                cyclicFiles.insert(path)
                fileToGroup[path] = groupIdx
            }
        }

        var edges: [CycleEdge] = []
        for i in 0..<n {
            let fromPath = files[i].path
            guard let groupIdx = fileToGroup[fromPath] else { continue }
            if hasSelfLoop[i] {
                edges.append(CycleEdge(from: fromPath, to: fromPath))
            }
            for targetIdx in adj[i] {
                let toPath = files[targetIdx].path
                if fileToGroup[toPath] == groupIdx {
                    edges.append(CycleEdge(from: fromPath, to: toPath))
                }
            }
        }
        edges.sort { lhs, rhs in
            if lhs.from != rhs.from { return lhs.from < rhs.from }
            return lhs.to < rhs.to
        }

        return ImportCyclesResult(
            files: cyclicFiles,
            groups: groups,
            edges: edges,
            fileToGroup: fileToGroup
        )
    }
}

public extension CodeMapModel {
    func computeBlastRadius(
        from filePath: String,
        maxDepth: BlastRadiusDepth = .all
    ) -> BlastRadiusResult {
        GraphAnalysis.computeBlastRadius(model: self, filePath: filePath, maxDepth: maxDepth)
    }

    func computeImportCycles() -> ImportCyclesResult {
        cycles
    }
}
