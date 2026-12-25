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
        float fine [[flat]];       // how much there is of the fine strokes on rock
        float skirt;               // more than 0: on the strip that hangs from a tile's edge
    };
    struct LandPoint { LandOut out; float cut [[clip_distance]] [2]; };

    inline LandOut landOut(uint id, constant World& w, constant LandPlace& t, const device LandVertex* points, thread float2& frac) {
        const device LandVertex& v = points[id];
        float2 f = float2(v.x & 0x7fff, v.y) / 32767;
        frac = f;
        float3 p = float3(t.place.x + f.x * t.place.z, t.place.y - f.y * t.place.w, t.heights.x + float(v.h) / 65535 * t.heights.y);
        float away = length(p);
        float m = 1 - (1 - saturate((away - t.morph.x) * t.morph.y)) * t.morph.z;
        p.z += float(v.step) * t.heights.z * m;
        if (v.x & 0x8000) p.z -= t.heights.w;
        float bent = max(0.0, away - \(LandCurve.begin));
        p.z -= bent * bent * \(1 / (2 * LandCurve.radius));
        LandOut o;
        o.p = p;
        o.skirt = v.x & 0x8000 ? 1 : 0;
        o.fine = t.morph.w;
        o.at = clipOf(w, p);
        o.lean = mix(float2(v.lean), float2(v.above), m) / 127 * t.heights.z;
        return o;
    }

    /// Clip-free fast path for uncut terrain tiles (~90% of tiles, avoids hardware clip-distance overhead).
    vertex LandOut landVertex(uint id [[vertex_id]], constant World& w [[buffer(0)]], constant LandPlace& t [[buffer(2)]], const device LandVertex* points [[buffer(3)]]) {
        float2 f;
        return landOut(id, w, t, points, f);
    }

    vertex LandPoint landCutVertex(uint id [[vertex_id]], constant World& w [[buffer(0)]], constant LandPlace& t [[buffer(2)]], const device LandVertex* points [[buffer(3)]]) {
        float2 f;
        LandPoint all;
        all.out = landOut(id, w, t, points, f);
        float2 cut = t.cut.x < 0 ? float2(1) : (f - t.cut.xy) * t.cut.zw;
        all.cut[0] = cut.x;
        all.cut[1] = cut.y;
        return all;
    }

    inline float rockChance(int2 c) { uint h = uint(c.x) * 374761393u + uint(c.y) * 668265263u; h = (h ^ (h >> 13)) * 1274126177u; return float((h ^ (h >> 16)) & 0xffff) / 65535; }
    inline float rockNoise(float2 p) {
        float2 c = floor(p), f = p - c;
        int2 i = int2(c);
        f = f * f * (3 - 2 * f);
        return mix(mix(rockChance(i), rockChance(i + int2(1, 0)), f.x), mix(rockChance(i + int2(0, 1)), rockChance(i + int2(1, 1)), f.x), f.y);
    }
    inline float rockWave(float2 p) { return 0.5 + 0.25 * (sin(p.x * 2.4 + 1.3 * sin(p.y * 1.7)) + sin(p.y * 2.9 + p.x * 0.9 + 2)); }
    // Strokes across a wall, as a draughtsman has them: layers that rise and fall a little, broken here and there, and short clefts between them. Not measured: only what
    // says "rock". The layers know only the place and the height, so they go on over a corner and from tile to tile. p: metres to the east, to the north and up;
    // to: how much the wall looks to the east or west, and to the north or south; pixel: how many metres a pixel is.
    inline float rockStrokes(float3 p, float2 to, float pixel, float fine) {
        // (slow bends need no noise: two waves cost a fraction of it)
        float high = p.z + (rockWave((p.xy + p.z * 0.3) / 83) - 0.5) * 30;
        float2 along = p.yx + (rockWave(p.zz / float2(23, 31) + p.xy / 90) - 0.5) * 9;
        float all = 0;
        for (int i = 0; i < 2; i++) {
            // (gone before they are thinner than a pixel; and most pixels lie on none: those are asked for as little as can be)
            float gap = i == 0 ? 34 : 11, wide = (i == 0 ? 1.7 : 0.75) + pixel * 0.6, clear = 1 - smoothstep(gap * 0.05, gap * 0.12, pixel);
            if (i == 1) clear *= fine;
            if (clear <= 0) continue;
            float row = floor(high / gap), d = abs(high - (row + 0.5) * gap);
            if (d < wide * 1.4) all = max(all, (1 - smoothstep(wide * 0.4, wide * 1.4, d)) * smoothstep(0.42, 0.62, rockNoise(p.xy / (gap * 1.9) + row * 7.3 + float(i) * 50)) * clear * (i == 0 ? 1 : 0.6));
            float side = gap * 0.8;
            for (int k = 0; k < 2; k++) {
                if (to[k] <= 0) continue;
                float column = floor(along[k] / side);
                if (rockChance(int2(int(column) + 70, int(row) + k * 50)) < 0.76) continue;
                float e = abs(along[k] - (column + 0.2 + 0.6 * rockChance(int2(int(column), int(row) + 900 + k * 50))) * side);
                all = max(all, (1 - smoothstep(wide * 0.35, wide * 1.2, e)) * clear * to[k] * (i == 0 ? 0.55 : 0.35));
            }
        }
        return all;
    }

    // What the slopes do to a colour of the ground. Flat land keeps it exactly, so the flat map goes over into the world unseen.
    // Keep slope geometry (`up`, `steep`) in float to prevent fp16 cancellation in `1 - up.z` on gentle terrain/glaciers, while colour math runs in half.
    inline half3 landShaded(constant World& w, half3 ground, float3 up, float away) {
        // (from afar slopes look flat, as the light falls on them: it is as if they were steeper, the way maps of small scale are shaded)
        float boost = 1.0f + (w.satellite > 0 ? 0.3f : 1.6f) * smoothstep(12000.0f, 90000.0f, away);
        up = normalize(float3(up.xy * boost, up.z));
        float steep = 1.0f - up.z, strength = (w.satellite > 0 ? 0.35f : 1.0f) * w.rise;
        if (w.dark > 0 && w.satellite == 0) {
            // On black there is no shade to draw with, so here the light draws: slopes that look to the sun rise to the grey of the roofs, the steeper the lighter, ice a step more;
            // those that look away stay near the black of the plain, and cliffs stand out on any side.
            float side = dot(up.xy, normalize(w.sun.xy));
            half ice = saturate((ground.b - ground.r) * 14.0h - 0.2h);
            half lift = half((1.0f - exp(-(2.9f * max(0.0f, side + 0.12f * length(up.xy)) + 1.1f * steep))) * strength) * mix(0.18h, 0.26h, ice);
            half3 tint = mix(half3(1.0h), ground / max(0.02h, dot(ground, half3(0.3h, 0.59h, 0.11h))), 0.28h);
            return ground * half(1.0f - 0.4f * saturate(-side * 1.6f) * strength) + lift * tint;
        }
        float light = dot(up, w.sun.xyz) - w.sun.z;
        // (the side in the light gets darker with its steepness too, or all of it would be one white)
        half shade = half(saturate(max(0.0f, -light) * 0.95f + steep * 0.42f) * strength);
        half glow = half(saturate(light * 1.6f - steep * 0.5f) * strength);
        // (room above the plain for slopes in the light: on a glacier that is all the form there is. What is flat stays all but as on the flat map)
        if (w.dark == 0 && w.satellite == 0) ground *= half(1.0f - w.rise * (0.022f + 0.028f * smoothstep(0.0f, 0.012f, steep)));
        half3 cold = w.dark > 0 ? half3(0.36h, 0.365h, 0.375h) : half3(0.6h, 0.61h, 0.62h);
        // (near by it is a wall among houses, not a mountain: lighter, and as grey as they are)
        half house = half(1.0f - smoothstep(600.0f, 4000.0f, away));
        cold = mix(cold, w.dark > 0 ? half3(0.55h) : half3(0.75h, 0.755h, 0.76h), house);
        half3 c = mix(ground, ground * cold, min(1.0h, shade * (w.dark > 0 ? 1.3h : 1.0h)));
        return mix(c, w.dark > 0 ? half3(0.46h, 0.47h, 0.485h) : half3(1.0h), min(0.85h, glow * (w.dark > 0 ? 1.1h : 0.8h) + (w.dark > 0 ? half(steep * 0.22f * strength) : 0.0h)));
    }

    fragment half4 landFragment(LandOut in [[stage_in]], constant World& w [[buffer(0)]], constant Ground& g [[buffer(1)]], texture2d_array<half> pages [[texture(0)]], texture2d<float> sight [[texture(1)]], texture2d_array<uint> tableTex [[texture(2)]]) {
        float3 up = float3(in.lean, sqrt(max(0.0f, 1.0f - dot(in.lean, in.lean))));
        float away = length(in.p);
        float near = 1.0f - smoothstep(400.0f, 900.0f, away);
        float wall = (1.0f - smoothstep(0.34f, 0.72f, up.z)) * w.rise;
        float3 dpx = dfdx(in.p), dpy = dfdy(in.p);
        // (at the top and the foot of a wall `lean` is half that of the flat land beside it, and a kerb there ran down the wall in zigzags: near by the triangle's own slope counts too,
        // but not on a tile's skirt, which has the ground's colour to hide a gap)
        float edge = 0.0f;
        if (w.satellite == 0 && in.skirt <= 1e-4f && near > 0.0f) {
            float3 face = cross(dpx, dpy);
            edge = near * (1.0f - smoothstep(0.2f, 0.5f, abs(face.z) / max(1e-12f, length(face)))) * w.rise;
        }
        half4 ground;
        // Sheer rock walls (`wall >= 1`) replace the ground picture completely and are never water: skip texture sampling when the whole SIMDgroup is sheer rock.
        if (w.satellite == 0 && simd_all(wall >= 1.0f)) {
            ground = half4(0.0h);
        } else {
            // (the picture is from above: on a wall every line of it would be a stripe from the top to the foot)
            ground = groundPictureFast(g, pages, sight, tableTex, in.p, away, dpx.xy, dpy.xy, 1.0f + 23.0f * max(wall, edge));
        }
        // (a weir is steep, too, and stays water; a wall by the water does not mirror the sky)
        wall = max(wall, edge * (1.0f - float(ground.a)));
        ground.a *= half(1.0f - wall);
        if (w.satellite == 0 && simd_any(wall > 0.0f)) {
            if (wall > 0.0f) {
                half3 rock = w.dark > 0 ? half3(0.165h, 0.168h, 0.172h) : half3(0.955h, 0.958h, 0.962h);
                // (a wall by a railway is no rock: near by it has the tone of the ground. In the dark halfway, or a cliff would be as black as the plain)
                rock = mix(rock, half3(g.plain.rgb), half(w.dark > 0 ? 0.5f * near : near));
                float pixel = max(length(dpx), length(dpy));
                if (pixel < 34.0f * 0.12f) {
                    float3 at = float3(groundMetresFast(g, in.p), (in.p.z + g.high) / max(0.05f, w.rise));
                    float2 aup = abs(up.xy);
                    float2 to = aup / max(1e-3f, aup.x + aup.y);
                    half strokes = half(rockStrokes(at, saturate((to - 0.25f) * 2.0f), pixel, in.fine));
                    rock = w.dark > 0 ? rock + 0.036h * strokes : rock * (1.0h - 0.1h * strokes);
                }
                ground.rgb = mix(ground.rgb, rock, half(wall));
            }
        }
        // (water is level: what rough land there is under it, or how a bank runs out in it, is not to be seen)
        half3 c = landShaded(w, ground.rgb, normalize(mix(up, float3(0.0f, 0.0f, 1.0f), float(ground.a))), away);
        // Water mirrors the sky, the more the flatter one looks at it. It stands still.
        if (ground.a > 0.0h) {
            half look = saturate(half(-in.p.z / away));
            half f = 1.0h - look;
            c = mix(c, half3(w.sky.rgb), ground.a * (w.dark > 0 ? 0.35h : 0.6h) * (f * f * f));
        }
        return half4(mix(half3(w.haze.rgb), hazedHalf(w, c, away), half(groundThereFast(g, in.p))), 1.0h);
    }
    """
}
