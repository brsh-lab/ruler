import simd
import Foundation
import SwiftUI
import UniformTypeIdentifiers

let projectType = UTType(exportedAs: "com.oulab.quadloom-project", conformingTo: .package)

struct WorkspaceFileActions {
    let open: () -> Void
    let importModels: () -> Void
    let document: Conversion
    let canSave: Bool
    let canExportModel: Bool
    let canExportSelected: Bool
    let openDICOM: (() -> Void)?
}

private struct WorkspaceFileActionsKey: FocusedValueKey {
    typealias Value = WorkspaceFileActions
}

extension FocusedValues {
    var quadloomFiles: WorkspaceFileActions? {
        get { self[WorkspaceFileActionsKey.self] }
        set { self[WorkspaceFileActionsKey.self] = newValue }
    }
}

struct WorkspaceFileCommands: Commands {
    @AppStorage(InterfaceLanguage.preference) private var language = InterfaceLanguage.english
    @FocusedValue(\.quadloomFiles) private var files

    var body: some Commands {
        CommandGroup(after: .newItem) {
            if let openDICOM = files?.openDICOM {
                Button(language.text("Open DICOM…"), action: openDICOM).keyboardShortcut("o")
            } else {
                Button(language.text("Open Project…")) { files?.open() }
                    .keyboardShortcut("o")
                    .disabled(files == nil)
            }
            Button(language.text("Import STL or STEP…")) { files?.importModels() }
                .keyboardShortcut("i")
                .disabled(files == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button(language.text("Save Project")) { files?.document.saveProject() }
                .keyboardShortcut("s")
                .disabled(files?.canSave != true)
            Button(language.text("Save Project As…")) { files?.document.saveProject(saveAs: true) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(files?.canSave != true)
            Divider()
            Menu(language.text("Export")) {
                Button(language.text("Export STL…")) { files?.document.exportSTL() }
                    .disabled(files?.canExportModel != true)
                Button(language.text("Export STEP…")) { files?.document.exportSTEP() }
                    .keyboardShortcut("e")
                    .disabled(files?.canExportModel != true)
                Button(language.text("Export Selected STL…")) { files?.document.exportSTL(selectedOnly: true) }
                    .disabled(files?.canExportSelected != true)
                Button(language.text("Export Selected STEP…")) { files?.document.exportSTEP(selectedOnly: true) }
                    .disabled(files?.canExportSelected != true)
            }
        }
    }
}

struct ProjectManifest: Codable {
    struct Body: Codable {
        struct Output: Codable {
            let detail: String?
            let hidden: Bool
            let showingCage: Bool
            var externalSTEP: Bool? = nil
            var revision: UUID? = nil
        }

        let name: String
        let sourceHidden: Bool
        let sourceDeleted: Bool
        let output: Output?
        var color: BodyColor? = nil
        var sourceRevision: UUID? = nil
    }

    var ctPlan: CTPlan? = nil
    let version: Int
    let bodies: [Body]
    let mode: String
    let showEdges: Bool
    let selection: [Int]
    let frame: PreviewMesh.Frame?
    let camera: PreviewCamera.State
    let activeSide: String
    let measurements: Measurements?
    var drafting: DraftingDocument? = nil
    var cad: [CADBody.Record]? = nil
    var cadConstruction: CADConstruction? = nil
    var cadCuts: [CADRecordedCut.Record]? = nil
}

struct ProjectAssets {
    let source: URL
    let step: URL?
    let preview: URL?
    let cage: URL?
}

enum ProjectStorage {
    static func write(_ manifest: ProjectManifest, assets: [ProjectAssets], cad: [CADBody]? = nil,
                      cuts: [CADRecordedCut] = [], to destination: URL) throws {
        let bodies = try Dictionary(uniqueKeysWithValues: assets.enumerated().map { index, files in
            var body: [String: FileWrapper] = [:]
            for (name, url) in [("source.stl", files.source), ("result.step", files.step),
                                ("surface.obj", files.preview), ("cage.obj", files.cage)] {
                guard let url else { continue }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey])
                guard values.isRegularFile == true else { throw ProjectError.invalid }
                let file = FileWrapper(regularFileWithContents: try Data(contentsOf: url, options: .mappedIfSafe))
                file.preferredFilename = name
                body[name] = file
            }
            return (String(index), FileWrapper(directoryWithFileWrappers: body))
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var directories: [String: FileWrapper] = [
            "project.json": FileWrapper(regularFileWithContents: try encoder.encode(manifest)),
            "bodies": FileWrapper(directoryWithFileWrappers: bodies)
        ]
        func cadFiles(_ body: CADBody) throws -> FileWrapper {
            let entry = zip(["shape.step", "shape.obj", "shape.edges.json"], body.files.urls)
            let wrapped = try entry.map { name, url in
                (name, FileWrapper(regularFileWithContents: try Data(contentsOf: url, options: .mappedIfSafe)))
            }
            return FileWrapper(directoryWithFileWrappers: Dictionary(uniqueKeysWithValues: wrapped))
        }
        if let cad {
            let files = try cad.map { (String($0.id), try cadFiles($0)) }
            directories["cad"] = FileWrapper(directoryWithFileWrappers: Dictionary(uniqueKeysWithValues: files))
        }
        if !cuts.isEmpty {
            let files = try cuts.map { ($0.id.uuidString, try cadFiles($0.source)) }
            directories["cad-cuts"] = FileWrapper(directoryWithFileWrappers: Dictionary(uniqueKeysWithValues: files))
        }
        let project = FileWrapper(directoryWithFileWrappers: directories)
        try project.write(to: destination, options: .atomic, originalContentsURL: nil)
    }

    static func read(_ url: URL, into work: URL) throws -> (ProjectManifest, [ProjectAssets]) {
        let manager = FileManager.default
        let data = try Data(contentsOf: url.appendingPathComponent("project.json"))
        let bodies = url.appendingPathComponent("bodies", isDirectory: true)
        struct Version: Decodable { let version: Int }
        let decoder = JSONDecoder()
        guard try decoder.decode(Version.self, from: data).version == 1 else { throw ProjectError.version }
        let manifest = try decoder.decode(ProjectManifest.self, from: data)
        let entries = try manager.contentsOfDirectory(at: bodies, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles])
        guard !manifest.bodies.isEmpty, entries.count == manifest.bodies.count else { throw ProjectError.invalid }
        let assets = try manifest.bodies.enumerated().map { index, metadata in
            let body = bodies.appendingPathComponent(String(index), isDirectory: true)
            let bodyValues = try body.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard bodyValues.isDirectory == true, bodyValues.isSymbolicLink != true else { throw ProjectError.invalid }
            let folder = work.appendingPathComponent(String(index), isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            func extract(_ name: String, required: Bool = false) throws -> URL? {
                let input = body.appendingPathComponent(name)
                guard manager.fileExists(atPath: input.path) else {
                    if required { throw ProjectError.invalid }
                    return nil
                }
                let values = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else { throw ProjectError.invalid }
                let destination = folder.appendingPathComponent(name)
                try manager.copyItem(at: input, to: destination)
                return destination
            }
            guard let source = try extract("source.stl", required: true) else { throw ProjectError.invalid }
            let step = try extract("result.step", required: metadata.output != nil)
            guard (step != nil) == (metadata.output != nil) else { throw ProjectError.invalid }
            return try ProjectAssets(source: source, step: step, preview: extract("surface.obj"), cage: extract("cage.obj"))
        }
        return (manifest, assets)
    }

    static func readCAD(_ manifest: ProjectManifest, from project: URL, into work: URL) throws -> [CADBody]? {
        if let construction = manifest.cadConstruction, !construction.isValid { throw ProjectError.invalid }
        let manager = FileManager.default
        let origin = project.appendingPathComponent("cad", isDirectory: true)
        let folder = work.appendingPathComponent("cad", isDirectory: true)
        let records = manifest.cad
        if let records {
            guard records.allSatisfy(\.isValid), Set(records.map(\.id)).count == records.count else { throw ProjectError.invalid }
            if records.isEmpty { return [] }
        } else if !manager.fileExists(atPath: origin.path) {
            return nil
        }

        func checkDirectory(_ url: URL) throws {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw ProjectError.invalid }
        }
        try checkDirectory(origin)
        // Builds that omitted CAD metadata may still have saved all three assets for each body.
        let ids = try records?.map(\.id) ?? manager.contentsOfDirectory(at: origin, includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles).compactMap { Int($0.lastPathComponent) }
            .filter { $0 >= 0 && $0 < Int.max - 1 }.sorted()
        let byID = Dictionary(uniqueKeysWithValues: (records ?? []).map { ($0.id, $0) })
        return try ids.map { id in
            let body = origin.appendingPathComponent(String(id), isDirectory: true)
            try checkDirectory(body)
            let copy = folder.appendingPathComponent(String(id), isDirectory: true)
            try manager.createDirectory(at: copy, withIntermediateDirectories: true)
            let output = CADBody.Files(folder: copy)
            for file in output.urls {
                let input = body.appendingPathComponent(file.lastPathComponent)
                let values = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else { throw ProjectError.invalid }
                try manager.copyItem(at: input, to: file)
            }
            if let record = byID[id] { return CADBody(record: record, files: output) }
            let mesh = try PreviewMesh.load(output.mesh)
            guard let first = mesh.points.first else { throw ProjectError.invalid }
            let lo = mesh.points.reduce(first, simd_min), hi = mesh.points.reduce(first, simd_max)
            let bounds = [lo.x, lo.y, lo.z, hi.x, hi.y, hi.z].map(Double.init)
            let record = CADBody.Record(id: id, name: ui("Body %ld", id + 1), bounds: bounds)
            guard record.isValid else { throw ProjectError.invalid }
            return CADBody(record: record, files: output)
        }
    }

    static func readCuts(_ manifest: ProjectManifest, from project: URL, into work: URL) throws -> [CADRecordedCut] {
        guard let records = manifest.cadCuts, !records.isEmpty else { return [] }
        guard Set(records.map(\.id)).count == records.count,
              records.allSatisfy({ $0.plane.isValid && $0.source.isValid }) else { throw ProjectError.invalid }
        let origin = project.appendingPathComponent("cad-cuts", isDirectory: true)
        let folder = work.appendingPathComponent("cad-cuts", isDirectory: true)
        func checkedDirectory(_ url: URL) throws {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw ProjectError.invalid }
        }
        try checkedDirectory(origin)
        let manager = FileManager.default
        return try records.map { record in
            let source = origin.appendingPathComponent(record.id.uuidString, isDirectory: true)
            try checkedDirectory(source)
            let output = folder.appendingPathComponent(record.id.uuidString, isDirectory: true)
            try manager.createDirectory(at: output, withIntermediateDirectories: true)
            let files = CADBody.Files(folder: output)
            for file in files.urls {
                let input = source.appendingPathComponent(file.lastPathComponent)
                let values = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else { throw ProjectError.invalid }
                try manager.copyItem(at: input, to: file)
            }
            return CADRecordedCut(id: record.id, plane: record.plane, source: .init(record: record.source, files: files))
        }
    }

    private enum ProjectError: LocalizedError {
        case invalid, version

        var errorDescription: String? {
            switch self {
            case .invalid: ui("Project data or body files are missing.")
            case .version: ui("This version of BRSH Ruler does not support the project format.")
            }
        }
    }
}
