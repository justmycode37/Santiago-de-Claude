import CoreGraphics
import Metal
import SceneKit
import simd

/// The station view's materials. Light, fog and the cutaway are worked out in one small shader of ours: the light never
/// changes, so a few flat materials do for the whole station.
nonisolated enum StationMaterials {
    /// Hands over what the fragment needs: place, normal, colour, pattern coordinates and the height the cutaway goes by.
    private static let vertex = """
    #pragma varyings
    float3 wp;
    float3 wn;
    float4 vc;
    float2 st;
    float2 ex;
    #pragma body
    out.wp = (scn_node.modelTransform * float4(_geometry.position.xyz, 1.0)).xyz;
    out.wn = (scn_node.modelTransform * float4(_geometry.normal, 0.0)).xyz;
    out.vc = _geometry.color;
    out.st = _geometry.texcoords[0];
    out.ex = _geometry.texcoords[1];
    """
    /// Lines lie on edges: a hair nearer to the eye than those.
    private static let lineVertex = vertex + """

    float3 towards = (scn_node.inverseModelTransform * float4(scn_frame.inverseViewTransform[3].xyz, 1.0)).xyz - _geometry.position.xyz;
    _geometry.position.xyz += towards * 0.0012;
    """

    private static let cut = """
    if (in.ex.x > cutY) discard_fragment();
    float2 q = (in.wp.xz - cutFrame.xy) * cutFrame.zw;
    if (q.x > 0.0 && q.y > 0.0 && q.x < 1.0 && q.y < 1.0) {
        constexpr sampler near(filter::linear, address::clamp_to_edge);
        float2 c = cutMap.sample(near, q).xy;
        if (c.y < 0.0 && in.ex.x > c.x) discard_fragment();
    }
    if (sight.w > 0.0 && in.ex.x > sightY) {
        float3 r = scn_frame.inverseViewTransform[3].xyz - sight.xyz;
        float l = length(r);
        float3 d = r / max(l, 0.001);
        float s = dot(in.wp - sight.xyz, d);
        if (s > 0.0 && s < l && length(in.wp - sight.xyz - d * s) < sight.w) discard_fragment();
    }

    """
    private static let cutArguments = "texture2d<float> cutMap;\nfloat4 cutFrame;\nfloat cutY;\nfloat4 sight;\nfloat sightY;\n"

    /// A sky above, the ground below and a low sun from the south-west.
    private static let light = """
    float3 n = normalize(in.wn);
    float3 toEye = scn_frame.inverseViewTransform[3].xyz - in.wp;
    bool back = dot(n, toEye) < 0.0;
    if (back) n = -n;
    float3 lit = mix(ground.xyz, sky.xyz, n.y * 0.5 + 0.5) + sun * max(0.0, dot(n, float3(-0.384, 0.768, 0.512)));

    """
    private static let lightArguments = "float4 ground;\nfloat4 sky;\nfloat sun;\nfloat4 fog;\nfloat2 fogRange;\nfloat glow;\n"
    private static let finish = """
    if (fogRange.y > 0.0) col = mix(col, fog.xyz, smoothstep(fogRange.x, fogRange.y, length(toEye)));
    _output.color = float4(col * alpha, alpha);
    """

    enum Kind { case body, glass, line, plain, unlit, pattern(CGImage, glow: CGImage?, strength: Float),
                     hologram(CGImage), flat
    }

    static func make(_ kind: Kind, look: StationLook, eyeHeight: Bool, cutaway: Bool = true) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.isDoubleSided = true
        m.diffuse.contents = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        var head = "", body = "", geometry = vertex, transparent = false
        let cuts = cutaway && !eyeHeight
        if cuts { head += cutArguments; body += cut }
        switch kind {
        case .body, .plain, .glass:
            head += lightArguments + "float4 section;\n"
            body += light + "float alpha = in.vc.w;\nfloat3 col = in.vc.xyz * (glow > 0.0 ? min(lit + glow, float3(1.0)) : lit);\n"
            if cuts { body += "if (back && in.ex.y > 0.5) col = section.xyz;\n" }
            body += finish
            if case .glass = kind { transparent = true }
        case .unlit, .line:
            head += "float4 fog;\nfloat2 fogRange;\n"
            body +=
                "float3 toEye = scn_frame.inverseViewTransform[3].xyz - in.wp;\nfloat alpha = in.vc.w;\nfloat3 col = in.vc.xyz;\n" +
                finish
            if case .line = kind { geometry = lineVertex; transparent = true }
        case .flat:
            head = "float alphaScale;\n"
            body = "float alpha = in.vc.w * alphaScale;\n_output.color = float4(in.vc.xyz * alpha, alpha);\n"
            transparent = true
        case let .pattern(image, glowImage, strength):
            head += lightArguments + "texture2d<float> pattern;\n"
            body += light + "constexpr sampler tile(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));\n"
                + "float alpha = 1.0;\nfloat3 col = in.vc.xyz * pattern.sample(tile, float2(in.st.x, 1.0 - in.st.y)).xyz * lit;\n"
            if let glowImage {
                head += "texture2d<float> glowing;\n"
                body += "col += glowing.sample(tile, float2(in.st.x, 1.0 - in.st.y)).xyz * \(strength);\n"
                m.setValue(texture(glowImage), forKey: "glowing")
            }
            body += finish
            m.setValue(texture(image), forKey: "pattern")
        case let .hologram(skin):
            head = "texture2d<float> skin;\nfloat4 tint;\nfloat clock;\nfloat foot;\nfloat strength;\nfloat2 fogRange;\nfloat cutY;\n"
            body = """
            if (foot + 1.0 > cutY) discard_fragment();
            constexpr sampler tile(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(4));
            float3 toEye = scn_frame.inverseViewTransform[3].xyz - in.wp;
            float facing = dot(normalize(in.wn), normalize(toEye));
            float rim = pow(1.0 - abs(facing), 2.0);
            float4 t = in.st.x < 0.0 ? float4(0.0) : skin.sample(tile, in.st);
            float3 paint = t.xyz / max(t.w, 0.01);
            t.w *= facing > 0.0 ? 1.0 : 0.28;
            float h = in.wp.y - foot;
            float scan = 0.6 + 0.4 * sin(h * 10.0 - clock * 2.6);
            float sweep = smoothstep(0.92, 1.0, fract(h * 0.22 - clock * 0.35));
            float alpha = clamp(strength * ((\(look.dark ? 0.08 : 0.26) + 0.7 * rim) * scan + 0.85 * t.w + 0.35 * sweep), 0.0, 1.0);
            float3 col = mix(tint.xyz * (0.75 + 0.7 * rim), paint, t.w * 0.8) + sweep * 0.35;
            if (fogRange.y > 0.0) alpha *= 1.0 - smoothstep(fogRange.x, fogRange.y, length(toEye));
            _output.color = float4(col * alpha, alpha);
            """
            m.setValue(texture(skin), forKey: "skin")
            transparent = true
            m.blendMode = look.dark ? .add : .alpha
        }
        m.shaderModifiers = [.geometry: geometry, .fragment: "#pragma arguments\n" + head + "#pragma body\n" + body]
        if transparent {
            m.writesToDepthBuffer = false
            m.transparencyMode = .aOne
            if case .hologram = kind {} else { m.blendMode = .alpha }
        }
        set(m, look: look, eyeHeight: eyeHeight)
        return m
    }

    private static func texture(_ i: CGImage) -> SCNMaterialProperty {
        let p = SCNMaterialProperty(contents: i)
        p.mipFilter = .linear
        return p
    }
    static func vector(_ v: SIMD4<Float>) -> NSValue {
        NSValue(scnVector4: SCNVector4(v))
    }
    static func pair(_ x: Float, _ y: Float) -> NSValue {
        #if canImport(UIKit)
            NSValue(cgPoint: CGPoint(x: CGFloat(x), y: CGFloat(y)))
        #else
            NSValue(point: CGPoint(x: CGFloat(x), y: CGFloat(y)))
        #endif
    }

    /// Everything a shader reads has a value from the start.
    private static func set(_ m: SCNMaterial, look: StationLook, eyeHeight eye: Bool) {
        let below: UInt32 = eye ? (look.dark ? 0x747474 : 0xDEDEDE) : 0x8F8F8F, k: Float = eye ? 0.73 : 0.7
        m.setValue(vector(LinearColour.hex(below) * k), forKey: "ground")
        m.setValue(vector(SIMD4(k, k, k, 1)), forKey: "sky")
        m.setValue(NSNumber(value: eye ? 0.175 : 0.445 as Float), forKey: "sun")
        m.setValue(NSNumber(value: 0 as Float), forKey: "glow")
        m.setValue(vector(look.section), forKey: "section")
        m.setValue(vector(LinearColour.hex(look.sky)), forKey: "fog")
        m.setValue(eye ? pair(16, 110) : pair(0, 0), forKey: "fogRange")
        m.setValue(NSNumber(value: StationCutaway.never * 10), forKey: "cutY")
        m.setValue(vector(SIMD4(0, 0, 1, 1)), forKey: "cutFrame")
        m.setValue(vector(.zero), forKey: "sight")
        m.setValue(NSNumber(value: 0 as Float), forKey: "sightY")
        m.setValue(NSNumber(value: 1 as Float), forKey: "alphaScale")
    }

    // MARK: - Geometry

    static func geometry(_ d: MeshData, _ material: SCNMaterial, lines: Bool = false) -> SCNGeometry? {
        guard !d.isEmpty else { return nil }
        func source<T>(_ a: [T], _ s: SCNGeometrySource.Semantic, _ n: Int) -> SCNGeometrySource {
            SCNGeometrySource(
                data: a.withUnsafeBytes { Data($0) },
                semantic: s,
                vectorCount: a.count,
                usesFloatComponents: true,
                componentsPerVector: n,
                bytesPerComponent: 4,
                dataOffset: 0,
                dataStride: MemoryLayout<T>.stride
            )
        }
        // SceneKit blends only what has a colour that is not opaque
        let colours = material.writesToDepthBuffer ? d.colours : d.colours
            .map { SIMD4($0.x, $0.y, $0.z, min($0.w, 0.99)) }
        let e = SCNGeometryElement(
            data: d.indices.withUnsafeBytes { Data($0) },
            primitiveType: lines ? .line : .triangles,
            primitiveCount: d.indices.count / (lines ? 2 : 3),
            bytesPerIndex: 4
        )
        let g = SCNGeometry(
            sources: [source(d.positions, .vertex, 3), source(d.normals, .normal, 3), source(colours, .color, 4),
                      source(
                          d.uv,
                          .texcoord,
                          2
                      ), source(d.extra, .texcoord, 2)],
            elements: [e]
        )
        g.materials = [material]
        return g
    }

    /// The cutaway's map as a texture of half floats.
    static func texture(_ map: StationCutaway.Map, device: any MTLDevice) -> (any MTLTexture)? {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Float,
            width: map.width,
            height: map.height,
            mipmapped: false
        )
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        let half = map.texels.map { SIMD2<Float16>(Float16($0.x), Float16($0.y)) }
        half.withUnsafeBytes { t.replace(
            region: MTLRegionMake2D(0, 0, map.width, map.height),
            mipmapLevel: 0,
            withBytes: $0.baseAddress!,
            bytesPerRow: map.width * 4
        ) }
        return t
    }
}
