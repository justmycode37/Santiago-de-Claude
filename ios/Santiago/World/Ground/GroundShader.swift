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
        var pad = SIMD3<Float>.zero
        /// Where the land ends: west, south, east and north, metres from the eye.
        var ends = SIMD4<Float>.zero
    }

    static let source = """
    struct GroundLevel { int2 corner; float2 eye; float scale, pad; };
    struct Ground { float4 plain; float near; float3 pad; float4 ends; GroundLevel levels[\(GroundPages.levels)]; uint table[\(GroundPages.levels * GroundPages.window * GroundPages.window)]; };

    // One page's picture at a point: `cell` is the page in the table of its level.
    inline float3 groundPage(const device Ground& g, texture2d_array<float> pages, uint entry, int l, int2 cell, float2 p, float2 dx, float2 dy) {
        constexpr sampler s(filter::linear, mip_filter::linear, max_anisotropy(8), address::clamp_to_edge);
        const device GroundLevel& v = g.levels[l];
        float2 f = clamp(v.eye + float2(p.x, -p.y) * v.scale - float2(cell), -0.01, 1.01);
        float k = v.scale * \(Float(GroundPages.side) / Float(GroundPages.full));
        return pages.sample(s, (f * \(GroundPages.side).0 + \(GroundPages.margin).0) / \(GroundPages.full).0, (entry & 0xff) - 1, gradient2d(float2(dx.x, -dx.y) * k, float2(dy.x, -dy.y) * k)).rgb;
    }

    // How much of the land is still seen, towards where it ends: 1 inside.
    inline float groundThere(const device Ground& g, float3 p) {
        float2 in = min(p.xy - g.ends.xy, g.ends.zw - p.xy);
        return smoothstep(500.0, 22000.0, min(in.x, in.y));
    }

    // The ground's colour at a point, metres round the eye. Only in a fragment shader.
    inline float3 groundColour(const device Ground& g, texture2d_array<float> pages, float3 p) {
        float2 dx = dfdx(p.xy), dy = dfdy(p.xy);
        if (g.near <= 0) return g.plain.rgb;
        const int side = \(GroundPages.window), first = \(GroundPages.first);
        // (one finer than wanted: what is not there has the one above it, so this is the finest there is)
        int l = clamp(int(ceil(log2(g.near / max(1.0, length(p))))) + 1, 0, \(GroundPages.levels - 1));
        int2 cell = 0;
        for (; l >= 0; l--) {
            cell = int2(floor(g.levels[l].eye + float2(p.x, -p.y) * g.levels[l].scale));
            if (all(cell >= 0) && all(cell < side)) break;
        }
        if (l < 0) return g.plain.rgb;
        uint e = g.table[(l * side + cell.y) * side + cell.x];
        if (e == 0) return g.plain.rgb;
        int real = int(e >> 8 & 0xff) - first;
        cell = ((g.levels[l].corner + cell) >> (l - real)) - g.levels[real].corner;
        float3 c = groundPage(g, pages, e, real, cell, p.xy, dx, dy);
        uint shown = e >> 16;
        if (shown >= 255) return c;
        // (still coming in: over what is above it)
        float3 below = g.plain.rgb;
        if (real > 0) {
            int2 up = ((g.levels[real].corner + cell) >> 1) - g.levels[real - 1].corner;
            uint b = all(up >= 0) && all(up < side) ? g.table[((real - 1) * side + up.y) * side + up.x] : 0;
            if (b != 0) {
                int r = int(b >> 8 & 0xff) - first;
                below = groundPage(g, pages, b, r, ((g.levels[real - 1].corner + up) >> (real - 1 - r)) - g.levels[r].corner, p.xy, dx, dy);
            }
        }
        return mix(below, c, float(shown) / 255);
    }
    """
}
