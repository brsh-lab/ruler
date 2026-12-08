import Foundation
import simd

@main enum DraftingTests {
    static func main() throws {
        let a = SIMD3<Double>(1, 9, 2), b = SIMD3<Double>(4, 5, 6)
        let points = [DraftingSide.front.project(a), DraftingSide.front.project(b)]
        let at = SIMD2<Double>(2, 12)
        let aligned = DraftingAnnotation(tool: .aligned, points: points, placement: at)
        let horizontal = DraftingAnnotation(tool: .horizontal, points: points, placement: at)
        let vertical = DraftingAnnotation(tool: .vertical, points: points, placement: at)
        equal(aligned.value, 5)
        equal(horizontal.value, 3)
        equal(vertical.value, 4)
        let top = DraftingAnnotation(tool: .aligned, points: [a, b].map(DraftingSide.top.project), placement: at)
        equal(top.value, 5)
        precondition(DraftingSide.back.project(b) == SIMD2(-4, 6))
        precondition(DraftingSide.bottom.project(b) == SIMD2(4, -5))
        precondition(Set(DraftingSide.allCases.map(\.normal)).count == 6)

        let angle = DraftingAnnotation(tool: .angle, points: [SIMD2(1, 0), .zero, SIMD2(0, 1)], placement: at)
        equal(angle.value, 90)
        precondition(angle.layout(clearance: 0.1)!.arc.count == 41)
        let round = [SIMD2<Double>(13, 10), SIMD2(10, 13), SIMD2(7, 10)]
        let radius = DraftingAnnotation(tool: .radius, points: round, placement: at)
        let diameter = DraftingAnnotation(tool: .diameter, points: round, placement: at)
        equal(radius.value, 3)
        equal(diameter.value, 6)
        precondition(radius.layout(clearance: 0.1)?.cross == SIMD2(10, 10))
        precondition(!DraftingAnnotation(tool: .diameter, points: [.zero, SIMD2(1, 0), SIMD2(2, 0)], placement: at).canPlace)
        precondition(!DraftingAnnotation(tool: .vertical, points: [.zero, SIMD2(1, 0)], placement: at).canPlace)

        let baseline = DraftingFraming(center: SIMD2(15, 13), height: 100)
        let viewport = SIMD2<Double>(800, 650), cursor = SIMD2<Double>(344, 205)
        let zoomed = baseline.zooming(by: 0.25, around: cursor, viewSize: viewport, baseline: baseline.height)
        equal(zoomed.height, 25)
        equal(simd_distance(baseline.sheetPoint(at: cursor, viewSize: viewport),
                            zoomed.sheetPoint(at: cursor, viewSize: viewport)), 0)
        let point = aligned.points[0]
        equal(simd_distance(zoomed.sheetPoint(at: zoomed.pixel(for: point, viewSize: viewport), viewSize: viewport), point), 0)
        let initialPixels = simd_distance(baseline.pixel(for: points[0], viewSize: viewport),
                                          baseline.pixel(for: points[1], viewSize: viewport))
        let zoomedPixels = simd_distance(zoomed.pixel(for: points[0], viewSize: viewport),
                                         zoomed.pixel(for: points[1], viewSize: viewport))
        equal(zoomedPixels / initialPixels, 4)
        let reset = DraftingFraming(center: zoomed.center, height: baseline.height)
        precondition(reset.center == zoomed.center && reset.height == baseline.height)
        let snapped = DraftingAnchor.grid.snap(SIMD2(2.49, -3.51))
        precondition(snapped == SIMD2(2, -4))
        precondition(DraftingAnchor.free.snap(SIMD2(2.49, -3.51)) == SIMD2(2.49, -3.51))
        let line = DraftingAnnotation(tool: .line, points: [.zero, snapped], placement: .zero)
        precondition(line.layout(clearance: 1)?.lines.first?.to == snapped)
        let rectangle = DraftingAnnotation(tool: .rectangle, points: [.zero, snapped], placement: .zero)
        precondition(rectangle.layout(clearance: 1)?.arc == [.zero, SIMD2(2, 0), snapped, SIMD2(0, -4), .zero])
        let circle = DraftingAnnotation(tool: .circle, points: [.zero, snapped], placement: .zero)
        equal(circle.layout(clearance: 1)?.arc.map(simd_length).min(), sqrt(20))
        let stroke = DraftingAnnotation(tool: .pencil, points: [.zero, SIMD2(1.25, 0.5), .zero], placement: .zero)
        precondition(stroke.canPlace && stroke.layout(clearance: 1)?.arc == stroke.points)

        let drawing = DraftingDocument(side: .top, sheets: [.front: [aligned, angle], .top: [diameter, line, rectangle, circle, stroke]],
                                      framings: [.front: zoomed, .top: reset])
        let restored = try JSONDecoder().decode(DraftingDocument.self, from: JSONEncoder().encode(drawing))
        precondition(restored == drawing)
        equal(restored.sheets[.front]?[0].value, 5)
        equal(restored.sheets[.front]?[1].value, 90)

        let vertices: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0),
                                       SIMD3(0, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0)]
        let faces: [UInt32] = [0, 1, 2, 3, 4, 5]
        let edges = DraftingEdges.build(positions: vertices.withUnsafeBytes { Data($0) },
                                        triangles: faces.withUnsafeBytes { Data($0) })
        precondition(edges[DraftingSide.top.index].count == 4 * 8, "A coplanar STL diagonal must not show")
        print("PASS: six views, CAD dimensions, view-only zoom, 1 mm snap, sketch geometry, pencil, serialization and STL outline")
    }

    private static func equal(_ actual: Double?, _ expected: Double) {
        guard let actual else { preconditionFailure("Expected \(expected), got no value") }
        precondition(abs(actual - expected) < 1e-7, "Expected \(expected), got \(actual)")
    }
}
