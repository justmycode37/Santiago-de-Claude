enum TrafficShader {
    /// Corners of the outline seen from above, and from further away; the triangles of one part.
    static let round = 16, rough = 8
    static func triangles(_ round: Int) -> Int {
        4 * round + round - 2
    }
    /// How much of a pixel what is hidden gets, 0…1; with Increase Contrast.
    static let hidden: Float = 0.5, strong: Float = 0.75

    static let source = ModelShader.common + """

    struct Out {
        float4 at [[position]];
        float3 p, n;
        /// Metres from its rear, and to its right; how high, 0…1 of it.
        float along, right, high;
        /// Metres to where the joint begins.
        float len [[flat]];
        float3 colour [[flat]];
        float there [[flat]];
        float4 doors [[flat]];
        uint flags [[flat]];
        float width [[flat]];
        /// How far it looks ahead, -1…1: for which of a model's pictures it shows.
        float ahead;
        uint mix [[flat]];
        /// How high its floor is there, how clear it is, how much a station's level leaves it out, and how much of its paint there is.
        float foot, clear;
        float cut [[flat]], fresh [[flat]];
    };

    /// A box whose upright edges are round, more so where a cab is, and whose roof goes over into its sides: all of it worked out from the number of the corner.
    /// `which`: the coaches of this draw.
    vertex Out coachVertex(uint v [[vertex_id]], uint i [[instance_id]], constant World& w [[buffer(0)]], constant Place& t [[buffer(2)]], const device Coach* coaches [[buffer(3)]],
                           const device Car* cars [[buffer(5)]], const device ushort* which [[buffer(6)]], constant uint& round [[buffer(8)]]) {
        Coach c = coaches[which[i] & kWhich];
        float3 a = t.at(c.rear), b = t.at(c.front), way = b - a;
        float len = max(length(way), 0.01);
        float3 u = way / len, r = normalize(float3(u.y, -u.x, 0) + float3(1e-6, 0, 0)), up = cross(r, u);
        // (a little into the next part, so that nothing opens between them in a bend)
        bool isModel = c.flags >> 16;
        float whole = len + (c.link > 0 ? c.link + 0.3 : 0), half_ = c.width / 2, bevel = min(0.17 * c.width, 0.3 * c.height);

        // Which corner: of the sides, of the round edge above them, or of the roof.
        uint tri = v / 3, k = v % 3, point, ring;
        if (tri < 4 * round) {
            uint band = tri / (2 * round), q = tri % (2 * round), side = q / 2;
            // (0, 1, 2 and 0, 2, 3 of the four corners, against the clock seen from outside)
            uint n = q & 1 ? (k == 0 ? 0 : k + 1) : k;
            point = (side + (n == 1 || n == 2 ? 1 : 0)) % round;
            ring = band * 2 + (n >= 2 ? 1 : 0);
        } else {
            uint f = tri - 4 * round;
            point = k == 0 ? 0 : f + k;
            ring = 4;
        }
        uint each = round / 4, corner = point / each;
        bool isFront = corner < 2, isCab = c.flags & (isFront ? kCabFront : kCabRear);
        float round_ = c.flags & kDisc ? half_ : min(isCab ? 0.4 * c.width : 0.07 * c.width, min(half_, whole / 2));
        float turn = (corner + float(point % each) / (each - 1)) * M_PI_2_F;
        float2 out = float2(cos(turn), sin(turn));
        // rings: 0 foot, 1 top of the sides, 2 the same with the roof's edge, 3 and 4 the roof
        bool isRoof = ring >= 3;
        float in = isRoof ? bevel : 0;
        float2 at = float2(corner == 0 || corner == 3 ? half_ - round_ : round_ - half_, isFront ? whole - round_ : round_) + out * (round_ - min(in, round_));
        // (what is not round enough to be drawn in by its corner goes in along both sides)
        float rest = max(in - round_, 0.0);
        at -= float2(corner == 0 || corner == 3 ? rest : -rest, isFront ? rest : -rest);
        // A cab's front leans back.
        float lean = isModel && !(c.flags & kJoint) ? min(cars[(c.flags >> 16) - 1].join.w, 0.3 * len) : 0.14 * c.height;
        if (isCab && ring > 0) at.y += (isFront ? -1 : 1) * lean * smoothstep(0.0, 1.0, abs(out.y));
        float high = ring == 0 ? 0 : isRoof ? c.height : c.height - bevel;

        Out o;
        o.p = a + u * at.y + r * at.x + up * (high * t.rise);
        o.n = isRoof ? up : r * out.x + u * out.y;
        o.along = at.y; o.right = at.x; o.high = high / c.height;
        o.len = len;
        o.colour = float3(c.colour >> 16 & 255, c.colour >> 8 & 255, c.colour & 255) / 255;
        o.there = float(c.colour >> 24) / 255;
        o.flags = c.flags; o.doors = c.doors;
        o.width = c.width; o.ahead = isRoof ? 0 : out.y;
        o.mix = mixOf(c, which[i]);
        o.foot = footOf(o.p, a, u);
        o.clear = mix(c.sight.y, c.sight.z, saturate(at.y / len));
        o.cut = c.sight.x; o.fresh = c.sight.w;
        o.at = clipOf(w, o.p);
        // It stands on the land, whose mesh is a little off, or on tracks that do the same.
        o.at = forward(w, o.at, o.p, c.before);
        return o;
    }

    struct Seen { float4 colour [[color(0)]]; uint samples [[sample_mask]]; };

    /// The rubber between two cars, and the bar a cabin hangs on.
    inline float3 jointed(constant World& w, float3 n) { return (w.dark > 0 ? float3(0.15, 0.155, 0.16) : float3(0.30, 0.31, 0.32)) * (1 - w.sun.w * (0.5 - 0.5 * dot(n, w.sun.xyz))); }

    /// A model from far away: its pictures on the box; `plain` as long as they are not there.
    inline float3 pictured(constant World& w, Out in, float3 n, float3 plain, Car m, Pages pages) {
        if (in.along > in.len) return jointed(w, n);
        float turn = in.flags & kTurned ? -1 : 1;
        // Along it from its own rear, across to its left, and down from the roof: 0…1.
        float3 at = float3(turn * (in.along / in.len - 0.5) + 0.5, 0.5 - turn * in.right / in.width, (1 - in.high) * m.size.z / (m.size.z - m.size.w));
        // (How many of its points a pixel is comes from where it is, before it is known which picture it takes: pixels beside each other may take different ones.)
        float points = sqrt(length(dfdx(in.p)) * length(dfdy(in.p))) * (m.side.z - m.side.x) * 1024 / m.size.x;
        float ahead = in.ahead * turn;
        float2 q; float4 r;
        if (n.z > 0.72) { r = m.roof; q = float2(at.x, 1 - at.y); }
        else if (abs(ahead) > 0.7 && (ahead > 0 ? m.front : m.rear).z > 0) { r = ahead > 0 ? m.front : m.rear; q = float2(ahead > 0 ? at.y : 1 - at.y, at.z); }
        else { r = in.right * turn > 0 ? m.side : m.left; q = at.xz; }
        // (a little inside the picture: beyond its edge begins another one)
        float2 rim = min(1.0 / 1024, (r.zw - r.xy) / 2);
        uint page = uint(max(m.page, 0.0));
        float4 t = pages[page / kLayers].sample(paints, clamp(mix(r.xy, r.zw, q), r.xy + rim, r.zw - rim), page % kLayers, level(log2(max(points, 1e-3))));
        if (m.page < 0) return plain;
        return mix(plain, painted(w, t.rgb, t.a, n, in.p, 1), in.fresh);
    }

    fragment Seen coachFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Car* cars [[buffer(5)]], Pages pages [[texture(4)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        float3 n = normalize(in.n), c = in.colour;
        bool isModel = in.flags >> 16;
        if (isModel) c = unpainted(w);
        float isRoof = smoothstep(0.5, 0.9, n.z), light = 0.5 + 0.5 * dot(n, w.sun.xyz);
        c = mix(c, float3(1), 0.12 * isRoof);
        c *= 1 - w.sun.w * (1 - light);
        // A band of windows all round, but not where two parts meet.
        float up = fwidth(in.high) + 1e-4, on = fwidth(in.along) + 1e-3;
        float band = smoothstep(0.44 - up, 0.44 + up, in.high) * (1 - smoothstep(0.76 - up, 0.76 + up, in.high)) * (1 - isRoof);
        if (!(in.flags & kCabRear)) band *= smoothstep(0.7 - on, 0.7 + on, in.along);
        if (!(in.flags & kCabFront)) band *= 1 - smoothstep(in.len - 0.7 - on, in.len - 0.7 + on, in.along);
        if (in.flags & (kDisc | kJoint)) band = 0;
        c = mix(c, float3(0.08), 0.5 * band);
        for (int k = 0; k < 4; k++) if (in.doors[k] >= 0 && !isModel) {
            float d = (1 - smoothstep(0.65 - on, 0.65 + on, abs(in.along - in.doors[k]))) * smoothstep(0.08 - up, 0.08 + up, in.high) * (1 - smoothstep(0.8 - up, 0.8 + up, in.high));
            c = mix(c, float3(0.97), 0.85 * d * (1 - isRoof) * step(0.0, in.right));
        }
        // The joint to the next part.
        if (!(in.flags & (kCabFront | kDisc))) c *= mix(1.0, 0.55, smoothstep(in.len - on, in.len + on, in.along));
        if (in.flags & kJoint) c = jointed(w, n);
        else if (isModel) c = pictured(w, in, n, c, cars[(in.flags >> 16) - 1], pages);
        return { softly(standing(w, c, in.p, in.clear), isModel || in.flags & kJoint ? 0 : 0.35), samplesOf(in.there * outOf(w, cut, float3(in.p.xy, in.foot), in.cut, 0), in.at) & partOf(in.mix, in.at) };
    }

    // What stands before a vehicle lets it through. Wherever something is before the far side of the room a part takes up, some of the pixel's samples get the depth of that far side:
    // the vehicles are drawn once, all alike, and what of them was hidden comes through in those samples, the nearest of it as everywhere. So it is the same vehicle there, only paler.
    struct Mark { float4 at [[position]]; float3 foot; float there [[flat]], cut [[flat]]; };

    /// `hidden`: how much of a pixel that is. A box round the part with all it carries, of which the far faces are drawn: larger than need be does no harm, for only the vehicle itself is seen in it.
    vertex Mark markVertex(uint v [[vertex_id]], uint i [[instance_id]], constant World& w [[buffer(0)]], constant Place& t [[buffer(2)]], const device Coach* coaches [[buffer(3)]],
                           const device ushort* which [[buffer(6)]], constant float& hidden [[buffer(7)]]) {
        Coach c = coaches[which[i] & kWhich];
        float3 a = t.at(c.rear), way = t.at(c.front) - a;
        float len = max(length(way), 0.01);
        float3 u = way / len, r = normalize(float3(u.y, -u.x, 0) + float3(1e-6, 0, 0)), up = cross(r, u);
        // (a strip of 14 corners round all six sides)
        bool isAhead = 0x287a >> v & 1, isRight = 0x31e3 >> v & 1, isTop = 0x02af >> v & 1;
        // (bogies two cars share; pantographs and a bus's poles, a steamer's funnel)
        float along = isAhead ? len + max(c.link, 0.0) + 1 : -1, aside = c.width / 2 + 0.3, high = isTop ? c.height + (c.width > 4.5 ? 7 : 3) : -0.1;
        float3 p = a + u * along + r * (isRight ? aside : -aside) + up * (high * t.rise);
        Mark o;
        o.at = forward(w, clipOf(w, p), p, c.before);
        o.foot = float3(p.xy, footOf(p, a, u));
        o.cut = c.sight.x;
        // (one strength for all, also for those that are only half there in the open; those that step back stay as faint as they are)
        float there = float(c.colour >> 24) / 255;
        o.there = c.flags & kAside ? there : min(1.0, c.flags & kFaded ? 2 * there : there) * hidden;
        return o;
    }
    struct Marked { uint samples [[sample_mask]]; };
    /// (the far side of the box lies some metres behind the vehicle that is seen before it: so much later it ends)
    fragment Marked markFragment(Mark in [[stage_in]], constant World& w [[buffer(0)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        return { outOf(w, cut, in.foot, in.cut, 5) > 0 ? samplesOf(in.there, in.at) : 0 };
    }
    """
}
