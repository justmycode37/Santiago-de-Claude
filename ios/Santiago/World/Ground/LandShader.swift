/// The land on the graphics chip: `LandVertex` and `LandPlace` in the shaders' own language. After `WorldShaders.common` and `GroundShader.source`.
nonisolated enum LandShader {
    static var source: String { source(bindless: false) }
    static func source(bindless: Bool) -> String {
        let fragTex = bindless ? "" : ", texture2d_array<half> pages [[texture(0)]], texture2d_array<uint> groundTable [[texture(1)]]"
        let picArgs = bindless ? "" : ", pages, groundTable"
        return """
    struct LandVertex { ushort x, y, h; packed_char2 lean; half step; packed_char2 above; };
    struct LandPlace { float4 place, heights, morph, cut; };

    static_assert(sizeof(LandVertex) == \(MemoryLayout<LandVertex>.stride) && sizeof(LandPlace) == \(MemoryLayout<LandPlace>.stride), "as in Swift");

    struct LandOut {
        float4 at [[position]];
        float3 p;                  // metres round the eye
        half2 lean;                // of the way up, to the east and to the north
        half fine [[flat]];        // how much there is of the fine strokes on rock
    };
    struct LandPoint { LandOut out; float cut [[clip_distance]] [2]; };

    inline LandOut landCompute(uint id, constant World& w, constant LandPlace& t, const device LandVertex* points, thread float2& f) {
        const device LandVertex& v = points[id];
        f = float2(v.x & 0x7fff, v.y) * (1.0f / 32767.0f);
        float3 p = float3(t.place.x + f.x * t.place.z, t.place.y - f.y * t.place.w, t.heights.x + float(v.h) * (1.0f / 65535.0f) * t.heights.y);
        float away = length(p);
        float m = 1.0f - (1.0f - saturate((away - t.morph.x) * t.morph.y)) * t.morph.z;
        p.z += float(v.step) * t.heights.z * m;
        if (v.x & 0x8000) p.z -= t.heights.w;
        float bent = max(0.0f, away - \(LandCurve.begin)f);
        p.z -= bent * bent * \(1 / (2 * LandCurve.radius))f;
        LandOut o;
        o.p = p;
        o.fine = half(t.morph.w);
        o.at = clipOf(w, p);
        o.lean = half2(mix(float2(v.lean), float2(v.above), m) * (t.heights.z / 127.0f));
        return o;
    }

    vertex LandOut landVertex(uint id [[vertex_id]], constant World& w [[buffer(0)]], constant LandPlace& t [[buffer(2)]], const device LandVertex* points [[buffer(3)]]) {
        float2 f;
        return landCompute(id, w, t, points, f);
    }

    vertex LandPoint landCutVertex(uint id [[vertex_id]], constant World& w [[buffer(0)]], constant LandPlace& t [[buffer(2)]], const device LandVertex* points [[buffer(3)]]) {
        float2 f;
        LandPoint all;
        all.out = landCompute(id, w, t, points, f);
        float2 cut = (f - t.cut.xy) * t.cut.zw;
        all.cut[0] = cut.x;
        all.cut[1] = cut.y;
        return all;
    }

    inline float rockChance(int2 c) { uint h = uint(c.x) * 374761393u + uint(c.y) * 668265263u; h = (h ^ (h >> 13)) * 1274126177u; return float((h ^ (h >> 16)) & 0xffff) * (1.0f / 65535.0f); }
    inline float rockNoise(float2 p) {
        float2 c = floor(p), f = p - c;
        int2 i = int2(c);
        f = f * f * (3.0f - 2.0f * f);
        return mix(mix(rockChance(i), rockChance(i + int2(1, 0)), f.x), mix(rockChance(i + int2(0, 1)), rockChance(i + int2(1, 1)), f.x), f.y);
    }
    inline float rockWave(float2 p) { return 0.5f + 0.25f * (sin(p.x * 2.4f + 1.3f * sin(p.y * 1.7f)) + sin(p.y * 2.9f + p.x * 0.9f + 2.0f)); }
    // Strokes across a wall, as a draughtsman has them: layers that rise and fall a little, broken here and there, and short clefts between them. Not measured: only what
    // says "rock". The layers know only the place and the height, so they go on over a corner and from tile to tile. p: metres to the east, to the north and up;
    // to: how much the wall looks to the east or west, and to the north or south; pixel: how many metres a pixel is.
    inline float rockStrokes(float3 p, float2 to, float pixel, float fine) {
        // (slow bends need no noise: two waves cost a fraction of it)
        float high = p.z + (rockWave((p.xy + p.z * 0.3f) * (1.0f / 83.0f)) - 0.5f) * 30.0f;
        float2 along = p.yx + (rockWave(p.zz / float2(23.0f, 31.0f) + p.xy * (1.0f / 90.0f)) - 0.5f) * 9.0f;
        float all = 0;
        for (int i = 0; i < 2; i++) {
            // (gone before they are thinner than a pixel; and most pixels lie on none: those are asked for as little as can be)
            float gap = i == 0 ? 34.0f : 11.0f, wide = (i == 0 ? 1.7f : 0.75f) + pixel * 0.6f, clear = 1.0f - smoothstep(gap * 0.05f, gap * 0.12f, pixel);
            if (i == 1) clear *= fine;
            if (clear <= 0) continue;
            float row = floor(high / gap), d = abs(high - (row + 0.5f) * gap);
            if (d < wide * 1.4f) all = max(all, (1.0f - smoothstep(wide * 0.4f, wide * 1.4f, d)) * smoothstep(0.42f, 0.62f, rockNoise(p.xy / (gap * 1.9f) + row * 7.3f + float(i) * 50.0f)) * clear * (i == 0 ? 1.0f : 0.6f));
            float side = gap * 0.8f;
            for (int k = 0; k < 2; k++) {
                if (to[k] <= 0) continue;
                float column = floor(along[k] / side);
                if (rockChance(int2(int(column) + 70, int(row) + k * 50)) < 0.76f) continue;
                float e = abs(along[k] - (column + 0.2f + 0.6f * rockChance(int2(int(column), int(row) + 900 + k * 50))) * side);
                all = max(all, (1.0f - smoothstep(wide * 0.35f, wide * 1.2f, e)) * clear * to[k] * (i == 0 ? 0.55f : 0.35f));
            }
        }
        return all;
    }

    // What the slopes do to a colour of the ground. Flat land keeps it exactly, so the flat map goes over into the world unseen.
    inline half3 landShaded(constant World& w, half3 ground, half3 up, float away) {
        // (from afar slopes look flat, as the light falls on them: it is as if they were steeper, the way maps of small scale are shaded)
        half boost = half(1.0f + (w.satellite > 0 ? 0.3f : 1.6f) * smoothstep(12000.0f, 90000.0f, away));
        up = normalize(half3(up.xy * boost, up.z));
        half steep = 1.0h - up.z, rise = half(w.rise), strength = (w.satellite > 0 ? 0.35h : 1.0h) * rise;
        if (w.dark > 0 && w.satellite == 0) {
            // On black there is no shade to draw with, so here the light draws: slopes that look to the sun rise to the grey of the roofs, the steeper the lighter, ice a step more;
            // those that look away stay near the black of the plain, and cliffs stand out on any side.
            half side = dot(up.xy, half2(normalize(w.sun.xy))), ice = saturate((ground.b - ground.r) * 14.0h - 0.2h);
            half lift = (1.0h - exp(-(2.9h * max(0.0h, side + 0.12h * length(up.xy)) + 1.1h * steep))) * mix(0.18h, 0.26h, ice) * strength;
            half3 tint = mix(half3(1.0h), ground / max(0.02h, dot(ground, half3(0.3h, 0.59h, 0.11h))), 0.28h);
            return ground * (1.0h - 0.4h * saturate(-side * 1.6h) * strength) + lift * tint;
        }
        half light = dot(up, half3(w.sun.xyz)) - half(w.sun.z);
        // (the side in the light gets darker with its steepness too, or all of it would be one white)
        half shade = saturate(max(0.0h, -light) * 0.95h + steep * 0.42h) * strength, glow = saturate(light * 1.6h - steep * 0.5h) * strength;
        // (room above the plain for slopes in the light: on a glacier that is all the form there is. What is flat stays all but as on the flat map)
        if (w.dark == 0 && w.satellite == 0) ground *= 1.0h - rise * (0.022h + 0.028h * smoothstep(0.0h, 0.012h, steep));
        half3 cold = w.dark > 0 ? half3(0.36h, 0.365h, 0.375h) : half3(0.6h, 0.61h, 0.62h);
        // (near by it is a wall among houses, not a mountain: lighter, and as grey as they are)
        half house = half(1.0f - smoothstep(600.0f, 4000.0f, away));
        cold = mix(cold, w.dark > 0 ? half3(0.55h) : half3(0.75h, 0.755h, 0.76h), house);
        half3 c = mix(ground, ground * cold, min(1.0h, shade * (w.dark > 0 ? 1.3h : 1.0h)));
        return mix(c, w.dark > 0 ? half3(0.46h, 0.47h, 0.485h) : half3(1.0h), min(0.85h, glow * (w.dark > 0 ? 1.1h : 0.8h) + (w.dark > 0 ? steep * 0.22h * strength : 0.0h)));
    }

    fragment half4 landFragment(LandOut in [[stage_in]], constant World& w [[buffer(0)]], constant Ground& g [[buffer(1)]]\(fragTex)) {
        half3 up = half3(in.lean, sqrt(max(0.0h, 1.0h - dot(in.lean, in.lean))));
        float away = length(in.p);
        half wall = (1.0h - smoothstep(0.34h, 0.72h, up.z)) * half(w.rise);
        float2 dx = dfdx(in.p.xy), dy = dfdy(in.p.xy);
        half4 ground;
        // (sheer rock walls replace the ground picture completely and are never water: skip texture fetch when the whole SIMDgroup is sheer wall)
        if (w.satellite == 0 && simd_all(wall >= 1.0h)) {
            ground = half4(0.0h);
        } else {
            // (the picture is from above: on a wall every line of it would be a stripe from the top to the foot)
            ground = groundPicture(g\(picArgs), in.p.xy, away, dx, dy, 1.0f + 23.0f * float(wall));
        }
        if (w.satellite == 0 && simd_any(wall > 0.0h)) {
            float dzx = dfdx(in.p.z), dzy = dfdy(in.p.z);
            if (wall > 0.0h) {
                half3 rock = w.dark > 0 ? half3(0.165h, 0.168h, 0.172h) : half3(0.955h, 0.958h, 0.962h);
                float pixel = sqrt(max(dot(dx, dx) + dzx * dzx, dot(dy, dy) + dzy * dzy));
                if (pixel < 34.0f * 0.12f) {
                    float3 at = float3(groundMetres(g, in.p), (in.p.z + g.high) / max(0.05f, w.rise));
                    float2 aup = abs(float2(up.xy));
                    float2 to = aup / max(1e-3f, aup.x + aup.y);
                    half strokes = half(rockStrokes(at, saturate((to - 0.25f) * 2.0f), pixel, float(in.fine)));
                    rock *= w.dark > 0 ? 1.0h + 0.22h * strokes : 1.0h - 0.1h * strokes;
                }
                ground.rgb = mix(ground.rgb, rock, wall);
            }
        }
        // (water is level: what rough land there is under it, or how a bank runs out in it, is not to be seen)
        half3 shadedUp = ground.a > 0.0h ? normalize(mix(up, half3(0.0h, 0.0h, 1.0h), ground.a * smoothstep(0.6h, 0.85h, up.z))) : up;
        half3 c = landShaded(w, ground.rgb, shadedUp, away);
        // Water mirrors the sky, the more the flatter one looks at it. It stands still.
        if (ground.a > 0.0h) {
            half look = saturate(half(-in.p.z / away));
            half f = 1.0h - look;
            c = mix(c, half3(w.sky.rgb), ground.a * (w.dark > 0 ? 0.35h : 0.6h) * f * f * f);
        }
        return half4(mix(half3(w.haze.rgb), hazedHalf(w, c, away), groundThere(g, in.p)), 1.0h);
    }
    """
    }
}
