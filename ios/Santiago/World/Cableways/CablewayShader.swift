/// Cableways: their supports of beams, each made into a bar with four sides or eight here, and their ropes as lines as wide as they are, never thinner than a pixel but paler instead.
enum CablewayShader {
    static let source = """
    struct Beam { packed_float3 a, b; uchar4 half4; uchar turn, look; ushort reach; };
    struct Corner { packed_float3 p; uint look; };
    static_assert(sizeof(Beam) == \(MemoryLayout<CablewayMesh.Beam>.stride) && sizeof(Corner) == \(MemoryLayout<CablewayMesh.Corner>.stride), "as in Swift");

    struct Out {
        float4 at [[position]];
        float3 p, n;
        float share [[flat]];
        int tone [[flat]];
    };

    // The bar a beam is, in the beam's own measure: its middle line, and which way it is wide and thick.
    struct Bar { float3 a, b, u, v; float2 from, to; };
    // `Place.a`: metres to which the smallest parts are seen; `b`: to which anything is, if its mast is not too low for that.
    inline Bar barOf(Beam b, constant World& w, constant Place& place, thread Out& o) {
        Bar r;
        r.a = b.a;
        r.b = b.b;
        float turn = b.turn * (M_PI_F / 256);
        float3 d = normalize(r.b - r.a), wide = float3(cos(turn), sin(turn), 0);
        r.u = normalize(wide - d * dot(wide, d));
        r.v = cross(d, r.u);
        float away = length(place.at((r.a + r.b) / 2));
        // Never thinner than most of a pixel, or it would flicker; and what is only seen from near is gone before it is left out.
        // (`end`: where `CablewayPart` leaves its mast out)
        float least = 0.42 * away / w.focal, there = 1, end = min(place.b * (b.look & \(CablewayMesh.Beam.slim) ? \(Float(CablewayMesh.slim)) : 1), float(b.reach));
        if (b.look & \(CablewayMesh.Beam.near)) { float to = min(place.a * (b.look & \(CablewayMesh.Beam.tall) ? \(Float(CablewayMesh.near.tall)) : b.look & \(CablewayMesh.Beam.slim) ? \(Float(CablewayMesh.near.slim)) : 1), \(Float(CablewayPart.solidly)) * end); there = 1 - smoothstep(0.7 * to, to, away); }
        float4 h = max(float4(b.half4) * \(Float(CablewayMesh.Beam.fine)), least) * there;
        r.from = h.xy;
        r.to = h.zw;
        o.share = 1 - smoothstep(0.75, 1.0, away / end);
        o.tone = b.look & 15;
        return r;
    }

    vertex Out cablewayBox(uint i [[vertex_id]], uint k [[instance_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Beam* beams [[buffer(3)]], device const uint* chosen [[buffer(4)]], constant float2& own [[buffer(5)]]) {
        Out o;
        Beam beam = beams[chosen[k] & \(CablewayPart.shut - 1)u];
        Bar b = barOf(beam, w, place, o);
        // (as much of it as of its ropes; those that are whole have no such mark)
        if (chosen[k] & \(CablewayPart.own)u) o.share *= beam.look & \(CablewayMesh.Beam.slim) ? own.y : own.x;
        const float2 corner[6] = {float2(0, -1), float2(1, -1), float2(0, 1), float2(0, 1), float2(1, -1), float2(1, 1)};
        uint side = i / 6;
        float2 q = corner[i % 6];
        // (two sides across, two along the thickness, and the two ends)
        float3 c = side < 4 ? float3(side < 2 ? float2(side == 0 ? 1 : -1, q.y) : float2(q.y, side == 2 ? 1 : -1), q.x) : float3(q.x * 2 - 1, q.y, side == 4 ? 1 : 0);
        float2 h = mix(b.from, b.to, c.z);
        o.p = place.at(mix(b.a, b.b, c.z) + b.u * (c.x * h.x) + b.v * (c.y * h.y));
        o.n = side < 2 ? b.u * c.x : side < 4 ? b.v * c.y : normalize(b.b - b.a) * (c.z * 2 - 1);
        o.at = clipOf(w, o.p);
        return o;
    }

    vertex Out cablewayTube(uint i [[vertex_id]], uint k [[instance_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Beam* beams [[buffer(3)]], device const uint* chosen [[buffer(4)]]) {
        Out o;
        Bar b = barOf(beams[chosen[k]], w, place, o);
        const float2 corner[6] = {float2(0, 0), float2(1, 0), float2(0, 1), float2(0, 1), float2(1, 0), float2(1, 1)};
        const float2 lid[3] = {float2(0, 1), float2(1, 1), float2(-1, 1)};
        // (its sides, then the lid on its head)
        bool isLid = i >= \(CablewayPart.sides * 6);
        uint n = isLid ? (i - \(CablewayPart.sides * 6)) / 3 : i / 6;
        float2 q = isLid ? lid[(i - \(CablewayPart.sides * 6)) % 3] : corner[i % 6];
        float turn = (n + max(q.x, 0.0)) * (2 * M_PI_F / \(CablewayPart.sides));
        float3 out = b.u * cos(turn) + b.v * sin(turn);
        o.p = place.at(mix(b.a, b.b, q.y) + (q.x < 0 ? 0 : 1) * out * mix(b.from.x, b.to.x, q.y));
        o.n = isLid ? normalize(b.b - b.a) : out;
        o.at = clipOf(w, o.p);
        return o;
    }

    inline float4 cablewayColour(Out in, constant World& w) {
        float3 n = normalize(in.n);
        bool dark = w.dark > 0.5;
        float light = 0.5 + 0.5 * dot(n, w.sun.xyz);
        float3 c = in.tone == 1 ? w.wall.rgb * (dark ? 1.0 : 0.96) : in.tone == 2 ? (dark ? float3(0.30, 0.31, 0.32) : float3(0.55, 0.56, 0.57)) : (dark ? float3(0.42, 0.43, 0.44) : float3(0.76, 0.77, 0.78));
        if (w.satellite > 0) c = in.tone == 1 ? float3(0.62, 0.61, 0.59) : in.tone == 2 ? float3(0.35) : float3(0.60, 0.61, 0.62);
        c *= 1 - w.sun.w * (1 - light);
        return softly(hazed(w, c, in.p), 0.1);
    }
    fragment float4 cablewayFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) { return cablewayColour(in, w); }
    fragment float4 cablewayFading(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        if (dithered(in.at, shown * in.share)) discard_fragment();
        return cablewayColour(in, w);
    }

    struct Rope {
        float4 at [[position]];
        float3 p;
        // Pixels from its middle, and half of its width.
        float across [[center_no_perspective]], half1 [[center_no_perspective]];
        float share;
    };
    vertex Rope ropeVertex(uint i [[vertex_id]], uint k [[instance_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]], device const uint* chosen [[buffer(4)]], constant float2& own [[buffer(5)]]) {
        const float2 corner[6] = {float2(0, -1), float2(1, -1), float2(0, 1), float2(0, 1), float2(1, -1), float2(1, 1)};
        uint flags = chosen[k], n = (flags & \(CablewayPart.shut - 1)u) * \(CablewayMesh.chunk) + i / 6;
        Corner a = corners[n], b = corners[n + 1];
        Rope o;
        if ((a.look & \(CablewayMesh.Corner.goesOn)u) == 0) { o.at = float4(0, 0, 0, 1); o.p = 0; o.across = o.half1 = o.share = 0; return o; }
        float2 q = corner[i % 6];
        float3 from = place.at(a.p), to = place.at(b.p), p = q.x > 0 ? to : from;
        // (along the whole piece it is the same: the eye and the piece lie in one plane)
        float3 side = cross(to - from, from);
        side = length(side) > 1e-4 ? normalize(side) : float3(0, 0, 1);
        float away = length(p), thick = (a.look & 0xffff) * 1e-4, pixel = max(clipOf(w, p).w, 0.2) / w.focal;
        bool isMark = a.look & \(CablewayMesh.Corner.mark)u;
        float size = a.look & \(CablewayMesh.Corner.slim)u ? \(Float(CablewayMesh.slim)) : 1;
        float wide = isMark ? pixel : max(thick, 0.5 * pixel);
        o.p = p + side * (q.y * (wide + 0.75 * pixel));
        o.at = clipOf(w, o.p);
        o.across = q.y * (wide / pixel + 0.75);
        o.half1 = wide / pixel;
        // Thinner than a pixel it is paler, but by less than it is thinner: against the sky or the snow one sees a rope from far away.
        // (over white land it has to be a little more than over dark)
        // A mark comes as the ropes go, and is gone where the ground's picture has one.
        bool isWhite = w.dark < 0.5 && w.satellite == 0;
        o.share = isMark ? (isWhite ? 0.75 : 0.6) * smoothstep(\(Float(CablewayPart.marked)) * size, 4500 * size, away) * (1 - smoothstep(0.88, 1.0, away / place.a))
            : pow(thick / wide, isWhite ? 0.45 : 0.6) * (1 - smoothstep(0.5, 1.0, away / (place.b * size)));
        // From afar the ski map's line is there instead, and a closed lift is paler.
        if (flags & \(CablewayPart.own)u) o.share *= size < 1 ? own.y : own.x;
        if (flags & \(CablewayPart.shut)u) o.share *= \(Float(CablewayPart.closed));
        return o;
    }
    fragment float4 ropeFragment(Rope in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        float3 c = w.satellite > 0 ? float3(0.24, 0.25, 0.26) : w.dark > 0.5 ? float3(0.62, 0.63, 0.64) : float3(0.30, 0.31, 0.33);
        return float4(hazed(w, c, in.p), 1) * (saturate(in.half1 + 0.5 - abs(in.across)) * in.share * shown);
    }
    """
}
