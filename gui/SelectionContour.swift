import AppKit
import Metal
import SceneKit
import simd

final class PreviewSurface: SCNNode {
    let positions: SCNGeometrySource
    let triangleIndices: Data
    private let openEdges: [UInt32]
    private let plainGeometry: SCNGeometry
    private let plainMaterials: [SCNMaterial]
    private var outline: SCNNode?
    private var presenting = false
    private var bodyColor: BodyColor?
    private var section: SectionCut?
    private var deviation: DeviationSamples?
    private var deviationGeometry: SCNGeometry?
    var showsDeviation: Bool { deviationGeometry != nil && geometry === deviationGeometry }

    init(positions: SCNGeometrySource, triangles: Data, surface: SCNGeometry, openEdges: [UInt32]) {
        self.positions = positions
        triangleIndices = triangles
        plainGeometry = surface
        plainMaterials = surface.materials
        self.openEdges = openEdges
        super.init()
        geometry = surface
    }

    required init?(coder: NSCoder) { nil }

    func setAppearance(presentation: Bool, color: BodyColor?) {
        guard presentation != presenting || color != bodyColor else { return }
        presenting = presentation
        bodyColor = color
        updateMaterials()
    }

    func setSection(_ cut: SectionCut?) {
        guard section != cut else { return }
        let needsMaterials = (section == nil) != (cut == nil)
        section = cut
        if needsMaterials { updateMaterials() }
        else if let cut { setSectionUniform(cut) }
    }

    private func setSectionUniform(_ cut: SectionCut) {
        let p = cut.equation
        let value = NSValue(scnVector4: SCNVector4(p.x, p.y, p.z, p.w))
        for material in plainGeometry.materials { material.setValue(value, forKey: "mtboSection") }
    }

    private func updateMaterials() {
        let materials = presenting ? [PresentationStyle.surface] : plainMaterials
        plainGeometry.materials = materials.map { base in
            guard (bodyColor != nil || section != nil), let material = base.copy() as? SCNMaterial else { return base }
            if let bodyColor { material.diffuse.contents = bodyColor.nsColor }
            if section != nil { material.shaderModifiers = [.fragment: Self.sectionShader] }
            return material
        }
        if let section { setSectionUniform(section) }
    }

    private static let sectionShader = """
    #pragma arguments
    float4 mtboSection;
    #pragma body
    float4 scenePoint = scn_frame.inverseViewTransform * float4(_surface.position, 1.0);
    if (dot(mtboSection, scenePoint) > 0.0) { discard_fragment(); }
    """

    func setDeviation(_ samples: DeviationSamples?) {
        guard samples !== deviation else {
            let target = samples == nil ? plainGeometry : deviationGeometry
            if geometry !== target { geometry = target }
            return
        }
        guard let samples, samples.distances.count == positions.vectorCount else {
            if geometry !== plainGeometry { geometry = plainGeometry }
            return
        }
        let texture = samples.distances.map { SIMD2($0 / DeviationScale.tolerance, 0.5) }
        let coordinates = SCNGeometrySource(data: texture.withUnsafeBytes { Data($0) }, semantic: .texcoord,
            vectorCount: texture.count, usesFloatComponents: true, componentsPerVector: 2,
            bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0, dataStride: MemoryLayout<SIMD2<Float>>.stride)
        let colored = SCNGeometry(sources: plainGeometry.sources + [coordinates], elements: plainGeometry.elements)
        colored.materials = [DeviationScale.material]
        deviation = samples
        deviationGeometry = colored
        geometry = colored
    }

    func setOutlined(_ selected: Bool, material: SCNMaterial?, color: NSColor) {
        if selected, outline == nil, let material, let normals = smoothNormalSource(),
           let faces = plainGeometry.elements.first {
            let shell = SCNGeometry(sources: [positions, normals], elements: [faces])
            shell.materials = [material]
            let node = SCNNode(geometry: shell)
            node.categoryBitMask = 4
            node.renderingOrder = 3
            if !openEdges.isEmpty {
                let boundary = SCNGeometry(sources: [positions],
                                           elements: [SCNGeometryElement(indices: openEdges, primitiveType: .line)])
                let ink = SCNMaterial()
                ink.lightingModel = .constant
                ink.diffuse.contents = color
                ink.writesToDepthBuffer = false
                boundary.materials = [ink]
                let rim = SCNNode(geometry: boundary)
                rim.categoryBitMask = 4
                rim.renderingOrder = 4
                node.addChildNode(rim)
            }
            addChildNode(node)
            outline = node
        }
        if selected, let outline, let material,
           outline.geometry?.firstMaterial !== material {
            outline.geometry?.materials = [material]
            outline.childNodes.first?.geometry?.firstMaterial?.diffuse.contents = color
        }
        outline?.isHidden = !selected
    }

    private func smoothNormalSource() -> SCNGeometrySource? {
        guard let normals = plainGeometry.sources(for: .normal).first else { return nil }
        // Binary STL duplicates vertices per triangle. Join normals at coincident positions
        // so the expanded back faces form a continuous selection contour.
        let smooth: [SIMD3<Float>] = positions.data.withUnsafeBytes { vertexBytes in
            let vertices = vertexBytes.bindMemory(to: SIMD3<Float>.self)
            return normals.data.withUnsafeBytes { normalBytes in
                let directions = normalBytes.bindMemory(to: SIMD3<Float>.self)
                var sums: [SIMD3<Float>: SIMD3<Float>] = [:]
                for i in vertices.indices { sums[vertices[i], default: .zero] += directions[i] }
                return vertices.indices.map { i in
                    let n = sums[vertices[i], default: .zero]
                    return simd_length_squared(n) > 1e-12 ? simd_normalize(n) : directions[i]
                }
            }
        }
        return Self.source(smooth, as: .normal)
    }

    static func source(_ values: [SIMD3<Float>], as semantic: SCNGeometrySource.Semantic) -> SCNGeometrySource {
        SCNGeometrySource(data: values.withUnsafeBytes { Data($0) }, semantic: semantic,
                          vectorCount: values.count, usesFloatComponents: true, componentsPerVector: 3,
                          bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
                          dataStride: MemoryLayout<SIMD3<Float>>.stride)
    }
}

enum SelectionContour {
    static func material(device: MTLDevice?, isResult: Bool, presentation: Bool = false) -> SCNMaterial? {
        guard let device else { return nil }
        do {
            let program = SCNProgram()
            program.library = try device.makeLibrary(source: metalSource, options: nil)
            program.vertexFunctionName = "quadloomOutlineVertex"
            program.fragmentFunctionName = presentation ? "quadloomOutlineOrange"
                : (isResult ? "quadloomOutlineBlue" : "quadloomOutlineYellow")
            let material = SCNMaterial()
            material.program = program
            material.cullMode = .front
            material.writesToDepthBuffer = false
            return material
        } catch {
            NSLog("BRSH Ruler contour shader: %@", error.localizedDescription)
            return nil
        }
    }

    private static let metalSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex {
        float3 position [[attribute(0)]];
        float3 normal [[attribute(1)]];
    };
    // Prefix of SceneKit's SCNSceneBuffer, through inverseResolution.
    struct Frame {
        float4x4 viewTransform, inverseViewTransform, projectionTransform;
        float4x4 viewProjectionTransform, viewToCubeTransform, lastFrameViewProjectionTransform;
        float4 ambientLightingColor, fogColor;
        float3 fogParameters;
        float2 inverseResolution;
    };
    struct Node {
        float4x4 modelViewTransform;
        float4x4 normalTransform;
        float4x4 modelViewProjectionTransform;
    };
    struct Raster { float4 position [[position]]; };
    vertex Raster quadloomOutlineVertex(Vertex vert [[stage_in]],
                                        constant Frame& scn_frame [[buffer(0)]],
                                        constant Node& scn_node [[buffer(1)]]) {
        float4 clip = scn_node.modelViewProjectionTransform * float4(vert.position, 1);
        float3 normal = (scn_node.normalTransform * float4(vert.normal, 0)).xyz;
        float4 projected = scn_frame.projectionTransform * float4(normal, 0);
        float2 pixels = (projected.xy * clip.w - clip.xy * projected.w) / scn_frame.inverseResolution;
        clip.xy += pixels / max(length(pixels), 1e-5) * scn_frame.inverseResolution * clip.w * 5.0;
        return {clip};
    }
    fragment half4 quadloomOutlineBlue() { return half4(0.23, 0.62, 1., 1.); }
    fragment half4 quadloomOutlineYellow() { return half4(1., 0.82, 0.06, 1.); }
    fragment half4 quadloomOutlineOrange() { return half4(1., 0.52, 0.24, 1.); }
    """
}
