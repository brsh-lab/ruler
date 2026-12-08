import Foundation
import simd

@main
enum CobbMeasurementTests {
    static func main() throws {
        let a = plane("A", SIMD3(0, 0, 0), SIMD3(0, 0, 1))
        let b = plane("B", SIMD3(-10, 2, 8), SIMD3(-0.5, 0, -sqrt(3) / 2))
        var angle = PlaneAngleMeasurement(name: "Test", planeA: a.id, planeB: b.id)
        var data = Measurements(planes: [a, b], cobbAngles: [angle])

        check(data.degrees(for: angle, in: .spatial), 30)
        check(data.degrees(for: angle, in: .coronal), 30)
        check(data.degrees(for: angle, in: .sagittal), 0)
        precondition(data.degrees(for: angle, in: .axial) == nil)
        let base = data.cobbGeometry(for: angle)!
        check(base.arc.degrees, 30)
        verifyConstruction(base, using: data.planes)

        angle.mode = .supplementary
        check(data.degrees(for: angle, in: .spatial), 150)
        let supplement = data.cobbGeometry(for: angle)!
        check(supplement.arc.degrees, 150)
        check(simd_dot(supplement.arc.first, supplement.arc.second), cos(150 * .pi / 180))

        data.planes[1].translate(alongNormal: 2.5)
        let shifted = data.cobbGeometry(for: angle)!
        check(shifted.arc.degrees, 150)
        check(simd_distance(shifted.secondPath[0], base.secondPath[0]), 2.5)
        verifyConstruction(shifted, using: data.planes)

        data.planes[1].rotate(around: SIMD3(0, 1, 0), degrees: 20)
        check(data.degrees(for: angle, in: .spatial), 130)
        verifyConstruction(data.cobbGeometry(for: angle)!, using: data.planes)
        data.anatomicalFrame = AnatomicalFrame(front: SIMD3(1, 0, 0), up: SIMD3(0, 0, 1))
        check(data.degrees(for: angle, in: .coronal), 180)
        check(data.degrees(for: angle, in: .sagittal), 130)
        data.cobbAngles[0] = angle
        precondition(data.cobbReport(angle).contains(cobbDegrees(130)))
        precondition(data.csv().contains("Top"))
        precondition(data.cobbReport(angle).contains("Front"))
        let restored = try JSONDecoder().decode(Measurements.self, from: JSONEncoder().encode(data))
        precondition(restored == data)
        let old = try JSONDecoder().decode(Measurements.self, from: Data(#"{"planes":[],"angles":[]}"#.utf8))
        precondition(old.isEmpty && old.anatomicalFrame == nil)

        let lengthPoints = [SIMD3<Double>(0, 0, 0), SIMD3(3, -4, 12), SIMD3(3, 2, 20)]
            .enumerated().map { MeasurePoint(body: $0.offset, position: $0.element) }
        let distance = MeasureLength(kind: .distance, points: Array(lengthPoints.prefix(2)))
        check(distance.millimetres, 13)
        precondition(distance.components == SIMD3(3, 4, 12))
        let polyline = MeasureLength(kind: .polyline, points: lengthPoints, hidden: true)
        check(polyline.millimetres, 23)
        precondition(polyline.components == nil)
        precondition(MeasureLength(kind: .distance, points: lengthPoints).millimetres == nil)
        precondition(MeasureLength(kind: .polyline, points: [lengthPoints[0], lengthPoints[0]]).millimetres == nil)
        let distances = Measurements(lengths: [distance, polyline])
        let restoredDistances = try JSONDecoder().decode(Measurements.self, from: JSONEncoder().encode(distances))
        precondition(restoredDistances == distances && !distances.isEmpty)
        precondition(distances.csv().contains("length_mm,delta_x_mm,delta_y_mm,delta_z_mm"))
        precondition(distances.csv().contains(#""true","23.0","","","""#))

        let freeAnchor = MeasurePoint(body: -1, position: SIMD3(2, 3, 4))
        let freeSurface = MeasureSurface(anchor: freeAnchor, normal: SIMD3(0, 0, 1),
                                         preferredAxis: SIMD3(1, 0, 0), size: 12)!
        var freePlane = MeasurePlane(name: "Free Plane 1", points: [], surface: freeSurface)
        freePlane.translate(by: SIMD3(1, -2, 3))
        precondition(freePlane.geometry?.center == SIMD3(3, 1, 7))
        precondition(freePlane.geometry?.normal == SIMD3(0, 0, 1))
        let motion = PlaneCursorMotion(original: freePlane, right: SIMD3(0, 1, 0), up: SIMD3(0, 0, 1),
                                       millimetresPerSceneUnit: 20)
        let moved = motion.plane(offset: SIMD2(0.5, -0.25))
        precondition(moved.geometry?.center == SIMD3(3, 11, 2))
        precondition(moved.geometry?.normal == freePlane.geometry?.normal && moved.id == freePlane.id)
        precondition(motion.plane(offset: .zero) == freePlane)
        let otherFreePlane = MeasurePlane(name: "Free Plane 2", points: [], surface: freeSurface)
        let freeAngle = PlaneAngleMeasurement(name: "Angle", planeA: freePlane.id, planeB: otherFreePlane.id)
        freePlane.rotate(around: SIMD3(0, 1, 0), degrees: 36)
        let freeMeasurements = Measurements(planes: [freePlane, otherFreePlane], cobbAngles: [freeAngle])
        check(freeMeasurements.degrees(for: freeAngle, in: .spatial), 36)
        let restoredFree = try JSONDecoder().decode(Measurements.self, from: JSONEncoder().encode(freeMeasurements))
        precondition(restoredFree == freeMeasurements)

        let section = SectionCut(center: .zero, normal: SIMD3(0, 0, 1), tangent: SIMD3(1, 0, 0), body: 2)
        precondition(section.applies(to: 2) && !section.applies(to: 3))
        precondition(section.includes(SIMD3(0, 0, -1)) && !section.includes(SIMD3(0, 0, 1)))
        precondition(section.flipping(true).includes(SIMD3(0, 0, 1)))
        precondition(section.meetsBox(min: SIMD3(repeating: -1), max: SIMD3(repeating: 1)))
        precondition(!section.meetsBox(min: SIMD3(0, 0, 1), max: SIMD3(1, 1, 2)))

        let depth = SectionAdjustment(depthMM: 15)
        let slid = depth.cut(from: section, millimetresPerSceneUnit: 30, flipped: false)
        precondition(slid.center == SIMD3(0, 0, 0.5) && slid.body == 2)
        precondition(slid.includes(SIMD3(0, 0, 0.4)) && !slid.includes(SIMD3(0, 0, 0.6)))
        let reverse = depth.cut(from: section, millimetresPerSceneUnit: 30, flipped: true)
        precondition(reverse.center == slid.center && reverse.normal == -slid.normal)
        let tilted = SectionAdjustment(depthMM: 15, tiltV: 90)
        let tiltedCut = tilted.cut(from: section, millimetresPerSceneUnit: 30, flipped: false)
        check(Double(simd_distance(tiltedCut.normal, SIMD3(1, 0, 0))), 0)
        check(Double(simd_distance(tiltedCut.center, SIMD3(0.5, 0, 0))), 0)
        check(Double(simd_dot(tiltedCut.normal, tiltedCut.tangent)), 0)
        precondition(tiltedCut.body == section.body)
        precondition(section.depthRange(min: SIMD3(-2, -1, -3), max: SIMD3(6, 1, 8)) == -3...8)
        precondition(section.depthRange(min: SIMD3<Float>(repeating: -.infinity),
                                         max: SIMD3<Float>(repeating: .infinity)) == nil)
        precondition(SectionAdjustment().cut(from: section, millimetresPerSceneUnit: 30, flipped: false) == section)

        var parallel = b
        parallel.surface?.normal = -a.geometry!.normal
        parallel.surface?.tangent = a.geometry!.tangent
        let parallelData = Measurements(planes: [a, parallel])
        let zero = parallelData.cobbGeometry(for: angle)!
        check(zero.arc.degrees, 180)
        verifyConstruction(zero, using: parallelData.planes)

        let hint = simd_normalize(SIMD3<Double>(0.2, -0.45, 1))
        let tangent = simd_normalize(simd_cross(hint, SIMD3(0, 1, 0)))
        let other = simd_cross(hint, tangent)
        let center = SIMD3<Double>(3e6, -4e6, 5e6)
        let points = [
            center + tangent * 4, center - tangent * 4,
            center + other * 3, center - other * 3, center
        ].map { PlaneFitSample(point: MeasurePoint(body: 1, position: $0)) }
        let fit = PlaneFit.surface(points, normalHint: hint, preferredAxis: tangent)!
        check(simd_distance(fit.anchor.position, center), 0)
        check(simd_dot(fit.normal, hint), 1)
        precondition(PlaneFit.surface([points[0], points[1], points[4]], normalHint: hint,
                                      preferredAxis: tangent) == nil)

        let triangle = PlaneFit.triangle(points[0].point, points[1].point, points[2].point)
        let face = PlaneFit.surface(triangle, normalHint: hint, preferredAxis: tangent)!
        check(simd_distance(face.anchor.position, center + other), 0)
        check(simd_dot(face.normal, hint), 1)
        print("PASS: Cobb geometry, live plane transforms, projections, free planes, section coordinates, depth, tilt, flip, old/new project data, PCA, distances and CSV")
    }

    static func plane(_ name: String, _ center: SIMD3<Double>, _ normal: SIMD3<Double>) -> MeasurePlane {
        let p = MeasurePoint(body: 0, position: center)
        return MeasurePlane(name: name, points: [],
                            surface: MeasureSurface(anchor: p, normal: normal, preferredAxis: SIMD3(0, 1, 0), size: 10)!)
    }

    static func check(_ actual: Double?, _ expected: Double) {
        guard let actual else { preconditionFailure("Missing value, expected \(expected)") }
        precondition(abs(actual - expected) < 1e-6, "\(actual) differs from \(expected)")
    }

    static func verifyConstruction(_ drawing: CobbGeometry, using planes: [MeasurePlane]) {
        for (plane, leg, line) in [(planes[0], drawing.firstPath, drawing.firstTrace),
                                   (planes[1], drawing.secondPath, drawing.secondTrace)] {
            check(simd_distance(plane.geometry!.center, leg[0]), 0)
            check(simd_distance(drawing.arc.center, leg.last!), 0)
            let normal = plane.geometry!.normal
            let projected = normal - drawing.section * simd_dot(normal, drawing.section)
            let extensionVector = leg.last! - leg[leg.count - 2]
            check(simd_length(simd_cross(projected, extensionVector)), 0)
            let trace = simd_normalize(line[1] - line[0])
            check(simd_dot(trace, projected), 0)
            check(simd_length(simd_cross(leg[2] - line[0], trace)), 0)
            check(simd_dot(extensionVector, trace), 0)
        }
    }
}
