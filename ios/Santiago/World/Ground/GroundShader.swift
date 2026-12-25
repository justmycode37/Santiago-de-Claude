import Metal
import simd

/// The picture of the ground on the graphics chip, for all that lies on it: land and roofs. Put `source` in front of a part's own shaders; the textures
/// and the buffer are bound by `WorldGround.bind`. `GroundPicture` fills it.
nonisolated enum GroundShader {
    struct Level: BitwiseCopyable {
        /// The page in the north-west of the table's part, on the whole earth.
        var corner = SIMD2<Int32>.zero
        /// Pages from there to the eye, and pages a metre.
        var eye = SIMD2<Float>.zero
        var scale: Float = 0, pad: Float = 0
    }
    struct Head: BitwiseCopyable {
        /// The colour where there is no picture.
        var plain = SIMD4<Float>(repeating: 1)
        /// Metres within which the coarsest level is wanted sharper; 0: there are no pictures.
        var near: Float = 0
        /// The finest level of a page there is, counted from the coarsest.
        var finest: Int32 = 0
        /// How high above the sea the eye is, as much of it as is seen of all heights.
        var high: Float = 0
        /// The finest level there are pictures of, counted likewise.
        var most: Int32 = 0
        /// Where the land ends: west, south, east and north, metres from the eye.
        var ends = SIMD4<Float>.zero
        /// `FlatView.seen`, column by column; the first one's w: 1 where there is a picture of the flat map, else 0; the second's: 1 if it is better than coarse pages.
        var sight = (SIMD4<Float>.zero, SIMD4<Float>.zero, SIMD4<Float>.zero)
    }

    static let source = """
    struct GroundLevel { int2 corner; float2 eye; float scale, pad; };
    struct Ground { float4 plain; float near; int finest; float high; int most; float4 ends, sight[3]; GroundLevel levels[\(GroundPages.levels)]; uint table[\(GroundPages.levels * GroundPages.window * GroundPages.window)]; };

    static_assert(sizeof(GroundLevel) == \(MemoryLayout<Level>.stride), "as in Swift");
    static_assert(sizeof(Ground) == \(MemoryLayout<Head>.stride + GroundPages.levels * (MemoryLayout<Level>.stride + GroundPages.window * GroundPages.window * 4)), "as in Swift");

    // One page's picture at a point: `cell` is the page in the table of its level.
    inline float4 groundPage(const device Ground& g, texture2d_array<float> pages, uint entry, int l, int2 cell, float2 p, float2 dx, float2 dy) {
        constexpr sampler s(filter::linear, mip_filter::linear, max_anisotropy(8), address::clamp_to_edge);
        const device GroundLevel& v = g.levels[l];
        float2 f = clamp(v.eye + float2(p.x, -p.y) * v.scale - float2(cell), -0.01, 1.01);
        float k = v.scale * \(Float(GroundPages.side) / Float(GroundPages.full));
        return pages.sample(s, (f * \(GroundPages.side).0 + \(GroundPages.margin).0) / \(GroundPages.full).0, (entry & 0xff) - 1, gradient2d(float2(dx.x, -dx.y) * k, float2(dy.x, -dy.y) * k));
    }

    // Metres to the east and to the north from a place that stays, to some millimetres; true for the middle of the country. For patterns that must not swim.
    inline float2 groundMetres(const device Ground& g, float3 p) {
        const int l = \(14 - GroundPages.first);
        float2 f = float2(g.levels[l].corner & 63) + g.levels[l].eye + float2(p.x, -p.y) * g.levels[l].scale;
        return float2(f.x, -f.y) * 1673;
    }

    // How much of the land is still seen, towards where it ends: 1 inside.
    inline float groundThere(const device Ground& g, float3 p) {
        float2 in = min(p.xy - g.ends.xy, g.ends.zw - p.xy);
        return smoothstep(500.0, 22000.0, min(in.x, in.y));
    }

    // Which page has the picture at a point, or the best there is: its entry, level and place in the table, and whether it is as fine as it should be. False: none.
    inline bool groundLook(const device Ground& g, float3 p, thread uint& entry, thread int& level, thread int2& cell, thread bool& isFine) {
        isFine = false;
        if (g.near <= 0) return false;
        const int side = \(GroundPages.window), first = \(GroundPages.first);
        // (one finer than wanted: what is not there has the one above it, so this is the finest there is)
        int wanted = int(ceil(log2(g.near / max(1.0, length(p)))));
        int l = clamp(wanted + 1, 0, g.finest);
        int2 c = 0;
        for (; l >= 0; l--) {
            c = int2(floor(g.levels[l].eye + float2(p.x, -p.y) * g.levels[l].scale));
            if (all(c >= 0) && all(c < side)) break;
        }
        if (l < 0) return false;
        entry = g.table[(l * side + c.y) * side + c.x];
        if (entry == 0) return false;
        level = int(entry >> 8 & 0xff) - first;
        isFine = level >= min(wanted, g.most);
        cell = ((g.levels[l].corner + c) >> (l - level)) - g.levels[level].corner;
        return true;
    }

    // Where the flat map's picture has a point, 0…1; z: how much of it counts there, less and less to its edge.
    inline float3 groundSight(const device Ground& g, float3 p) {
        float3 q = g.sight[0].xyz * p.x + g.sight[1].xyz * p.y + g.sight[2].xyz;
        float2 at = q.xy / max(q.z, 1e-3), in = min(at, 1 - at);
        return float3(at, g.sight[0].w > 0 && q.z > 0 ? smoothstep(0.0, 0.02, min(in.x, in.y)) : 0);
    }
    // Whether the place lies before that camera: beside the picture its colours go on (`groundFlat`), for land that is higher or lower than the flat map comes from there into view.
    inline bool groundBeside(const device Ground& g, float3 p) { return g.sight[0].w > 0 && dot(float3(g.sight[0].z, g.sight[1].z, g.sight[2].z), float3(p.xy, 1)) > 0; }

    // The flat map's picture at a place of it, or beside it: there it is turned back at the edge, and softer the further out, so that its colours go on without a seam and nothing
    // looks like a place it is not. (Held at the edge, each of its points would be drawn out into a line.)
    inline float groundPast(texture2d<float> sight, float2 at) {
        float2 past = abs(at - saturate(at)) * float2(sight.get_width(), sight.get_height());
        return max(past.x, past.y) * 0.35;
    }
    inline float3 groundFlat(texture2d<float> sight, float2 at, float2 dx, float2 dy) {
        constexpr sampler s(filter::linear, mip_filter::linear, max_anisotropy(4), address::mirrored_repeat);
        float2 size = float2(sight.get_width(), sight.get_height());
        float wide = groundPast(sight, at);
        // (each on its own: on tilted land one is some times as long as the other, and both widened at once would be a seam where the softness begins)
        float a = length(dx * size), b = length(dy * size);
        if (a < wide) dx = a > 0 ? dx * (wide / a) : float2(wide / size.x, 0);
        if (b < wide) dy = b > 0 ? dy * (wide / b) : float2(0, wide / size.y);
        return sight.sample(s, at, gradient2d(dx, dy)).rgb;
    }
    inline float3 groundFlat(texture2d<float> sight, float2 at, float soft) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::mirrored_repeat);
        return sight.sample(s, at, level(max(soft, log2(max(1.0, groundPast(sight, at)))))).rgb;
    }

    // The ground's picture at a point, metres round the eye; w: how much of it is water. Only in a fragment shader.
    // sight: what the flat map shows, wherever there is no picture yet that is fine enough.
    // soft: 1, or how many times as much of the picture goes into a pixel: on a wall every line of it would be a stripe from the top to the bottom.
    inline float4 groundPicture(const device Ground& g, texture2d_array<float> pages, texture2d<float> sight, float3 p, float soft = 1) {
        float2 dx = dfdx(p.xy), dy = dfdy(p.xy);
        if (soft > 1) { float d = max(length(dx), length(dy)) * soft; dx = float2(d, 0); dy = float2(0, d); }
        bool hasSight = g.sight[0].w > 0;
        float3 flat = hasSight ? groundSight(g, p) : float3(0);
        float2 fx = hasSight ? dfdx(flat.xy) * soft : float2(0), fy = hasSight ? dfdy(flat.xy) * soft : float2(0);
        uint e; int l; int2 cell; bool isFine;
        float4 map = (hasSight && groundBeside(g, p)) ? float4(groundFlat(sight, flat.xy, fx, fy), 0) : float4(g.plain.rgb, 0), c = map, out = map;
        float shown = 0;
        if (groundLook(g, p, e, l, cell, isFine)) {
            flat.z *= g.sight[1].w;
            c = out = groundPage(g, pages, e, l, cell, p.xy, dx, dy);
            shown = float(e >> 16) / 255;
            if (shown >= 1 && (isFine || flat.z <= 0)) return c;
            if (shown < 1) {
                // (still coming in: over what is above it)
                const int side = \(GroundPages.window);
                float4 below = map;
                if (l > 0) {
                    int2 up = ((g.levels[l].corner + cell) >> 1) - g.levels[l - 1].corner;
                    uint b = all(up >= 0) && all(up < side) ? g.table[((l - 1) * side + up.y) * side + up.x] : 0;
                    if (b != 0) {
                        int r = int(b >> 8 & 0xff) - \(GroundPages.first);
                        below = groundPage(g, pages, b, r, ((g.levels[l - 1].corner + up) >> (l - 1 - r)) - g.levels[r].corner, p.xy, dx, dy);
                    }
                }
                out = mix(below, c, shown);
            }
        }
        if (flat.z <= 0) return out;
        return mix(out, isFine ? mix(map, c, shown) : map, flat.z);
    }

    // Fast constant-cache + r32Uint table-texture path for `LandShader` (skips FlatSight math when `g.sight[0].w == 0`).
    inline float2 groundMetresFast(constant Ground& g, float3 p) {
        const int l = \(14 - GroundPages.first);
        float2 f = float2(g.levels[l].corner & 63) + g.levels[l].eye + float2(p.x, -p.y) * g.levels[l].scale;
        return float2(f.x, -f.y) * 1673.0f;
    }
    inline float groundThereFast(constant Ground& g, float3 p) {
        float2 in = min(p.xy - g.ends.xy, g.ends.zw - p.xy);
        return smoothstep(500.0f, 22000.0f, min(in.x, in.y));
    }
    inline half4 groundPageFast(constant Ground& g, texture2d_array<half> pages, uint entry, int l, int2 cell, float2 p, float2 dx, float2 dy) {
        constexpr sampler s(filter::linear, mip_filter::linear, max_anisotropy(8), address::clamp_to_edge);
        constant GroundLevel& v = g.levels[l];
        float2 f = clamp(v.eye + float2(p.x, -p.y) * v.scale - float2(cell), -0.01f, 1.01f);
        float k = v.scale * \(Float(GroundPages.side) / Float(GroundPages.full));
        return pages.sample(s, (f * \(GroundPages.side).0f + \(GroundPages.margin).0f) / \(GroundPages.full).0f, (entry & 0xff) - 1, gradient2d(float2(dx.x, -dx.y) * k, float2(dy.x, -dy.y) * k));
    }
    inline bool groundLookFast(constant Ground& g, texture2d_array<uint> tableTex, float2 pxy, float away, thread uint& entry, thread int& level, thread int2& cell, thread bool& isFine) {
        isFine = false;
        if (g.near <= 0.0f) return false;
        const int side = \(GroundPages.window), first = \(GroundPages.first);
        int wanted = int(ceil(log2(g.near / max(1.0f, away))));
        int l = clamp(wanted + 1, 0, g.finest);
        int2 c = 0;
        for (; l >= 0; l--) {
            c = int2(floor(g.levels[l].eye + float2(pxy.x, -pxy.y) * g.levels[l].scale));
            if (all(c >= 0) && all(c < side)) break;
        }
        if (l < 0) return false;
        entry = tableTex.read(uint2(c), l).x;
        if (entry == 0) return false;
        level = int(entry >> 8 & 0xff) - first;
        isFine = level >= min(wanted, g.most);
        cell = ((g.levels[l].corner + c) >> (l - level)) - g.levels[level].corner;
        return true;
    }
    inline half4 groundPictureFast(constant Ground& g, texture2d_array<half> pages, texture2d<float> sight, texture2d_array<uint> tableTex, float3 p, float away, float2 dx, float2 dy, float soft) {
        if (soft > 1.0f) { float d = max(length(dx), length(dy)) * soft; dx = float2(d, 0.0f); dy = float2(0.0f, d); }
        bool hasSight = g.sight[0].w > 0.0f;
        float3 flat = float3(0.0f);
        half4 map = half4(half3(g.plain.rgb), 0.0h);
        if (hasSight) {
            float3 q = g.sight[0].xyz * p.x + g.sight[1].xyz * p.y + g.sight[2].xyz;
            float2 at = q.xy / max(q.z, 1e-3f), in = min(at, 1.0f - at);
            flat = float3(at, q.z > 0.0f ? smoothstep(0.0f, 0.02f, min(in.x, in.y)) : 0.0f);
            float2 fx = dfdx(at) * soft, fy = dfdy(at) * soft;
            if (dot(float3(g.sight[0].z, g.sight[1].z, g.sight[2].z), float3(p.xy, 1.0f)) > 0.0f) {
                map = half4(half3(groundFlat(sight, at, fx, fy)), 0.0h);
            }
        }
        half4 c = map, out = map;
        half shown = 0.0h;
        uint e; int l; int2 cell; bool isFine;
        if (groundLookFast(g, tableTex, p.xy, away, e, l, cell, isFine)) {
            flat.z *= g.sight[1].w;
            c = out = groundPageFast(g, pages, e, l, cell, p.xy, dx, dy);
            shown = half(float(e >> 16) * (1.0f / 255.0f));
            if (shown >= 1.0h && (isFine || flat.z <= 0.0f)) return c;
            if (shown < 1.0h) {
                const int side = \(GroundPages.window);
                half4 below = map;
                if (l > 0) {
                    int2 up = ((g.levels[l].corner + cell) >> 1) - g.levels[l - 1].corner;
                    uint b = (all(up >= 0) && all(up < side)) ? tableTex.read(uint2(up), l - 1).x : 0;
                    if (b != 0) {
                        int r = int(b >> 8 & 0xff) - \(GroundPages.first);
                        below = groundPageFast(g, pages, b, r, ((g.levels[l - 1].corner + up) >> (l - 1 - r)) - g.levels[r].corner, p.xy, dx, dy);
                    }
                }
                out = mix(below, c, shown);
            }
        }
        if (flat.z <= 0.0f) return out;
        return mix(out, isFine ? mix(map, c, shown) : map, half(flat.z));
    }

    // The ground's colour at a point: for roofs. Only in a fragment shader.
    inline float3 groundColour(const device Ground& g, texture2d_array<float> pages, texture2d<float> sight, float3 p) { return groundPicture(g, pages, sight, p).rgb; }

    // The same for a vertex shader, for one colour of something small: `soft` is the page's smaller picture that is taken, 0…3.
    inline float3 groundAt(const device Ground& g, texture2d_array<float> pages, texture2d<float> sight, float3 p, float soft) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
        uint e; int l; int2 cell; bool isFine;
        bool isThere = groundLook(g, p, e, l, cell, isFine);
        float3 flat = groundSight(g, p);
        if (!isThere) return groundBeside(g, p) ? groundFlat(sight, flat.xy, soft) : g.plain.rgb;
        float2 f = clamp(g.levels[l].eye + float2(p.x, -p.y) * g.levels[l].scale - float2(cell), 0.0, 1.0);
        float3 c = pages.sample(s, (f * \(GroundPages.side).0 + \(GroundPages.margin).0) / \(GroundPages.full).0, (e & 0xff) - 1, level(soft)).rgb;
        flat.z *= g.sight[1].w;
        return isFine || flat.z <= 0 ? c : mix(c, groundFlat(sight, flat.xy, soft), flat.z);
    }
    """
}
