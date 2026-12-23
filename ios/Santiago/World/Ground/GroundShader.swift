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
        var high: Float = 0, pad: Float = 0
        /// Where the land ends: west, south, east and north, metres from the eye.
        var ends = SIMD4<Float>.zero
        /// Metal 3 GPU resource IDs of the ground pages array and page-lookup table (used when drawing via indirect command buffers).
        var pages = MTLResourceID(), table = MTLResourceID()
    }

    static var source: String { source(bindless: false) }

    static func source(bindless: Bool) -> String {
        let texFields = bindless ? "texture2d_array<half> pages; texture2d_array<uint> groundTable;" : "uint64_t pagesPad, tablePad;"
        let texParams = bindless ? "" : ", texture2d_array<half> pages, texture2d_array<uint> groundTable"
        let texTableParam = bindless ? "" : ", texture2d_array<uint> groundTable"
        let texArgs = bindless ? "" : ", pages, groundTable"
        let texTableArg = bindless ? "" : ", groundTable"
        let pagesRef = bindless ? "g.pages" : "pages"
        let tableRef = bindless ? "g.groundTable" : "groundTable"
        return """
    struct GroundLevel { int2 corner; float2 eye; float scale, pad; };
    struct Ground { float4 plain; float near; int finest; float high, pad; float4 ends; \(texFields) GroundLevel levels[\(GroundPages.levels)]; };

    static_assert(sizeof(GroundLevel) == \(MemoryLayout<Level>.stride), "as in Swift");
    static_assert(sizeof(Ground) == \(MemoryLayout<Head>.stride + GroundPages.levels * MemoryLayout<Level>.stride), "as in Swift");

    // One page's picture at a point: `cell` is the page in the table of its level.
    inline half4 groundPage(constant Ground& g\(bindless ? "" : ", texture2d_array<half> pages"), uint entry, int l, int2 cell, float2 p, float2 dx, float2 dy) {
        constexpr sampler s(filter::linear, mip_filter::linear, max_anisotropy(8), address::clamp_to_edge);
        constant GroundLevel& v = g.levels[l];
        float2 f = clamp(v.eye + float2(p.x, -p.y) * v.scale - float2(cell), -0.01f, 1.01f);
        float k = v.scale * \(Float(GroundPages.side) / Float(GroundPages.full));
        return \(pagesRef).sample(s, (f * \(GroundPages.side).0f + \(GroundPages.margin).0f) / \(GroundPages.full).0f, (entry & 0xff) - 1, gradient2d(float2(dx.x, -dx.y) * k, float2(dy.x, -dy.y) * k));
    }

    // Metres to the east and to the north from a place that stays, to some millimetres; true for the middle of the country. For patterns that must not swim.
    inline float2 groundMetres(constant Ground& g, float3 p) {
        const int l = \(14 - GroundPages.first);
        float2 f = float2(g.levels[l].corner & 63) + g.levels[l].eye + float2(p.x, -p.y) * g.levels[l].scale;
        return float2(f.x, -f.y) * 1673.0f;
    }

    // How much of the land is still seen, towards where it ends: 1 inside.
    inline half groundThere(constant Ground& g, float3 p) {
        float2 in = min(p.xy - g.ends.xy, g.ends.zw - p.xy);
        return half(smoothstep(500.0f, 22000.0f, min(in.x, in.y)));
    }

    // Which page has the picture at a point, or the best there is: its entry, level and place in the table. False: none.
    inline bool groundLook(constant Ground& g\(texTableParam), float2 xy, float away, thread uint& entry, thread int& level, thread int2& cell) {
        if (g.near <= 0) return false;
        const uint side = \(GroundPages.window);
        const int first = \(GroundPages.first);
        // (one finer than wanted: what is not there has the one above it, so this is the finest there is)
        int l = clamp(int(ceil(log2(g.near / max(1.0f, away)))) + 1, 0, g.finest);
        float2 q = float2(xy.x, -xy.y);
        int2 c = 0;
        for (; l >= 0; l--) {
            c = int2(floor(g.levels[l].eye + q * g.levels[l].scale));
            if (all(uint2(c) < uint2(side))) break;
        }
        if (l < 0) return false;
        entry = \(tableRef).read(uint2(c), uint(l)).r;
        if (entry == 0) return false;
        level = int(entry >> 8 & 0xff) - first;
        cell = ((g.levels[l].corner + c) >> (l - level)) - g.levels[level].corner;
        return true;
    }

    // The ground's picture at a point, metres round the eye; w: how much of it is water. Only in a fragment shader.
    // soft: 1, or how many times as much of the picture goes into a pixel: on a wall every line of it would be a stripe from the top to the bottom.
    inline half4 groundPicture(constant Ground& g\(texParams), float2 pxy, float away, float2 dx, float2 dy, float soft = 1) {
        if (soft > 1) { float d = sqrt(max(dot(dx, dx), dot(dy, dy))) * soft; dx = float2(d, 0); dy = float2(0, d); }
        uint e; int l; int2 cell;
        half4 plain = half4(half3(g.plain.rgb), 0.0h);
        if (!groundLook(g\(texTableArg), pxy, away, e, l, cell)) return plain;
        half4 c = groundPage(g\(bindless ? "" : ", pages"), e, l, cell, pxy, dx, dy);
        uint shown = e >> 16;
        if (shown >= 255) return c;
        // (still coming in: over what is above it)
        const uint side = \(GroundPages.window);
        half4 below = plain;
        if (l > 0) {
            int2 up = ((g.levels[l].corner + cell) >> 1) - g.levels[l - 1].corner;
            uint b = all(uint2(up) < uint2(side)) ? \(tableRef).read(uint2(up), uint(l - 1)).r : 0;
            if (b != 0) {
                int r = int(b >> 8 & 0xff) - \(GroundPages.first);
                below = groundPage(g\(bindless ? "" : ", pages"), b, r, ((g.levels[l - 1].corner + up) >> (l - 1 - r)) - g.levels[r].corner, pxy, dx, dy);
            }
        }
        return mix(below, c, half(shown) / 255.0h);
    }

    inline half4 groundPicture(constant Ground& g\(texParams), float3 p, float soft = 1) {
        return groundPicture(g\(texArgs), p.xy, length(p), dfdx(p.xy), dfdy(p.xy), soft);
    }

    // The ground's colour at a point: for roofs. Only in a fragment shader.
    inline half3 groundColour(constant Ground& g\(texParams), float3 p) { return groundPicture(g\(texArgs), p).rgb; }

    // The same for a vertex shader, for one colour of something small: `soft` is the page's smaller picture that is taken, 0…3.
    inline half3 groundAt(constant Ground& g\(texParams), float3 p, float away, float soft) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
        uint e; int l; int2 cell;
        if (!groundLook(g\(texTableArg), p.xy, away, e, l, cell)) return half3(g.plain.rgb);
        float2 f = clamp(g.levels[l].eye + float2(p.x, -p.y) * g.levels[l].scale - float2(cell), 0.0f, 1.0f);
        return \(pagesRef).sample(s, (f * \(GroundPages.side).0f + \(GroundPages.margin).0f) / \(GroundPages.full).0f, (e & 0xff) - 1, level(soft)).rgb;
    }
    """
    }
}
