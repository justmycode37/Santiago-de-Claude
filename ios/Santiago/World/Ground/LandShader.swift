/// The land on the graphics chip: `LandVertex` and `LandPlace` in the shaders' own language. After `WorldShaders.common`.
nonisolated enum LandShader {
    static let source = """
    struct LandVertex { ushort x, y, h; packed_char2 lean; half step; packed_char2 above; };
    struct LandPlace { float4 place, heights, morph, cut; };

    struct LandOut {
        float4 at [[position]];
        float cut [[clip_distance]] [2];
        float3 p;                  // metres round the eye
        float2 lean;               // of the way up, to the east and to the north
    };

    vertex LandOut landVertex(uint id [[vertex_id]], constant World& w [[buffer(0)]], constant LandPlace& t [[buffer(2)]], const device LandVertex* points [[buffer(3)]]) {
        const device LandVertex& v = points[id];
        float2 f = float2(v.x & 0x7fff, v.y) / 32767;
        float3 p = float3(t.place.x + f.x * t.place.z, t.place.y - f.y * t.place.w, t.heights.x + float(v.h) / 65535 * t.heights.y);
        float away = length(p);
        float m = 1 - (1 - saturate((away - t.morph.x) * t.morph.y)) * t.morph.z;
        p.z += float(v.step) * t.heights.z * m;
        if (v.x & 0x8000) p.z -= t.heights.w;
        float bent = max(0.0, away - \(LandCurve.begin));
        p.z -= bent * bent * \(1 / (2 * LandCurve.radius));
        LandOut o;
        o.p = p;
        o.at = clipOf(w, p);
        o.lean = mix(float2(v.lean), float2(v.above), m) / 127 * t.heights.z;
        float2 cut = t.cut.x < 0 ? float2(1) : (f - t.cut.xy) * t.cut.zw;
        o.cut[0] = cut.x;
        o.cut[1] = cut.y;
        return o;
    }

    // What the slopes do to a colour of the ground. Flat land keeps it exactly, so the flat map goes over into the world unseen.
    inline float3 landShaded(constant World& w, float3 ground, float3 up) {
        float light = dot(up, w.sun.xyz) - w.sun.z;
        float strength = w.satellite > 0 ? 0.35 : 1;
        float shade = saturate(-light * 1.1 + (1 - up.z) * 0.18) * strength, glow = saturate(light) * strength;
        float3 cold = w.dark > 0 ? float3(0.02, 0.05, 0.07) : float3(0.40, 0.48, 0.53);
        float3 c = mix(ground, ground * cold, shade * (w.dark > 0 ? 0.75 : 0.95));
        return mix(c, w.dark > 0 ? float3(0.40, 0.45, 0.48) : float3(1), glow * (w.dark > 0 ? 0.5 : 0.8));
    }

    fragment float4 landFragment(LandOut in [[stage_in]], constant World& w [[buffer(0)]], constant float4& plain [[buffer(1)]]) {
        float3 up = float3(in.lean, sqrt(max(0.0, 1 - dot(in.lean, in.lean))));
        return float4(hazed(w, landShaded(w, plain.rgb, up), in.p), 1);
    }
    """
}
