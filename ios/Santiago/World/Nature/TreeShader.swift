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

    static var source: String { source(bindless: false) }
    static func source(bindless: Bool) -> String {
        let texParams = bindless ? "" : ", texture2d_array<half> pages, texture2d_array<uint> groundTable"
        let texVertParams = bindless ? "" : ", texture2d_array<half> pages [[texture(0)]], texture2d_array<uint> groundTable [[texture(1)]]"
        let texArgs = bindless ? "" : ", pages, groundTable"
        return """
    struct Tree { ushort x, y, foot, before; uchar tall, broad, form, turn, seed, hemmed; packed_char2 lean; };
    struct TreePoint { float4 at, up; };
    struct Grove { float4 place, heights; float shown, settled, slack, shade; uint points, each; uint2 pad; };
    static_assert(sizeof(Tree) == \(MemoryLayout<TreeStand>.stride) && sizeof(Grove) == \(MemoryLayout<Grove>.stride) && sizeof(TreePoint) == \(MemoryLayout<TreeShape.Point>.stride), "as in Swift");
    struct TreeOut { float4 at [[position]]; half3 colour; half3 up; half haze; };

    // Where a tree stands and how large it is just now.
    struct Standing { float3 foot; float height, broad, away, grown; bool isFir, isBush; };
    inline Standing treeStanding(constant Grove& t, const device Tree& tree) {
        Standing o;
        float up = mix(float(tree.before), float(tree.foot), t.settled) * (1.0f / 65535.0f);
        o.foot = float3(t.place.x + float(tree.x) * (1.0f / 65535.0f) * t.place.z, t.place.y - float(tree.y) * (1.0f / 65535.0f) * t.place.w, t.heights.x + up * t.heights.y);
        o.away = length(o.foot);
        float far = o.away / t.heights.w;
        // (seen from 0.3 to all of the way, by chance; and there it grows over a tenth of it)
        float g = saturate((0.3f + 0.7f * float(tree.seed) * (1.0f / 255.0f) - far) * 10.0f);
        o.grown = g * g * (3.0f - 2.0f * g) * t.shown;
        o.isFir = tree.form >= \(TreeShape.firs.lowerBound) && tree.form < \(TreeShape.firs.upperBound);
        o.isBush = tree.form >= \(TreeShape.bushes.lowerBound);
        // (no two are alike: the heights are measured, so they differ less than the crowns, and those only get smaller, or one would grow into a house)
        float2 own = fract(float2(tree.seed, tree.turn) * float2(0.137f, 0.219f));
        o.height = float(tree.tall) * 0.25f * o.grown * (0.96f + 0.08f * own.x);
        // (where only some of them are left the crowns are wider: a wood stays closed)
        o.broad = float(tree.broad) * 0.0625f * o.grown * (0.84f + 0.16f * own.y) * (tree.hemmed > 0 ? 1.0f : min(1.5f, rsqrt(max(0.3f, 1.0f - max(0.0f, far - 0.3f) * (1.0f / 0.7f)))));
        // (from afar the land is drawn coarser: the foot goes that much deeper, so that nothing hovers)
        o.foot.z -= min(3.0f, o.away * t.slack) * t.heights.z;
        return o;
    }

    // One soft, matte tone. Its light comes for each pixel, or the triangles would be seen.
    inline half3 treeTone(constant World& w, constant Ground& g\(texParams), const device Tree& tree, float3 foot, float away, float z) {
        half third = half(fract(float(tree.turn) * 0.37f));
        half3 tone = w.satellite > 0 ? groundAt(g\(texArgs), foot, away, 1.5f) * (0.96h + 0.12h * third) + 0.03h : (w.dark > 0 ? half3(0.215h, 0.235h, 0.215h) : half3(0.862h, 0.888h, 0.848h)) * (0.98h + 0.04h * third);
        return tone * mix(0.94h, 1.0h, smoothstep(0.0h, 0.6h, half(z)));
    }

    vertex TreeOut treeVertex(uint id [[vertex_id]], uint n [[instance_id]], constant World& w [[buffer(0)]], constant Ground& g [[buffer(1)]], const device TreePoint* shape [[buffer(2)]],
                              constant Grove& t [[buffer(3)]], const device Tree* trees [[buffer(4)]]\(texVertParams)) {
        const device Tree& tree = trees[n];
        Standing s = treeStanding(t, tree);
        TreeOut o;
        if (s.grown <= 0) { o.at = float4(NAN); o.colour = 0; o.up = 0; o.haze = 0; return o; }
        const device TreePoint& v = shape[t.points + tree.form * t.each + id];
        float a = float(tree.turn) * (6.28318f / 256.0f), c = cos(a), d = sin(a);
        float2 turned = float2(v.at.x * c - v.at.y * d, v.at.x * d + v.at.y * c), side = float2(v.up.x * c - v.up.y * d, v.up.x * d + v.up.y * c);
        float3 p = s.foot + float3(turned * s.broad, v.at.z * s.height * t.heights.z);
        o.up = half3(normalize(float3(side / s.broad, v.up.z / max(0.01f, s.height * t.heights.z))));
        o.colour = treeTone(w, g\(texArgs), tree, s.foot, s.away, v.at.z) * (v.at.w > 0 ? 0.93h : 1.0h);
        o.haze = hazeFactor(w, length(p));
        o.at = clipOf(w, p);
        return o;
    }

    // Far away: the half of the crown that one sees, a lid that always looks at the eye. It reaches the ground, for the trunk is too small to be seen.
    vertex TreeOut treeFarVertex(uint id [[vertex_id]], uint n [[instance_id]], constant World& w [[buffer(0)]], constant Ground& g [[buffer(1)]],
                                 constant Grove& t [[buffer(3)]], const device Tree* trees [[buffer(4)]]\(texVertParams)) {
        const device Tree& tree = trees[n];
        Standing s = treeStanding(t, tree);
        TreeOut o;
        if (s.grown <= 0) { o.at = float4(NAN); o.colour = 0; o.up = 0; o.haze = 0; return o; }
        float half_ = s.height * t.heights.z * (s.isBush ? 1.0f : 0.5f), from = s.isBush || s.isFir ? 0.0f : 0.08f;
        float3 size = float3(s.broad, s.broad, max(0.01f, half_ * (1.0f - from))), middle = s.foot + float3(0, 0, s.isBush ? 0.0f : half_ * (1.0f + from));
        // (`TreeShape`'s rounded cone: where its two balls are round, its outline is found; the upper one is a little larger, or so few points would make a spike of it)
        if (s.isFir) size.z = max(0.01f, 2.0f * half_ / \(TreeShape.high)f);
        float3 look = normalize(-middle / size), side = normalize(cross(look, abs(look.z) < 0.9f ? float3(0, 0, 1) : float3(1, 0, 0))), top = cross(side, look);
        float a = float(id) * (6.28318f / \(lid).0f);
        float3 q = id == 0 ? look : side * cos(a) + top * sin(a), up = normalize(q / size);
        float z = q.z * 0.5f + 0.5f;
        if (s.isFir) {
            bool tip = q.z > \(TreeShape.cone[0].turn)f;
            float ball = tip ? 0.35f : \(TreeShape.cone[0].foot)f;
            z = tip ? 1.0f - (1.0f - q.z) * ball / \(TreeShape.high)f : (\(TreeShape.low)f + q.z * ball * (q.z < 0 ? 0.5f : 1.0f)) / \(TreeShape.high)f;
            q = float3(q.xy * ball, (z * 2.0f - 1.0f) * \(TreeShape.high / 2)f);
        }
        float3 p = middle + q * size;
        o.up = half3(up);
        o.colour = treeTone(w, g\(texArgs), tree, s.foot, s.away, z);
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
        float2 qv = float2(id & 1, id >> 1) * 2.0f - 1.0f;
        o.q = half2(qv);
        float much = s.grown * (w.satellite > 0 ? 0.16f : w.dark > 0 ? 0.42f : 0.24f) * (1.0f - smoothstep(0.6f, 1.0f, s.away * t.shade));
        o.much = half(much);
        o.nearer = 0;
        if (much <= 0) { o.at = float4(NAN); return o; }
        float2 lean = float2(tree.lean) * (1.0f / 127.0f);
        float steep = rsqrt(max(0.15f, 1.0f - dot(lean, lean)));
        float2 q = qv * s.broad * 1.3f;
        // (the land in the tree's own middle: the foot is taken from the lower side)
        float middle = length(lean) * steep * float(tree.broad) * 0.0625f * (tree.form < \(TreeShape.leafy.upperBound) ? \(TreeStand.side.trunk)f : \(TreeStand.side.cone)f);
        float sunk = min(3.0f, s.away * t.slack);
        float3 p = s.foot + float3(q, (middle + sunk - dot(lean, q) * steep) * t.heights.z);
        // (a little towards the eye, or the land it lies on would hide it)
        p *= 1.0f - min(0.05f, (0.2f + 1.5f * sunk) / max(1.0f, s.away));
        o.at = clipOf(w, p);
        // (land that rises half a metre beside the tree still lies under it)
        o.nearer = min(0.05f, 0.5f / max(1.0f, max(-s.foot.z, s.away * 0.25f)));
        return o;
    }
    // Away from the trunk it is that much nearer to the eye; at the trunk it would climb it.
    fragment Shade treeShadeFragment(ShadeOut in [[stage_in]]) {
        half away = dot(in.q, in.q), r = saturate(1.0h - away);
        return { half4(0, 0, 0, in.much * r * r), in.at.z * (1.0f + in.nearer * float(smoothstep(0.01h, 0.12h, away))) };
    }
    """
    }
}
