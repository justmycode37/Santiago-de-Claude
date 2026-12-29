/// How the vehicles' models are painted and lit, near (their own shapes) and far away (the box of `TrafficShader` with the same pictures on it).
enum ModelShader {
    /// Before `TrafficShader`'s own text.
    static let common = """
    struct Coach { packed_float3 rear; float width; packed_float3 front; float height; uint colour, flags; float before, link; float4 doors; float4 sight; };
    constant uint kCabFront = 1, kCabRear = 2, kDisc = 4, kAside = 8, kFaded = 16, kTurned = 32, kJoint = 64, kTail = 128;
    /// The pages of all models, in pieces of a few layers.
    constant uint kLayers = \(VehicleModel.layers);
    typedef array<texture2d_array<float>, \(VehicleModel.pieces)> Pages;
    /// A list of coaches says which, and with its highest bit that this is the shape that gives way (`TrafficPart.going`).
    constant uint kWhich = 0x7fff;
    /// `TrafficModels.Car`
    struct Car { float4 side, left, front, rear, roof, size, join, turns; float page, turnsAt, a, b; };
    constexpr sampler paints(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(4));

    /// A vehicle nobody has painted, and one whose picture is not there yet.
    inline float3 unpainted(constant World& w) { return w.dark > 0 ? float3(0.44, 0.45, 0.46) : float3(0.80, 0.81, 0.82); }

    /// The place on the ground under a point of a vehicle: `p.xy`, and as high as its floor is there. `u`: the way it goes, from `a`, its rear.
    inline float footOf(float3 p, float3 a, float3 u) { return a.z + dot(p - a, u) * u.z; }

    /// Paint in the map's light: colours a little calmer than they are, matte like clay, and panes that have some of the sky in them (in the dark some of the light behind them).
    /// `glass`: how much of it is a pane; `open`: how open to the sky it is.
    inline float3 painted(constant World& w, float3 c, float glass, float3 n, float3 p, float open) {
        float grey = dot(c, float3(0.3, 0.59, 0.11));
        c = mix(float3(grey), c, \(calm));
        c = w.dark > 0 ? c * 0.86 + 0.02 : c * 0.96 + 0.03;
        float light = 0.5 + 0.5 * dot(n, w.sun.xyz);
        float3 lit = c * (1 - w.sun.w * (1 - light)) * (0.45 + 0.55 * open);
        lit += (w.dark > 0 ? 0.05 : 0.04) * saturate(n.z);
        float edge = 1 - saturate(dot(n, normalize(-p)));
        float3 pane = w.dark > 0 ? mix(c, float3(0.62, 0.53, 0.38), 0.42) : mix(c, w.sky.rgb, 0.10 + 0.5 * edge * edge * edge);
        return mix(lit, pane, glass);
    }
    /// What is only partly there covers some of a pixel's four samples: the same for all, so that nothing adds up where a train lies over itself; the first, which roofs have, is the last to go.
    inline uint samplesOf(float there, float4 at) {
        const uint m[16] = {0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5}, masks[5] = {0, 0b0100, 0b0110, 0b1110, 0b1111};
        uint2 px = uint2(at.xy) & 3;
        return masks[min(4u, uint(there * 4 + (float(m[px.x + px.y * 4]) + 0.5) / 16 - 0.001))];
    }
    /// How much of this shape there is while one takes the place of another: 0…255 of the finer one, and 256 more for the other, which has the samples that one leaves.
    inline uint mixOf(Coach c, ushort which) { return (c.flags >> 9 & 127) * 255 / 127 | (which & 0x8000 ? 256 : 0); }
    inline uint partOf(uint mix, float4 at) { uint m = samplesOf(float(mix & 255) / 255, at); return mix & 256 ? 15 & ~m : m; }
    /// In the air between; round a station that is looked into it steps back with everything there.
    inline float3 standing(constant World& w, float3 c, float3 p, float clear) { return mix(hazed(w, c, p), aired(w, c, p), clear); }
    /// A lamp: white ahead, red behind; dark where the vehicle goes on.
    inline float3 lamp(bool isLit, bool isAhead) { return !isLit ? float3(0.32, 0.33, 0.34) : isAhead ? float3(1.0, 0.98, 0.90) : float3(0.86, 0.09, 0.07); }

    """

    static let calm = 0.88

    static let source = common + """
    struct Corner { short x, y, z; uchar material, open; char nx, ny, nz; uchar turns; ushort u, v; };

    struct Seen { float4 at [[position]]; float3 p, n; float2 uv; float open; float3 plain [[flat]]; float gloss [[flat]]; float there [[flat]]; int page [[flat]]; float fresh [[flat]]; uint mix [[flat]]; float foot, clear; float cut [[flat]]; };

    vertex Seen modelVertex(uint v [[vertex_id]], uint i [[instance_id]], constant World& w [[buffer(0)]], constant Place& t [[buffer(2)]], const device Coach* coaches [[buffer(3)]],
                            const device Corner* corners [[buffer(4)]], const device Car* cars [[buffer(5)]], const device ushort* which [[buffer(6)]]) {
        Coach c = coaches[which[i] & kWhich];
        Car m = cars[(c.flags >> 16) - 1];
        Corner q = corners[v];
        float3 a = t.at(c.rear), b = t.at(c.front), way = b - a;
        float len = max(length(way), 0.01), turn = c.flags & kTurned ? -1 : 1, k = c.width / m.size.y;
        float3 u = way / len, l = normalize(float3(-u.y, u.x, 0) + float3(1e-6, 0, 0)), up = cross(u, l);
        // (as long as the stretch of the way it lies on; wider than it is only from further away)
        float3 at = float3(q.x, q.y, q.z) / 1000 * float3(turn * len / m.size.x, turn * k, c.height / m.size.z), n = float3(q.nx * turn, q.ny * turn, q.nz) / 127;
        Seen o;
        o.p = (a + b) / 2;
        if (q.turns > 0) {
            // (it stays level: from its axle on there is no slope)
            float2 axle = float2(m.turns[(q.turns - 1) & 3] * turn * len / m.size.x, m.turnsAt * c.height / m.size.z);
            o.p += u * axle.x + up * (axle.y * t.rise);
            at -= float3(axle.x, 0, axle.y);
            up = float3(0, 0, 1); u = cross(l, up);
        }
        o.p += u * at.x + l * at.y + up * (at.z * t.rise);
        o.n = u * n.x + l * n.y + up * n.z;
        o.uv = float2(q.u, q.v) / 65535;
        o.open = q.open / 255.0;
        o.page = q.material == 0 ? int(m.page) : -1;
        o.gloss = q.material == 1 ? (q.v >> 8) / 255.0 : 0;
        // (as long as its page is not there what is painted is plain grey)
        o.plain = q.material == 0 ? unpainted(w) : float3(q.u & 255, q.u >> 8, q.v & 255) / 255;
        // (4 and 5 only in the tour's film: a windscreen, and paint that shines)
        if (q.material >= 4) o.gloss = q.material;
        else if (q.material >= 2) {
            bool isAhead = (q.material == 2) == (turn > 0);
            o.plain = lamp(c.flags & (isAhead ? kCabFront : kTail), isAhead);
            o.gloss = 2;
        }
        o.there = float(c.colour >> 24) / 255;
        o.fresh = c.sight.w;
        o.mix = mixOf(c, which[i]);
        float3 along = way / len;
        o.foot = footOf(o.p, a, along);
        o.clear = mix(c.sight.y, c.sight.z, saturate(dot(o.p - a, along) / len));
        o.cut = c.sight.x;
        o.at = clipOf(w, o.p);
        o.at = forward(w, o.at, o.p, c.before);
        return o;
    }

    /// For the film, close by. A windscreen has the sky in it and the edge of a roof; at night a little of the light on the driver's desk. `up`: how high on the pane, 0…1.
    /// Paint gets some of the sky where one looks along it.
    inline float3 shining(constant World& w, float3 c, float3 n, float3 p, bool isPane, float up) {
        float3 v = normalize(p), r = reflect(v, n);
        float edge = pow(1 - saturate(dot(n, -v)), 4.0);
        if (!isPane) return w.dark > 0 ? c + 0.07 * edge : mix(c, float3(0.97, 0.98, 0.99), 0.5 * edge) + 0.10 * pow(saturate(dot(r, w.sun.xyz)), 30.0);
        if (w.dark > 0) return float3(0.020, 0.023, 0.028) + float3(0.17, 0.17, 0.165) * pow(1 - up, 2.0) + 0.05 * edge;
        // (the roof is over the platform on the left: where the mirrored ray gets to, for each metre it rises)
        float aside = dot(r.xy, normalize(float2(v.y, -v.x))) / max(r.z, 0.1), sky = smoothstep(-0.30, -0.22, aside + 0.10 * up);
        return mix(mix(float3(0.13, 0.145, 0.16), float3(0.19, 0.21, 0.23), up), mix(float3(0.27, 0.32, 0.36), float3(0.68, 0.75, 0.80), up), sky) + 0.25 * edge;
    }

    struct Drawn { float4 colour [[color(0)]]; uint samples [[sample_mask]]; };

    fragment Drawn modelFragment(Seen in [[stage_in]], constant World& w [[buffer(0)]], Pages pages [[texture(4)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        float3 n = normalize(in.n), c = in.plain;
        float glass = 0;
        // (asked for everywhere, or its size on the screen would not be known at the edges)
        uint page = uint(max(in.page, 0));
        float4 t = pages[page / kLayers].sample(paints, in.uv, page % kLayers);
        if (in.page >= 0) { c = t.rgb; glass = t.a; }
        c = in.gloss > 1 && in.gloss < 4 ? c : painted(w, mix(unpainted(w), c, in.fresh), glass, n, in.p, in.open);
        if (in.gloss > 3) c = shining(w, c, n, in.p, in.gloss < 4.5, in.open);
        return { float4(standing(w, c, in.p, in.clear), 1), samplesOf(in.there * outOf(w, cut, float3(in.p.xy, in.foot), in.cut, 0), in.at) & partOf(in.mix, in.at) };
    }

    // The soft shade a vehicle has under it: it is what makes it stand on the ground.
    struct Shade { float4 at [[position]]; float3 p; float cut [[flat]]; float2 along; float2 half_ [[flat]]; float there [[flat]], isShip [[flat]]; };
    vertex Shade shadeVertex(uint v [[vertex_id]], uint i [[instance_id]], constant World& w [[buffer(0)]], constant Place& t [[buffer(2)]], const device Coach* coaches [[buffer(3)]],
                             const device Car* cars [[buffer(5)]], const device ushort* which [[buffer(6)]]) {
        Coach c = coaches[which[i]];
        float3 a = t.at(c.rear), b = t.at(c.front), way = b - a;
        float len = max(length(way), 0.01);
        float3 u = way / len, l = normalize(float3(-u.y, u.x, 0) + float3(1e-6, 0, 0));
        float2 s = float2(v & 1 ? 1 : -1, v & 2 ? 1 : -1), h = float2(len / 2 + (c.link > 0 ? c.link / 2 : 0), c.width / 2);
        Shade o;
        o.half_ = h;
        o.along = s * (h + 0.7);
        // (nothing on land is as wide)
        o.isShip = c.flags >> 16 && cars[(c.flags >> 16) - 1].size.y > 4.5;
        o.there = (c.flags & (kDisc | kJoint)) || c.link < 0 ? 0 : float(c.colour >> 24) / 255;
        float3 p = (a + b) / 2 + u * (o.along.x + (c.link > 0 ? c.link / 2 : 0)) + l * o.along.y + float3(0, 0, 0.06 * t.rise);
        o.p = p;
        o.cut = c.sight.x;
        o.at = forward(w, clipOf(w, p), p, c.before);
        return o;
    }
    fragment float4 shadeFragment(Shade in [[stage_in]], constant World& w [[buffer(0)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        float2 at = abs(in.along), h = in.half_;
        // A ship's gets narrow towards its bow and its stern.
        if (in.isShip > 0) h.y *= 1 - 0.85 * pow(saturate(at.x / h.x * 1.6 - 0.6), 2.0);
        float2 d = max(at - h + 0.25, 0);
        float dark = (1 - smoothstep(0.0, 0.95, length(d))) * (w.dark > 0 ? 0.5 : 0.3) * in.there * outOf(w, cut, in.p, in.cut, 0);
        return float4(0, 0, 0, dark);
    }
    """
}
