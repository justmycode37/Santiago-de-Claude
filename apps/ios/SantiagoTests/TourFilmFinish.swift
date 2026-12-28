// LOGIC_TEST
import CoreGraphics
import CoreVideo
import Foundation
import Metal
import simd
@testable import Santiago

/// What the tour's films have more than the map: shadows (the same world drawn once more, from the sun), the soft shade where things stand on others, a sky that gets deeper upwards, and at night the light of the
/// train's lamps. Out of the pictures the world's renderer makes, and how far away all in them is.
@MainActor final class TourFilmFinish {
    /// `cab`: metres behind it in which nobody has the light on. `at`: where its light comes from, at the very front and low, so that it falls on the track and not on a platform; `glass`: where one sees it.
    struct Lamp { var at: SIMD3<Float>, toward: SIMD3<Float>, cab: Float, glass: SIMD3<Float> }
    /// `Finish` in the shaders.
    struct Lens { var from: Float = 0, to: Float = 0, wide: Float = 0 }
    /// `Finish` in the shaders.
    private struct Values {
        var from = SIMD4<Float>(), right = SIMD4<Float>(), down = SIMD4<Float>()
        /// From metres round the eye to the sun's picture.
        var sun = matrix_identity_float4x4
        /// w: how much darker shade is.
        var toSun = SIMD4<Float>()
        var low = SIMD4<Float>(), high = SIMD4<Float>()
        /// x: metres a texel of the sun's picture is, y: 1 at night, z: how much light a lamp gives, w: focal
        var more = SIMD4<Float>()
        /// Four lamps, each its place (w: metres of the dark cab behind it, 0 if there is no lamp) and where it shines.
        var lamps = simd_float4x4(), others = simd_float4x4()
        var clip = matrix_identity_float4x4
        /// x: how high water stands, from the eye, y: 1 if there is any, z: seconds, w: how much of what is behind it it mirrors
        var water = SIMD4<Float>()
        /// Nearer than x it gets softer, from y on by z pixels. w: how much paler what is far off is.
        var lens = SIMD4<Float>()
        /// y: metres to each side a lamp lights up, z: 1 on a platform, whose joints are closed.
        var bed = SIMD4<Float>()
        /// Where one sees each lamp.
        var glass = simd_float4x4()
    }

    private let device: any MTLDevice, light: any MTLComputePipelineState, small: any MTLComputePipelineState,
                glow: any MTLComputePipelineState, near: any MTLComputePipelineState,
                mirrored: any MTLComputePipelineState
    private var full: (any MTLTexture)?, first: (any MTLTexture)?, warm: (any MTLTexture)?

    init?(_ device: any MTLDevice) {
        self.device = device
        do {
            let l = try device.makeLibrary(source: Self.source, options: nil)
            light = try device.makeComputePipelineState(function: l.makeFunction(name: "light")!)
            near = try device.makeComputePipelineState(function: l.makeFunction(name: "near")!)
            mirrored = try device.makeComputePipelineState(function: l.makeFunction(name: "mirror")!)
            glow = try device.makeComputePipelineState(function: l.makeFunction(name: "glow")!)
            small = try device.makeComputePipelineState(function: l.makeFunction(name: "small")!)
        } catch { print("TROUBLE \(error)"); return nil }
    }

    /// - Parameter out: smaller by a whole number
    func draw(
        _ main: WorldPicture,
        sun: WorldPicture?,
        lamps: [Lamp],
        shade: Float,
        lamplight: Float,
        lens: Lens = Lens(),
        water: Double? = nil,
        mirror: Float = 0,
        beam: Float = 0,
        isPlatform: Bool = false,
        isBank: Bool = false,
        pale: Float = 0,
        time: Double = 0,
        cut: FilmCut? = nil,
        aside: Double = 0,
        into out: any MTLTexture,
        down: Int
    ) async {
        guard let drawn = main.renderer.drawing, let f = main.renderer.frame,
              let c = main.queue.makeCommandBuffer() else { return }
        // (a station that is cut open is so for the sun, too)
        let opened = cut?.open(main, c), sunny = sun.flatMap { cut?.open($0, c)?.away ?? $0.renderer.drawing?.away }
        let look = main.renderer.context.look, picture = opened?.picture ?? main.picture,
            away = opened?.away ?? drawn.away
        if full?.width != picture.width || full?.height != picture.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: picture.width,
                height: picture.height,
                mipmapped: false
            )
            (d.usage, d.storageMode) = ([.shaderRead, .shaderWrite], .private)
            full = device.makeTexture(descriptor: d)
            first = device.makeTexture(descriptor: d)
            // (what glows, a quarter as large, and each of its levels half of the one before)
            let w = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: picture.width / 4,
                height: picture.height / 4,
                mipmapped: true
            )
            (w.usage, w.storageMode) = ([.shaderRead, .shaderWrite], .private)
            warm = device.makeTexture(descriptor: w)
        }
        guard let full, let first, let warm else { return }
        let soft = WorldSoftness(
            clip: f.clip,
            part: SIMD2(1, 1),
            size: SIMD2(Float(picture.width), Float(picture.height)),
            focal: Float(f.focal * f.scale),
            blend: 1,
            taps: 0
        )
        var v = Values()
        (v.from, v.right, v.down, v.clip) = (soft.from, soft.right, soft.down, f.clip)
        v.toSun = SIMD4(look.sun, 0)
        v.more = SIMD4(1, look.isDark ? 1 : 0, lamplight, Float(f.focal * f.scale))
        func rgb(_ hex: UInt32) -> SIMD4<Float> {
            SIMD4(WorldLook.rgb(hex), 1)
        }
        (v.low, v.high) = look.isDark ? (rgb(0x4A525A), rgb(0x171A1F)) : (rgb(0xF1F4F6), rgb(0xBFD4E1))
        if let sun, let s = sun.renderer.frame, sun.renderer.drawing != nil {
            // From the one eye's metres to the other's: both count from places of their own.
            let k = f.anchor.metre / s.anchor.metre
            let at = SIMD2(f.anchor.x - s.anchor.x, s.anchor.y - f.anchor.y) / s.anchor
                .metre + SIMD2(f.eye.x, f.eye.y) * k - SIMD2(
                    s.eye.x,
                    s.eye.y
                )
            let move = simd_float4x4(
                SIMD4(Float(k), 0, 0, 0),
                SIMD4(0, Float(k), 0, 0),
                SIMD4(0, 0, 1, 0),
                SIMD4(Float(at.x), Float(at.y), Float(f.eye.z + f.shift - s.eye.z - s.shift), 1)
            )
            v.sun = s.clip * move
            v.toSun.w = shade
            v.more.x = Float(simd_length(s.eye) / (s.focal * s.scale))
        }
        v.lens = SIMD4(lens.from, lens.to, lens.wide * Float(picture.height) / 5736, pale)
        if let water { v.water = SIMD4(Float(water - f.shift - f.eye.z), 1, Float(time), mirror) }
        (v.bed.y, v.bed.z, v.bed.w) = (beam, isPlatform ? 1 : 0, isBank ? 1 : 0)
        for (i, l) in lamps.prefix(4).enumerated() {
            let k = i % 2 * 2
            v.glass[i] = SIMD4(l.glass, 0)
            if i < 2 { (v.lamps[k], v.lamps[k + 1]) = (SIMD4(l.at, l.cab), SIMD4(l.toward, 0)) } else { (
                v.others[k],
                v.others[k + 1]
            ) = (SIMD4(l.at, l.cab), SIMD4(l.toward, 0)) }
        }
        let signs = cut?.signs(
            time,
            f,
            pixels: SIMD2(Double(picture.width), Double(picture.height)),
            aside: aside,
            down: Double(down)
        ) ?? []
        func run(_ p: any MTLComputePipelineState, _ size: any MTLTexture, _ textures: [(any MTLTexture)?]) {
            guard let e = c.makeComputeCommandEncoder() else { return }
            e.setComputePipelineState(p)
            for (i, t) in textures.enumerated() { e.setTexture(t, index: i) }
            e.setBytes(&v, length: MemoryLayout<Values>.stride, index: 0)
            var down = Int32(down)
            e.setBytes(&down, length: 4, index: 1)
            var count = Int32(signs.count)
            e.setBytes(&count, length: 4, index: 2)
            if let b = device.makeBuffer(
                bytes: signs.isEmpty ? [FilmCut.Sign(at: .zero, more: .zero)] : signs,
                length: max(1, signs.count) * MemoryLayout<FilmCut.Sign>.stride,
                options: .storageModeShared
            ) { e.setBuffer(b, offset: 0, index: 3) }
            e.dispatchThreads(
                MTLSize(width: size.width, height: size.height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1)
            )
            e.endEncoding()
        }
        // (each reads what the one before has written: the last one writes `full`)
        let steps = (water != nil ? 1 : 0) + (lens.wide > 0 ? 1 : 0)
        run(light, full, [picture, away, sunny ?? away, steps == 1 ? first : full])
        if water != nil { run(mirrored, full, [steps == 1 ? first : full, away, steps == 1 ? full : first, picture]) }
        if lens.wide > 0 { run(near, full, [first, away, full]) }
        run(glow, warm, [full, warm])
        if let b = c.makeBlitCommandEncoder() { b.generateMipmaps(for: warm); b.endEncoding() }
        run(small, out, [full, away, out, warm, cut?.sign ?? warm])
        await withCheckedContinuation { done in
            c.addCompletedHandler { if let e = $0.error { print("TROUBLE \(e)") }; done.resume() }
            c.commit()
        }
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Finish { float4 from, right, down; float4x4 sun; float4 toSun, low, high, more; float4 lamps[8]; float4x4 clip; float4 water, lens, bed; float4 glass[4]; };
    constexpr sampler one(filter::nearest, address::clamp_to_edge), even(filter::linear, address::clamp_to_edge);
    inline float2 seed(int i, float of, float turn) { float a = 2.39996 * i + turn; return float2(cos(a), sin(a)) * sqrt((i + 0.5) / of); }
    // (evenly over the picture, and no pattern the eye finds)
    inline float noise(float2 p) { return fract(52.9829189 * fract(dot(p, float2(0.06711056, 0.00583715)))); }

    /// How much of the sun gets to a place, metres round the eye.
    inline float lit(constant Finish& f, depth2d<float> map, float3 p, float3 n, float turn) {
        // (from some way off on: close by it follows the triangles of what is round)
        float far = smoothstep(200, 300, length(p));
        float texel = f.more.x, faces = dot(n, f.toSun.xyz);
        p += n * 0.05 + f.toSun.xyz * (0.22 + 2 * texel);
        float4 at = f.sun * float4(p, 1);
        float2 uv = float2(at.x / at.w, -at.y / at.w) * 0.5 + 0.5;
        float2 edge = min(uv, 1 - uv);
        if (edge.x <= 0.002 || edge.y <= 0.002) return 1;
        float one_ = 1 / (texel * map.get_width()), before = 0, count = 0;
        // Beside the place the surface itself is nearer to the sun or further from it: a wall the sun only touches would have stripes of its own shade. (Metres of depth for a metre over the map.)
        float2 leans = float2(dot(n, normalize(float3(f.sun[0].x, f.sun[1].x, f.sun[2].x))), -dot(n, normalize(float3(f.sun[0].y, f.sun[1].y, f.sun[2].y)))) / max(faces, 0.12);
        leans = faces > 0 ? leans * min(1.0, 5 / max(length(leans), 1e-3)) * max(far, f.bed.w * smoothstep(0.6, 0.75, n.z)) : 0; // (and on snow beside a track, close by)
        // (and it goes over softly into what looks away from the sun)
        float turned = mix(1.0, smoothstep(0.0, 0.16, faces), far);
        // What stands before it, and how far: from further up the shade is softer.
        for (int i = 0; i < 20; i++) {
            float2 o = seed(i, 20, turn) * 0.9;
            float z = map.sample(one, uv + o * one_), d = z > 0 ? at.w + dot(o, leans) - 1 / z : 0;
            if (d > 0.12 + 0.5 * texel * length(leans)) { before += d; count += 1; }
        }
        if (count == 0) return mix(1.0, turned, smoothstep(0.002, 0.08, min(edge.x, edge.y)));
        float wide = clamp(before / count * 0.03, 0.12, 1.6), sum = 0;
        for (int i = 0; i < 40; i++) {
            float2 o = seed(i, 40, turn) * wide;
            float z = map.sample(one, uv + o * one_), d = z > 0 ? at.w + dot(o, leans) - 1 / z - 0.5 * texel * length(leans) : 0;
            sum += smoothstep(0.06, 0.16 + wide * 0.3, d);
        }
        float rim = smoothstep(0.002, 0.08, min(edge.x, edge.y));
        return 1 - (1 - (1 - sum / 40) * turned) * rim;
    }

    kernel void light(uint2 g [[thread_position_in_grid]], texture2d<float> picture [[texture(0)]], depth2d<float> depth [[texture(1)]], depth2d<float> map [[texture(2)]],
                      texture2d<float, access::write> out [[texture(3)]], constant Finish& f [[buffer(0)]]) {
        float2 size = float2(picture.get_width(), picture.get_height()), px = 1 / size, uv = (float2(g) + 0.5) * px;
        float3 c = picture.read(g).rgb;
        bool night = f.more.y > 0;
        float z = depth.read(g);
        float3 ray = normalize((f.from + uv.x * f.right + uv.y * f.down).xyz);
        if (z <= 1e-7) {
            float up = saturate(ray.z / 0.62);
            float3 sky = mix(f.low.rgb, f.high.rgb, smoothstep(0.0, 1.0, pow(up, 0.8)));
            // (an edge has some of what stands before it)
            out.write(float4(sky, 0), g);
            return;
        }
        auto place = [&](float2 at) -> float3 { return (f.from + at.x * f.right + at.y * f.down).xyz / max(depth.sample(one, at), 1e-7); };
        float3 p = place(uv);
        // Where two level pieces of a platform meet a centimetre off, the edge between them would be a thin dark line: it takes what is on both sides of it. (1 / distance is even over a plane)
        // (only on what lies level: up and down the picture it goes far away and hardly up. On a train's front it goes up)
        float3 over = place(uv - float2(0, 8 * px.y)) - p, under = p - place(uv + float2(0, 8 * px.y));
        bool isGap = false, isLevel = abs(over.z) < 0.35 * length(over.xy) && abs(under.z) < 0.35 * length(under.xy);
        for (int k = 0; k < 4 && !isGap && isLevel && f.bed.z > 0; k++) {
            float2 o = (k == 0 ? float2(0, 3) : k == 1 ? float2(3, 0) : k == 2 ? float2(2, 2) : float2(2, -2)) * px;
            float a = depth.sample(one, uv - o), b = depth.sample(one, uv + o), even_ = (a + b) / 2;
            if (f.bed.z <= 0 || a <= 1e-7 || b <= 1e-7 || abs(z - even_) > even_ * 0.05) continue;
            float3 l = place(uv - o), m = place(uv + o), x = picture.sample(one, uv - o).rgb, y = picture.sample(one, uv + o).rgb;
            float darker = min(x.g, y.g) - c.g;
            if (abs(l.z - m.z) > 0.04 || l.z > -0.5 || distance(x, y) > 0.012 || darker < -0.004 || darker > 0.2) continue;
            isGap = true;
            c = (x + y) / 2;
            p = (f.from + uv.x * f.right + uv.y * f.down).xyz / even_;
        }
        // Which way it looks: from the nearer neighbour on each side.
        float3 e = place(uv + float2(px.x, 0)) - p, w = p - place(uv - float2(px.x, 0)), s = place(uv + float2(0, px.y)) - p, o = p - place(uv - float2(0, px.y));
        float3 a = dot(e, e) < dot(w, w) ? e : w, b = dot(s, s) < dot(o, o) ? s : o, n = normalize(cross(b, a));
        if (dot(n, p) > 0) n = -n;
        if (isGap) n = float3(0, 0, 1);
        float turn = noise(float2(g)) * 6.2832, away = length(p), focal = f.more.w / max(away, 0.1);
        // Where things meet it is darker, at two sizes: a wheel on its rail, a house on its street.
        float dark = 0;
        for (int k = 0; k < 2; k++) {
            float reach = k == 0 ? 0.9 : 6.0 + away * 0.01, wide = min(reach * focal, 240.0), sum = 0, seen = 0;
            if (wide < 1.5) continue;
            const int taps = 28;
            for (int i = 0; i < taps; i++) {
                float2 at = uv + seed(i, taps, turn + k) * wide * px;
                if (any(at < 0) || any(at > 1)) continue;
                seen += 1;
                float3 v = place(at) - p;
                float d = length(v);
                if (d > reach || d < 1e-3) continue;
                sum += max(0.0, dot(n, v) / d - 0.12) * (1 - d * d / (reach * reach));
            }
            dark += sum / max(seen, taps * 0.3) * (k == 0 ? 0.9 : 1.5); // (or it would be lighter along the picture's edges)
        }
        float open = 1 - min(0.55, dark * (night ? 1.1 : 0.85));
        // The sun, or the moon: what looks away from it has itself before it.
        float sun = f.toSun.w > 0 ? lit(f, map, p, n, turn) : 1, lost = f.toSun.w * (1 - sun) * exp(-away / 2500);
        c *= mix(float3(1), night ? float3(0.35, 0.38, 0.45) : float3(0.40, 0.46, 0.56), lost) * mix(night ? float3(0.0) : float3(0.12, 0.15, 0.20), float3(1), open);
        // Behind the panes of a train and of a house there is light: they are the only things in the night with that tone.
        float lamp = 0;
        if (night) {
            float3 q = picture.read(g).rgb;
            lamp = smoothstep(0.045, 0.085, q.r - q.b) * (1 - smoothstep(0.07, 0.12, q.r - q.g)) * smoothstep(0.0, 0.025, q.g - q.b) * smoothstep(0.12, 0.2, q.g);
            // (the driver sits in the dark. Where the ray gets into the box round the train, not where the picture's depth says: `forward` draws a train nearer than it is. What lies beyond the box is a house behind the train)
            for (int i = 0; i < 8; i += 4) if (f.lamps[i].w > 0 && lamp > 0) {
                float3 m = (f.lamps[i].xyz + f.lamps[i + 2].xyz) / 2, u = normalize(float3(f.lamps[i + 1].xy, 0)), l = float3(-u.y, u.x, 0);
                float3 from = -float3(dot(m, u), dot(m, l), m.z), r = float3(dot(ray, u), dot(ray, l), ray.z);
                r = select(r, float3(1e-5), abs(r) < 1e-5);
                float3 s = (float3(-400, -1.6, -1.3) - from) / r, t = (float3(1.5, 1.6, 3.4) - from) / r, in = min(s, t), end = max(s, t);
                float enters = max(max(in.x, in.y), in.z), leaves = min(min(end.x, end.y), end.z);
                if (enters < 0 || enters > leaves || away < enters * 0.4 || away > leaves + 1 || from.x + r.x * enters < -f.lamps[i].w) continue;
                if (q.g < 0.6) c = mix(c, float3(0.055, 0.06, 0.066), lamp);
                lamp = 0;
            }
            c = mix(c, float3(1.0, 0.86, 0.62) * (0.35 + 1.5 * q.g), lamp * 0.9);
        }
        if (!night) c = mix(c, 1 - (1 - mix(float3(dot(c, float3(0.3, 0.59, 0.11))) * float3(0.985, 1.0, 1.0), c, 0.45)) * 0.5, f.lens.w * smoothstep(120, 500, away));
        // Far off a mountain keeps its light and its shade.
        if (!night) c = 0.93 + (c - 0.93) * (1 + 0.7 * smoothstep(500, 2500, away));
        // Far things take the air's colour, a mountain more than the hill before it.
        c = mix(c, night ? float3(0.165, 0.18, 0.20) : float3(0.90, 0.93, 0.955), 0.55 * (1 - exp(-pow(away / 11000, 1.2))));
        // The lamps ahead of a train.
        for (int i = 0; i < 8; i += 2) if (f.lamps[i].w > 0 && f.more.z > 0) {
            float3 v = p - f.lamps[i].xyz;
            float d = max(length(v), 0.3), on = dot(v / d, f.lamps[i + 1].xyz);
            float narrow = f.bed.y > 0 ? (1 - smoothstep(f.bed.y, f.bed.y * 2, length(v.xy - f.lamps[i + 1].xy * dot(v.xy, f.lamps[i + 1].xy)))) * (n.z > 0.6 ? smoothstep(0.65, 0.85, -v.z) : 1) : 1;
            float beam = narrow * smoothstep(0.72, 0.985, on) / (1 + d * d * 0.0011) * saturate(0.55 + dot(n, -v / d) * 1.4) * smoothstep(0.0, 3.0, d);
            float3 more = float3(1.0, 0.93, 0.78) * beam * f.more.z * (0.05 + c * 0.9);
            // (what is bright already, a rail, shines, but not whiter than the lamps themselves)
            c += more * (1 - 0.8 * smoothstep(0.10, 0.45, dot(c, float3(0.3, 0.59, 0.11))));
        }
        if (night) c = c * 1.14 + 0.006;
        out.write(float4(c, lamp), g);
    }

    // Still water has what is behind it upside down in it, softly, and the more the flatter one looks at it: the ray goes over the picture, near things first.
    kernel void mirror(uint2 g [[thread_position_in_grid]], texture2d<float> done [[texture(0)]], depth2d<float> depth [[texture(1)]], texture2d<float, access::write> out [[texture(2)]],
                       texture2d<float> picture [[texture(3)]], constant Finish& f [[buffer(0)]]) {
        float2 px = 1 / float2(done.get_width(), done.get_height()), uv = (float2(g) + 0.5) * px;
        float4 c = done.read(g), raw = picture.read(g);
        float z = depth.read(g);
        auto place = [&](float2 at) -> float3 { return (f.from + at.x * f.right + at.y * f.down).xyz / max(depth.sample(one, at), 1e-7); };
        float3 p = place(uv);
        float away = length(p);
        if (z <= 1e-7 || abs(p.z - f.water.x) > 1.0 + away * 0.002 || raw.b - raw.r < 0.015 || abs(place(uv + float2(0, 2 * px.y)).z - p.z) > 0.5 + away * 0.002) { out.write(c, g); return; }
        float3 d = p / away;
        float4 sum = 0, here = f.clip * float4(p, 1);
        float turn = noise(float2(g));
        const int rays = 5, steps = 72;
        for (int i = 0; i < rays; i++) {
            // (small waves, wider than they are high in the picture)
            float2 k = seed(i, rays, turn * 6.2832), wave = float2(sin(p.x * 0.21 + p.y * 0.13 + f.water.z * 0.9), sin(p.y * 0.17 - p.x * 0.09 + f.water.z * 0.7)) * 0.0012;
            float3 r = normalize(float3(d.xy + k.x * 0.0015 + wave, -d.z * (1 + 0.05 * k.y) + 0.0005));
            float4 far = f.clip * float4(r, 0);
            float up = saturate(r.z / 0.62);
            float4 hit = float4(mix(f.low.rgb, f.high.rgb, smoothstep(0.0, 1.0, pow(up, 0.8))), 0);
            if (far.w > 1e-4) {
                // From here to where the ray would vanish, a straight line on the screen; so far along it, `s`, the ray is `here.w / (1 - s)` away.
                float2 to = float2(far.x, -far.y) / far.w * 0.5 + 0.5, way = to - uv;
                float most = 0.9995;
                if (way.y < 0) most = min(most, uv.y / -way.y);
                if (way.x > 0) most = min(most, (1 - uv.x) / way.x); else if (way.x < 0) most = min(most, uv.x / -way.x);
                float last = 0;
                for (int j = 0; j < steps; j++) {
                    float s = most * (j + turn) / steps, there = depth.sample(one, uv + way * s), ray = here.w / (1 - s);
                    if (there > 1e-7 && ray * there >= 1 && s > 0.004) {
                        // (thin things in front are passed behind; what is hit is found exactly)
                        float before = here.w / (1 - last), deep = ray - 1 / there;
                        if (deep < (ray - before) * 1.3 + ray * 0.03) {
                            float a = last, b = s;
                            for (int q = 0; q < 6; q++) { float m = (a + b) / 2, t = depth.sample(one, uv + way * m); if (t > 1e-7 && here.w / (1 - m) * t >= 1) b = m; else a = m; }
                            hit = done.sample(even, uv + way * b);
                            break;
                        }
                    }
                    last = s;
                }
            }
            sum += hit;
        }
        sum /= rays;
        float flat = pow(1 - abs(d.z), 4.0), much = f.water.w > 0 ? f.water.w * (0.7 + 0.3 * flat) : 0.18 + 0.5 * flat;
        out.write(float4(mix(c.rgb, sum.rgb * (f.more.y > 0 ? float3(0.86, 0.93, 1.0) : float3(0.95, 0.98, 1.0)), much), mix(c.a, sum.a, much)), g);
    }

    // What is close to the lens is soft, as in any film: the eye goes to the train.
    inline float softOf(constant Finish& f, float z) { return z > 1e-7 ? smoothstep(f.lens.x, f.lens.y, 1 / z) * f.lens.z : 0; }
    kernel void near(uint2 g [[thread_position_in_grid]], texture2d<float> first [[texture(0)]], depth2d<float> depth [[texture(1)]], texture2d<float, access::write> out [[texture(2)]], constant Finish& f [[buffer(0)]]) {
        float2 px = 1 / float2(first.get_width(), first.get_height()), uv = (float2(g) + 0.5) * px;
        float4 c = first.read(g), sum = c; float all = 1, turn = noise(float2(g)) * 6.2832;
        for (int i = 0; i < 44; i++) {
            float2 k = seed(i, 44, turn) * f.lens.z, at = uv + k * px;
            float w = smoothstep(length(k) - 1.5, length(k) + 1.5, softOf(f, depth.sample(one, at)));
            sum += first.sample(even, at) * w; all += w;
        }
        out.write(sum / all, g);
    }

    kernel void glow(uint2 g [[thread_position_in_grid]], texture2d<float> full [[texture(0)]], texture2d<float, access::write> out [[texture(1)]]) {
        float3 sum = 0;
        for (uint y = 0; y < 4; y++) for (uint x = 0; x < 4; x++) { float4 c = full.read(g * 4 + uint2(x, y)); sum += c.rgb * c.a; }
        out.write(float4(sum / 16, 1), g);
    }

    // What the app draws over its map, as large as there: dots and arrows of a walk, the traveller with where they look, a platform's sign.
    struct Sign { float4 at, more; };
    inline float bar(float2 p, float2 a, float2 b) { float2 d = b - a; return length(p - a - d * saturate(dot(p - a, d) / dot(d, d))); }
    inline float3 over(float3 c, float3 on, float a) { return mix(c, on, saturate(a)); }
    inline float3 signs(float3 c, float2 at, float away, constant int& count, device const Sign* marks, bool night, texture2d<float> plate) {
        float3 card = night ? float3(0.129) : float3(1), accent = night ? float3(0.396, 0.710, 0.808) : float3(0.090, 0.420, 0.529), line = accent;
        for (int i = 0; i < count; i++) {
            Sign s = marks[i];
            float2 d = at - s.at.xy;
            float r = s.at.z;
            if (max(abs(d.x), abs(d.y)) > r + 16) continue;
            int kind = int(s.at.w);
            // (as the app does it, a line is seen faintly through what stands before it)
            float shown = (kind < 2 && away > 0 && 1 / away < 1 / s.more.z - 0.8 ? 0.36 : 1) * s.more.w, l = length(d);
            if (kind == 0) c = over(c, line, (r + 0.5 - l) * shown);
            else if (kind == 1) {
                float2 u = s.more.xy, q = float2(dot(d, float2(-u.y, u.x)), -dot(d, u)) / 3;
                c = over(c, card, (r + 0.5 - l) * shown);
                float b = min(bar(q, float2(-3.5, 2), float2(0, -2)), bar(q, float2(0, -2), float2(3.5, 2))) * 3;
                c = over(c, line, (3.5 - b) * shown);
            } else if (kind == 2) {
                float turn = acos(clamp(dot(d / max(l, 1e-3), s.more.xy), -1.0, 1.0));
                c = over(c, accent, 0.55 * (1 - smoothstep(0.2, 1.0, l / r)) * saturate((0.5 - turn) * l + 0.5));
            } else if (kind == 3) {
                c = over(c, float3(0), 0.3 * (1 - smoothstep(r - 6, r + 12, length(d - float2(0, 3)))));
                c = over(c, float3(1), r + 0.5 - l);
                c = over(c, accent, r * 8 / 11 + 0.5 - l);
            } else {
                constexpr sampler s_(filter::linear, address::clamp_to_zero);
                float4 p = plate.sample(s_, d / float2(plate.get_width(), plate.get_height()) + 0.5);
                c = c * (1 - p.a) + p.rgb;
            }
        }
        return c;
    }

    kernel void small(uint2 g [[thread_position_in_grid]], texture2d<float> full [[texture(0)]], depth2d<float> depth [[texture(1)]], texture2d<float, access::write> out [[texture(2)]],
                      texture2d<float> warm [[texture(3)]], texture2d<float> plate [[texture(4)]], constant Finish& f [[buffer(0)]], constant int& down [[buffer(1)]], constant int& count [[buffer(2)]], device const Sign* marks [[buffer(3)]]) {
        // (what was drawn beside the picture stays away)
        int2 first = int2((int(full.get_width()) - int(out.get_width()) * down) / 2, 0);
        float2 size = float2(full.get_width(), full.get_height()), middle = (float2(g) + 0.5) * down + float2(first);
        float3 sum = 0; float all = 0;
        for (int y = -down; y < down * 2; y++) for (int x = -down; x < down * 2; x++) {
            float2 at = float2(int2(g) * down + first + int2(x, y)) + 0.5, d = abs(at - middle) / down;
            float2 k = select(max(0.0, 1.5 - d) * max(0.0, 1.5 - d) * 0.5, 0.75 - d * d, d < 0.5);
            float w = (k.x - 0.04) * (k.y - 0.04);
            sum += full.read(uint2(clamp(at, 0.5, size - 0.5))).rgb * w; all += w;
        }
        float3 c = sum / all;
        if (f.more.y > 0) {
            constexpr sampler wide(filter::linear, mip_filter::linear, address::clamp_to_edge);
            float2 uv = middle / size;
            for (int k = 1; k < 6; k++) c += warm.sample(wide, uv, level(k)).rgb * 0.11;
        }
        // What a lamp looks like when it looks at one: a small sun with a wide, faint rim, as much of it as nothing stands before.
        if (f.more.z > 0) for (int i = 0; i < 8; i += 2) if (f.lamps[i].w > 0) {
            float3 l = f.glass[i / 2].xyz;
            float4 at = f.clip * float4(l, 1);
            if (at.w < 1) continue;
            float2 uv = float2(at.x / at.w, -at.y / at.w) * 0.5 + 0.5;
            float facing = smoothstep(0.1, 0.9, dot(normalize(-l), f.lamps[i + 1].xyz)), seen = 0;
            for (int k = 0; k < 24; k++) { float z = depth.sample(one, uv + seed(k, 24, 0) * 0.35 * f.more.w / at.w / size); seen += z < 1 / max(at.w - 1.2, 0.1) ? 1.0 / 24 : 0; }
            float d = length((uv * size - middle) / f.more.w * at.w);
            c += float3(1.0, 0.92, 0.76) * f.more.z * facing * seen * clamp(0.25 + at.w / 60, 0.5, 1.0) * (0.85 * exp(-d * d * 14) + 0.26 * exp(-d * 1.3));
        }
        if (count > 0) c = signs(c, float2(g) + 0.5, depth.read(uint2(clamp(middle, 0.5, size - 0.5))), count, marks, f.more.y > 0, plate);
        // (a sky is one long, soft gradient: a grain of one step of ten bits, and there are no steps in it)
        c = saturate(c + (noise(float2(g)) + noise(float2(g) + 47.3) - 1) / 1023);
        out.write(float4(c, 1), g);
    }
    """
}
