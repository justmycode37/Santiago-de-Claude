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
        float part;                // how much of a wall it is a part of
    };
    struct LandPoint { LandOut out; float cut [[clip_distance]] [4]; };

    vertex LandPoint landVertex(uint id [[vertex_id]], constant World& w [[buffer(0)]], constant LandPlace& t [[buffer(2)]], const device LandVertex* points [[buffer(3)]]) {
        const device LandVertex& v = points[id];
        float2 f = float2(v.x & 0x7fff, v.y & 0x7fff) / 32767;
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
        o.fine = v.y & \(LandVertex.masonry) ? -1 : t.morph.w; // (less than 0: no strokes at all)
        o.at = clipOf(w, p - float3(0, 0, w.sink));
        o.lean = mix(float2(v.lean), float2(v.above), m) / 127 * t.heights.z;
        // (`LandMesh.Point.wall`)
        o.part = mix(float((v.lean[0] & 1) * 2 + (v.lean[1] & 1)), float((v.above[0] & 1) * 2 + (v.above[1] & 1)), m) / 3;
        if (t.cut.x < -1.5 || (t.cut.z <= 0 && t.cut.w <= 0)) {
            all.cut[0] = 1;
            all.cut[1] = 1;
            all.cut[2] = 1;
            all.cut[3] = 1;
        } else {
            all.cut[0] = f.x - t.cut.x;
            all.cut[1] = t.cut.z - f.x;
            all.cut[2] = f.y - t.cut.y;
            all.cut[3] = t.cut.w - f.y;
        }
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
    inline float3 landShaded(constant World& w, float3 ground, float3 up, float away) {
        // (from afar slopes look flat, as the light falls on them: it is as if they were steeper, the way maps of small scale are shaded)
        up = normalize(float3(up.xy * (1 + (w.satellite > 0 ? 0.3 : 1.6) * smoothstep(12000.0, 90000.0, away)), up.z));
        float steep = 1 - up.z, strength = (w.satellite > 0 ? 0.35 : 1) * w.rise;
        if (w.dark > 0 && w.satellite == 0) {
            // On black there is no shade to draw with, so here the light draws: slopes that look to the sun rise to the grey of the roofs, the steeper the lighter, ice a step more;
            // those that look away stay near the black of the plain, and cliffs stand out on any side.
            float side = dot(up.xy, normalize(w.sun.xy)), ice = saturate((ground.b - ground.r) * 14 - 0.2);
            float lift = (1 - exp(-(2.9 * max(0.0, side + 0.12 * length(up.xy)) + 1.1 * steep))) * mix(0.18, 0.26, ice) * strength;
            float3 tint = mix(float3(1), ground / max(0.02, dot(ground, float3(0.3, 0.59, 0.11))), 0.28);
            return ground * (1 - 0.4 * saturate(-side * 1.6) * strength) + lift * tint;
        }
        float light = dot(up, w.sun.xyz) - w.sun.z;
        // (the side in the light gets darker with its steepness too, or all of it would be one white)
        float shade = saturate(max(0.0, -light) * 0.95 + steep * 0.42) * strength, glow = saturate(light * 1.6 - steep * 0.5) * strength;
        // (room above the plain for slopes in the light: on a glacier that is all the form there is. What is flat stays all but as on the flat map)
        if (w.dark == 0 && w.satellite == 0) ground *= 1 - w.rise * (0.022 + 0.028 * smoothstep(0.0, 0.012, steep));
        float3 cold = w.dark > 0 ? float3(0.36, 0.365, 0.375) : float3(0.6, 0.61, 0.62);
        // (near by it is a wall among houses, not a mountain: lighter, and as grey as they are)
        float house = 1 - smoothstep(600.0, 4000.0, away);
        cold = mix(cold, w.dark > 0 ? float3(0.55) : float3(0.75, 0.755, 0.76), house);
        float3 c = mix(ground, ground * cold, min(1.0, shade * (w.dark > 0 ? 1.3 : 1)));
        return mix(c, w.dark > 0 ? float3(0.46, 0.47, 0.485) : float3(1), min(0.85, glow * (w.dark > 0 ? 1.1 : 0.8) + (w.dark > 0 ? steep * 0.22 * strength : 0)));
    }

    inline float4 landColour(LandOut in, constant World& w, const device Ground& g, texture2d_array<float> pages, texture2d<float> sight) {
        float3 up = float3(in.lean, sqrt(max(0.0, 1 - dot(in.lean, in.lean))));
        float away = length(in.p), near = 1 - smoothstep(400.0, 900.0, away), wall = (1 - smoothstep(0.34, 0.72, up.z)) * w.rise;
        // (at the top and the foot of a wall `lean` is half that of the flat land beside it, and a kerb there ran down the wall in zigzags: near by it also counts what the land's points say is a wall. Of that only what is steep,
        // or the street above it would have a rim, but ledges in the middle of a wall too. Not on a tile's skirt, which has the ground's colour to hide a gap)
        float3 face = cross(dfdx(in.p), dfdy(in.p));
        float edge = w.satellite > 0 || in.skirt > 1e-4 || in.part <= 0 ? 0
            : near * smoothstep(0.0, 0.6, in.part) * max(1 - smoothstep(0.8, 0.97, abs(face.z) / max(1e-12, length(face))), smoothstep(0.8, 1.0, in.part)) * w.rise;
        // (the picture is from above: on a wall every line of it would be a stripe from the top to the foot)
        float4 ground = groundPicture(g, pages, sight, in.p, 1 + 23 * max(wall, edge));
        if (w.bareCliffs > 0) {
            // (nor is a line of the map on a lake: what is there is what the middle two of four places round it have)
            float4 a = groundPicture(g, pages, sight, in.p + float3(9, 5, 0)), b = groundPicture(g, pages, sight, in.p + float3(-9, -5, 0)), c = groundPicture(g, pages, sight, in.p + float3(-5, 9, 0)), d = groundPicture(g, pages, sight, in.p + float3(5, -9, 0));
            if (min(min(a.a, b.a), min(c.a, d.a)) > 0.98) ground = (a + b + c + d - max(max(a, b), max(c, d)) - min(min(a, b), min(c, d))) / 2;
            ground.rgb = mix(g.plain.rgb, ground.rgb, max(ground.a, smoothstep(w.bareCliffs - 0.1, w.bareCliffs, up.z)));
        }
        // (a weir is steep, too, and stays water; a wall by the water does not mirror the sky)
        wall = max(wall, edge * (1 - ground.a));
        ground.a *= 1 - wall;
        float pixel = max(length(dfdx(in.p)), length(dfdy(in.p)));
        if (wall > 0 && w.satellite == 0) {
            float3 rock = w.dark > 0 ? float3(0.165, 0.168, 0.172) : float3(0.955, 0.958, 0.962);
            // (a wall by a railway is no rock: near by it has the tone of the ground. In the dark halfway, or a cliff would be as black as the plain)
            rock = mix(rock, g.plain.rgb, w.dark > 0 ? 0.5 * near : near);
            if (pixel < 34 * 0.12 && in.fine >= 0) {
                float3 at = float3(groundMetres(g, in.p), (in.p.z + g.high) / max(0.05, w.rise));
                float2 to = abs(up.xy) / max(1e-3, abs(up.x) + abs(up.y));
                float strokes = rockStrokes(at, saturate((to - 0.25) * 2), pixel, in.fine);
                // (a stroke is metres wide: from so near as a film goes it would be a band)
                if (w.bareCliffs > 0) strokes *= smoothstep(0.1, 0.5, pixel);
                rock = w.dark > 0 ? rock + 0.036 * strokes : rock * (1 - 0.1 * strokes);
            }
            ground.rgb = mix(ground.rgb, rock, wall);
        }
        // (water is level: what rough land there is under it, or how a bank runs out in it, is not to be seen)
        float3 c = landShaded(w, ground.rgb, normalize(mix(up, float3(0, 0, 1), ground.a)), away);
        // Water mirrors the sky, the more the flatter one looks at it. It stands still.
        if (ground.a > 0) {
            float look = saturate(-in.p.z / away);
            c = mix(c, w.sky.rgb, ground.a * (w.dark > 0 ? 0.35 : 0.6) * pow(1 - look, 3.0));
        }
        return float4(mix(w.haze.rgb, hazed(w, c, in.p), groundThere(g, in.p)), 1);
    }
    fragment float4 landFragment(LandOut in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]]) { return landColour(in, w, g, pages, sight); }

    fragment float4 landCut(LandOut in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutAway(w, cut, in.at, in.p)) discard_fragment();
        return landColour(in, w, g, pages, sight);
    }
    """
}
