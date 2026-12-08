import Foundation
import simd

@main enum MeasureConstructionTests {
    static func main() throws {
        let center = SIMD3<Double>(100_000, -37_000, 75_000)
        let directions: [SIMD3<Double>] = [
            SIMD3(1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 1, 0),
            SIMD3(0, 0, 1), SIMD3(0, -1, 0), SIMD3(0, 0, -1)
        ]
        let exact = directions.map { center + $0 * 18 }
        let sphere = SphereGeometry.fit(Array(exact.prefix(4)))!
        near(simd_distance(sphere.center, center), 0)
        near(sphere.radius, 18)
        near(sphere.rms!, 0)
        var noisy = exact
        noisy[0].x += 0.4
        let fit = SphereGeometry.fit(noisy)!
        precondition(fit.rms! > 0.05 && fit.rms! < 0.2)
        precondition(SphereGeometry.fit([.zero, SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(1, 1, 0)]) == nil)

        let circle = SectionCircle.through(SIMD2(7, 4), SIMD2(3, 8), SIMD2(-1, 4))!
        near(simd_distance(circle.center, SIMD2(3, 4)), 0)
        near(circle.radius, 4)
        precondition(SectionCircle.through(.zero, SIMD2(1, 0), SIMD2(2, 0)) == nil)

        let contour: [[SIMD2<Float>]] = [[SIMD2(7, 15), SIMD2(2, 5), SIMD2(1, 0)], [SIMD2(-4, 4), SIMD2(-1, 8)]]
        let offsets = SectionProfileMeasurements.extremes(from: SIMD2(0, 10), to: .zero, in: contour)
        precondition(offsets.count == 2)
        near(offsets[0].signedDistance, -4)
        near(offsets[1].signedDistance, 4.5)
        near(simd_distance(offsets[1].foot, SIMD2(0, 10)), 0)
        near(simd_distance(SectionProfileMeasurements.nearest(to: SIMD2(1, 0), in: contour)!, SIMD2(1, 0)), 0)

        var plane = MeasurePlane(name: "Datum", points: [], surface:
            MeasureSurface(anchor: MeasurePoint(body: -1, position: SIMD3(0, 0, 2)),
                           normal: SIMD3(0, 0, 1), preferredAxis: SIMD3(1, 0, 0), size: 10))
        let datum = plane.id
        let a = MeasurePoint(body: 0, position: SIMD3(2, 3, -5))
        let signed = MeasureConstruction(geometry: .pointToPlane(a, datum))
        let first = MeasureConstruction(geometry: .sphere(sphere))
        let second = MeasureConstruction(geometry: .sphere(SphereGeometry(center: center + SIMD3(12, 0, 0), radius: 5)))
        let centers = MeasureConstruction(geometry: .sphereCenters(first.id, second.id))
        var document = Measurements(planes: [plane], constructions: [signed, first, second, centers])
        near(document.displayValues(for: signed)[0], -7)
        near(document.displayValues(for: centers)[0], 12)
        let found = document.perpendicular(from: a.position, to: datum)!
        near(simd_distance(found.foot, SIMD3(2, 3, 2)), 0)
        plane.translate(alongNormal: 3)
        document.planes[0] = plane
        near(document.displayValues(for: signed)[0], -10)
        let roundTrip = try JSONDecoder().decode(Measurements.self, from: JSONEncoder().encode(document))
        precondition(roundTrip == document)
        let old = try JSONDecoder().decode(Measurements.self, from: Data(#"{"planes":[],"angles":[]}"#.utf8))
        precondition(old.constructions.isEmpty)
        precondition(document.csv().contains("signed_offset_mm,radius_mm,fit_rms_mm,construction_ids"))
        let section = MeasuredSection(center: .zero, normal: SIMD3(0, 0, 1), tangent: SIMD3(1, 0, 0),
                                      cutBody: 0, planeID: datum, body: 0, revision: UUID())
        let shape: [SIMD3<Double>] = [SIMD3(-50, 0, 0), SIMD3(0, 37.5, 0), SIMD3(50, 0, 0)]
        func polyline(_ positions: [SIMD3<Double>]) -> MeasureLength {
            MeasureLength(kind: .polyline, points: positions.map { MeasurePoint(body: 0, position: $0) },
                          section: section)
        }
        let length = polyline(shape)
        near(length.millimetres!, 125)
        near(length.chord!, 100)
        near(length.sagitta!.signedMM, 37.5)
        near(simd_length(length.sagitta!.foot), 0)
        near(polyline(shape.reversed()).sagitta!.signedMM, -37.5)
        let loop = polyline([shape[0], shape[1], shape[0]])
        near(loop.chord!, 0)
        precondition(loop.sagitta == nil)
        let legacyLength = MeasureLength(kind: .polyline, points: length.points)
        precondition(legacyLength.section == nil && legacyLength.chord == nil)
        document.lengths = [legacyLength, length]
        let restored = try JSONDecoder().decode(Measurements.self, from: JSONEncoder().encode(document))
        precondition(restored == document)
        let csv = restored.csv()
        precondition(csv.contains("chord_mm,signed_sagitta_mm"))
        precondition(csv.contains(#""100.0","37.5""#))
        print("PASS: section polyline length, chord, signed sagitta, coincident endpoints, project and CSV")
        print("PASS: sphere exact and fitted, degeneracy, section circle, both profile sides and clipped endpoints, live plane offset, center distance, project and CSV")
    }

    private static func near(_ a: Double, _ b: Double) {
        precondition(abs(a - b) < 1e-6, "\(a) != \(b)")
    }
}
