import Foundation
import simd

@main struct CTPlanTest {
    @MainActor static func main() async throws {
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
