import Foundation
import RealityKit
import simd
import CodeMapCore

/// Procedural, zero-asset RealityKit meshes for the Architectural Maquette aesthetic.
@MainActor
enum ProceduralMeshes {
    /// Flat-shaded unit box covering x in [-0.5, 0.5], y in [0, 1], z in [-0.5, 0.5].
    /// Per-face normals ensure crisp architectural shading contrast between top and side planes.
    static func makeUnitBox() -> MeshResource {
        let positions: [SIMD3<Float>] = [
            // Top (+Y)
            [-0.5, 1.0,  0.5], [ 0.5, 1.0,  0.5], [ 0.5, 1.0, -0.5], [-0.5, 1.0, -0.5],
            // Bottom (-Y)
            [-0.5, 0.0, -0.5], [ 0.5, 0.0, -0.5], [ 0.5, 0.0,  0.5], [-0.5, 0.0,  0.5],
            // Front (+Z)
            [-0.5, 0.0,  0.5], [ 0.5, 0.0,  0.5], [ 0.5, 1.0,  0.5], [-0.5, 1.0,  0.5],
            // Back (-Z)
            [ 0.5, 0.0, -0.5], [-0.5, 0.0, -0.5], [-0.5, 1.0, -0.5], [ 0.5, 1.0, -0.5],
            // Right (+X)
            [ 0.5, 0.0,  0.5], [ 0.5, 0.0, -0.5], [ 0.5, 1.0, -0.5], [ 0.5, 1.0,  0.5],
            // Left (-X)
            [-0.5, 0.0, -0.5], [-0.5, 0.0,  0.5], [-0.5, 1.0,  0.5], [-0.5, 1.0, -0.5],
        ]

        let normals: [SIMD3<Float>] = [
            [ 0,  1,  0], [ 0,  1,  0], [ 0,  1,  0], [ 0,  1,  0],
            [ 0, -1,  0], [ 0, -1,  0], [ 0, -1,  0], [ 0, -1,  0],
            [ 0,  0,  1], [ 0,  0,  1], [ 0,  0,  1], [ 0,  0,  1],
            [ 0,  0, -1], [ 0,  0, -1], [ 0,  0, -1], [ 0,  0, -1],
            [ 1,  0,  0], [ 1,  0,  0], [ 1,  0,  0], [ 1,  0,  0],
            [-1,  0,  0], [-1,  0,  0], [-1,  0,  0], [-1,  0,  0],
        ]

        var indices: [UInt32] = []
        indices.reserveCapacity(36)
        for face in 0..<6 {
            let base = UInt32(face * 4)
            indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
        }

        var desc = MeshDescriptor(name: "UnitArchitecturalBox")
        desc.positions = MeshBuffer(positions)
        desc.normals = MeshBuffer(normals)
        desc.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [desc])) ?? MeshResource.generateBox(size: 1)
    }

    /// Shared 12-edge ink wireframe for a unit tower (x in [-0.5, 0.5], y in [0, 1], z in [-0.5, 0.5]).
    /// Slightly outset from the matte faces to avoid z-fighting at all camera distances.
    static func makeUnitBoxEdgeFrame() -> MeshResource {
        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        positions.reserveCapacity(12 * 8)
        indices.reserveCapacity(12 * 36)

        let pad: Float = 0.004
        let h: Float = 0.5 + pad
        let y0: Float = -0.002
        let y1: Float = 1.0 + 0.003
        let txz: Float = 0.013
        let ty: Float = 0.009

        // 4 vertical edges
        for sx in [-h, h] {
            for sz in [-h, h] {
                appendAxisBox(
                    center: SIMD3<Float>(sx, (y0 + y1) * 0.5, sz),
                    size: SIMD3<Float>(txz, y1 - y0 + ty, txz),
                    positions: &positions,
                    indices: &indices
                )
            }
        }
        // 4 horizontal X edges (bottom & top)
        for y in [y0, y1] {
            for sz in [-h, h] {
                appendAxisBox(
                    center: SIMD3<Float>(0, y, sz),
                    size: SIMD3<Float>(h * 2 + txz, ty, txz),
                    positions: &positions,
                    indices: &indices
                )
            }
        }
        // 4 horizontal Z edges (bottom & top)
        for y in [y0, y1] {
            for sx in [-h, h] {
                appendAxisBox(
                    center: SIMD3<Float>(sx, y, 0),
                    size: SIMD3<Float>(txz, ty, h * 2 + txz),
                    positions: &positions,
                    indices: &indices
                )
            }
        }

        var desc = MeshDescriptor(name: "UnitBoxInkEdges")
        desc.positions = MeshBuffer(positions)
        desc.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [desc])) ?? MeshResource.generateBox(size: 0.01)
    }

    /// Flat-shaded unit octahedron (radius 1) for Graph view nodes.
    /// Per-face outward normals give crisp architectural facet contrast under studio lights.
    static func makeUnitOctahedron() -> MeshResource {
        let top = SIMD3<Float>(0, 1, 0)
        let bottom = SIMD3<Float>(0, -1, 0)
        let px = SIMD3<Float>(1, 0, 0)
        let nx = SIMD3<Float>(-1, 0, 0)
        let pz = SIMD3<Float>(0, 0, 1)
        let nz = SIMD3<Float>(0, 0, -1)

        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            // Upper 4 faces (counter-clockwise outward)
            (top, pz, px),
            (top, px, nz),
            (top, nz, nx),
            (top, nx, pz),
            // Lower 4 faces
            (bottom, px, pz),
            (bottom, nz, px),
            (bottom, nx, nz),
            (bottom, pz, nx),
        ]

        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        positions.reserveCapacity(faces.count * 3)
        normals.reserveCapacity(faces.count * 3)
        indices.reserveCapacity(faces.count * 3)

        for (a, b, c) in faces {
            let base = UInt32(positions.count)
            let n = simd_normalize(simd_cross(b - a, c - a))
            positions.append(contentsOf: [a, b, c])
            normals.append(contentsOf: [n, n, n])
            indices.append(contentsOf: [base, base + 1, base + 2])
        }

        var desc = MeshDescriptor(name: "UnitArchitecturalOctahedron")
        desc.positions = MeshBuffer(positions)
        desc.normals = MeshBuffer(normals)
        desc.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [desc])) ?? MeshResource.generateSphere(radius: 1.0)
    }

    /// Shared 12-edge ink wireframe for a unit octahedron, slightly outset to prevent z-fighting.
    static func makeUnitOctahedronEdgeFrame() -> MeshResource {
        let s: Float = 1.012
        let top = SIMD3<Float>(0, s, 0)
        let bottom = SIMD3<Float>(0, -s, 0)
        let px = SIMD3<Float>(s, 0, 0)
        let nx = SIMD3<Float>(-s, 0, 0)
        let pz = SIMD3<Float>(0, 0, s)
        let nz = SIMD3<Float>(0, 0, -s)

        let edges: [(SIMD3<Float>, SIMD3<Float>)] = [
            (top, px), (top, nx), (top, pz), (top, nz),
            (bottom, px), (bottom, nx), (bottom, pz), (bottom, nz),
            (px, pz), (pz, nx), (nx, nz), (nz, px),
        ]

        return makeLineSegmentsMesh(segments: edges, radius: 0.022, name: "UnitOctahedronInkEdges")
            ?? MeshResource.generateBox(size: 0.01)
    }

    /// Batches arbitrary 3D line segments into one lightweight 3-sided prism mesh.
    /// Used for Graph view directional import edges and octahedron wireframes.
    static func makeLineSegmentsMesh(
        segments: [(start: SIMD3<Float>, end: SIMD3<Float>)],
        radius: Float,
        name: String = "BatchedLineSegments"
    ) -> MeshResource? {
        guard !segments.isEmpty else { return nil }
        let sides = 3
        let r = max(0.006, radius)

        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        positions.reserveCapacity(segments.count * sides * 2)
        indices.reserveCapacity(segments.count * sides * 6)

        let angles: [Float] = [0, 2.0 * .pi / 3.0, 4.0 * .pi / 3.0]
        let cosA = angles.map { cos($0) }
        let sinA = angles.map { sin($0) }

        for (start, end) in segments {
            let delta = end - start
            let len = simd_length(delta)
            guard len > 1e-4 else { continue }
            let dir = delta / len
            let refUp: SIMD3<Float> = abs(dir.y) > 0.92 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
            let sideA = simd_normalize(simd_cross(refUp, dir))
            let sideB = simd_normalize(simd_cross(dir, sideA))

            let base = UInt32(positions.count)
            for k in 0..<sides {
                let offset = (sideA * cosA[k] + sideB * sinA[k]) * r
                positions.append(start + offset)
            }
            for k in 0..<sides {
                let offset = (sideA * cosA[k] + sideB * sinA[k]) * r
                positions.append(end + offset)
            }

            for k in 0..<sides {
                let next = (k + 1) % sides
                let a = base + UInt32(k)
                let b = base + UInt32(next)
                let c = base + UInt32(sides + next)
                let d = base + UInt32(sides + k)
                indices.append(contentsOf: [a, b, c, a, c, d])
            }
        }

        guard !indices.isEmpty else { return nil }
        var desc = MeshDescriptor(name: name)
        desc.positions = MeshBuffer(positions)
        desc.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [desc])
    }

    /// Batches multiple flat-shaded architectural boxes (with per-face normals) into a single MeshResource.
    /// Used by Strata view to render thousands of commit slabs in a handful of draw calls.
    static func makeBatchedBoxesMesh(
        boxes: [(center: SIMD3<Float>, size: SIMD3<Float>)],
        name: String = "BatchedStrataSlabs"
    ) -> MeshResource? {
        guard !boxes.isEmpty else { return nil }
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        positions.reserveCapacity(boxes.count * 24)
        normals.reserveCapacity(boxes.count * 24)
        indices.reserveCapacity(boxes.count * 36)

        for (center, size) in boxes {
            let hx = size.x * 0.5
            let hy = size.y * 0.5
            let hz = size.z * 0.5
            let x0 = center.x - hx, x1 = center.x + hx
            let y0 = center.y - hy, y1 = center.y + hy
            let z0 = center.z - hz, z1 = center.z + hz

            let base = UInt32(positions.count)
            positions.append(contentsOf: [
                // Top (+Y)
                SIMD3<Float>(x0, y1, z1), SIMD3<Float>(x1, y1, z1), SIMD3<Float>(x1, y1, z0), SIMD3<Float>(x0, y1, z0),
                // Bottom (-Y)
                SIMD3<Float>(x0, y0, z0), SIMD3<Float>(x1, y0, z0), SIMD3<Float>(x1, y0, z1), SIMD3<Float>(x0, y0, z1),
                // Front (+Z)
                SIMD3<Float>(x0, y0, z1), SIMD3<Float>(x1, y0, z1), SIMD3<Float>(x1, y1, z1), SIMD3<Float>(x0, y1, z1),
                // Back (-Z)
                SIMD3<Float>(x1, y0, z0), SIMD3<Float>(x0, y0, z0), SIMD3<Float>(x0, y1, z0), SIMD3<Float>(x1, y1, z0),
                // Right (+X)
                SIMD3<Float>(x1, y0, z1), SIMD3<Float>(x1, y0, z0), SIMD3<Float>(x1, y1, z0), SIMD3<Float>(x1, y1, z1),
                // Left (-X)
                SIMD3<Float>(x0, y0, z0), SIMD3<Float>(x0, y0, z1), SIMD3<Float>(x0, y1, z1), SIMD3<Float>(x0, y1, z0),
            ])
            normals.append(contentsOf: [
                [ 0,  1,  0], [ 0,  1,  0], [ 0,  1,  0], [ 0,  1,  0],
                [ 0, -1,  0], [ 0, -1,  0], [ 0, -1,  0], [ 0, -1,  0],
                [ 0,  0,  1], [ 0,  0,  1], [ 0,  0,  1], [ 0,  0,  1],
                [ 0,  0, -1], [ 0,  0, -1], [ 0,  0, -1], [ 0,  0, -1],
                [ 1,  0,  0], [ 1,  0,  0], [ 1,  0,  0], [ 1,  0,  0],
                [-1,  0,  0], [-1,  0,  0], [-1,  0,  0], [-1,  0,  0],
            ])
            for face in 0..<6 {
                let fb = base + UInt32(face * 4)
                indices.append(contentsOf: [fb, fb + 1, fb + 2, fb, fb + 2, fb + 3])
            }
        }

        var desc = MeshDescriptor(name: name)
        desc.positions = MeshBuffer(positions)
        desc.normals = MeshBuffer(normals)
        desc.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [desc])
    }

    /// Batches crisp 12-edge ink wireframes around multiple world-space boxes.
    static func makeBatchedBoxEdgesMesh(
        boxes: [(center: SIMD3<Float>, size: SIMD3<Float>)],
        thickness: Float,
        name: String = "BatchedBoxInkEdges"
    ) -> MeshResource? {
        guard !boxes.isEmpty else { return nil }
        let t = max(0.014, thickness)
        let pad = t * 0.35

        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        positions.reserveCapacity(boxes.count * 12 * 8)
        indices.reserveCapacity(boxes.count * 12 * 36)

        for (center, size) in boxes {
            let hx = size.x * 0.5 + pad
            let hy = size.y * 0.5 + pad * 0.5
            let hz = size.z * 0.5 + pad
            let x0 = center.x - hx, x1 = center.x + hx
            let y0 = center.y - hy, y1 = center.y + hy
            let z0 = center.z - hz, z1 = center.z + hz

            // 4 vertical edges
            for x in [x0, x1] {
                for z in [z0, z1] {
                    appendAxisBox(
                        center: SIMD3<Float>(x, center.y, z),
                        size: SIMD3<Float>(t, hy * 2 + t, t),
                        positions: &positions,
                        indices: &indices
                    )
                }
            }
            // 4 X edges
            for y in [y0, y1] {
                for z in [z0, z1] {
                    appendAxisBox(
                        center: SIMD3<Float>(center.x, y, z),
                        size: SIMD3<Float>(hx * 2 + t, t, t),
                        positions: &positions,
                        indices: &indices
                    )
                }
            }
            // 4 Z edges
            for y in [y0, y1] {
                for x in [x0, x1] {
                    appendAxisBox(
                        center: SIMD3<Float>(x, y, center.z),
                        size: SIMD3<Float>(t, t, hz * 2 + t),
                        positions: &positions,
                        indices: &indices
                    )
                }
            }
        }

        guard !indices.isEmpty else { return nil }
        var desc = MeshDescriptor(name: name)
        desc.positions = MeshBuffer(positions)
        desc.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [desc])
    }

    /// Batched drafting paper / blueprint floor grid (major & minor lines on XZ plane).
    static func makeDraftingGrid(citySize: Float) -> (major: MeshResource, minor: MeshResource) {
        let span = max(48.0, citySize * 3.0)
        let half = span * 0.5
        let divisions = 90
        let step = span / Float(divisions)

        let majorHalfWidth = max(0.032, citySize * 0.00075)
        let minorHalfWidth = max(0.016, citySize * 0.00038)

        var majorPos: [SIMD3<Float>] = []
        var majorIdx: [UInt32] = []
        var minorPos: [SIMD3<Float>] = []
        var minorIdx: [UInt32] = []

        for i in 0...divisions {
            let offset = -half + Float(i) * step
            let isMajor = (i % 5 == 0)
            let hw = isMajor ? majorHalfWidth : minorHalfWidth

            // Line parallel to Z at x = offset
            if isMajor {
                appendGroundQuad(
                    minX: offset - hw, maxX: offset + hw,
                    minZ: -half, maxZ: half,
                    y: 0.001,
                    positions: &majorPos, indices: &majorIdx
                )
                // Line parallel to X at z = offset
                appendGroundQuad(
                    minX: -half, maxX: half,
                    minZ: offset - hw, maxZ: offset + hw,
                    y: 0.001,
                    positions: &majorPos, indices: &majorIdx
                )
            } else {
                appendGroundQuad(
                    minX: offset - hw, maxX: offset + hw,
                    minZ: -half, maxZ: half,
                    y: 0.0,
                    positions: &minorPos, indices: &minorIdx
                )
                appendGroundQuad(
                    minX: -half, maxX: half,
                    minZ: offset - hw, maxZ: offset + hw,
                    y: 0.0,
                    positions: &minorPos, indices: &minorIdx
                )
            }
        }

        let majorMesh = buildFlatMesh(name: "DraftingGridMajor", positions: majorPos, indices: majorIdx)
        let minorMesh = buildFlatMesh(name: "DraftingGridMinor", positions: minorPos, indices: minorIdx)
        return (major: majorMesh, minor: minorMesh)
    }

    /// Batched elevated-quad district outlines on the XZ plane (`y = 0` in local space).
    static func makeDistrictOutlines(
        rects: [DistrictFocusRect],
        lineWidth: Float
    ) -> MeshResource? {
        guard !rects.isEmpty else { return nil }
        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        positions.reserveCapacity(rects.count * 16)
        indices.reserveCapacity(rects.count * 24)

        let hw = max(0.02, lineWidth * 0.5)
        for rect in rects {
            let minX = rect.x - rect.w * 0.5
            let maxX = rect.x + rect.w * 0.5
            let minZ = rect.z - rect.d * 0.5
            let maxZ = rect.z + rect.d * 0.5

            // North & South edges (spanning full corners)
            appendGroundQuad(minX: minX - hw, maxX: maxX + hw, minZ: minZ - hw, maxZ: minZ + hw, y: 0, positions: &positions, indices: &indices)
            appendGroundQuad(minX: minX - hw, maxX: maxX + hw, minZ: maxZ - hw, maxZ: maxZ + hw, y: 0, positions: &positions, indices: &indices)
            // West & East edges
            appendGroundQuad(minX: minX - hw, maxX: minX + hw, minZ: minZ + hw, maxZ: maxZ - hw, y: 0, positions: &positions, indices: &indices)
            appendGroundQuad(minX: maxX - hw, maxX: maxX + hw, minZ: minZ + hw, maxZ: maxZ - hw, y: 0, positions: &positions, indices: &indices)
        }

        return buildFlatMesh(name: "DistrictOutlines", positions: positions, indices: indices)
    }

    /// Crisp vertical architectural pin for the selected tower.
    static func makeSelectionBeam(height: Float = 52.0, radius: Float = 0.085) -> MeshResource {
        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []

        // Thin 4-sided shaft rising from y = 0 to y = height
        appendAxisBox(
            center: SIMD3<Float>(0, height * 0.5, 0),
            size: SIMD3<Float>(radius * 2, height, radius * 2),
            positions: &positions,
            indices: &indices
        )

        // Subtle architectural collar near the base so the pin anchors visually onto the roof
        appendAxisBox(
            center: SIMD3<Float>(0, 0.25, 0),
            size: SIMD3<Float>(radius * 4.5, 0.14, radius * 4.5),
            positions: &positions,
            indices: &indices
        )

        var desc = MeshDescriptor(name: "SelectionBeam")
        desc.positions = MeshBuffer(positions)
        desc.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [desc])) ?? MeshResource.generateBox(size: 0.1)
    }

    /// Batches multiple quadratic Bézier import arcs (and optional self-loop rings) into one 3D tube mesh.
    static func makeBezierArcsMesh(
        arcs: [(start: SIMD3<Float>, end: SIMD3<Float>)],
        selfLoops: [SIMD3<Float>] = [],
        radius: Float,
        segments: Int = 26
    ) -> MeshResource? {
        guard !arcs.isEmpty || !selfLoops.isEmpty else { return nil }
        let segs = max(6, segments)
        let sides = 4

        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        positions.reserveCapacity((arcs.count + selfLoops.count) * (segs + 1) * sides)
        indices.reserveCapacity((arcs.count + selfLoops.count) * segs * sides * 6)

        for (start, end) in arcs {
            let chord = simd_distance(start, end)
            guard chord > 0.05 else { continue }
            var mid = (start + end) * 0.5
            mid.y += 3.0 + chord * 0.25

            let baseVertex = UInt32(positions.count)

            for s in 0...segs {
                let t = Float(s) / Float(segs)
                let inv = 1.0 - t
                let point = inv * inv * start + 2.0 * inv * t * mid + t * t * end

                // Tangent of quadratic Bézier: 2(1-t)(mid - start) + 2t(end - mid)
                let rawTangent = 2.0 * inv * (mid - start) + 2.0 * t * (end - mid)
                let tangentLen = simd_length(rawTangent)
                let tangent = tangentLen > 1e-5 ? rawTangent / tangentLen : SIMD3<Float>(0, 1, 0)

                let refUp: SIMD3<Float> = abs(tangent.y) > 0.92 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
                let sideA = simd_normalize(simd_cross(refUp, tangent))
                let sideB = simd_normalize(simd_cross(tangent, sideA))

                // Slight taper at endpoints for clean drafting look
                let taper = 0.75 + 0.25 * sin(t * .pi)
                let r = radius * taper

                positions.append(point + sideA * r)
                positions.append(point + sideB * r)
                positions.append(point - sideA * r)
                positions.append(point - sideB * r)
            }

            for s in 0..<segs {
                let ring0 = baseVertex + UInt32(s * sides)
                let ring1 = baseVertex + UInt32((s + 1) * sides)
                for k in 0..<sides {
                    let next = (k + 1) % sides
                    let a = ring0 + UInt32(k)
                    let b = ring0 + UInt32(next)
                    let c = ring1 + UInt32(next)
                    let d = ring1 + UInt32(k)
                    indices.append(contentsOf: [a, b, c, a, c, d])
                }
            }
        }

        let loopRadius: Float = 1.45
        for anchor in selfLoops {
            let baseVertex = UInt32(positions.count)
            for s in 0...segs {
                let theta = (Float(s) / Float(segs)) * (.pi * 2.0)
                let point = SIMD3<Float>(
                    anchor.x + sin(theta) * loopRadius,
                    anchor.y + 0.3 + (1.0 - cos(theta)) * loopRadius * 0.85,
                    anchor.z + sin(theta) * loopRadius * 0.45
                )
                let rawTangent = SIMD3<Float>(
                    cos(theta) * loopRadius,
                    sin(theta) * loopRadius * 0.85,
                    cos(theta) * loopRadius * 0.45
                )
                let tangentLen = simd_length(rawTangent)
                let tangent = tangentLen > 1e-5 ? rawTangent / tangentLen : SIMD3<Float>(1, 0, 0)
                let refUp: SIMD3<Float> = abs(tangent.y) > 0.92 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
                let sideA = simd_normalize(simd_cross(refUp, tangent))
                let sideB = simd_normalize(simd_cross(tangent, sideA))
                let r = radius * 1.1

                positions.append(point + sideA * r)
                positions.append(point + sideB * r)
                positions.append(point - sideA * r)
                positions.append(point - sideB * r)
            }

            for s in 0..<segs {
                let ring0 = baseVertex + UInt32(s * sides)
                let ring1 = baseVertex + UInt32((s + 1) * sides)
                for k in 0..<sides {
                    let next = (k + 1) % sides
                    let a = ring0 + UInt32(k)
                    let b = ring0 + UInt32(next)
                    let c = ring1 + UInt32(next)
                    let d = ring1 + UInt32(k)
                    indices.append(contentsOf: [a, b, c, a, c, d])
                }
            }
        }

        guard !indices.isEmpty else { return nil }
        var desc = MeshDescriptor(name: "ImportArcs")
        desc.positions = MeshBuffer(positions)
        desc.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [desc])
    }

    /// Batches segmented/dashed quadratic Bézier temporal-coupling arcs into one 3D mesh.
    /// Elevated slightly above solid import arcs so pairs with both stay visually distinct.
    static func makeDashedBezierArcsMesh(
        arcs: [(start: SIMD3<Float>, end: SIMD3<Float>)],
        radius: Float
    ) -> MeshResource? {
        guard !arcs.isEmpty else { return nil }
        let sides = 4
        let subSteps = 2

        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []

        for (start, end) in arcs {
            let chord = simd_distance(start, end)
            guard chord > 0.05 else { continue }
            var mid = (start + end) * 0.5
            mid.y += 4.5 + chord * 0.32

            let dashCount = max(7, min(22, Int((chord * 0.45).rounded())))
            let step = 1.0 / Float(dashCount)

            for d in 0..<dashCount {
                let t0 = Float(d) * step + step * 0.12
                let t1 = Float(d) * step + step * 0.72
                let baseVertex = UInt32(positions.count)

                for s in 0...subSteps {
                    let u = Float(s) / Float(subSteps)
                    let t = t0 + (t1 - t0) * u
                    let inv = 1.0 - t
                    let point = inv * inv * start + 2.0 * inv * t * mid + t * t * end

                    let rawTangent = 2.0 * inv * (mid - start) + 2.0 * t * (end - mid)
                    let tangentLen = simd_length(rawTangent)
                    let tangent = tangentLen > 1e-5 ? rawTangent / tangentLen : SIMD3<Float>(0, 1, 0)

                    let refUp: SIMD3<Float> = abs(tangent.y) > 0.92 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
                    let sideA = simd_normalize(simd_cross(refUp, tangent))
                    let sideB = simd_normalize(simd_cross(tangent, sideA))

                    let taper = 0.78 + 0.22 * sin(t * .pi)
                    let r = radius * taper

                    positions.append(point + sideA * r)
                    positions.append(point + sideB * r)
                    positions.append(point - sideA * r)
                    positions.append(point - sideB * r)
                }

                for s in 0..<subSteps {
                    let ring0 = baseVertex + UInt32(s * sides)
                    let ring1 = baseVertex + UInt32((s + 1) * sides)
                    for k in 0..<sides {
                        let next = (k + 1) % sides
                        let a = ring0 + UInt32(k)
                        let b = ring0 + UInt32(next)
                        let c = ring1 + UInt32(next)
                        let dIdx = ring1 + UInt32(k)
                        indices.append(contentsOf: [a, b, c, a, c, dIdx])
                    }
                }

                // Cap start and end of each dash so segments read cleanly from every angle.
                let startRing = baseVertex
                let endRing = baseVertex + UInt32(subSteps * sides)
                indices.append(contentsOf: [
                    startRing, startRing + 2, startRing + 1,
                    startRing, startRing + 3, startRing + 2,
                    endRing, endRing + 1, endRing + 2,
                    endRing, endRing + 2, endRing + 3,
                ])
            }
        }

        guard !indices.isEmpty else { return nil }
        var desc = MeshDescriptor(name: "TemporalCouplingArcs")
        desc.positions = MeshBuffer(positions)
        desc.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [desc])
    }

    // MARK: - Helpers

    private static func buildFlatMesh(
        name: String,
        positions: [SIMD3<Float>],
        indices: [UInt32]
    ) -> MeshResource {
        guard !positions.isEmpty, !indices.isEmpty else {
            return MeshResource.generatePlane(width: 0.001, depth: 0.001)
        }
        var desc = MeshDescriptor(name: name)
        desc.positions = MeshBuffer(positions)
        desc.normals = MeshBuffer(Array(repeating: SIMD3<Float>(0, 1, 0), count: positions.count))
        desc.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [desc])) ?? MeshResource.generatePlane(width: 0.001, depth: 0.001)
    }

    private static func appendGroundQuad(
        minX: Float,
        maxX: Float,
        minZ: Float,
        maxZ: Float,
        y: Float,
        positions: inout [SIMD3<Float>],
        indices: inout [UInt32]
    ) {
        let base = UInt32(positions.count)
        positions.append(SIMD3<Float>(minX, y, maxZ))
        positions.append(SIMD3<Float>(maxX, y, maxZ))
        positions.append(SIMD3<Float>(maxX, y, minZ))
        positions.append(SIMD3<Float>(minX, y, minZ))
        indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
    }

    private static func appendAxisBox(
        center: SIMD3<Float>,
        size: SIMD3<Float>,
        positions: inout [SIMD3<Float>],
        indices: inout [UInt32]
    ) {
        let h = size * 0.5
        let base = UInt32(positions.count)
        let x0 = center.x - h.x, x1 = center.x + h.x
        let y0 = center.y - h.y, y1 = center.y + h.y
        let z0 = center.z - h.z, z1 = center.z + h.z

        positions.append(contentsOf: [
            SIMD3<Float>(x0, y0, z1), // 0 front-bottom-left
            SIMD3<Float>(x1, y0, z1), // 1 front-bottom-right
            SIMD3<Float>(x1, y1, z1), // 2 front-top-right
            SIMD3<Float>(x0, y1, z1), // 3 front-top-left
            SIMD3<Float>(x0, y0, z0), // 4 back-bottom-left
            SIMD3<Float>(x1, y0, z0), // 5 back-bottom-right
            SIMD3<Float>(x1, y1, z0), // 6 back-top-right
            SIMD3<Float>(x0, y1, z0), // 7 back-top-left
        ])

        let boxTriangles: [UInt32] = [
            0, 1, 2, 0, 2, 3, // Front
            5, 4, 7, 5, 7, 6, // Back
            1, 5, 6, 1, 6, 2, // Right
            4, 0, 3, 4, 3, 7, // Left
            3, 2, 6, 3, 6, 7, // Top
            4, 5, 1, 4, 1, 0, // Bottom
        ]
        for idx in boxTriangles {
            indices.append(base + idx)
        }
    }
}
