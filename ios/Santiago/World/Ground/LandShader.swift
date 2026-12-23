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
        o.at = clipOf(w, p);
        o.lean = mix(float2(v.lean), float2(v.above), m) / 127 * t.heights.z;
        float2 cut = t.cut.x < 0 ? float2(1) : (f - t.cut.xy) * t.cut.zw;
        all.cut[0] = cut.x;
        all.cut[1] = cut.y;
        return all;
    }

    // What the slopes do to a colour of the ground. Flat land keeps it exactly, so the flat map goes over into the world unseen.
    inline float3 landShaded(constant World& w, float3 ground, float3 up, float away) {
        // (from afar slopes look flat, as the light falls on them: it is as if they were steeper, the way maps of small scale are shaded)
        up = normalize(float3(up.xy * (1 + (w.satellite > 0 ? 0.3 : 1.6) * smoothstep(12000.0, 90000.0, away)), up.z));
        float light = dot(up, w.sun.xyz) - w.sun.z, steep = 1 - up.z;
        float strength = (w.satellite > 0 ? 0.35 : 1) * w.rise;
        // (the side in the light gets darker with its steepness too, or all of it would be one white)
        float shade = saturate(max(0.0, -light) * 0.95 + steep * 0.42) * strength, glow = saturate(light * 1.6 - steep * 0.5) * strength;
        // (room above the plain for slopes in the light: on a glacier that is all the form there is)
        if (w.dark == 0 && w.satellite == 0) ground *= mix(1.0, 0.95, w.rise);
        float3 cold = w.dark > 0 ? float3(0.08, 0.085, 0.09) : float3(0.43, 0.445, 0.46);
        // (near by it is a wall among houses, not a mountain: lighter, and as grey as they are)
        float house = 1 - smoothstep(600.0, 4000.0, away);
        cold = mix(cold, w.dark > 0 ? float3(0.45) : float3(0.7, 0.71, 0.72), house);
        float3 c = mix(ground, ground * cold, min(1.0, shade * (w.dark > 0 ? 1.3 : 1)));
        return mix(c, w.dark > 0 ? float3(0.46, 0.47, 0.485) : float3(1), min(0.85, glow * (w.dark > 0 ? 1.1 : 0.8) + (w.dark > 0 ? steep * 0.22 * strength : 0)));
    }

    fragment float4 landFragment(LandOut in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], texture2d_array<float> pages [[texture(0)]]) {
        float3 up = float3(in.lean, sqrt(max(0.0, 1 - dot(in.lean, in.lean))));
        float away = length(in.p), wall = (1 - smoothstep(0.3, 0.6, up.z)) * w.rise;
        float4 ground = groundPicture(g, pages, in.p, 1 + 23 * wall);
        float3 c = landShaded(w, ground.rgb, up, away);
        // Water mirrors the sky, the more the flatter one looks at it. It stands still.
        if (ground.a > 0) {
            float look = saturate(-in.p.z / away);
            c = mix(c, w.sky.rgb, ground.a * (w.dark > 0 ? 0.35 : 0.6) * pow(1 - look, 3.0));
        }
        return float4(mix(w.haze.rgb, hazed(w, c, in.p), groundThere(g, in.p)), 1);
    }
    """
}
