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
}

/// The shaders are text in the app, made into programs in the background as it starts: that takes no Metal toolchain to
/// build the app (Xcode 26 has it as a download of its own), and the system keeps them from then on. `WorldRenderTests` makes all of them.
enum WorldShaders {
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

    /// `p`: metres round the eye, as everywhere in the world's shaders.
    inline float4 clipOf(constant World& w, float3 p) { return w.clip * float4(p, 1); }

    /// Far things take the colour of the air.
    inline float3 hazed(constant World& w, float3 colour, float3 p) {
        float d = length(p) / w.haze.w;
        return mix(colour, w.haze.rgb, 1 - exp(-d * d));
    }
    inline half hazeFactor(constant World& w, float away) {
        float d = away / w.haze.w;
        return half(1 - exp(-d * d));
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
    // A station's walls are of a quiet petrol grey, the colour of the house times this; its roofs like everybody's, or they look like water.
    inline float3 petrol(constant World& w) { return w.dark > 0 ? float3(0.92, 1.03, 1.07) : float3(0.925, 0.97, 0.98); }
    constant float kRoofPetrol = 0.12;

    /// A roof without walls, one of glass too: a thin sheet, one of four samples of each pixel left open. `n`: towards the eye.
    struct Sheet { half4 colour [[color(0)]]; uint samples [[sample_mask]]; };
    inline Sheet sheetOf(constant World& w, float3 n, float3 p) {
        half3 c = (w.dark > 0 ? half3(0.235h, 0.24h, 0.245h) : half3(0.875h, 0.885h, 0.89h)) * half(1 - w.sun.w * (1 - (0.5 + 0.5 * dot(n, w.sun.xyz))));
        return { half4(hazedHalf(w, c, length(p)), 1.0h), n.z > 0.25 ? 0b0111u : 0b1111u };
    }

    """

    static let compose = """
    struct Out { float4 at [[position]]; float2 uv; };
    vertex Out composeVertex(uint i [[vertex_id]], constant float2& part [[buffer(0)]]) {
        float2 p = float2(i & 1, i >> 1) * 2;
        return { float4(p.x * 2 - 1, 1 - p.y * 2, 1, 1), p * part };
    }
    fragment half4 composeFragment(Out in [[stage_in]], texture2d<half> picture [[texture(0)]], constant float& blend [[buffer(0)]], constant float2& last [[buffer(1)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        // (what lies beyond the share that is drawn into is an older frame's)
        return picture.sample(s, min(in.uv, last)) * half(blend);
    }
    """
}
