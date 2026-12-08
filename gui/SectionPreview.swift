import AppKit
import SceneKit
import simd

struct SectionProfile {
    var paths: [[SIMD2<Float>]] = []
    var closed = Set<Int>()

    static func trace(_ cut: SectionCut, vertices: Data, triangles: Data) -> Self {
        typealias Key = SIMD2<Int64>
        var points: [Key: SIMD2<Float>] = [:]
        var neighbors: [Key: Set<Key>] = [:]
        let grid = SectionCut.epsilon * 2
        func key(_ p: SIMD2<Float>) -> Key? {
            guard let x = Int64(exactly: (p.x / grid).rounded()),
                  let y = Int64(exactly: (p.y / grid).rounded()) else { return nil }
            return Key(x, y)
        }

        let complete = vertices.withUnsafeBytes { vertexBytes in
            let positions = vertexBytes.bindMemory(to: SIMD3<Float>.self)
            return triangles.withUnsafeBytes { indexBytes in
                let indices = indexBytes.bindMemory(to: UInt32.self)
                for i in stride(from: 0, to: indices.count, by: 3) {
                    if i.isMultiple(of: 3072), Task.isCancelled { return false }
                    let a = positions[Int(indices[i])]
                    let b = positions[Int(indices[i + 1])]
                    let c = positions[Int(indices[i + 2])]
                    let da = simd_dot(cut.normal, a - cut.center)
                    let db = simd_dot(cut.normal, b - cut.center)
                    let dc = simd_dot(cut.normal, c - cut.center)
                    guard min(da, db, dc) <= SectionCut.epsilon,
                          max(da, db, dc) > SectionCut.epsilon else { continue }

                    var hits: [SIMD2<Float>] = []
                    for (first, second, d1, d2) in [(a, b, da, db), (b, c, db, dc), (c, a, dc, da)] {
                        guard (d1 > SectionCut.epsilon) != (d2 > SectionCut.epsilon) else { continue }
                        let (p, q, dp, dq) = d1 < d2 ? (first, second, d1, d2) : (second, first, d2, d1)
                        let t = max(0, min(1, -dp / (dq - dp)))
                        hits.append(cut.inPlane(p + (q - p) * t))
                    }
                    guard hits.count == 2 else { continue }
                    guard let from = key(hits[0]), let to = key(hits[1]), from != to else { continue }
                    points[from] = hits[0]
                    points[to] = hits[1]
                    neighbors[from, default: []].insert(to)
                    neighbors[to, default: []].insert(from)
                    if points.count > 120_000 { return false }
                }
                return true
            }
        }
        guard complete else { return Self() }

        var result = Self()
        func follow(_ start: Key) {
            var current = start
            var path: [SIMD2<Float>] = []
            var canFill = neighbors[start]?.count == 2
            while let point = points[current], let next = neighbors[current]?.first {
                path.append(point)
                neighbors[current]?.remove(next)
                neighbors[next]?.remove(current)
                current = next
                if current == start { break }
                canFill = canFill && neighbors[current]?.count == 1
            }
            if let last = points[current] { path.append(last) }
            guard path.count >= 2 else { return }
            if canFill, current == start, path.count >= 4 { result.closed.insert(result.paths.count) }
            result.paths.append(path)
        }
        let keys = Array(neighbors.keys)
        for start in keys where neighbors[start]?.count == 1 { follow(start) }
        for start in keys {
            while let next = neighbors[start], !next.isEmpty { follow(start) }
        }
        return result
    }
}

@MainActor
final class SectionCaps {
    static let category = 1 << 9
    private var cut: SectionCut?
    private weak var model: SCNNode?
    private var worker: Task<Void, Never>?
    let node = SCNNode()
    private(set) var paths: [[SIMD2<Float>]]?
    private(set) var pathBodies: [Int] = []
    private(set) var generation = UUID()

    func show(_ next: SectionCut?, model: SCNNode?) {
        guard cut != next || self.model !== model else { return }
        cut = next
        paths = nil
        pathBodies = []
        generation = UUID()
        self.model = model
        worker?.cancel()
        worker = nil
        for child in node.childNodes { child.removeFromParentNode() }
        guard let next, let model else { return }

        let inputs: [(Int, Data, Data)] = model.childNodes.compactMap { node in
            guard let body = node as? PreviewSurface, let id = node.name.flatMap(Int.init),
                  next.applies(to: id) else { return nil }
            let (lo, hi) = node.boundingBox
            guard next.meetsBox(min: SIMD3(Float(lo.x), Float(lo.y), Float(lo.z)),
                                max: SIMD3(Float(hi.x), Float(hi.y), Float(hi.z))) else { return nil }
            return (id, body.positions.data, body.triangleIndices)
        }
        guard !inputs.isEmpty else { paths = []; return }

        worker = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 100_000_000) }
            catch { return }
            let calculation = Task.detached(priority: .utility) {
                inputs.map { _, vertices, indices in
                    Task.isCancelled ? SectionProfile() : SectionProfile.trace(next, vertices: vertices, triangles: indices)
                }
            }
            let profiles = await withTaskCancellationHandler {
                await calculation.value
            } onCancel: {
                calculation.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            self.paths = profiles.flatMap(\.paths)
            self.pathBodies = zip(inputs, profiles).flatMap { input, profile in
                Array(repeating: input.0, count: profile.paths.count)
            }
            self.draw(profiles, for: next)
        }
    }

    private func draw(_ profiles: [SectionProfile], for cut: SectionCut) {
        let basis = simd_float3x3(columns: (cut.tangent, cut.bitangent, cut.normal))
        let orient = simd_quatf(basis)
        for profile in profiles where !profile.paths.isEmpty {
            let path = NSBezierPath()
            path.windingRule = .evenOdd
            var vertices: [SIMD3<Float>] = []
            var edges: [UInt32] = []
            for (index, points) in profile.paths.enumerated() {
                guard let first = points.first else { continue }
                let base = UInt32(vertices.count)
                vertices += points.map { SIMD3($0.x, $0.y, 0) }
                for i in 1..<points.count { edges += [base + UInt32(i - 1), base + UInt32(i)] }
                if profile.closed.contains(index) {
                    path.move(to: NSPoint(x: CGFloat(first.x), y: CGFloat(first.y)))
                    for p in points.dropFirst().dropLast() { path.line(to: NSPoint(x: CGFloat(p.x), y: CGFloat(p.y))) }
                    path.close()
                }
            }
            let group = SCNNode()
            group.simdPosition = cut.center
            group.simdOrientation = orient
            group.categoryBitMask = Self.category
            node.addChildNode(group)

            if !path.isEmpty {
                let shape = SCNShape(path: path, extrusionDepth: 0)
                let material = SCNMaterial()
                material.lightingModel = .constant
                material.isDoubleSided = true
                material.diffuse.contents = NSColor(srgbRed: 0.37, green: 0.42, blue: 0.45, alpha: 1)
                shape.materials = [material]
                let cap = SCNNode(geometry: shape)
                cap.categoryBitMask = group.categoryBitMask
                group.addChildNode(cap)
            }

            let lines = SCNGeometry(sources: [PreviewSurface.source(vertices, as: .vertex)],
                                    elements: [SCNGeometryElement(indices: edges, primitiveType: .line)])
            let ink = SCNMaterial()
            ink.lightingModel = .constant
            ink.diffuse.contents = NSColor(srgbRed: 0.44, green: 0.82, blue: 0.83, alpha: 1)
            ink.writesToDepthBuffer = false
            lines.materials = [ink]
            let rim = SCNNode(geometry: lines)
            rim.categoryBitMask = group.categoryBitMask
            rim.renderingOrder = 9
            rim.simdPosition.z = SectionCut.epsilon * 2
            group.addChildNode(rim)
        }
    }

    deinit { worker?.cancel() }
}
