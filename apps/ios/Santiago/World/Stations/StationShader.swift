import Foundation

/// Behind `GroundShader.source`: over the aerial pictures what one sees of a station from above has its colour from there.
enum StationShader {
    /// `StationTone`'s order: light, dark.
    private static let tones: [(UInt32, UInt32)] = [
        (0xE6E6E6, 0x2B2C2D), (0xD2D2D2, 0x242526), (0xCDCDCC, 0x1D1E1E), (0xE0E0E0, 0x434445), (0xA3A4A5, 0x8C8D8E), (
            0xE4E4E4,
            0x5C5D5E
        ), (0xFFFFFF, 0x4A4C4E), (0xE5E5E5, 0x323436), (0xE2E2E2, 0x434445), (0xC8C8C8, 0x2A2B2C),
        (0x176B87, 0x2C7D99), (0x3A4246, 0x202324), (0xFFFFFF, 0xF1F3F4), (0xC6C6C6, 0x525354), (0xD6D3CC, 0x5A5B5B), (
            0xD9DBDC,
            0x8A8D8F
        ), (0x8E9091, 0x7B7D7E), (0x3A3C3D, 0x202122),
        (0xCDCDCC, 0x1D1E1E), (0xEBEBEB, 0x323334), (0xE4E4E4, 0x292A2B), (0xDFE2E3, 0x3C3D3E),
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
    struct Corner { short x, y, z; uchar tone, shade; char nx, ny, nz, share; short u, v; };
    struct Mouth { float2 middle, along, size; float height, pad; };
    constant int kTrack = 18, kKerb = 19, kStreet = 20, kPost = 5, kSign = 10, kInk = 11, kFace = 12, kGlass = 15;

    /// `Place`: a, how much of it is there (0…1; below 0, the other pixels); b, metres of a step; c, see `forward`.
    struct Out {
        float4 at [[position]];
        float3 p;
        float3 n;
        float2 uv;
        float shade, share;
        int tone [[flat]];
        int well [[flat]];
    };

    inline Out cornerOut(Corner c, constant World& w, constant Place& place) {
        Out o;
        float3 step = float3(c.x, c.y, c.z);
        // (only in the tour's film: `WorldStationMesh.steel`)
        if (c.tone == 4 && c.u > 50) { int y = int(char(c.v & 0xff)); step += float3((int(c.v) - y) / 256, y, int(c.share)) / 254; }
        o.p = place.at(step * place.b);
        o.n = float3(c.nx, c.ny, c.nz) / 127;
        o.uv = float2(c.u, c.v);
        o.shade = c.shade / 255.0;
        o.share = c.share / 127.0;
        o.tone = c.tone;
        o.well = 0;
        // (the safety line lies on a platform that is not quite even)
        o.at = forward(w, clipOf(w, o.p), o.p, place.c + (c.tone == kKerb ? 0.15 : 0));
        return o;
    }

    vertex Out stationVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        return cornerOut(corners[i], w, place);
    }

    /// How much of a pixel a stripe from `a` to `b` covers, where `x` is and `d` is how wide the pixel is there.
    inline float stripe(float x, float a, float b, float d) { return saturate((min(x + d / 2, b) - max(x - d / 2, a)) / d); }

    /// What is painted along a ribbon. `at`: metres along, and across in halves of the gauge.
    inline float3 trackColour(float2 at, float2 d, int tone, constant World& w, int dark) {
        float3 c = tones[dark][tone], sleeper = dark ? float3(0.20, 0.202, 0.203) : float3(0.745, 0.745, 0.74), rail = tones[dark][4];
        float across = abs(at.y);
        if (tone == kTrack) {
            float period = 0.6, x = fract(at.x / period) * period, dx = max(d.x, 0.004);
            // (as wide as the pattern itself: its mean)
            float s = dx > period ? 0.26 / period : stripe(x, 0.17, 0.43, dx) + stripe(x + period, 0.17, 0.43, dx) + stripe(x - period, 0.17, 0.43, dx);
            // (seen one by one or not at all: from afar they would be a grey haze)
            s *= stripe(across, -1, 1.68, max(d.y, 0.004)) * (1 - smoothstep(0.12, 0.5, dx));
            c = mix(c, sleeper, s);
        }
        float dy = max(d.y, 0.004);
        return mix(c, rail, stripe(across, 0.952, 1.048, dy) * mix(1.0, 0.5, smoothstep(0.15, 1.2, dy)));
    }

    inline float3 stationColour(Out in, constant World& w, const device Ground& g, texture2d_array<float> pages, texture2d<float> sight, bool isAbove = true) {
        int dark = w.dark > 0.5;
        // (roofs and walls have the tones of all houses)
        float3 c = in.tone == 6 ? w.roof.rgb : in.tone == 7 ? w.wall.rgb : tones[dark][in.tone], n = normalize(in.n);
        n = dot(n, in.p) > 0 ? -n : n;
        if (in.tone == kTrack || in.tone == kStreet) {
            float2 at = in.uv / float2(32, 512);
            c = trackColour(at, fwidth(at), in.tone, w, dark);
        } else if (in.tone == kKerb) {
            float v = in.uv.y / 512, d = max(fwidth(v), 0.002);
            // (from afar a white line of 15 cm shines more than it is wide: it gets fainter, and is gone where it is a tenth of a pixel)
            float from = mix(1.0, 0.35, smoothstep(0.05, 0.4, d));
            c = mix(c, dark ? float3(0.80) : float3(1.12), stripe(v, 0.78, 0.93, d) * from * (dark ? 0.8 : 1));
            // (white on white is only seen by the shade beside it)
            if (!dark) c *= 1 - 0.10 * from * (stripe(v, 0.72, 0.78, d) + stripe(v, 0.93, 0.99, d));
        }
        // (only in the tour's film: `WorldStationMesh.steel`)
        if (in.tone == 4 && in.uv.x > 50) {
            float d = max(fwidth(in.uv.x), 0.5);
            c = in.uv.x < 250 ? mix(float3(dark ? 0.27 : 0.50), float3(dark ? 0.60 : 0.95, dark ? 0.61 : 0.955, dark ? 0.62 : 0.96), 1 - smoothstep(30 - d, 30 + d, abs(in.uv.x - 150)))
                              : float3(mix(mix(dark ? 0.24 : 0.52, dark ? 0.12 : 0.40, smoothstep(325 - d, 325 + d, in.uv.x)), dark ? 0.17 : 0.72, smoothstep(372 - d, 372 + d, in.uv.x)));
        }
        float isRoof = smoothstep(0.25, 0.4, n.z), light = 0.5 + 0.5 * dot(n, w.sun.xyz);
        // (what is painted, signs and clocks keep their colours; the sun is in the photo already)
        if (w.satellite > 0 && !(in.tone >= kSign && in.tone <= kFace)) {
            // (no photo shows what lies under the ground)
            c = mix(min(c, 1.0) * 0.72, groundPicture(g, pages, sight, in.p).rgb, isAbove ? isRoof : 0);
            light = mix(light, 1, 0.65 * isRoof);
        }
        c *= 1 - w.sun.w * (1 - light);
        // what looks down only gets light from the ground
        c *= 1 - 0.22 * saturate(-n.z);
        c *= 0.45 + 0.55 * in.shade;
        if (in.tone < 10 && in.tone != kTrack && in.tone != kKerb) c *= 1 - w.shade * (1 - isRoof) * exp(-max(0.0, in.uv.y / 32) / 2.8) * (in.tone == 7 ? 1 : 0.0);
        // A little petrol, the houses' own: their walls, and as good as nothing of it on roofs. What lies on the ground is as grey as the map.
        if (in.tone == 6 || in.tone == 7) c *= mix(float3(1), petrol(w), in.tone == 7 ? 1.0 : kRoofPetrol);
        return hazed(w, c, in.p);
    }

    /// Roofs and walls as the houses, platforms and furniture half of it; what is painted on the ground, signs and letters stay sharp.
    inline float softness(int tone) { return tone == 6 || tone == 7 ? 1 : tone == kTrack || tone == kKerb || tone == kStreet || tone == kSign || tone == kInk || tone == kFace || tone == 4 ? 0 : 0.5; }

    fragment float4 stationFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]]) {
        return softly(stationColour(in, w, g, pages, sight), softness(in.tone));
    }

    /// Posts, roofs, walls and signs.
    inline bool isOver(int tone) { return (tone >= 5 && tone <= 7) || (tone >= kSign && tone <= kFace); }

    fragment float4 stationFading(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], constant float& shown [[buffer(2)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (isOver(in.tone) ? cutOver(w, cut, in.at, in.p) : cutAway(w, cut, in.at, in.p)) discard_fragment();
        if (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown)) discard_fragment();
        return softly(stationColour(in, w, g, pages, sight), softness(in.tone));
    }

    /// The end of a track: thinner and thinner, over the lines of the ground.
    fragment float4 stationTail(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], constant float& shown [[buffer(2)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutAway(w, cut, in.at, in.p)) discard_fragment();
        float a = smoothstep(0, 1, in.share) * abs(shown);
        return float4(stationColour(in, w, g, pages, sight), 1) * a;
    }

    // A flight under the ground, seen through its mouth. The land has no hole there: so each corner gets the depth its ray has in the mouth's
    // plane (that is even over a triangle on the screen, as a plane's depth is), a hair behind it by how deep it lies. It is in front of
    // the land and of the platform round it, and rays that do not pass the mouth are dropped.
    struct Well { float4 at [[position]]; float3 p, n; float shade; int tone [[flat]]; int well [[flat]]; };
    vertex Well wellVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]], device const Mouth* mouths [[buffer(4)]]) {
        Out o = cornerOut(corners[i], w, place);
        Well r = { clipOf(w, o.p), o.p, o.n, o.shade, o.tone, corners[i].u };
        float h = place.at(float3(0, 0, mouths[r.well].height + 0.03)).z;
        // (the eye is above the mouth, or there is nothing to see)
        float t = h < -0.5 && o.p.z < h ? h / o.p.z : 1;
        float4 q = clipOf(w, o.p * t);
        float own = r.at.z / r.at.w;
        // a corner in the plane or behind the eye keeps its own depth
        r.at = forward(w, r.at, o.p, place.c);
        if (r.at.w > 0.5 && q.w > 0.5) { float4 f = forward(w, q, o.p * t, place.c + 0.04); r.at.z = mix(f.z / f.w, own, 0.0002) * r.at.w; }
        return r;
    }
    fragment float4 wellFragment(Well in [[stage_in]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Mouth* mouths [[buffer(4)]], constant float& shown [[buffer(3)]], const device Ground& g [[buffer(1)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutAway(w, cut, in.at, in.p)) discard_fragment();
        Mouth m = mouths[in.well];
        float h = (m.height + 0.03) * place.rise + place.offset.z;
        if (h > -0.5) discard_fragment();
        float2 q = in.p.xy * min(1.0, h / min(in.p.z, h)), d = q - (m.middle * place.scale + place.offset.xy);
        float2 a = abs(float2(dot(d, m.along), dot(d, float2(-m.along.y, m.along.x)))) / place.scale;
        // (round a level that is open all is calm: no pattern, but paler)
        bool isCalm = w.cutAt.z > 0;
        if (a.x > m.size.x || a.y > m.size.y || dithered(in.at, isCalm ? step(0.02, abs(shown)) : abs(shown))) discard_fragment();
        Out o = { in.at, in.p, mix(in.n, float3(0, 0, 1), isCalm ? smoothstep(0.05, 0.16, length(in.p) / w.focal) : 0.0), float2(0, 3200), in.shade, 1, in.tone, 0 };
        float3 c = stationColour(o, w, g, pages, sight, false);
        // darker the deeper it is
        float deep = max(0.0, (h - in.p.z) / max(place.rise, 0.05));
        return float4(mix(w.haze.rgb, c * mix(0.42, 1.0, exp(-deep / 3.2)), isCalm ? smoothstep(0, 1, abs(shown)) : 1.0), 1);
    }

    // Letters: from their picture, as sharp as it has them.
    struct Letter { float4 at [[position]]; float3 p, n; float2 uv; };
    vertex Letter letterVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Out o = cornerOut(corners[i], w, place);
        return { forward(w, clipOf(w, o.p), o.p, place.c + 0.01), o.p, o.n, o.uv / 32000 };
    }
    fragment float4 letterFragment(Letter in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]], texture2d<float> letters [[texture(4)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutOver(w, cut, in.at, in.p)) discard_fragment();
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(4));
        // (from behind it is the other side's)
        if (dot(in.n, in.p) > 0) discard_fragment();
        float a = letters.sample(s, in.uv).r * abs(shown);
        return float4(hazed(w, float3(w.dark > 0.5 ? 0.94 : 1.0), in.p), 1) * a;
    }

    fragment float4 glassFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutOver(w, cut, in.at, in.p)) discard_fragment();
        float3 n = normalize(in.n), e = normalize(in.p);
        float a = mix(0.20, 0.55, pow(1 - abs(dot(n, e)), 3.0)) * abs(shown);
        return float4(hazed(w, tones[w.dark > 0.5][kGlass], in.p), 1) * a;
    }

    fragment Sheet sheetFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutOver(w, cut, in.at, in.p)) discard_fragment();
        float3 n = normalize(in.n);
        return sheetOf(w, dot(n, in.p) > 0 ? -n : n, in.p);
    }

    /// All four samples, for the depth (`WorldPass.moving`).
    fragment void sheetCover(Out in [[stage_in]], constant World& w [[buffer(0)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutOver(w, cut, in.at, in.p)) discard_fragment();
    }

    struct Shadow { float4 at [[position]]; float3 p; float much; };
    /// The soft shadow of such a roof on the platform, as the houses' canopies have it: four times, each a little to another side. (`v`: how high over the platform)
    vertex Shadow sheetShadowVertex(uint i [[vertex_id]], uint copy [[instance_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Corner c = corners[i];
        float high = c.v / 32.0;
        float3 p = float3(c.x, c.y, c.z) * place.b;
        p.z -= high - 0.03;
        p.xy += float2(copy & 1 ? 0.8 : -0.8, copy & 2 ? 0.8 : -0.8) - w.sun.xy / w.sun.z * high * 0.4;
        float3 eye = place.at(p);
        Shadow o;
        o.p = eye;
        o.at = c.nz < 32 || high < 1 ? float4(0, 0, 0, 1) : forward(w, clipOf(w, eye), eye, place.c + 0.2);
        o.much = w.shade * 0.24 * (1 - smoothstep(600.0, 1500.0, length(eye))) * w.rise;
        return o;
    }
    fragment float4 sheetShadowFragment(Shadow in [[stage_in]], constant World& w [[buffer(0)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutOver(w, cut, in.at, in.p)) discard_fragment();
        return float4(0, 0, 0, in.much);
    }

    struct Wire { float4 at [[position]]; float3 p; float share; };
    vertex Wire wireVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Corner c = corners[i];
        Out o = cornerOut(c, w, place);
        float3 d = float3(c.nx, c.ny, c.nz) / 127, side = normalize(cross(d, o.p));
        // 1.4 cm, but at least 0.7 pixels: thinner ones are paler instead
        float one = length(o.p) / w.focal, wide = max(0.007, 0.35 * one);
        o.p += side * wide * (c.v < 0 ? -1 : 1);
        return { forward(w, clipOf(w, o.p), o.p, place.c), o.p, // (from afar the many wires of a station would be a haze over its tracks)
                 clamp(0.007 / wide, 0.08, 1.0) * saturate((180 - length(o.p)) / 110) };
    }
    fragment float4 wireFragment(Wire in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutOver(w, cut, in.at, in.p)) discard_fragment();
        return float4(hazed(w, tones[w.dark > 0.5][16] * 0.8, in.p), 1) * in.share * abs(shown);
    }
    """
}
