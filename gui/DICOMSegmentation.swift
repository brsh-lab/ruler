import Foundation

enum DICOMSegmentation {
    struct SurfaceReport: Decodable, Sendable {
        let clipped: Bool
        let faces: Int
        let seed_faces: Int
        let original_errors: Int
        let mask_errors: Int
        let components: Int?
        let review: Bool?
    }

    struct Output: Sendable {
        let directory: URL
        let models: [URL]
        let reports: [String: SurfaceReport]
    }

    enum Failure: LocalizedError {
        case runtime, weights, prediction, empty, surface, masks, interrupted

        var errorDescription: String? {
            switch self {
            case .runtime: ui("Install the TotalSegmentator extension in 3D Slicer first.")
            case .weights: ui("TotalSegmentator could not prepare the high-resolution models. Check the Slicer installation and Internet connection.")
            case .prediction: ui("TotalSegmentator could not segment this CT series.")
            case .surface: ui("Could not create or verify the 3D surfaces.")
            case .masks: ui("TotalSegmentator did not write the expected masks.")
            case .interrupted: ui("The segmentation process was interrupted by the system.")
            case .empty: ui("No selected structures found in this series.")
            }
        }
    }

    private struct Runtime {
        let python: URL
        let script: URL
        let directory: URL
        let environment: [String: String]

        init(directory: URL) throws {
            let manager = FileManager.default
            let contents = URL(fileURLWithPath: "/Applications/Slicer.app/Contents", isDirectory: true)
            let executable = contents.appendingPathComponent("bin/python-real")
            let library = contents.appendingPathComponent("lib", isDirectory: true)
            let modules = (try? manager.contentsOfDirectory(at: library, includingPropertiesForKeys: nil))?
                .first { $0.lastPathComponent.hasPrefix("Slicer-") }
            guard manager.isExecutableFile(atPath: executable.path), let modules,
                  let script = Bundle.main.resourceURL?.appendingPathComponent("engine/tools/dicom_segment.py") else {
                throw Failure.runtime
            }
            python = executable
            self.script = script
            self.directory = directory
            environment = [
                "PATH": "/usr/bin:/bin",
                "LC_ALL": "en_US.UTF-8",
                "PYTHONHOME": library.appendingPathComponent("Python").path,
                "PYTHONPATH": [contents.appendingPathComponent("bin/Python").path, modules.path].joined(separator: ":"),
                "PYTHONNOUSERSITE": "1",
                "PYTORCH_ENABLE_MPS_FALLBACK": "1",
                "OMP_NUM_THREADS": "4",
                "MKL_NUM_THREADS": "4",
                "SSL_CERT_FILE": contents.appendingPathComponent("share")
                    .appendingPathComponent(modules.lastPathComponent).appendingPathComponent("Slicer.crt").path,
                "TOTALSEG_HOME_DIR": directory.path,
                "TOTALSEG_WEIGHTS_PATH": manager.homeDirectoryForCurrentUser
                    .appendingPathComponent(".totalsegmentator/nnunet/results").path,
                "TMPDIR": directory.path,
                "MPLCONFIGDIR": directory.appendingPathComponent("matplotlib").path
            ]
        }

        func run(_ arguments: [String], session: CADWorker.Session, failure: Failure) throws {
            let process = Process()
            process.executableURL = python
            process.arguments = ["-B", "-u", script.path] + arguments
            process.environment = environment
            let log = directory.appendingPathComponent("worker.log")
            try Data().write(to: log)
            let stream = try FileHandle(forWritingTo: log)
            defer { try? stream.close() }
            process.standardOutput = stream
            process.standardError = stream
            try session.launch(process)
            process.waitUntilExit()
            try session.finished()
            guard process.terminationReason == .exit else { throw Failure.interrupted }
            if process.terminationStatus != 0 {
                // Only expose known errors. Tracebacks can contain patient file paths.
                let tail = (try? Data(contentsOf: log, options: .mappedIfSafe).suffix(4096)) ?? Data()
                let message = String(decoding: tail, as: UTF8.self)
                if message.contains("No space left on device") { throw DICOMFailure(code: "space") }
                for code in ["geometry", "size", "missing", "unsupported"] where message.contains("ValueError: " + code + "\n") {
                    throw DICOMFailure(code: code)
                }
                if message.contains("ModuleNotFoundError:") { throw Failure.runtime }
                throw failure
            }
        }
    }

    static func run(source: URL, seriesID: String, session: CADWorker.Session, targets: Set<String>, prepareSTEP: Bool,
                    progress: @Sendable (String) async -> Void) async throws -> Output {
        let manager = FileManager.default
        // The nnU-Net worker creates Unix sockets under TMPDIR, which has a short path limit on macOS.
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("rsp-\(UUID().uuidString)", isDirectory: true)
        let work = root.appendingPathComponent("work", isDirectory: true)
        let output = root.appendingPathComponent("surfaces", isDirectory: true)
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        var keepSurfaces = false
        defer {
            try? manager.removeItem(at: keepSurfaces ? work : root)
        }
        try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: attributes)
        try manager.createDirectory(at: work, withIntermediateDirectories: false, attributes: attributes)
        try manager.createDirectory(at: output, withIntermediateDirectories: false, attributes: attributes)
        let selected = Anatomy.labels.filter(targets.contains)
        guard !selected.isEmpty, selected.count == targets.count else { throw Failure.masks }
        try JSONEncoder().encode(selected).write(to: work.appendingPathComponent("targets.json"))
        let runtime = try Runtime(directory: work)
        try runtime.run(["probe", "accurate"], session: session, failure: .runtime)
        try runtime.run(["prepare", "accurate"], session: session, failure: .weights)
        let manifest = output.appendingPathComponent("surfaces.json")
        var names: [String] = []
        for retry in [false, true] {
            if retry && !manager.fileExists(atPath: work.appendingPathComponent("retry-ready").path) { break }
            await progress(retry ? ui("Retrying with finer localization…") : ui("Segmenting selected structures…"))
            try runtime.run([retry ? "retry" : "predict", "accurate", source.path, seriesID, work.path, output.path],
                            session: session, failure: .prediction)
            let masks = work.appendingPathComponent(retry ? "retry-masks" : "masks")
            guard let files = try? manager.contentsOfDirectory(atPath: masks.path),
                  files.contains(where: { $0.hasSuffix(".nii.gz") }) else { throw Failure.masks }
            await progress(prepareSTEP ? ui("Checking surfaces and preparing STEP meshes…") : ui("Building and smoothing 3D surfaces…"))
            if retry { try manager.removeItem(at: manifest) }
            try runtime.run([prepareSTEP ? "surface-step" : "surface", "accurate", masks.path, output.path], session: session, failure: .surface)
            guard let validated = try? JSONDecoder().decode([String].self, from: Data(contentsOf: manifest))
            else { throw Failure.surface }
            names = validated
            if !names.isEmpty { break }
        }
        guard !names.isEmpty else { throw Failure.empty }
        let validNames = Set(selected.map { Anatomy.name($0) + ".stl" })
        guard names.allSatisfy(validNames.contains), Set(names).count == names.count else { throw Failure.prediction }
        let models = names.map { output.appendingPathComponent($0) }
        guard models.allSatisfy({ manager.isReadableFile(atPath: $0.path) }) else { throw Failure.prediction }
        var reports: [String: SurfaceReport] = [:]
        if prepareSTEP {
            let url = output.appendingPathComponent("quality.json")
            guard let checked = try? JSONDecoder().decode([String: SurfaceReport].self, from: Data(contentsOf: url)),
                  Set(checked.keys.map { $0 + ".stl" }) == Set(names) else { throw Failure.surface }
            reports = checked
        }
        keepSurfaces = true
        return Output(directory: root, models: models, reports: reports)
    }
}
