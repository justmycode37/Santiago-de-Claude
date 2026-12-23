import simd

/// Trees on the graphics chip: one small shape, drawn many times. After `WorldShaders.common` and `GroundShader.source`.
nonisolated enum TreeShader {
    /// One tile of trees; the shader has the same.
    struct Grove: BitwiseCopyable {
        /// Metres round the eye of its north-west corner, metres to the east and to the south.
        var place = SIMD4<Float>.zero
        /// Its lowest ground above the eye, how much there is above that, how much of all heights is seen, how far trees are seen.
        var heights = SIMD4<Float>.zero
        /// How much of it has come in, its lowest ground above the sea, and how much there is above that.
        var shown: Float = 0, low: Float = 0, range: Float = 0, pad: Float = 0
    }

    /// A round lid: its middle, and one ring round it or two. The shader makes it the half of a ball one sees, or a cone. x and y: the direction, z: how far out,
    /// w: 0, or 1 … 2 for the stem, from its foot up.
    static func shape(sides: Int, isNear: Bool) -> (points: [SIMD4<Float>], triangles: [UInt16]) {
        var points: [SIMD4<Float>] = [SIMD4(1, 0, 0, 0)], triangles: [UInt16] = []
        // (as large as the circle it stands for)
        let wide = (2 * .pi / Float(sides) / sin(2 * .pi / Float(sides))).squareRoot(), rings: [Float] = isNear ? [0.62, 1] : [1]
        for r in rings { for s in 0..<sides { let a = Float(s) / Float(sides) * 2 * .pi; points.append(SIMD4(cos(a), sin(a), r == 1 ? wide : r, 0)) } }
        func at(_ r: Int, _ s: Int) -> UInt16 { UInt16(1 + r * sides + s % sides) }
        for s in 0..<sides {
            triangles += [0, at(0, s), at(0, s + 1)]
            if isNear { triangles += [at(0, s), at(1, s), at(1, s + 1), at(0, s), at(1, s + 1), at(0, s + 1)] }
        }
        if isNear {
            let from = points.count
            for s in 0..<4 { let a = Float(s) / 4 * 2 * .pi; points += [SIMD4(cos(a), sin(a), 1, 1), SIMD4(cos(a), sin(a), 1, 2)] }
            for s in 0..<4 { let (a, b) = (UInt16(from + s * 2), UInt16(from + (s + 1) % 4 * 2)); triangles += [a, b, a + 1, b, b + 1, a + 1] }
        }
        return (points, triangles)
    }

    static let source = """
    struct Tree { ushort x, y, ground; uchar tall, seed; };
    struct Grove { float4 place, heights; float shown, low, range, pad; };
    static_assert(sizeof(Tree) == \(MemoryLayout<TreeFile.Tree>.stride) && sizeof(Grove) == \(MemoryLayout<Grove>.stride), "as in Swift");
    struct TreeOut { float4 at [[position]]; float3 p; float3 colour; };

    vertex TreeOut treeVertex(uint id [[vertex_id]], uint n [[instance_id]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], const device float4* shape [[buffer(2)]],
                              constant Grove& t [[buffer(3)]], const device Tree* trees [[buffer(4)]], texture2d_array<float> pages [[texture(0)]]) {
        const device Tree& tree = trees[n];
        float4 s = shape[id];
        float chance = float(tree.seed) / 255, other = fract(chance * 37.7), third = fract(chance * 91.3), up = float(tree.ground) / 65535;
        float3 foot = float3(t.place.x + float(tree.x) / 65535 * t.place.z, t.place.y - float(tree.y) / 65535 * t.place.w, t.heights.x + up * t.heights.y);
        float away = length(foot), reach = t.heights.w, far = away / reach;
        TreeOut o;
        // (seen from 0.3 to all of the way, by chance; and there it grows over a tenth of it)
        float grown = saturate((0.3 + 0.7 * chance - far) * 10);
        grown = grown * grown * (3 - 2 * grown) * t.shown;
        if (grown <= 0) { o.at = float4(0, 0, -1, 1); o.p = 0; o.colour = 0; return o; }
        float height = float(tree.tall) / 4 * grown;
        // The higher up, the more of them are firs, and so are the tallest.
        bool isFir = other < 0.15 + 0.75 * smoothstep(600.0, 1500.0, t.low + up * t.range) || float(tree.tall) / 4 > 30;
        // (where only some of them are left the crowns are wider: a wood stays closed)
        float fill = min(1.5, rsqrt(max(0.3, 1 - max(0.0, far - 0.3) / 0.7)));
        float broad = min(isFir ? 5.5 : 8.0, height * (isFir ? 0.21 : 0.36)) * (0.88 + 0.24 * third) * fill;
        float from = isFir ? 0.1 : 0.16;
        float3 p, n3;
        float low = 1;
        if (s.w > 0) {
            float thick = clamp(height * 0.022, 0.12, 0.5) * grown;
            p = foot + float3(s.xy * thick, s.w > 1 ? height * (from + 0.1) * t.heights.z : -1.0);
            n3 = float3(s.xy, 0);
            low = 0.72;
        } else if (isFir) {
            float r = min(s.z, 1.0);
            p = foot + float3(s.xy * s.z * broad, height * (1 - (1 - from) * pow(r, 1.2)) * t.heights.z);
            n3 = normalize(float3(s.xy * r, 0.12 + 0.35 * broad / height + 0.6 * (1 - r)));
            low = mix(1.0, 0.84, r);
        } else {
            // The half of the ball that one sees: a lid that always looks at the eye.
            float3 size = float3(broad, broad, max(0.01, height * (1 - from) / 2 * t.heights.z)), middle = foot + float3(0, 0, height * (1 + from) / 2 * t.heights.z);
            float3 look = normalize(-middle / size), side = normalize(cross(look, abs(look.z) < 0.9 ? float3(0, 0, 1) : float3(1, 0, 0))), top = cross(side, look);
            float r = min(s.z, 1.0);
            float3 q = look * sqrt(max(0.0, 1 - r * r)) + (side * s.x + top * s.y) * s.z;
            p = middle + q * size;
            n3 = normalize(q / size);
            low = mix(0.82, 1.0, saturate(q.z * 0.6 + 0.5));
        }
        float light = dot(n3, w.sun.xyz) * 0.5 + 0.5;
        float3 tone;
        if (w.satellite > 0) {
            // The photo has the tree from above: its own colour, a little less so by chance.
            tone = groundAt(g, pages, foot, 1.5) * (0.92 + 0.2 * third) + 0.02;
        } else {
            tone = (w.dark > 0 ? float3(0.185, 0.205, 0.19) : float3(0.875, 0.90, 0.86)) * (0.97 + 0.06 * third);
        }
        o.p = p;
        o.at = clipOf(w, p);
        o.colour = tone * mix(0.76, 1.05, light) * low;
        return o;
    }

    fragment float4 treeFragment(TreeOut in [[stage_in]], constant World& w [[buffer(0)]]) { return float4(hazed(w, in.colour, in.p), 1); }
    """
}
