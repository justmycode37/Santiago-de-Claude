/// The land on the graphics chip. Text, not a `.metal` file, so that the same code runs in the app, on the Mac's tools and in tests.
nonisolated enum LandShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct LandPatch { float4 place, fine, coarse, heights, morph; uint4 layers; };
    struct LandScene {
        float4x4 clip;
        float4 sun;        // where the light comes from (east, north, up); how much the slopes are shaded
        float4 lit;        // the tint of slopes in the light, how much
        float4 dark;       // and of those in the shade
        float4 haze;       // its colour; metres after which about two thirds are gone
        float4 plain;      // the ground where nothing is drawn on it; the height of the eye above the sea
        float4 curve;      // metres where the earth begins to bend, 1 / twice its radius; how high the haze lies, free
    };

    struct LandOut {
        float4 at [[position]];
        float3 place;                         // metres round the eye
        float2 fine, coarse;                  // in the picture of slopes
        float mix;                            // 0: the fine one … 1: the coarse one
        uint2 layers [[flat]];
    };

    constant uint landSide = 64;

    static inline float landHeight(texture2d_array<float> heights, float2 at, uint layer) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        return heights.sample(s, (at * 128 + 0.5) / 129, layer, level(0)).r;
    }

    // Points 0 … 65 · 65 are the grid; after them four edges once more, which hang down as a skirt.
    vertex LandOut landVertex(uint id [[vertex_id]], uint n [[instance_id]],
                              constant LandPatch *patches [[buffer(0)]], constant LandScene &scene [[buffer(1)]],
                              texture2d_array<float> heights [[texture(0)]]) {
        const uint row = landSide + 1;
        uint2 g; float hang = 0;
        if (id < row * row) g = uint2(id % row, id / row);
        else {
            uint k = id - row * row, edge = k / row, i = k % row;
            g = edge == 0 ? uint2(i, 0) : edge == 1 ? uint2(i, landSide) : edge == 2 ? uint2(0, i) : uint2(landSide, i);
            hang = 1;
        }
        constant LandPatch &p = patches[n];
        float2 f = float2(g) / float(landSide);
        float2 plane = float2(p.place.x + f.x * p.place.z, p.place.y - f.y * p.place.w);
        LandOut o;
        o.fine = p.fine.xy + f * p.fine.zw;
        o.coarse = p.coarse.xy + f * p.coarse.zw;
        float a = p.heights.x + p.heights.y * landHeight(heights, o.fine, p.layers.x);
        float b = p.heights.z + p.heights.w * landHeight(heights, o.coarse, p.layers.y);
        float away = length(float3(plane, a));
        o.mix = 1 - (1 - saturate((away - p.morph.x) * p.morph.y)) * p.morph.z;
        float h = mix(a, b, o.mix) - hang * p.morph.w;
        float bent = max(0.0, away - scene.curve.x);
        h -= bent * bent * scene.curve.y;
        o.place = float3(plane, h);
        o.at = scene.clip * float4(o.place, 1);
        o.fine = (o.fine * 256 + 0.5) / 257;
        o.coarse = (o.coarse * 256 + 0.5) / 257;
        o.layers = p.layers.xy;
        return o;
    }

    // What the slopes do to a colour of the ground: flat land keeps it exactly, so the flat map goes over into the world unseen.
    static inline float3 landShade(float3 ground, float3 up, constant LandScene &scene) {
        float light = (dot(up, scene.sun.xyz) - scene.sun.z) * scene.sun.w;
        float steep = 1 - up.z;
        float shade = saturate(-light + steep * 0.25 * scene.sun.w), glow = saturate(light);
        float3 c = ground * mix(float3(1), scene.dark.rgb, shade * scene.dark.a);
        return mix(c, scene.lit.rgb, glow * scene.lit.a);
    }

    static inline float3 landHaze(float3 colour, float3 place, constant LandScene &scene) {
        float away = length(place);
        // (thinner above: the line of sight's middle height counts)
        float high = scene.plain.a + place.z * 0.5;
        float thick = exp(-max(0.0, high) / scene.curve.z);
        float gone = 1 - exp(-pow(away / scene.haze.a, 1.4) * mix(0.35, 1.0, thick));
        return mix(colour, scene.haze.rgb, gone);
    }

    fragment float4 landFragment(LandOut in [[stage_in]], constant LandScene &scene [[buffer(1)]],
                                 texture2d_array<float> slopes [[texture(1)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 lean = mix(slopes.sample(s, in.fine, in.layers.x).rg, slopes.sample(s, in.coarse, in.layers.y).rg, in.mix);
        float3 up = float3(lean, sqrt(max(0.0, 1 - dot(lean, lean))));
        float3 c = landShade(scene.plain.rgb, up, scene);
        return float4(landHaze(c, in.place, scene), 1);
    }
    """
}
