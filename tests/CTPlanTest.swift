import Foundation
import simd

@main struct CTPlanTest {
    @MainActor static func main() async throws {
        precondition(Anatomy.labels.count == 63 && Set(Anatomy.labels).count == 63)
        precondition(Anatomy.parse("Бёдра и кости таза").labels == ["hip_left", "hip_right", "femur_left", "femur_right"])
        precondition(Anatomy.parse("позвоночник, рёбра или хрящи").unknown.count == 1)
        precondition(Anatomy.parse("позвоночник, рёбра и хрящи").labels.count == 50)
        precondition(Anatomy.parse("левое бедро и правая тазовая кость").labels == ["femur_left", "hip_right"])
        precondition(Anatomy.parse("L2–L5, левое ребро 4").labels == ["vertebrae_L2", "vertebrae_L3", "vertebrae_L4", "vertebrae_L5", "rib_left_4"])
        precondition(Anatomy.parse("Th12-L2").labels.count == 3)
        precondition(Anatomy.parse("L4 L5 S1").labels.count == 3)
        precondition(Anatomy.parse("rib 13, суставные хрящи, L8").unknown.count == 3)
        precondition(Anatomy.parse("femurs and pelvis, left rib 4").labels.count == 5)
        print("PASS: named CT targets, laterality, ranges and unsupported requests")
        let modelFilter = ModelFileFilter(["step", "stp", "stl"])
        for name in ["288.step", "деталь.STP", "body.StL"] {
            precondition(modelFilter.panel(modelFilter, shouldEnable: URL(fileURLWithPath: "/tmp/" + name)))
        }
        precondition(!modelFilter.panel(modelFilter, shouldEnable: URL(fileURLWithPath: "/tmp/test.step.txt")))
        func volume(_ x: Double) throws -> DICOMVolume {
            let header = DICOMHeader(size: [10,12,8], spacing: [0.5,1.25,2], origin: [x,-20,30],
                center: 200, width: 1000, inverted: false, modality: "CT", calibrated: true,
                patientGeometry: true, storageAxes: nil, direction: [0,-1,0,1,0,0,0,0,1])
            return try DICOMVolume(header: header, pixels: Data(count: 10*12*8*4))
        }
        let v = try volume(10)
        let lines = DICOMPlane.allCases.map { DICOMLength(plane: $0, slice: 3,
            start: CGPoint(x: 2.5,y: 1), end: CGPoint(x: 5,y: 4)) }
        let plan = CTPlan(series: "synthetic", volume: v, lengths: Array(lines.prefix(2)), trajectories: [lines[2]])
        let expected = [SIMD3(8.75,-18.75,36),SIMD3(6.25,-18.75,42),SIMD3(6.875,-18.5,42)]
        let end = [SIMD3(5.0,-17.5,36),SIMD3(6.25,-17.5,36),SIMD3(3.75,-18.5,36)]
        let shifted = try volume(11)
        precondition(!plan.matches("other",v) && !plan.matches("synthetic",shifted))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        // A densely traced, noisy contour must visibly change in the sketch and in the STEP request.
        let pad = CADBody(record: .init(id: 1, name: "Plate", bounds: [-20,-20,-20,20,20,0]),
                          files: .init(folder: dir))
        let basis = CADWorkPlane.surface(at: .zero, normal: SIMD3(0,0,1), horizontal: SIMD3(1,0,0))!
        var draft = CADSurfaceDraft(source: pad, basis: basis)
        let mark = CADPaintStroke(radius: 1, erase: false, points: [
            .init(position: .zero, normal: SIMD3(0,0,1)),
            .init(position: SIMD3(1,0,-1), normal: SIMD3(1,0,0))])
        let local = draft.paintRequest(strokes: [mark], thickness: 2, trim: nil)!.brush![0]
        precondition(local.points.last == [1,0,-1] && local.normals?.last == [1,0,0])
        let flat = draft.paintRequest(strokes: [mark], thickness: 2, trim: nil, conform: false)!.brush![0]
        precondition(flat.points.last == [1,0,0] && flat.normals == nil)
        let maskMesh = PreviewMesh(points: [SIMD3(-2,-2,0), SIMD3(2,-2,0), SIMD3(0,2,0)],
                                   triangles: [0,1,2], edges: [], faceCount: 1)
        let maskFrame = PreviewMesh.Frame(center: .zero, diameter: 2)
        let painted = CADPaintMask.make(mesh: maskMesh, frame: maskFrame, strokes: [mark])
        precondition(painted != nil && painted!.points.count > 3)
        let erase = CADPaintStroke(radius: mark.radius, erase: true, points: mark.points)
        precondition(CADPaintMask.make(mesh: maskMesh, frame: maskFrame, strokes: [mark,erase]) == nil)
        print("PASS: 3D stroke encoding, planar compatibility and mesh overlay")
        for i in 0..<96 {
            let t = Double(i) * Double.pi / 48
            let r = 9.0 + (i.isMultiple(of: 2) ? 0.3 : -0.3)
            draft.points.append(.init(position: SIMD3(r*cos(t), r*sin(t), 0), normal: basis.normal))
        }
        let raw = draft.patchOutline(smooth: false, spacing: 2)
        let smooth = draft.patchOutline(smooth: true, spacing: 2)
        let strong = draft.patchOutline(smooth: true, spacing: 4)
        precondition(raw.points.count == 96 && smooth.isSimple() && strong.isSimple())
        precondition(strong.points.count < smooth.points.count && smooth.points.count < raw.points.count)
        let curve = smooth.segments(closed: true)
        for i in curve.indices {
            let a = curve[i], b = curve[(i+1) % curve.count]
            precondition(simd_distance(a[3], b[0]) < 1e-10)
            precondition(simd_distance(a[3]-a[2], b[1]-b[0]) < 1e-10)
        }
        let request = draft.patchRequest(thickness: 2, smooth: true, spacing: 2, trim: nil)!
        precondition(request.segments?.count == curve.count)
        if let file = ProcessInfo.processInfo.environment["RULER_TEST_OUTLINE"] {
            try JSONEncoder().encode(request).write(to: URL(fileURLWithPath: file))
        }
        print("PASS: outline closed, continuous and smoothed",raw.points.count, smooth.points.count, strong.points.count)
        let project = dir.appendingPathComponent("test.quadloom")
        let input = dir.appendingPathComponent("test.stl")
        try Data("fixture".utf8).write(to: input)
        let manifest = ProjectManifest(ctPlan: plan, version: 1, bodies: [.init(name:"fixture",sourceHidden:false,sourceDeleted:false,output:nil)],
            mode:"quadFlow",showEdges:false,selection:[],frame:nil,camera:PreviewCamera().state,activeSide:"stl",measurements:nil)
        try ProjectStorage.write(manifest,assets:[.init(source:input,step:nil,preview:nil,cage:nil)],to:project)
        let saved = try ProjectStorage.read(project,into:dir.appendingPathComponent("work")).0.ctPlan!
        precondition(saved == plan && saved.matches("synthetic",v))
        for frame in [PreviewMesh.Frame(center: .zero, diameter: 200), .init(center: SIMD3(50,-64,122),diameter: 450)] {
            let overlay = saved.overlay(frame: frame, alignment: .lps, active: nil)!
            precondition(overlay.paths.count == 3)
            for i in lines.indices {
                let p = overlay.paths[i].points.map(frame.modelPoint(fromScene:))
                precondition(simd_distance(p[0],expected[i]) < 0.0001 && simd_distance(p[1],end[i]) < 0.0001)
                precondition(abs(lines[i].millimeters(in:v) - simd_distance(p[0],p[1])) < 0.0001)
            }
        }
        do {
            let job = Conversion()
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stl")
            defer { try? FileManager.default.removeItem(at: file) }
            let cube = try PreviewMesh.load(URL(fileURLWithPath: "examples/cube.obj"))
            var other = cube
            other.points = cube.points.map { $0 + SIMD3<Float>(42, 0, 0) }
            try PreviewMesh.writeSTL([cube, other], to: file)
            job.openSource([file])
            for _ in 0..<300 where job.loading { try await Task.sleep(nanoseconds: 50_000_000) }
            job.beginPresentation()
            precondition(job.measureRows.count == 1 && job.measurePreview?.faceCount == 24)
            job.ungroup(0)
            for _ in 0..<300 where job.loading { try await Task.sleep(nanoseconds: 50_000_000) }
            precondition(job.measureRows.count == 2 && job.measurePreview?.faceCount == 24)
            job.selectMeasure([], extending: false, toggling: false)
            precondition(job.conversionIDs(selectedOnly: true).isEmpty)
            job.selectMeasure([1], extending: false, toggling: false)
            precondition(job.conversionIDs(selectedOnly: true) == [1])
            precondition(job.toggleIsolation() && job.conversionIDs(selectedOnly: false) == [0,1])
            precondition(job.toggleIsolation())
            for _ in 0..<300 where job.measurePreview?.faceCount != 24 { try await Task.sleep(nanoseconds: 20_000_000) }
            precondition(job.deleteMeasureBodies([1]) && job.conversionIDs(selectedOnly: false) == [0])
            precondition(job.measurePreview?.faceCount == 12 && job.undoDeletion())
            precondition(job.visibleSelection == [1])
            print("PASS: grouped STL, ungroup, isolated/selected/all, deletion and undo")
            if ProcessInfo.processInfo.environment["RULER_TEST_CAD"] != nil {
                job.mode = .planarFaces
                for selectedOnly in [true, false, false] {
                    var opened = false
                    job.sendToCAD(selectedOnly: selectedOnly) { opened = true }
                    for _ in 0..<1200 where !job.canClose { try await Task.sleep(nanoseconds: 50_000_000) }
                    precondition(opened && job.cad.bodies.count == (selectedOnly ? 1 : 2), job.status ?? "CAD transfer failed")
                    precondition(job.inCAD(1) && job.inCAD(0) == !selectedOnly)
                }
                precondition(job.deleteMeasureBodies([1]) && job.cad.bodies.count == 2)
                precondition(job.undoDeletion() && job.inCAD(1))
                precondition(job.cad.remove(Set(job.cad.bodies.map(\.id))))
                precondition(!job.inCAD(1) && job.stepReady(1))
                job.endPresentation()
                job.beginCAD()
                precondition(job.cad.initialized && job.cad.bodies.isEmpty && !job.canExportModel)
                print("PASS: selected STEP, all STEP, no duplicates, independent deletion")
                let mixed = Conversion()
                mixed.openSource([file, URL(fileURLWithPath: "examples/Guide-demo.step")])
                for _ in 0..<600 where mixed.loading { try await Task.sleep(nanoseconds: 50_000_000) }
                precondition(mixed.hasResult && mixed.sourcePreview?.faceCount == 24)
                mixed.beginPresentation()
                precondition(mixed.measureRows.count == 1 && mixed.conversionIDs(selectedOnly: false) == [0])
                precondition(mixed.measurePreview?.faceCount == 24 && !mixed.deleteMeasureBodies([1]))
                mixed.endPresentation()
                precondition(!mixed.cadResults(preferSelection: false).isEmpty)
                print("PASS: mixed STL/STEP import, only true meshes in measurements")
            }
        }
        // The markup fixture is generated by markup_guide_test.py.
        if let fixture = ProcessInfo.processInfo.environment["RULER_MARKUP_FIXTURE"] {
            let job = Conversion()
            job.openProject(URL(fileURLWithPath: fixture))
            for _ in 0..<300 where job.loading { try await Task.sleep(nanoseconds: 50_000_000) }
            precondition(!job.loading && job.source != nil, job.status ?? "Project did not load")
            job.beginPresentation()
            let first = job.visibleTrajectories[0]
            precondition(job.activeTrajectory == first)
            var second = first
            second.id = UUID()
            job.measurements.constructions.append(second)
            precondition(job.activeTrajectory == nil)
            job.selectedTrajectoryID = second.id
            let view = PreviewCamera.State(target: SIMD3(0.1,0.2,0), yaw: 1.2, pitch: 0.3, distance: 3)
            job.modelingCamera.restore(view)
            job.selectMeasure([0], extending: false, toggling: false)
            job.endPresentation()
            job.beginCAD()
            precondition(job.isInCAD && job.selectedParts.isEmpty && job.activeTrajectory == second)
            precondition(job.cad.camera.state.target == view.target && job.cad.camera.state.distance == view.distance)
            job.measurements.constructions[0].hidden = true
            job.endCAD()
            job.beginPresentation()
            precondition(job.visibleTrajectories == [second] && job.visibleSelection.isEmpty)
            precondition(job.modelingCamera.state.yaw == view.yaw && job.modelingCamera.state.pitch == view.pitch)
            job.measurements.constructions[1].hidden = true
            precondition(job.activeTrajectory == nil)
            precondition(job.measureRows.isEmpty && job.measurePreview == nil && !job.canExportModel)
            precondition(!job.deleteMeasureBodies([0]) && job.cadResults(preferSelection: false).count == 1)
            print("PASS: STEP is excluded from measurements and preserved for CAD")
            print("PASS: markup selection, screw visibility and viewport across mode changes")
        }
        if CommandLine.arguments.count == 2 {
            let fixtures = URL(fileURLWithPath: CommandLine.arguments[1])
            let generated = dir.appendingPathComponent("surfaces")
            try FileManager.default.copyItem(at: fixtures, to: generated)
            let job = Conversion()
            job.ctPlan = saved
            job.openSource(["T3.stl", "L1.stl"].map { generated.appendingPathComponent($0) },
                           generatedDirectory: generated, segmentationSeries: saved.series)
            for _ in 0..<300 where job.loading { try await Task.sleep(nanoseconds: 50_000_000) }
            precondition(!job.loading && job.dicomSTLHeaderAlignment == .lps, job.sourcePreviewNote ?? "Import failed")
            precondition(job.dicomPreview(.stl)?.node.childNodes.count == 2)
            precondition((job.dicomPreview(.stl)?.faceCount ?? 0) > 0)
            print("PASS: two Slicer STL files visible in DICOM preview scene")
        }
        print("PASS: CT coordinates, three planes, two frames, project round-trip, series and grid mismatch")
    }
}
