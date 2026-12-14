import AppKit
import CoreGraphics
import simd

struct DICOMSeries: Decodable, Identifiable {
    let id: String
    let count: Int
    let modality: String
    let description: String
    let number: String
    let preferred: Bool

    var title: String {
        if !description.isEmpty { return description }
        return number.isEmpty ? ui("DICOM Series") : ui("Series %@", number)
    }
}

enum DICOMPlane: Int, Codable, CaseIterable, Identifiable {
    case axial = 2, coronal = 1, sagittal = 0

    var id: Self { self }
    var horizontal: Int { self == .sagittal ? 1 : 0 }
    var vertical: Int { self == .axial ? 1 : 2 }
    var descending: Bool { self != .axial }
    var name: String {
        switch self {
        case .axial: ui("Axial slice")
        case .coronal: ui("Coronal slice")
        case .sagittal: ui("Sagittal slice")
        }
    }
    var edges: (top: String, left: String, right: String, bottom: String) {
        switch self {
        case .axial: ("A", "R", "L", "P")
        case .coronal: ("S", "R", "L", "I")
        case .sagittal: ("S", "A", "P", "I")
        }
    }
    var color: NSColor {
        switch self {
        case .axial: NSColor(srgbRed: 0.47, green: 0.86, blue: 0.66, alpha: 1)
        case .coronal: NSColor(srgbRed: 0.64, green: 0.76, blue: 1, alpha: 1)
        case .sagittal: NSColor(srgbRed: 1, green: 0.70, blue: 0.43, alpha: 1)
        }
    }

    func sliceCoordinates(_ index: SIMD3<Int>, size: SIMD3<Int>) -> CGPoint {
        let row = index[vertical]
        return CGPoint(x: index[horizontal], y: descending ? size[vertical] - 1 - row : row)
    }
}

struct DICOMWindow: Equatable {
    var center: Double
    var width: Double
}

struct DICOMHeader: Decodable {
    let size: [Int]
    let spacing: [Double]
    let origin: [Double]
    let center: Double
    let width: Double
    let inverted: Bool
    let modality: String
    let calibrated: Bool
    let patientGeometry: Bool
    let storageAxes: [Int]?
    let direction: [Double]?
}

final class DICOMVolume: @unchecked Sendable {
    let size: SIMD3<Int>
    let spacing: SIMD3<Double>
    let origin: SIMD3<Double>
    private let direction: simd_double3x3
    let window: DICOMWindow
    let modality: String
    let calibrated: Bool
    let patientGeometry: Bool
    private let inverted: Bool
    private let pixels: Data
    private let strides: SIMD3<Int>
    private let firstVoxel: Int

    init(header: DICOMHeader, pixels: Data) throws {
        guard header.size.count == 3, header.spacing.count == 3, header.origin.count == 3,
              header.size.allSatisfy({ (1...16_384).contains($0) }),
              header.spacing.allSatisfy({ $0.isFinite && $0 > 0 }),
              header.origin.allSatisfy(\.isFinite),
              header.center.isFinite, header.width.isFinite, header.width >= 1,
              header.size.sorted().suffix(2).reduce(1, *) <= 16_777_216,
              header.size.reduce(1, *) <= 1_073_741_824 else {
            throw DICOMFailure(code: "read")
        }
        let axes = header.storageAxes ?? [1, 2, 3]
        guard axes.count == 3, axes.allSatisfy({ (-3...3).contains($0) }),
              Set(axes.map(abs)) == [1, 2, 3] else { throw DICOMFailure(code: "read") }
        var stride = SIMD3<Int>.zero
        var offset = 0
        var count = 1
        for signedAxis in axes {
            let axis = abs(signedAxis) - 1
            stride[axis] = signedAxis < 0 ? -count : count
            if signedAxis < 0 { offset += (header.size[axis] - 1) * count }
            count *= header.size[axis]
        }
        guard pixels.count == count * MemoryLayout<Float>.size else { throw DICOMFailure(code: "read") }
        if let values = header.direction {
            guard values.count == 9, values.allSatisfy(\.isFinite) else { throw DICOMFailure(code: "read") }
            direction = simd_double3x3(rows: [
                SIMD3(values[0], values[1], values[2]), SIMD3(values[3], values[4], values[5]),
                SIMD3(values[6], values[7], values[8])
            ])
        } else {
            direction = matrix_identity_double3x3
        }
        strides = stride
        firstVoxel = offset
        size = SIMD3(header.size[0], header.size[1], header.size[2])
        spacing = SIMD3(header.spacing[0], header.spacing[1], header.spacing[2])
        origin = SIMD3(header.origin[0], header.origin[1], header.origin[2])
        window = DICOMWindow(center: header.center, width: header.width)
        modality = header.modality
        calibrated = header.calibrated
        patientGeometry = header.patientGeometry
        inverted = header.inverted
        self.pixels = pixels
    }

    func image(in plane: DICOMPlane, index: Int, window: DICOMWindow) -> CGImage? {
        let width = size[plane.horizontal], height = size[plane.vertical]
        let horizontalStep = strides[plane.horizontal]
        let verticalStep = strides[plane.vertical] * (plane.descending ? -1 : 1)
        let firstRow = plane.descending ? (height - 1) * strides[plane.vertical] : 0
        let first = firstVoxel + index * strides[plane.rawValue] + firstRow
        let low = Float(window.center - 0.5 - (window.width - 1) / 2)
        let scale = 255 / Float(max(window.width - 1, 0.0001))
        let data = Data(count: width * height).withUpdatedBytes { target in
            pixels.withUnsafeBytes { raw in
                let source = raw.bindMemory(to: Float.self)
                for y in 0..<height {
                    var offset = first + y * verticalStep
                    for x in 0..<width {
                        let value = source[offset]
                        if value.isFinite {
                            let gray: UInt8
                            if window.width == 1 { gray = value > low ? 255 : 0 }
                            else { gray = UInt8(min(255, max(0, (value - low) * scale))) }
                            target[y * width + x] = inverted ? 255 - gray : gray
                        } else {
                            target[y * width + x] = 0
                        }
                        offset += horizontalStep
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    func coordinates(_ index: SIMD3<Int>) -> SIMD3<Double> {
        physicalPoint(SIMD3(Double(index.x), Double(index.y), Double(index.z)))
    }
    func coordinates(_ point: CGPoint, on plane: DICOMPlane, slice: Int) -> SIMD3<Double> {
        var index = SIMD3<Double>.zero
        index[plane.rawValue] = Double(slice)
        index[plane.horizontal] = point.x
        index[plane.vertical] = plane.descending ? Double(size[plane.vertical] - 1) - point.y : point.y
        return physicalPoint(index)
    }

    func nearestVoxel(to point: SIMD3<Double>) -> SIMD3<Int>? {
        let index = direction.inverse * (point - origin) / spacing
        guard (0..<3).allSatisfy({ index[$0].isFinite && index[$0] >= -0.5
            && index[$0] <= Double(size[$0]) - 0.5 }) else { return nil }
        return SIMD3((0..<3).map { min(size[$0] - 1, max(0, Int(index[$0].rounded()))) })
    }

    private func physicalPoint(_ index: SIMD3<Double>) -> SIMD3<Double> {
        origin + direction * (spacing * index)
    }
}

private extension Data {
    func withUpdatedBytes(_ update: (UnsafeMutableBufferPointer<UInt8>) -> Void) -> Self {
        var result = self
        result.withUnsafeMutableBytes { update($0.bindMemory(to: UInt8.self)) }
        return result
    }
}

struct DICOMFailure: LocalizedError {
    let code: String
    var errorDescription: String? {
        switch code {
        case "runtime": ui("The DICOM reader is missing from this build.")
        case "empty": ui("No readable grayscale DICOM series was found in this folder.")
        case "size": ui("This DICOM volume is too large to open.")
        case "space": ui("There is not enough temporary disk space for this DICOM volume.")
        case "large_oblique": ui("This large DICOM series requires oblique resampling.")
        case "missing": ui("The selected DICOM series is no longer available.")
        case "unsupported": ui("This DICOM series uses an unsupported image layout.")
        case "geometry": ui("The series has inconsistent slice geometry.")
        default: ui("The selected DICOM series could not be decoded.")
        }
    }
}

enum DICOMReader {
    private struct Result: Decodable {
        let series: [DICOMSeries]?
        let header: DICOMHeader?
        let error: String?
    }

    static func scan(_ source: URL) throws -> [DICOMSeries] {
        try execute("scan", source: source) { result, _ in
            guard let series = result.series, !series.isEmpty else { throw DICOMFailure(code: "empty") }
            return series
        }
    }

    static func load(_ source: URL, series: DICOMSeries) throws -> DICOMVolume {
        try execute("read", source: source, options: [series.id]) { result, directory in
            guard let header = result.header else { throw DICOMFailure(code: "read") }
            let pixels = try Data(contentsOf: directory.appendingPathComponent("volume.raw"), options: .alwaysMapped)
            return try DICOMVolume(header: header, pixels: pixels)
        }
    }

    private static func execute<T>(_ command: String, source: URL, options: [String] = [],
                                   read: (Result, URL) throws -> T) throws -> T {
        guard let resources = Bundle.main.resourceURL else { throw DICOMFailure(code: "runtime") }
        let runner = resources.appendingPathComponent("dicom-runtime/dicom-python")
        let script = resources.appendingPathComponent("engine/tools/dicom_volume.py")
        guard FileManager.default.isExecutableFile(atPath: runner.path) else { throw DICOMFailure(code: "runtime") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ruler-dicom-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }

        let process = Process()
        process.executableURL = runner
        process.arguments = [script.path, command, source.path, directory.path] + options
        process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw DICOMFailure(code: "read") }
        let response = try Data(contentsOf: directory.appendingPathComponent("result.json"))
        let result = try JSONDecoder().decode(Result.self, from: response)
        if let code = result.error { throw DICOMFailure(code: code) }
        return try read(result, directory)
    }
}
