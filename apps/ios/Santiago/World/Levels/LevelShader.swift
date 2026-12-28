/// The levels of a station (`LevelPart`), after `GroundShader.source`. One even tone a face, as all of the drawn world; the light comes from where it comes for the houses.
nonisolated enum LevelShader {
    /// `LevelTone`'s order: light, dark.
    private static let tones: [(UInt32, UInt32)] = [
        // floor, platform, side, wall, top, room, roof, step, riser
        (0xFFFFFF, 0x55585A), (0xFBFBFB, 0x505355), (0xC9CCCE, 0x303234), (0xE3E5E7, 0x494C4E), (0xB3B7BA, 0x7A7E80), (
            0xCFD0D1,
            0x3C3F41
        ), (0xDCDDDE, 0x45484A), (0xF6F7F7, 0x5E6163), (0xC1C3C4, 0x383B3D),
        // belt, arrow, rail, track, line, post, pane, pillar, rim, soil
        (0xB0B3B4, 0x2A2D2F), (0xFFFFFF, 0xB9BDBF), (0x8D9295, 0x8C9093), (0xBABCBC, 0x1D1E1E), (0xFFFFFF, 0xB4B6B8), (
            0x9A9EA1,
            0x8A8D90
        ), (0xD5DDE1, 0x8A9BA3), (0xBCC0C3, 0x65686A), (0xDADCDD, 0x2C2E2F), (0xC8C9CA, 0x1C1D1E),
        // earth, lip
        (0xD0D1D2, 0x2A2C2D), (0xFAFAFA, 0x56595B),
    ]

    static var source: String {
        func rgb(_ h: UInt32)
            -> String
        {
            "float3(\(Float(h >> 16 & 255) / 255), \(Float(h >> 8 & 255) / 255), \(Float(h & 255) / 255))"
        }
        return "constant float3 tones[2][\(tones.count)] = {{\(tones.map { rgb($0.0) }.joined(separator: ", "))}, {\(tones.map { rgb($0.1) }.joined(separator: ", "))}};\n" +
            body
    }

    private static let body = """
    struct Corner { short x, y, z; uchar tone, pad; char nx, ny, nz, pad2; short u, v; };
    constant int kTrackBed = \(LevelTone.track.rawValue), kWall = \(LevelTone.wall.rawValue), kRoom = \(LevelTone.room.rawValue), kPillar = \(LevelTone.pillar.rawValue), kRim = \(LevelTone.rim.rawValue), kFloor = \(LevelTone.floor.rawValue), kPlatform = \(LevelTone.platform.rawValue), kSoil = \(LevelTone.soil.rawValue), kEarth = \(LevelTone.earth.rawValue), kPane = \(LevelTone.pane.rawValue), kLip = \(LevelTone.lip.rawValue), kStep = \(LevelTone.step.rawValue), kRiser = \(LevelTone.riser.rawValue), kBelt = \(LevelTone.belt.rawValue), kArrow = \(LevelTone.arrow.rawValue);

    /// `Place`: b, metres of a step; c, how far it steps back for lying under the level that is looked at; a, how high the floor lies that is looked at.
    struct Out {
        float4 at [[position]];
        float3 p, n;
        float2 uv;
        /// Metres under the floor that is looked at.
        float deep;
        float back [[flat]];
        int tone [[flat]];
    };

    inline Out cornerOut(Corner c, constant World& w, constant Place& place) {
        Out o;
        o.p = place.at(float3(c.x, c.y, c.z) * place.b);
        o.n = float3(c.nx, c.ny, c.nz) / 127;
        o.uv = float2(c.u, c.v);
        o.deep = place.a - c.z * place.b;
        o.back = place.c;
        o.tone = c.tone;
        o.at = clipOf(w, o.p);
        return o;
    }
    vertex Out levelVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) { return cornerOut(corners[i], w, place); }

    /// How much of a pixel a stripe from `a` to `b` covers, where `x` is and `d` is how wide the pixel is there.
    inline float stripe(float x, float a, float b, float d) { return saturate((min(x + d / 2, b) - max(x - d / 2, a)) / d); }

    /// Sleepers and rails, as the stations have them. `at`: metres along, and across in halves of the gauge.
    inline float3 trackOf(float2 at, float2 d, float3 bed, bool dark) {
        float across = abs(at.y), period = 0.6, x = fract(at.x / period) * period, dx = max(d.x, 0.004), dy = max(d.y, 0.004);
        float s = dx > period ? 0.26 / period : stripe(x, 0.17, 0.43, dx) + stripe(x + period, 0.17, 0.43, dx) + stripe(x - period, 0.17, 0.43, dx);
        s *= stripe(across, -1, 1.68, dy) * (1 - smoothstep(0.12, 0.5, dx));
        float3 c = mix(bed, dark ? float3(0.20, 0.202, 0.203) : float3(0.665, 0.67, 0.67), s);
        return mix(c, dark ? float3(0.55) : float3(0.55), stripe(across, 0.952, 1.048, dy) * mix(1.0, 0.5, smoothstep(0.15, 1.2, dy)));
    }

    constant float kFieldReach = \(255.0 / 127 * Double(LevelField.reach));

    /// `near`: the picture that says how far a place is from the next thing that stands on the floor; 0: there is none.
    inline float3 levelColour(Out in, constant World& w, texture2d_array<float> cut, int near) {
        // (over the aerial pictures it is the light one: no photo shows what lies under the ground)
        bool dark = w.dark > 0.5 && w.satellite == 0;
        float3 c = tones[dark][in.tone], n = in.n;
        float high = max(0.0, in.uv.y / 32), pixel = length(in.p) / w.focal;
        if (in.tone == kRim || in.tone == kLip) {
            // One tone all along it, whichever way it goes: darker the deeper down the cut, as a pit is, and where its edge is round.
            c *= 1 - w.shade * (in.tone == kRim ? 0.3 + 1.9 * (1 - exp(-max(0.0, in.uv.x - in.uv.y) / 32 / 7)) : 0.35 * (1 - saturate(sin(in.uv.x / 1000))));
            return aired(w, c, in.p);
        }
        // (steps and arrows that are finer than the picture: their mean, not a pattern of dots)
        float far = smoothstep(0.05, 0.16, pixel);
        if (in.tone == kStep || in.tone == kRiser) { c = mix(c, mix(tones[dark][kStep], tones[dark][kRiser], 0.4), far); n = mix(n, float3(0, 0, 1), far); }
        if (in.tone == kArrow) c = mix(c, mix(tones[dark][kBelt], c, 0.25), smoothstep(0.08, 0.25, pixel));
        n = normalize(n);
        n = dot(n, in.p) > 0 ? -n : n;
        if (in.tone == kTrackBed) { float2 at = in.uv / float2(32, 512); c = trackOf(at, fwidth(at), c, dark); }
        float light = 0.5 + 0.5 * dot(n, w.sun.xyz);
        c *= 1 - w.sun.w * (1 - light) * (n.z > 0.9 ? 0.6 : 1.0);
        c *= 1 - 0.22 * saturate(-n.z);
        // (darker where a wall meets its floor)
        if (in.tone == kWall || in.tone == kRoom || in.tone == kPillar) c *= 1 - w.shade * 0.8 * exp(-high / 0.7);
        // (and the floor along its walls, blocks and stairs: a room, not a sheet of paper)
        if (near > 0 && (in.tone == kFloor || in.tone == kPlatform)) c *= 1 - w.shade * 0.75 * exp(-max(0.0, cut.sample(cutSampler, (in.p.xy - w.cutAt.xy) * w.cutAt.zw, uint(near)).r - kCutEdge) * kFieldReach / 0.8);
        // (what leads down gets darker on its way)
        if (in.back == 0 && in.tone != kTrackBed) c *= 1 - 0.38 * (1 - exp(-max(0.0, in.deep - 0.5) / 3.5));
        c = mix(c, tones[dark][kSoil] * (dark ? 0.8 : 0.86), in.back);
        return aired(w, c, in.p);
    }

    /// The cut round the level and the edge on it. `Place.a`: how high the ground is cut open. Of the cut `uv.x` is how high the land is over that, as `uv.y` is of the place itself.
    vertex Out rimVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Out o = cornerOut(corners[i], w, place);
        o.deep = 0;
        // (over the last pixel of the ground, which is there or not)
        if (o.tone == kRim || o.uv.x < 1000) o.p.xy += o.n.xy * max(0.0, 1.2 * length(o.p) / w.focal - 0.15);
        // (before the platforms, the ballast and what else lies a little higher than the land there: a station counts for up to 5 m more, `StationPart.before`)
        o.at = clipOf(w, o.p);
        if (o.tone == kLip) o.at = forward(w, o.at, o.p, 5.5);
        return o;
    }

    /// The side of the cut between the eye and the level (`levelFront`). `deep`: how high the land over it is, from the eye.
    vertex Out frontVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Out o = cornerOut(corners[i], w, place);
        o.deep = place.at(float3(0, 0, place.a + (o.tone == kRim ? o.uv.x / 32 : 0))).z;
        // (a little into the land, which hides it there: no gap between the two)
        o.p.xy -= o.n.xy * (0.5 + 2 * length(o.p) / w.focal);
        o.at = clipOf(w, o.p);
        return o;
    }

    fragment float4 levelFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], constant int& near [[buffer(3)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) { return softly(levelColour(in, w, cut, near), in.tone == kTrackBed ? 0 : 0.25); }

    /// Whether a place stands between the eye and the level.
    inline bool stoodBefore(constant World& w, texture2d_array<float> cut, float4 at, float3 p) {
        int level = cutLevel(w, at);
        float top = level == int(w.cutBy.z) ? w.cutUp.y : w.cutUp.x;
        return level > 0 && top < -0.5 && p.z > top + 0.1 && p.z < -0.1 && inCut(w, cut, p.xy * (top / p.z), level);
    }

    fragment float4 levelFading(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]], constant int& near [[buffer(3)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown)) discard_fragment();
        // (the side of the cut before the floor is `levelFront`'s)
        if (in.tone == kRim && dot(in.n, in.p) > 0) discard_fragment();
        // (the edge's outer side goes down into the land: across the level it stands behind the wall, and before it there is no land it would go into)
        if (in.tone == kLip && in.uv.x > 2250 && (dot(in.n, in.p) < 0 || stoodBefore(w, cut, in.at, in.p - float3(in.n.xy * 0.6, 0)))) discard_fragment();
        return softly(levelColour(in, w, cut, near), in.tone == kTrackBed ? 0 : 0.25);
    }

    /// The side of the cut before the level, over all that is behind it: the land goes on to the edge and hides what a pit's edge does, but the floor shines through a little. It has the land's own picture, where the eye has it.
    fragment float4 levelFront(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], constant float& shown [[buffer(2)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]]) {
        float3 p = in.p * min(1.0, in.deep / min(in.p.z, -0.01));
        float3 c = groundColour(g, pages, sight, p) * (w.dark > 0 || w.satellite > 0 ? 1 : 0.978);
        if (in.tone != kRim || dot(in.n, in.p) <= 0 || in.deep > -0.1) discard_fragment();
        // (all of it at its foot: there it goes over into the land without a line)
        float up = saturate(in.uv.y / max(in.uv.x, 1.0));
        return float4(hazed(w, c, p), 1) * mix(mix(0.66, 0.8, up), 1.0, 1 - smoothstep(0.0, 0.22, up)) * abs(shown);
    }

    fragment float4 levelGlass(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        float3 n = normalize(in.n), e = normalize(in.p);
        float a = mix(0.16, 0.5, pow(1 - abs(dot(n, e)), 3.0)) * abs(shown) * (1 - in.back);
        return float4(aired(w, tones[w.dark > 0.5 && w.satellite == 0][kPane], in.p), 1) * a;
    }

    /// The ground between the corridors: a plane, there where the outline is, and open where stairs lead down. `Place.offset`: its corner; `scale`: 1; a, b: how far it goes; c: how far it steps back.
    struct Soil { float4 at [[position]]; float3 p; float2 uv; float back [[flat]]; };
    vertex Soil soilVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]]) {
        float2 f = float2(i & 1, i >> 1);
        Soil o;
        o.p = float3(f * float2(place.a, place.b), 0) + place.offset;
        o.uv = f;
        o.back = place.c;
        o.at = clipOf(w, o.p);
        return o;
    }
    /// `slices`: of its outline and of where it is not, its tone, and whether it is darker towards its edge.
    fragment float4 soilFragment(Soil in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]], constant int4& slices [[buffer(3)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown)) discard_fragment();
        float edge = cut.sample(cutSampler, in.uv, slices.x).r;
        if (edge <= kCutEdge - 0.02) discard_fragment();
        if (slices.y > 0 && cut.sample(cutSampler, in.uv, slices.y).r > kCutEdge) discard_fragment();
        bool dark = w.dark > 0.5 && w.satellite == 0;
        float3 c = tones[dark][slices.z] * (1 - w.sun.w * (0.5 - 0.5 * w.sun.z) * 0.6);
        // (a little darker towards its edge: it lies lower than all round it)
        if (slices.w > 0) c *= 1 - w.shade * 0.5 * exp(-(edge - kCutEdge) * kFieldReach / 1.6);
        return float4(aired(w, mix(c, tones[dark][kSoil] * (dark ? 0.8 : 0.86), in.back), in.p), 1);
    }
    """
}
