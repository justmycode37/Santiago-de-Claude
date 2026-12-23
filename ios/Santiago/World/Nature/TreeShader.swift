import simd

/// Trees on the graphics chip: one small shape, drawn many times. After `WorldShaders.common` and `GroundShader.source`.
nonisolated enum TreeShader {
    /// One tile of trees; the shader has the same.
    struct Grove: BitwiseCopyable {
        /// Metres round the eye of its north-west corner, metres to the east and to the south.
        var place = SIMD4<Float>.zero
        /// Its lowest ground above the eye, how much there is above that, how much of all heights is seen, how far trees are seen.
        var heights = SIMD4<Float>.zero
        /// How much of it has come in.
        var shown: Float = 0
        var pad = SIMD3<Float>.zero
    }

    /// A crown from the foot to the top, height 1: x and y round the middle and z up, each −1…1 of the width; w: how much it is in the shade of what is above it.
    /// The shader gives it a width and bends it into a round or a pointed tree.
    static func shapes(sides: Int, rings: Int) -> (points: [SIMD4<Float>], triangles: [UInt16]) {
        var points: [SIMD4<Float>] = [SIMD4(0, 0, 0, 0)], triangles: [UInt16] = []
        for r in 1...rings {
            let t = Float(r) / Float(rings + 1)
            for s in 0..<sides {
                let a = (Float(s) + Float(r % 2) * 0.5) / Float(sides) * 2 * .pi
                points.append(SIMD4(cos(a), sin(a), t, 1))
            }
        }
        points.append(SIMD4(0, 0, 1, 0))
        func at(_ r: Int, _ s: Int) -> UInt16 { UInt16(1 + (r - 1) * sides + s % sides) }
        for s in 0..<sides {
            triangles += [0, at(1, s + 1), at(1, s)]
            for r in 1..<rings {
                // (each ring is turned by half a side)
                let k = r % 2
                triangles += [at(r, s), at(r, s + 1), at(r + 1, s + k)]
                triangles += [at(r, s + 1), at(r + 1, s + 1 + k), at(r + 1, s + k)]
            }
            triangles += [at(rings, s), at(rings, s + 1), UInt16(points.count - 1)]
        }
        return (points, triangles)
    }

    static let source = """
    struct Tree { ushort x, y, ground; uchar tall, seed; };
    struct Grove { float4 place, heights; float shown; float3 pad; };
    static_assert(sizeof(Tree) == \(MemoryLayout<TreeFile.Tree>.stride) && sizeof(Grove) == \(MemoryLayout<Grove>.stride), "as in Swift");
    struct TreeOut { float4 at [[position]]; float3 p; float3 colour; };

    vertex TreeOut treeVertex(uint id [[vertex_id]], uint n [[instance_id]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], const device float4* shape [[buffer(2)]],
                              constant Grove& t [[buffer(3)]], const device Tree* trees [[buffer(4)]], texture2d_array<float> pages [[texture(0)]]) {
        const device Tree& tree = trees[n];
        float4 s = shape[id];
        float chance = float(tree.seed) / 255, other = fract(chance * 37.7);
        float3 foot = float3(t.place.x + float(tree.x) / 65535 * t.place.z, t.place.y - float(tree.y) / 65535 * t.place.w, t.heights.x + float(tree.ground) / 65535 * t.heights.y);
        float away = length(foot), reach = t.heights.w;
        // (seen from 0.3 to all of the way, by chance; and there it grows over a tenth of it)
        float grown = saturate((reach * (0.3 + 0.7 * chance) - away) / (reach * 0.1));
        grown = grown * grown * (3 - 2 * grown) * t.shown;
        float height = float(tree.tall) / 4;
        // High up, and some elsewhere, they are firs: pointed and slim. The others are round.
        bool isFir = other < 0.35 || height > 24;
        float z = s.z, wide = isFir ? (1 - z) * 0.98 + 0.02 : sin(min(1.0, z * 1.02) * 3.14159);
        float broad = min(6.5, height * (isFir ? 0.17 : 0.24)) * (0.85 + 0.3 * other);
        float start = isFir ? 0.1 : 0.18;
        float turn = chance * 40, c = cos(turn), d = sin(turn);
        float2 side = float2(s.x * c - s.y * d, s.x * d + s.y * c) * s.w;
        float lift = s.w > 0 || z > 0.5 ? start + (1 - start) * z : start * 0.6;
        float3 p = foot + float3(side * wide * broad, lift * height * t.heights.z) * grown;
        // (near enough the way out of the crown)
        float3 up = normalize(float3(side, (isFir ? 0.45 : (z - 0.45) * 1.7) + 0.001));
        float light = dot(up, w.sun.xyz) * 0.5 + 0.5;
        float shade = mix(0.72, 1.06, light) * mix(0.82, 1.0, z);
        float3 tone;
        if (w.satellite > 0) {
            // The photo has the tree from above: its own colour, a little less so by chance.
            tone = groundAt(g, pages, foot, 1.5) * (0.92 + 0.2 * other) + 0.02;
        } else {
            tone = w.dark > 0 ? float3(0.165, 0.19, 0.17) : float3(0.815, 0.85, 0.80);
            tone *= 0.96 + 0.08 * other;
        }
        TreeOut o;
        o.p = p;
        o.at = grown <= 0 ? float4(0, 0, -1, 1) : clipOf(w, p);
        o.colour = tone * shade;
        return o;
    }

    fragment float4 treeFragment(TreeOut in [[stage_in]], constant World& w [[buffer(0)]]) { return float4(hazed(w, in.colour, in.p), 1); }
    """
}
