import simd

/// What every shader of the world knows of the frame: `WorldUniforms` below and in the shaders' own language, field by field.
struct WorldUniforms {
    var clip = matrix_identity_float4x4, shadow = matrix_identity_float4x4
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
    var dark: Float = 0, satellite: Float = 0, shadowed: Float = 0
    /// How dark shade is.
    var shade: Float = 0
    var pad = SIMD3<Float>()
}

/// The shaders are text in the app, made into programs in the background as it starts: that takes no Metal toolchain to
/// build the app (Xcode 26 has it as a download of its own), and the system keeps them from then on. `WorldRenderTests` makes all of them.
enum WorldShaders {
    /// Before the source of each part.
    static let common = """
    #include <metal_stdlib>
    using namespace metal;

    struct World {
        float4x4 clip, shadow;
        float4 sun, sky, haze, wall, roof, edge;
        float2 pixels;
        float time, eyeHeight, focal, dark, satellite, shadowed, shade;
        float3 pad;
    };

    /// `p`: metres round the eye, as everywhere in the world's shaders.
    inline float4 clipOf(constant World& w, float3 p) { return w.clip * float4(p, 1); }

    /// Far things take the colour of the air.
    inline float3 hazed(constant World& w, float3 colour, float3 p) {
        float d = length(p) / w.haze.w;
        return mix(colour, w.haze.rgb, 1 - exp(-d * d));
    }

    /// For what comes and goes: drops a share of the pixels, in an even pattern that stands still on the screen.
    inline bool dithered(float4 at, float shown) {
        const uint m[16] = {0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5};
        uint2 p = uint2(at.xy) & 3;
        return (float(m[p.x + p.y * 4]) + 0.5) / 16 >= shown;
    }

    /// 1 in the sun, 0 in the shade of something; soft at the edges.
    inline float sunlit(constant World& w, depth2d<float> map, float3 p, float3 normal) {
        if (w.shadowed == 0) return 1;
        constexpr sampler s(filter::linear, address::clamp_to_edge, compare_func::less_equal);
        float3 at = (w.shadow * float4(p + normal * 0.6, 1)).xyz;
        float2 uv = float2(at.x + 1, 1 - at.y) / 2;
        float edge = max(abs(at.x), abs(at.y));
        if (edge >= 1) return 1;
        float lit = 0, step = 1.2 / map.get_width();
        for (int i = 0; i < 4; i++) lit += map.sample_compare(s, uv + step * (float2(i & 1, i >> 1) * 2 - 1), at.z - 0.0008);
        return mix(lit / 4, 1, smoothstep(0.85, 1.0, edge));
    }

    """

    static let compose = """
    struct Out { float4 at [[position]]; float2 uv; };
    vertex Out composeVertex(uint i [[vertex_id]], constant float2& part [[buffer(0)]]) {
        float2 p = float2(i & 1, i >> 1) * 2;
        return { float4(p.x * 2 - 1, 1 - p.y * 2, 1, 1), p * part };
    }
    fragment float4 composeFragment(Out in [[stage_in]], texture2d<float> picture [[texture(0)]], constant float& blend [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        return picture.sample(s, in.uv) * blend;
    }
    """
}
