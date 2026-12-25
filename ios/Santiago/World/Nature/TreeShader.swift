import simd

/// Trees on the graphics chip: the forms of `TreeShape`, drawn many times. After `WorldShaders.common` and `GroundShader.source`.
nonisolated enum TreeShader {
    /// One tile of trees; the shader has the same.
    struct Grove: BitwiseCopyable {
        /// Metres round the eye of its north-west corner, metres to the east and to the south.
        var place = SIMD4<Float>.zero
        /// Its lowest height above the eye, how much there is above that, how much of all heights is seen, how far trees are seen.
        var heights = SIMD4<Float>.zero
        /// How much of it has come in, how far the feet have gone from where they stood, how far the land may be off for each metre from the eye.
        var shown: Float = 0, settled: Float = 1, slack: Float = 0
        /// 1 / how far there is shade at the foot.
        var shade: Float = 0
        /// Where this fineness has its points, and how many each form has.
        var points: UInt32 = 0, each: UInt32 = 0, pad = SIMD2<UInt32>.zero
    }
    /// Sides of the round lid that is a tree far away.
    static let lid = 12

    static let source = """
    struct Tree { ushort x, y, foot, before; uchar tall, broad, form, turn, seed, hemmed; packed_char2 lean; };
    struct TreePoint { float4 at, up; };
    struct Grove { float4 place, heights; float shown, settled, slack, shade; uint points, each; uint2 pad; };
    static_assert(sizeof(Tree) == \(MemoryLayout<TreeStand>.stride) && sizeof(Grove) == \(MemoryLayout<Grove>.stride) && sizeof(TreePoint) == \(MemoryLayout<TreeShape.Point>.stride), "as in Swift");
    struct TreeOut { float4 at [[position]]; half3 colour; half3 up; half haze; };

    // Where a tree stands and how large it is just now.
    struct Standing { float3 foot; float height, broad, away, grown; bool isFir, isBush; };
    inline Standing treeStanding(constant Grove& t, const device Tree& tree) {
        Standing o;
        float up = mix(float(tree.before), float(tree.foot), t.settled) / 65535;
        o.foot = float3(t.place.x + float(tree.x) / 65535 * t.place.z, t.place.y - float(tree.y) / 65535 * t.place.w, t.heights.x + up * t.heights.y);
        o.away = length(o.foot);
        float far = o.away / t.heights.w;
        // (seen from 0.3 to all of the way, by chance; and there it grows over a tenth of it)
        float g = saturate((0.3 + 0.7 * float(tree.seed) / 255 - far) * 10);
        o.grown = g * g * (3 - 2 * g) * t.shown;
        o.isFir = tree.form >= \(TreeShape.firs.lowerBound) && tree.form < \(TreeShape.firs.upperBound);
        o.isBush = tree.form >= \(TreeShape.bushes.lowerBound);
        // (no two are alike: the heights are measured, so they differ less than the crowns, and those only get smaller, or one would grow into a house)
        float2 own = fract(float2(tree.seed, tree.turn) * float2(0.137, 0.219));
        o.height = float(tree.tall) / 4 * o.grown * (0.96 + 0.08 * own.x);
        // (where only some of them are left the crowns are wider: a wood stays closed)
        o.broad = float(tree.broad) / 16 * o.grown * (0.84 + 0.16 * own.y) * (tree.hemmed > 0 ? 1.0 : min(1.5, rsqrt(max(0.3, 1 - max(0.0, far - 0.3) / 0.7))));
        // (from afar the land is drawn coarser: the foot goes that much deeper, so that nothing hovers)
        o.foot.z -= min(3.0, o.away * t.slack) * t.heights.z;
        return o;
    }

    // One soft, matte tone. Its light comes for each pixel, or the triangles would be seen.
    inline float3 treeTone(constant World& w, const device Ground& g, texture2d_array<float> pages, texture2d<float> sight, const device Tree& tree, float3 foot, float z) {
        float third = fract(float(tree.turn) * 0.37);
        float3 tone = w.satellite > 0 ? groundAt(g, pages, sight, foot, 1.5) * (0.96 + 0.12 * third) + 0.03 : (w.dark > 0 ? float3(0.215, 0.235, 0.215) : float3(0.862, 0.888, 0.848)) * (0.98 + 0.04 * third);
        return tone * mix(0.94, 1.0, smoothstep(0.0, 0.6, z));
    }

    vertex TreeOut treeVertex(uint id [[vertex_id]], uint n [[instance_id]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], const device TreePoint* shape [[buffer(2)]],
                              constant Grove& t [[buffer(3)]], const device Tree* trees [[buffer(4)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]]) {
        const device Tree& tree = trees[n];
        Standing s = treeStanding(t, tree);
        TreeOut o;
        if (s.grown <= 0) { o.at = float4(NAN); o.colour = 0; o.up = 0; o.haze = 0; return o; }
        const device TreePoint& v = shape[t.points + tree.form * t.each + id];
        float a = float(tree.turn) / 256 * 6.28318, c = cos(a), d = sin(a);
        float2 turned = float2(v.at.x * c - v.at.y * d, v.at.x * d + v.at.y * c), side = float2(v.up.x * c - v.up.y * d, v.up.x * d + v.up.y * c);
        float3 p = s.foot + float3(turned * s.broad, v.at.z * s.height * t.heights.z);
        o.up = half3(normalize(float3(side / s.broad, v.up.z / max(0.01, s.height * t.heights.z))));
        o.colour = half3(treeTone(w, g, pages, sight, tree, s.foot, v.at.z) * (v.at.w > 0 ? 0.93 : 1.0));
        o.haze = hazeFactor(w, length(p));
        o.at = clipOf(w, p);
        return o;
    }

    // Far away: the half of the crown that one sees, a lid that always looks at the eye. It reaches the ground, for the trunk is too small to be seen.
    vertex TreeOut treeFarVertex(uint id [[vertex_id]], uint n [[instance_id]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]],
                                 constant Grove& t [[buffer(3)]], const device Tree* trees [[buffer(4)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]]) {
        const device Tree& tree = trees[n];
        Standing s = treeStanding(t, tree);
        TreeOut o;
        if (s.grown <= 0) { o.at = float4(NAN); o.colour = 0; o.up = 0; o.haze = 0; return o; }
        float half_ = s.height * t.heights.z * (s.isBush ? 1.0 : 0.5), from = s.isBush || s.isFir ? 0.0 : 0.08;
        float3 size = float3(s.broad, s.broad, max(0.01, half_ * (1 - from))), middle = s.foot + float3(0, 0, s.isBush ? 0.0 : half_ * (1 + from));
        // (`TreeShape`'s rounded cone: where its two balls are round, its outline is found; the upper one is a little larger, or so few points would make a spike of it)
        if (s.isFir) size.z = max(0.01, 2 * half_ / \(TreeShape.high));
        float3 look = normalize(-middle / size), side = normalize(cross(look, abs(look.z) < 0.9 ? float3(0, 0, 1) : float3(1, 0, 0))), top = cross(side, look);
        float a = float(id) / \(lid) * 6.28318;
        float3 q = id == 0 ? look : side * cos(a) + top * sin(a), up = normalize(q / size);
        float z = q.z * 0.5 + 0.5;
        if (s.isFir) {
            bool tip = q.z > \(TreeShape.cone[0].turn);
            float ball = tip ? 0.35 : \(TreeShape.cone[0].foot);
            z = tip ? 1 - (1 - q.z) * ball / \(TreeShape.high) : (\(TreeShape.low) + q.z * ball * (q.z < 0 ? 0.5 : 1)) / \(TreeShape.high);
            q = float3(q.xy * ball, (z * 2 - 1) * \(TreeShape.high / 2));
        }
        float3 p = middle + q * size;
        o.up = half3(up);
        o.colour = half3(treeTone(w, g, pages, sight, tree, s.foot, z));
        o.haze = hazeFactor(w, length(p));
        o.at = clipOf(w, p);
        return o;
    }

    // Light from above, a little from the sun's side, a gentle darker underside.
    fragment half4 treeFragment(TreeOut in [[stage_in]], constant World& w [[buffer(0)]]) {
        half3 up = normalize(in.up);
        half sun = dot(up, half3(w.sun.xyz)) * 0.5h + 0.5h;
        half light = (w.dark > 0 ? 0.72h : 0.79h) + (w.dark > 0 ? 0.24h : 0.17h) * (up.z * 0.5h + 0.5h) + 0.08h * sun * sun;
        return half4(mix(in.colour * light, half3(w.haze.rgb), in.haze), 1.0h);
    }

    // The soft shade on the ground under a tree: it is what makes it stand.
    struct ShadeOut { float4 at [[position]]; half2 q; half much; float nearer; };
    struct Shade { half4 colour [[color(0)]]; float depth [[depth(greater)]]; };
    vertex ShadeOut treeShadeVertex(uint id [[vertex_id]], uint n [[instance_id]], constant World& w [[buffer(0)]], constant Grove& t [[buffer(3)]], const device Tree* trees [[buffer(4)]]) {
        const device Tree& tree = trees[n];
        Standing s = treeStanding(t, tree);
        ShadeOut o;
        float2 qf = float2(id & 1, id >> 1) * 2.0f - 1.0f;
        o.q = half2(qf);
        o.much = half(s.grown * (w.satellite > 0 ? 0.16f : w.dark > 0 ? 0.42f : 0.24f) * (1.0f - smoothstep(0.6f, 1.0f, s.away * t.shade)));
        o.nearer = 0;
        if (o.much <= 0.0h) { o.at = float4(NAN); return o; }
        float2 lean = float2(tree.lean) / 127;
        float steep = 1 / sqrt(max(0.15, 1 - dot(lean, lean)));
        float2 q = qf * s.broad * 1.3;
        // (the land in the tree's own middle: the foot is taken from the lower side)
        float middle = length(lean) * steep * float(tree.broad) / 16 * (tree.form < \(TreeShape.leafy.upperBound) ? \(TreeStand.side.trunk) : \(TreeStand.side.cone));
        float sunk = min(3.0, s.away * t.slack);
        float3 p = s.foot + float3(q, (middle + sunk - dot(lean, q) * steep) * t.heights.z);
        // (a little towards the eye, or the land it lies on would hide it)
        p *= 1 - min(0.05, (0.2 + 1.5 * sunk) * t.heights.z / max(1.0, s.away));
        o.at = clipOf(w, p);
        // (land that rises half a metre beside the tree still lies under it)
        o.nearer = min(0.05, 0.5 * t.heights.z / max(1.0, max(-s.foot.z, s.away / 4)));
        return o;
    }
    // Away from the trunk it is that much nearer to the eye; at the trunk it would climb it.
    fragment Shade treeShadeFragment(ShadeOut in [[stage_in]]) {
        half away = dot(in.q, in.q), r = saturate(1.0h - away);
        return { half4(0.0h, 0.0h, 0.0h, in.much * r * r), in.at.z * (1.0f + in.nearer * smoothstep(0.01f, 0.12f, float(away))) };
    }
    """
}
