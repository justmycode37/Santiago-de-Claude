/// The land on the graphics chip: `LandVertex` and `LandPlace` in the shaders' own language. After `WorldShaders.common` and `GroundShader.source`.
nonisolated enum LandShader {
    static let source = """
    struct LandVertex { ushort x, y, h; packed_char2 lean; half step; packed_char2 above; };
    struct LandPlace { float4 place, heights, morph, cut; };

    static_assert(sizeof(LandVertex) == \(MemoryLayout<LandVertex>.stride) && sizeof(LandPlace) == \(MemoryLayout<LandPlace>.stride), "as in Swift");

    struct LandOut {
        float4 at [[position]];
        float3 p;                  // metres round the eye
        float2 lean;               // of the way up, to the east and to the north
        float skirt;               // more than 0: on the strip that hangs from a tile's edge
        float part;                // how much of a wall it is a part of
    };
    struct LandPoint { LandOut out; float cut [[clip_distance]] [2]; };

    vertex LandPoint landVertex(uint id [[vertex_id]], constant World& w [[buffer(0)]], constant LandPlace& t [[buffer(2)]], const device LandVertex* points [[buffer(3)]]) {
        const device LandVertex& v = points[id];
        float2 f = float2(v.x & 0x7fff, v.y) / 32767;
        float3 p = float3(t.place.x + f.x * t.place.z, t.place.y - f.y * t.place.w, t.heights.x + float(v.h) / 65535 * t.heights.y);
        float away = length(p);
        float m = 1 - (1 - saturate((away - t.morph.x) * t.morph.y)) * t.morph.z;
        p.z += float(v.step) * t.heights.z * m;
        if (v.x & 0x8000) p.z -= t.heights.w;
        float bent = max(0.0, away - \(LandCurve.begin));
        p.z -= bent * bent * \(1 / (2 * LandCurve.radius));
        LandPoint all;
        thread LandOut& o = all.out;
        o.p = p;
        o.skirt = v.x & 0x8000 ? 1 : 0;
        o.at = clipOf(w, p);
        o.lean = mix(float2(v.lean), float2(v.above), m) / 127 * t.heights.z;
        // (`LandMesh.Point.wall`)
        o.part = mix(float((v.lean[0] & 1) * 2 + (v.lean[1] & 1)), float((v.above[0] & 1) * 2 + (v.above[1] & 1)), m) / 3;
        float2 cut = t.cut.x < 0 ? float2(1) : (f - t.cut.xy) * t.cut.zw;
        all.cut[0] = cut.x;
        all.cut[1] = cut.y;
        return all;
    }

    // MapLibre's hillshade with the web's numbers (`terrainStyle` in src/app/terrain.ts): light from the north-west, warm shade. The photos have the sun in them already.
    inline float3 landShaded(constant World& w, float3 ground, float3 up, float away) {
        if (w.satellite > 0) return ground;
        const float much = 0.38, base = 1.875 - much * 1.75, most = M_PI_2_F, clear = 2 * much;
        // (from afar slopes look flat: it is as if they were steeper, as in `hillshade_prepare`)
        float steeper = pow(max(1.0, 1.85 * away / w.focal), 0.3), across = length(up.xy);
        float slope = atan(1.25 * across / max(0.001, up.z) * steeper), scaled = (pow(base, slope) - 1) / (pow(base, most) - 1) * most;
        float3 shadow = w.dark > 0 ? float3(0, 0, 0.0235) : float3(0.3333, 0.3059, 0.2863), glow = w.dark > 0 ? float3(0.3333, 0.3843, 0.4941) : float3(1);
        float3 accent = w.dark > 0 ? float3(0.0431, 0.0588, 0.0941) : float3(0.3843, 0.3608, 0.3216);
        float toLight = across > 1e-5 ? 1 - acos(clamp(dot(up.xy / across, float2(-0.4226, 0.9063)), -1.0, 1.0)) / M_PI_F : 0.5;
        float a = (1 - cos(scaled)) * clear, s = sin(scaled) * clear;
        return mix(mix(ground, accent, a), mix(shadow, glow, toLight), s);
    }

    fragment float4 landFragment(LandOut in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]]) {
        float3 up = float3(in.lean, sqrt(max(0.0, 1 - dot(in.lean, in.lean))));
        float away = length(in.p), near = 1 - smoothstep(400.0, 900.0, away), wall = (1 - smoothstep(0.34, 0.72, up.z)) * w.rise;
        // (at the top and the foot of a wall `lean` is half that of the flat land beside it, and a kerb there ran down the wall in zigzags: near by it also counts what the land's points say is a wall. Of that only what is steep,
        // or the street above it would have a rim, but ledges in the middle of a wall too. Not on a tile's skirt, which has the ground's colour to hide a gap)
        float3 face = cross(dfdx(in.p), dfdy(in.p));
        float edge = w.satellite > 0 || in.skirt > 1e-4 || in.part <= 0 ? 0
            : near * smoothstep(0.0, 0.6, in.part) * max(1 - smoothstep(0.8, 0.97, abs(face.z) / max(1e-12, length(face))), smoothstep(0.8, 1.0, in.part)) * w.rise;
        // (the picture is from above: on a wall every line of it would be a stripe from the top to the foot)
        float4 ground = groundPicture(g, pages, sight, in.p, 1 + 23 * max(wall, edge));
        // (a weir is steep, too, and stays water)
        wall = max(wall, edge * (1 - ground.a));
        ground.a *= 1 - wall;
        // (water is level: what rough land there is under it, or how a bank runs out in it, is not to be seen)
        float3 c = landShaded(w, ground.rgb, normalize(mix(up, float3(0, 0, 1), ground.a)), away);
        return float4(mix(w.haze.rgb, hazed(w, c, in.p), groundThere(g, in.p)), 1);
    }
    """
}
