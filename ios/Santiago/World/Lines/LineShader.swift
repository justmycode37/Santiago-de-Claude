import simd

/// How one line looks in this frame: `Look` in the shader.
struct LineLook {
    /// Not yet multiplied by its alpha.
    var colour = SIMD4<Float>()
    /// Pixels, in the middle of the map.
    var width: Float = 0
    /// Metres on the ground: a dash, and from one to the next; 0: none.
    var dash: Float = 0, period: Float = 0
    /// Round ends, 1 or 0.
    var round: Float = 0
}

enum LineShader {
    /// A corner on its way to the graphics chip: metres round the line's own middle.
    struct Corner {
        var x: Float, y: Float, z: Float
        /// Metres along the line.
        var along: Float
        /// How much nearer to the eye than it is it counts as being, metres (`WorldContext.before`).
        var before: Float
        /// Which look; `starts`, `under` and `whole` are bits of it.
        var look: UInt32
        static let starts: UInt32 = 1 << 31, under: UInt32 = 1 << 30, whole: UInt32 = 1 << 29
    }

    /// How strongly what is hidden is seen, and what is in a tunnel, where all of it is hidden.
    static let hidden: Float = 0.36, under: Float = 0.6
    /// With Increase Contrast.
    static let strong = SIMD2<Float>(0.6, 0.8)

    static let source = """
    struct Corner { packed_float3 at; float along, before; uint look; };
    struct Look { float4 colour; float width, dash, period, round; };
    struct Out {
        float4 at [[position]];
        float across [[center_no_perspective]];
        /// Pixels from the corner it begins at.
        float from [[center_no_perspective]];
        float along;
        /// Pixels between its corners, and one metre along it; half its width.
        float len [[flat]], metre [[flat]], half_ [[flat]];
        uint look [[flat]];
        /// Whether the line ends at its corners; whether it is in a tunnel; whether it is as strong where it is hidden.
        uchar ends [[flat]], under [[flat]], whole [[flat]];
    };
    constant uint kStarts = 1u << 31, kUnder = 1u << 30, kWhole = 1u << 29, kLook = kWhole - 1;

    /// One piece between two corners, facing the eye: as wide as on the flat map in the middle, narrower far away but never less than about half.
    vertex Out lineVertex(uint v [[vertex_id]], uint i [[instance_id]], constant World& w [[buffer(0)]], constant Place& t [[buffer(2)]],
                          const device Corner* corners [[buffer(3)]], constant Look* looks [[buffer(4)]], constant uint& count [[buffer(5)]]) {
        Out o = {};
        o.at = float4(2, 2, 2, 1);
        Corner a = corners[i], b = corners[i + 1];
        if (b.look & kStarts) return o;
        bool first = a.look & kStarts, last = i + 2 >= count || (corners[i + 2].look & kStarts);
        float4 ca = clipOf(w, t.at(a.at)), cb = clipOf(w, t.at(b.at));
        float4 cp = first ? ca : clipOf(w, t.at(corners[i - 1].at)), cn = last ? cb : clipOf(w, t.at(corners[i + 2].at));
        // (what is behind the eye is cut off there)
        const float near = 2;
        if (ca.w < near && cb.w < near) return o;
        float sa = a.along, sb = b.along;
        if (ca.w < near) { float k = (near - ca.w) / (cb.w - ca.w); ca = mix(ca, cb, k); sa = mix(sa, sb, k); cp = ca; first = false; }
        if (cb.w < near) { float k = (near - cb.w) / (ca.w - cb.w); cb = mix(cb, ca, k); sb = mix(sb, sa, k); cn = cb; last = false; }
        if (cp.w < near) cp = ca;
        if (cn.w < near) cn = cb;
        float2 half_ = w.pixels / 2, pa = ca.xy / ca.w * half_, pb = cb.xy / cb.w * half_;
        float2 d = pb - pa;
        float len = length(d);
        float2 dir = len > 1e-3 ? d / len : float2(1, 0), side = float2(-dir.y, dir.x);
        bool atB = v & 1;
        float4 c = atB ? cb : ca;
        Look l = looks[a.look & kLook];
        // `t.a`: metres from the eye to the middle of the map
        float wide = l.width * clamp(t.a / max(c.w, 1.0), 0.55, 1.25), total = wide / 2 + 1;
        // two pieces meet at the line that halves their corner; where that would be a long spike each ends round
        float2 other = atB ? cn.xy / cn.w * half_ - pb : pa - cp.xy / cp.w * half_;
        bool ends = atB ? last : first;
        float2 offset = side * total * ((v & 2) ? 1.0 : -1.0);
        if (!ends && length(other) > 1e-3) {
            float2 m = normalize(normalize(other) + dir + 1e-6);
            float k = dot(float2(-m.y, m.x), side);
            if (k > 0.55) offset = float2(-m.y, m.x) * total / k * ((v & 2) ? 1.0 : -1.0); else ends = true;
        }
        // (whether it ends here is one answer for the whole piece: both corners ask for both)
        bool sharpA = first, sharpB = last;
        float2 before = pa - cp.xy / cp.w * half_, after = cn.xy / cn.w * half_ - pb;
        if (!first && length(before) > 1e-3) sharpA = dot(normalize(normalize(before) + dir + 1e-6), dir) <= 0.55;
        if (!last && length(after) > 1e-3) sharpB = dot(normalize(normalize(after) + dir + 1e-6), dir) <= 0.55;
        if (ends) offset += dir * (atB ? total : -total);
        o.ends = (sharpA ? 1 : 0) | (sharpB ? 2 : 0);
        o.across = dot(offset, side);
        o.from = dot(offset, dir) + (atB ? len : 0);
        o.len = len;
        o.metre = len / max(sb - sa, 1e-3);
        o.along = (atB ? sb : sa) + dot(offset, dir) / max(o.metre, 1e-4);
        o.half_ = wide / 2;
        o.look = a.look & kLook;
        o.under = a.look & b.look & kUnder ? 1 : 0;
        o.whole = a.look & b.look & kWhole ? 1 : 0;
        // It lies on the land, whose mesh is a little off, far away more: tested that much nearer to the eye than it is. In a tunnel it is under it.
        float nearer = o.under ? 0 : min(c.w * 0.5, (atB ? b : a).before + 0.5 + c.w * 0.01) * orderOf(w);
        // On a map that is nearly flat that is less than the ground is nearer to the eye at the line's lower edge than in its middle, and further away at its upper one: there each edge has the
        // depth level ground has at its own place on the screen.
        float2 aside = offset / half_;
        float ground = w.rise < 1 ? max(0.5, 1 + dot(groundOf(w).xy, aside) / dot(groundOf(w), float3(c.xy / c.w, 1))) : 1;
        o.at = float4(c.xy + aside * c.w, c.z * mix(ground, 1.0, w.rise) * c.w / (c.w - nearer), c.w);
        return o;
    }

    /// `shares`: how strongly this draw shows a line, and one in a tunnel; 0: as it is.
    fragment float4 lineFragment(Out in [[stage_in]], constant Look* looks [[buffer(2)]], constant float2& shares [[buffer(3)]]) {
        Look l = looks[in.look];
        float d = abs(in.across), beyond = max(in.ends & 1 ? -in.from : 0.0, in.ends & 2 ? in.from - in.len : 0.0);
        if (l.period > 0) {
            // (far away the gaps close: every second dash goes, then every fourth)
            float gap = (l.period - l.dash) * in.metre, need = l.round > 0 ? in.half_ * 2.6 : in.half_, wide = l.period * exp2(max(0.0, ceil(log2(max(need / max(gap, 1e-3), 1.0)))));
            float off = (fract(in.along / wide + 0.5) - 0.5) * wide;
            beyond = max(beyond, abs(off) * in.metre - l.dash / l.period * wide * in.metre / 2);
        }
        d = l.round > 0 ? length(float2(d, max(beyond, 0.0))) : max(d, beyond + in.half_);
        float a = l.colour.a * saturate(in.half_ + 0.5 - d);
        // (what is faint already does not vanish behind a house; nor is it ever stronger there)
        if (shares.x > 0 && !in.whole) a *= min(1.0, (in.under ? shares.y : shares.x) / sqrt(max(l.colour.a, 0.05)));
        return float4(l.colour.rgb * a, a);
    }
    """
}
