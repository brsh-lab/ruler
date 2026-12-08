import Foundation
import simd

enum DraftingEdges {
    private struct Edge {
        let first: UInt32
        let second: UInt32
        let normal: SIMD3<Float>
        var adjacent = false
        var crease = false
        var front: UInt8
        var back: UInt8
        var tangent: UInt8
    }

    static func build(positions: Data, triangles: Data) -> [Data] {
        positions.withUnsafeBytes { points in
            triangles.withUnsafeBytes { faces in
                build(points.bindMemory(to: SIMD3<Float>.self), faces.bindMemory(to: UInt32.self))
            }
        }
    }

    private static func build(_ points: UnsafeBufferPointer<SIMD3<Float>>,
                              _ indices: UnsafeBufferPointer<UInt32>) -> [Data] {
        var welded: [SIMD3<Float>: UInt32] = [:]
        var vertex: [UInt32] = []
        vertex.reserveCapacity(points.count)
        for (index, point) in points.enumerated() {
            let id = UInt32(index)
            vertex.append(welded[point, default: id])
            if vertex[index] == id { welded[point] = id }
        }
        var edges: [UInt64: Edge] = [:]
        edges.reserveCapacity(indices.count / 2)
        let creaseLimit = cos(Float.pi * 35 / 180)
        for i in stride(from: 0, to: indices.count - indices.count % 3, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            guard a < points.count, b < points.count, c < points.count else { continue }
            let normal = simd_cross(points[b] - points[a], points[c] - points[a])
            let length = simd_length(normal)
            guard length.isFinite && length > 1e-15 else { continue }
            let n = normal / length
            var front: UInt8 = 0, back: UInt8 = 0, tangent: UInt8 = 0
            func accumulate(_ dot: Float, bit: UInt8) {
                if abs(dot) <= 1e-5 { tangent |= 3 << bit }
                else if dot > 0 { front |= 1 << bit; back |= 2 << bit }
                else { front |= 2 << bit; back |= 1 << bit }
            }
            accumulate(-n.y, bit: 0)
            accumulate(n.x, bit: 2)
            accumulate(n.z, bit: 4)

            func add(_ a: UInt32, _ b: UInt32) {
                guard a != b else { return }
                let first = min(a, b), second = max(a, b)
                let key = (UInt64(first) << 32) | UInt64(second)
                if var edge = edges[key] {
                    edge.adjacent = true
                    edge.crease = edge.crease || simd_dot(edge.normal, n) < creaseLimit
                    edge.front |= front
                    edge.back |= back
                    edge.tangent |= tangent
                    edges[key] = edge
                } else {
                    edges[key] = Edge(first: first, second: second, normal: n, front: front, back: back, tangent: tangent)
                }
            }
            add(vertex[a], vertex[b])
            add(vertex[b], vertex[c])
            add(vertex[c], vertex[a])
        }

        var sides: [[UInt32]] = Array(repeating: [], count: DraftingSide.allCases.count)
        for edge in edges.values {
            let outline = (edge.front & edge.back) | (edge.tangent & (edge.front | edge.back))
            let mask: UInt8 = !edge.adjacent || edge.crease ? 63 : outline
            guard mask != 0 else { continue }
            for i in sides.indices where mask & (1 << i) != 0 {
                sides[i].append(edge.first)
                sides[i].append(edge.second)
            }
        }
        return sides.map { $0.withUnsafeBytes { Data($0) } }
    }
}
