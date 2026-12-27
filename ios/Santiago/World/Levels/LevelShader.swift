/// The levels of a station (`LevelPart`), after `GroundShader.source`. One even tone a face, as all of the drawn world; the light comes from where it comes for the houses.
nonisolated enum LevelShader {
    /// `LevelTone`'s order: light, dark.
    private static let tones: [(UInt32, UInt32)] = [
        (0xFFFFFF, 0x494C4E), (0xF1F1F1, 0x434547), (0xD9D9D9, 0x303234), (0xF3F3F3, 0x505355), (0xBFC1C3, 0x6B6E70), (0xE4E6E7, 0x424446), (0xE9EBEC, 0x505254), (0xF2F2F2, 0x5A5C5E), (0xC4C6C8, 0x343637),
        (0x8A8E91, 0x26282A), (0xF7F7F7, 0xC4C7C9), (0x5E6265, 0x8C9093), (0xCDCDCC, 0x1D1E1E), (0xFFFFFF, 0xB4B6B8), (0x9A9EA1, 0x8A8D90), (0xD5DDE1, 0x8A9BA3), (0xCED0D2, 0x5C5E60), (0xC9CACB, 0x232425), (0xD6D7D8, 0x1C1D1E),
        (0xDDDEDF, 0x2A2C2D),
    ]

    static var source: String {
        func rgb(_ h: UInt32) -> String { "float3(\(Float(h >> 16 & 255) / 255), \(Float(h >> 8 & 255) / 255), \(Float(h & 255) / 255))" }
        return "constant float3 tones[2][\(tones.count)] = {{\(tones.map { rgb($0.0) }.joined(separator: ", "))}, {\(tones.map { rgb($0.1) }.joined(separator: ", "))}};\n" + body
    }

    private static let body = """
    struct Corner { short x, y, z; uchar tone, pad; char nx, ny, nz, pad2; short u, v; };
    constant int kTrackBed = \(LevelTone.track.rawValue), kWall = \(LevelTone.wall.rawValue), kRoom = \(LevelTone.room.rawValue), kPillar = \(LevelTone.pillar.rawValue), kRim = \(LevelTone.rim.rawValue), kFloor = \(LevelTone.floor.rawValue), kPlatform = \(LevelTone.platform.rawValue), kSoil = \(LevelTone.soil.rawValue), kEarth = \(LevelTone.earth.rawValue), kPane = \(LevelTone.pane.rawValue);

    /// `Place`: a, how much of it is there (0…1; below 0, the other pixels); b, metres of a step; c, how far it steps back for lying under the level that is looked at.
    struct Out {
        float4 at [[position]];
        float3 p, n;
        float2 uv;
        float back [[flat]];
        int tone [[flat]];
    };

    vertex Out levelVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Corner c = corners[i];
        Out o;
        o.p = place.at(float3(c.x, c.y, c.z) * place.b);
        o.n = float3(c.nx, c.ny, c.nz) / 127;
        o.uv = float2(c.u, c.v);
        o.back = place.c;
        o.tone = c.tone;
        o.at = clipOf(w, o.p);
        return o;
    }

    /// How much of a pixel a stripe from `a` to `b` covers, where `x` is and `d` is how wide the pixel is there.
    inline float stripe(float x, float a, float b, float d) { return saturate((min(x + d / 2, b) - max(x - d / 2, a)) / d); }

    /// Sleepers and rails, as the stations have them. `at`: metres along, and across in halves of the gauge.
    inline float3 trackOf(float2 at, float2 d, float3 bed, bool dark) {
        float across = abs(at.y), period = 0.6, x = fract(at.x / period) * period, dx = max(d.x, 0.004), dy = max(d.y, 0.004);
        float s = dx > period ? 0.26 / period : stripe(x, 0.17, 0.43, dx) + stripe(x + period, 0.17, 0.43, dx) + stripe(x - period, 0.17, 0.43, dx);
        s *= stripe(across, -1, 1.68, dy) * (1 - smoothstep(0.12, 0.5, dx));
        float3 c = mix(bed, dark ? float3(0.20, 0.202, 0.203) : float3(0.745, 0.745, 0.74), s);
        return mix(c, dark ? float3(0.55) : float3(0.64), stripe(across, 0.952, 1.048, dy) * mix(1.0, 0.5, smoothstep(0.15, 1.2, dy)));
    }

    constant float kFieldReach = \(255.0 / 127 * Double(LevelField.reach));

    /// `room`: the picture that says how far a place is from the ground beside the floor; 0: there is none.
    inline float3 levelColour(Out in, constant World& w, texture2d_array<float> cut, int room) {
        // (over the aerial pictures it is the light one: no photo shows what lies under the ground)
        bool dark = w.dark > 0.5 && w.satellite == 0;
        float3 c = tones[dark][in.tone], n = normalize(in.n);
        n = dot(n, in.p) > 0 ? -n : n;
        if (in.tone == kTrackBed) { float2 at = in.uv / float2(32, 512); c = trackOf(at, fwidth(at), c, dark); }
        float light = 0.5 + 0.5 * dot(n, w.sun.xyz), high = max(0.0, in.uv.y / 32);
        c *= 1 - w.sun.w * (1 - light) * (n.z > 0.9 ? 0.6 : 1.0);
        c *= 1 - 0.22 * saturate(-n.z);
        // (darker where a wall meets its floor, and down the cut through the ground)
        if (in.tone == kWall || in.tone == kRoom || in.tone == kPillar) c *= 1 - w.shade * 0.8 * exp(-high / 0.7);
        // (and the floor along its walls: a room, not a sheet of paper)
        if (room > 0 && (in.tone == kFloor || in.tone == kPlatform)) c *= 1 - w.shade * 0.42 * exp(-max(0.0, cut.sample(cutSampler, (in.p.xy - w.cutAt.xy) * w.cutAt.zw, uint(room)).r - kCutEdge) * kFieldReach / 0.9);
        if (in.tone == kRim) c *= 1 - w.shade * 0.9 * exp(-high / 3.5);
        c = mix(c, tones[dark][kSoil] * (dark ? 0.8 : 0.86), in.back);
        return aired(w, c, in.p);
    }

    fragment float4 levelFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], constant int& room [[buffer(3)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) { return softly(levelColour(in, w, cut, room), in.tone == kTrackBed ? 0 : 0.25); }

    fragment float4 levelFading(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]], constant int& room [[buffer(3)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown)) discard_fragment();
        // (of the cut round it one sees the far side: the near one would stand before the floor)
        if (in.tone == kRim && dot(in.n, in.p) > 0) discard_fragment();
        return softly(levelColour(in, w, cut, room), in.tone == kTrackBed ? 0 : 0.25);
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
