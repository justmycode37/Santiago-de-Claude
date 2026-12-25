import simd

/// What every shader of the world knows of the frame: `WorldUniforms` below and in the shaders' own language, field by field.
struct WorldUniforms {
    var clip = matrix_identity_float4x4
    /// Towards the sun; w: how much of the light is its.
    var sun = SIMD4<Float>()
    var sky = SIMD4<Float>()
    /// w: metres.
    var haze = SIMD4<Float>()
    var wall = SIMD4<Float>(), roof = SIMD4<Float>(), edge = SIMD4<Float>()
    /// The pixels drawn into now.
    var pixels = SIMD2<Float>()
    var time: Float = 0, eyeHeight: Float = 0
    /// Pixels something of one metre is wide, one metre away.
    var focal: Float = 0
    /// 1 or 0.
    var dark: Float = 0, satellite: Float = 0
    /// How dark shade is.
    var shade: Float = 0
    /// How far the heights have grown, 0…1.
    var rise: Float = 0
    /// Explicit tail padding so `size == stride == sizeof(World)` in Metal (208 B).
    var pad0: Float = 0, pad1: Float = 0, pad2: Float = 0
}

/// What the picture is put into the map with (`WorldShaders.compose`): `Soft` there.
struct WorldSoftness {
    /// From a place in the picture, 0…1, to the way from the eye that is one metre long along the middle of the view.
    var from = SIMD4<Float>(), right = SIMD4<Float>(), down = SIMD4<Float>()
    /// The picture's pixels.
    var size = SIMD2<Float>()
    var near: Float = 0, focal: Float = 0, blend: Float = 0
    /// How many places round a pixel are looked at.
    var taps: Int32 = 0
    /// Explicit tail padding so `size == stride == sizeof(Soft)` in Metal (80 B).
    var pad0: Int32 = 0, pad1: Int32 = 0

    init() {}
    /// - Parameter part: the share of the picture that is drawn into
    init(clip c: simd_float4x4, part: SIMD2<Float>, size: SIMD2<Float>, focal: Float, blend: Float, taps: Int) {
        // (x and y on the screen and the depth along the view are three rows of `clip`: their inverse leads back)
        let rows = simd_float3x3(rows: [SIMD3(c.columns.0.x, c.columns.1.x, c.columns.2.x), SIMD3(c.columns.0.y, c.columns.1.y, c.columns.2.y), SIMD3(c.columns.0.w, c.columns.1.w, c.columns.2.w)])
        let back = rows.inverse
        (from, right, down) = (SIMD4(back * SIMD3(-1, 1, 1), 0), SIMD4(back.columns.0 * 2 / part.x, 0), SIMD4(back.columns.1 * -2 / part.y, 0))
        (self.size, near, self.focal, self.blend, self.taps) = (size, c.columns.3.z, focal, blend, Int32(taps))
    }
}

/// The shaders are text in the app, made into programs in the background as it starts: that takes no Metal toolchain to
/// build the app (Xcode 26 has it as a download of its own), and the system keeps them from then on. `WorldRenderTests` makes all of them.
enum WorldShaders {
    /// Metres round the edge of a house in which the light goes over from one side to the other: the style of the whole world. Others have a share of it (`softly`).
    nonisolated static let soft: Float = 0.6

    /// Before the source of each part.
    static let common = """
    #include <metal_stdlib>
    using namespace metal;

    struct World {
        float4x4 clip;
        float4 sun, sky, haze, wall, roof, edge;
        float2 pixels;
        float time, eyeHeight, focal, dark, satellite, shade, rise;
    };

    /// `WorldPlace`: how a tile's own metres get to the eye.
    struct Place {
        float3 offset;
        float scale, rise, a, b, c;
        float3 at(float3 local) const constant { return float3(local.xy * scale, local.z * rise) + offset; }
    };
    static_assert(sizeof(World) == \(MemoryLayout<WorldUniforms>.size) && sizeof(World) == \(MemoryLayout<WorldUniforms>.stride), "WorldUniforms layout");
    static_assert(sizeof(Place) == \(MemoryLayout<WorldPlace>.size) && sizeof(Place) == \(MemoryLayout<WorldPlace>.stride), "WorldPlace layout");

    /// How much of its height everything has here (`WorldFrame.order`).
    inline float orderOf(constant World& w) { return max(w.rise, \(Float(WorldFrame.least))); }

    /// `p`: metres round the eye, as everywhere in the world's shaders. On a map that lies flat, or nearly, it is where that is, with the depth it has at `orderOf`:
    /// seen from up there, a metre higher is a metre nearer. (Linear in `p`, so that it is right all over a triangle of many kilometres: some of its corners may be beside the eye, or behind it.)
    inline float4 clipOf(constant World& w, float3 p) {
        float4 at = w.clip * float4(p, 1);
        float order = orderOf(w);
        if (w.rise >= order) return at;
        float4 flat = w.clip * float4(p.xy, (p.z + w.eyeHeight) * (w.rise / order) - w.eyeHeight, 1);
        flat.z += (flat.w - at.w) * (flat.z / max(w.eyeHeight, 60.0));
        return flat;
    }

    /// How 1 / distance changes over the screen (-1…1) on level ground, whichever ground: `dot(groundOf(w), float3(x, y, 1))`, but for a factor.
    inline float3 groundOf(constant World& w) {
        float2 x = float2(w.clip[0][0], w.clip[1][0]), y = float2(w.clip[0][1], w.clip[1][1]), away = float2(w.clip[0][3], w.clip[1][3]);
        return float3(y.x * away.y - y.y * away.x, away.x * x.y - away.y * x.x, x.x * y.y - x.y * y.x);
    }

    /// As if it stood this much higher, metres, but only for what hides what: the land is drawn simpler than it is, flattens the steps between
    /// platforms and tracks, and would poke through. The way a ray saves by that depends on the ray alone: so a station's own things, and
    /// the vehicles on it, keep their order. On flatter land it is off by less: by as much less as the heights are. (`Place.c`: `StationPart.before`, more where the land is still coarse)
    inline float4 forward(constant World& w, float4 at, float3 p, float by) {
        by *= orderOf(w);
        float d = max(length(p), 0.01), nearer = min(by * d / max(-p.z, 0.02 * d), 4 * by);
        at.z *= d / max(d - nearer, d * 0.5);
        return at;
    }

    /// A colour, and how much of a house's softness the edges of this thing get: the picture's alpha is 1 less the metres
    /// (1 stays as sharp as it is drawn: the ground, tracks, letters, whatever does not ask for it).
    constant float kSoft = \(soft);
    inline float4 softly(float3 colour, float share) { return float4(colour, 1 - saturate(kSoft * share)); }
    inline half4 softlyHalf(half3 colour, half share) { return half4(colour, 1.0h - saturate(half(kSoft) * share)); }

    /// Far things take the colour of the air.
    inline float3 hazed(constant World& w, float3 colour, float3 p) {
        float d = length(p) / w.haze.w;
        return mix(colour, w.haze.rgb, 1 - exp(-d * d));
    }
    inline half hazeFactor(constant World& w, float away) {
        float d = away / w.haze.w;
        return half(1.0f - exp(-d * d));
    }
    inline half3 hazedHalf(constant World& w, half3 colour, float away) {
        return mix(colour, half3(w.haze.rgb), hazeFactor(w, away));
    }

    /// For what comes and goes: drops a share of the pixels, in an even pattern that stands still on the screen.
    inline bool dithered(float4 at, float shown) {
        const uint m[16] = {0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5};
        uint2 p = uint2(at.xy) & 3;
        return (float(m[p.x + p.y * 4]) + 0.5) / 16 >= shown;
    }

    // Stations, whether the houses' part draws them or the stations' own.
    // A station's walls have a breath of petrol, the colour of the house times this; its roofs are like everybody's.
    inline float3 petrol(constant World& w) { return w.dark > 0 ? float3(0.97, 1.01, 1.03) : float3(0.97, 0.99, 0.995); }
    constant float kRoofPetrol = 0;

    /// A roof without walls, one of glass too: a thin sheet, one of four samples of each pixel left open. `n`: towards the eye.
    struct Sheet { half4 colour [[color(0)]]; uint samples [[sample_mask]]; };
    inline Sheet sheetOf(constant World& w, float3 n, float3 p) {
        // (over the aerial pictures as grey as such roofs are there)
        half3 c = (w.satellite > 0 ? half3(0.60h, 0.60h, 0.59h) : w.dark > 0 ? half3(0.235h, 0.24h, 0.245h) : half3(0.875h, 0.885h, 0.89h)) * half(1 - w.sun.w * (1 - (0.5 + 0.5 * dot(n, w.sun.xyz))));
        return { softlyHalf(hazedHalf(w, c, length(p)), 0.6h), n.z > 0.25 ? 0b0111u : 0b1111u };
    }

    """

    static let compose = """
    struct Out { float4 at [[position]]; float2 uv; };
    vertex Out composeVertex(uint i [[vertex_id]], constant float2& part [[buffer(0)]]) {
        float2 p = float2(i & 1, i >> 1) * 2;
        return { float4(p.x * 2 - 1, 1 - p.y * 2, 1, 1), p * part };
    }
    struct Soft { float4 from, right, down; float2 size; float near, focal, blend; int taps; };
    static_assert(sizeof(Soft) == \(MemoryLayout<WorldSoftness>.size) && sizeof(Soft) == \(MemoryLayout<WorldSoftness>.stride), "WorldSoftness layout");

    // Soft edges, as if the world were cast in plaster: where a wall meets a roof, or two walls each other, the light goes over from one to the
    // other within some decimetres. Every face has one calm tone, so the mean of the tones on the thing itself, within a small ball round the
    // place of a pixel, is what a rounded edge would show. It takes no triangles, and all parts of the world have it in the same way. What lies
    // behind is outside of the ball: an outline stays where it is, and as sharp.
    constexpr sampler even(filter::linear, address::clamp_to_edge), one(filter::nearest, address::clamp_to_edge);
    // Precomputed 6-direction probe ring (`i * pi/3 + 0.2`, scaled by 0.9) and 20 sunflower disc offsets (`cos/sin(2.39996*i + 0.6) * sqrt(i + 0.6)`),
    // eliminating 26 cos/sin/sqrt evaluations per edge pixel with identical tap coordinates.
    constant float2 kProbe[6] = {
        float2( 0.8820599f,  0.1788024f), float2( 0.2861229f,  0.8533075f), float2(-0.5959370f,  0.6745051f),
        float2(-0.8820599f, -0.1788024f), float2(-0.2861229f, -0.8533075f), float2( 0.5959370f, -0.6745051f),
    };
    constant float2 kSun[20] = {
        float2( 0.6393215f,  0.4373420f), float2(-1.2522563f,  0.1784781f), float2( 1.0772018f, -1.1998483f), float2(-0.0725787f,  1.8959781f),
        float2(-1.3189624f, -1.6912535f), float2( 2.3404853f,  0.3494695f), float2(-2.2266810f,  1.2813634f), float2( 0.9462332f, -2.5893326f),
        float2( 1.1583194f,  2.6941226f), float2(-2.9906833f, -1.2867841f), float2( 3.2494390f, -0.2028408f), float2(-1.8256861f,  2.8752166f),
        float2(-0.8165224f, -3.4544596f), float2( 3.3106954f,  1.6245848f), float2(-3.8054107f,  0.3446194f), float2( 2.5210612f, -3.0404358f),
        float2( 0.3635547f,  4.0580572f), float2(-3.5504694f, -2.2347635f), float2( 4.2435036f, -0.7698562f), float2(-3.1656565f,  3.0949343f),
    };

    fragment half4 composeFragment(Out in [[stage_in]], texture2d<half> picture [[texture(0)]], depth2d<float> depth [[texture(1)]], constant Soft& s [[buffer(0)]], constant float2& last [[buffer(1)]]) {
        // (what lies beyond the share that is drawn into is an older frame's: nothing is read there)
        float2 uv = min(in.uv, last);
        half4 c = picture.sample(even, uv);
        half blend = half(s.blend);
        half ball = 1.0h - c.a;
        if (ball <= 0.02h) return half4(c.rgb, 1.0h) * blend;
        float z = depth.sample(one, uv);
        if (z <= 0.0f) return half4(c.rgb, 1.0h) * blend;
        float2 pixel = 1.0f / s.size;
        float away = s.near / z, metre = away / s.focal, wide = clamp(float(ball) / metre, 1.2f, 24.0f);
        float2 widePx = wide * pixel;
        // In the middle of a face there is nothing to do: that is most of the picture.
        half most = 0.0h;
        for (int i = 0; i < 6; i++) {
            half3 d = abs(picture.sample(even, min(uv + kProbe[i] * widePx, last)).rgb - c.rgb);
            most = max(most, max3(d.x, d.y, d.z));
        }
        if (most < 0.006h) return half4(c.rgb, 1.0h) * blend;
        // On an outline the pixel is part this, part what is behind: it is left as it is, or the outline would fray.
        float2 bend = abs(float2(depth.sample(one, min(uv + float2(pixel.x, 0.0f), last)) + depth.sample(one, uv - float2(pixel.x, 0.0f)),
                                 depth.sample(one, min(uv + float2(0.0f, pixel.y), last)) + depth.sample(one, uv - float2(0.0f, pixel.y))) - 2.0f * z) / z * away;
        if (max(bend.x, bend.y) > 0.4f + 10.0f * metre) return half4(c.rgb, 1.0h) * blend;
        float3 baseRay = s.from.xyz + uv.x * s.right.xyz + uv.y * s.down.xyz;
        float3 p = baseRay * away;
        float reach = 1.0f / (wide * metre);
        half invBall = 1.0h / ball;
        half4 sum = half4(c.rgb, 1.0h);
        int taps = min(s.taps, int(6.0f + wide * 2.0f));
        float2 stepPx = widePx * rsqrt(float(taps));
        for (int i = 0; i < taps; i++) {
            float2 at = min(uv + kSun[i] * stepPx, last);
            half4 o = picture.sample(even, at);
            float2 duv = at - uv;
            float3 q = (baseRay + duv.x * s.right.xyz + duv.y * s.down.xyz) * (s.near / max(depth.sample(one, at), 1e-9f)) - p;
            // (less and less to the rim: no steps)
            float d = length(q) * reach;
            half w = saturate(half(1.15f - d * d)) * saturate((1.0h - o.a) * invBall);
            sum += half4(o.rgb, 1.0h) * w;
        }
        return half4(sum.rgb / sum.w, 1.0h) * blend;
    }
    """
}
