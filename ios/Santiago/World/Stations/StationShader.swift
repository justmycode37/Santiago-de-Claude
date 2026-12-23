import Foundation

enum StationShader {
    /// `StationTone`'s order: light, dark.
    private static let tones: [(UInt32, UInt32)] = [
        (0xEDEEEF, 0x4A4C4E), (0xDADBDC, 0x3B3D3F), (0xD8D8D7, 0x2A2C2D), (0xE2E2E2, 0x47494B), (0xA6A9AC, 0x8E9194), (0xE4E5E6, 0x5E6062), (0xFFFFFF, 0x434547), (0xEAEAEA, 0x36383A), (0xE8E9EA, 0x505254), (0xCDCECF, 0x2F3132),
        (0x176B87, 0x2C7D99), (0x3A4246, 0x202324), (0xFFFFFF, 0xF1F3F4), (0xB9C6CB, 0x4C6470), (0xD6D3CC, 0x5A5C5D), (0xBFD3DB, 0x7FA3B0), (0x8E9396, 0x7B7F82), (0x3A4246, 0x202324),
        (0xD8D8D7, 0x2A2C2D), (0xEDEEEF, 0x4A4C4E), (0xE8E9EA, 0x37393B),
    ]

    static var source: String {
        func rgb(_ h: UInt32) -> String { "float3(\(Float(h >> 16 & 255) / 255), \(Float(h >> 8 & 255) / 255), \(Float(h & 255) / 255))" }
        return "constant float3 tones[2][\(tones.count)] = {{\(tones.map { rgb($0.0) }.joined(separator: ", "))}, {\(tones.map { rgb($0.1) }.joined(separator: ", "))}};\n" + body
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

    /// As if it stood this much higher, metres, but only for what hides what: the land is drawn simpler than it is, flattens the steps between
    /// platforms and tracks, and would poke through. The way a ray saves by that depends on the ray alone: so a station's own things, and
    /// vehicles that do the same, keep their order. (`Place.c`: 0.7 m, more where the land is still coarse)
    inline float4 forward(float4 at, float3 p, float by) {
        float d = length(p), nearer = min(by * d / max(-p.z, 0.02 * d), 4 * by);
        at.z *= d / max(d - nearer, d * 0.5);
        return at;
    }

    inline Out cornerOut(Corner c, constant World& w, constant Place& place) {
        Out o;
        o.p = place.at(float3(c.x, c.y, c.z) * place.b);
        o.n = float3(c.nx, c.ny, c.nz) / 127;
        o.uv = float2(c.u, c.v);
        o.shade = c.shade / 255.0;
        o.share = c.share / 127.0;
        o.tone = c.tone;
        o.well = 0;
        // (the safety line lies on a platform that is not quite even)
        o.at = forward(clipOf(w, o.p), o.p, place.c + (c.tone == kKerb ? 0.15 : 0));
        return o;
    }

    vertex Out stationVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        return cornerOut(corners[i], w, place);
    }

    /// How much of a pixel a stripe from `a` to `b` covers, where `x` is and `d` is how wide the pixel is there.
    inline float stripe(float x, float a, float b, float d) { return saturate((min(x + d / 2, b) - max(x - d / 2, a)) / d); }

    /// What is painted along a ribbon. `at`: metres along, and across in halves of the gauge.
    inline float3 trackColour(float2 at, float2 d, int tone, constant World& w, int dark) {
        float3 c = tones[dark][tone], sleeper = dark ? float3(0.27, 0.28, 0.285) : float3(0.795, 0.795, 0.79), rail = tones[dark][4];
        float across = abs(at.y);
        if (tone == kTrack) {
            float period = 0.6, x = fract(at.x / period) * period, dx = max(d.x, 0.004);
            // (as wide as the pattern itself: its mean)
            float s = dx > period ? 0.26 / period : stripe(x, 0.17, 0.43, dx) + stripe(x + period, 0.17, 0.43, dx) + stripe(x - period, 0.17, 0.43, dx);
            s *= stripe(across, -1, 1.68, max(d.y, 0.004));
            c = mix(c, sleeper, s);
        }
        float dy = max(d.y, 0.004);
        return mix(c, rail, stripe(across, 0.952, 1.048, dy));
    }

    inline float3 stationColour(Out in, constant World& w) {
        int dark = w.dark > 0.5;
        // (roofs and walls have the tones of all houses)
        float3 c = in.tone == 6 ? w.roof.rgb : in.tone == 7 ? w.wall.rgb : tones[dark][in.tone], n = normalize(in.n);
        n = dot(n, in.p) > 0 ? -n : n;
        if (in.tone == kTrack || in.tone == kStreet) {
            float2 at = in.uv / float2(32, 512);
            c = trackColour(at, fwidth(at), in.tone, w, dark);
        } else if (in.tone == kKerb) {
            float v = in.uv.y / 512, d = max(fwidth(v), 0.002);
            c = mix(c, dark ? float3(0.86, 0.87, 0.88) : float3(1.12), stripe(v, 0.78, 0.93, d) * (dark ? 0.8 : 1));
            // (white on white is only seen by the shade beside it)
            if (!dark) c *= 1 - 0.13 * (stripe(v, 0.72, 0.78, d) + stripe(v, 0.93, 0.99, d));
        }
        float isRoof = smoothstep(0.25, 0.4, n.z), light = 0.5 + 0.5 * dot(n, w.sun.xyz);
        c *= 1 - w.sun.w * (1 - light);
        // what looks down only gets light from the ground
        c *= 1 - 0.22 * saturate(-n.z);
        c *= 0.45 + 0.55 * in.shade;
        if (in.tone < 10 && in.tone != kTrack && in.tone != kKerb) c *= 1 - w.shade * (1 - isRoof) * exp(-max(0.0, in.uv.y / 32) / 3.5) * (in.tone == 7 ? 1 : 0.0);
        // a station is a shade of petrol apart from the houses
        if (in.tone != kSign && in.tone != kFace && in.tone != kInk) {
            // (`BuildingShader`'s for its houses, half of it for what lies on the ground)
            float3 petrol = dark ? float3(0.87, 1.04, 1.09) : float3(0.915, 0.965, 0.972);
            c *= in.tone == 6 || in.tone == 7 ? petrol : mix(float3(1), petrol, 0.5);
        }
        return hazed(w, c, in.p);
    }

    fragment float4 stationFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) { return float4(stationColour(in, w), 1); }

    fragment float4 stationFading(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        if (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown)) discard_fragment();
        return float4(stationColour(in, w), 1);
    }

    /// The end of a track: thinner and thinner, over the lines of the ground.
    fragment float4 stationTail(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        float a = smoothstep(0, 1, in.share) * abs(shown);
        return float4(stationColour(in, w), 1) * a;
    }

    // A flight under the ground, seen through its mouth. The land has no hole there: so each corner gets the depth its ray has in the mouth's
    // plane (that is even over a triangle on the screen, as a plane's depth is), a hair behind it by how deep it lies. It is in front of
    // the land and of the platform round it, and rays that do not pass the mouth are dropped.
    struct Well { float4 at [[position]]; float3 p, n; float shade; int tone [[flat]]; int well [[flat]]; };
    vertex Well wellVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]], device const Mouth* mouths [[buffer(4)]]) {
        Out o = cornerOut(corners[i], w, place);
        Well r = { clipOf(w, o.p), o.p, o.n, o.shade, o.tone, corners[i].u };
        float h = place.at(float3(0, 0, mouths[r.well].height)).z + 0.03;
        // (the eye is above the mouth, or there is nothing to see)
        float t = h < -0.5 && o.p.z < h ? h / o.p.z : 1;
        float4 q = clipOf(w, o.p * t);
        float own = r.at.z / r.at.w;
        // a corner in the plane or behind the eye keeps its own depth
        r.at = forward(r.at, o.p, place.c);
        if (r.at.w > 0.5 && q.w > 0.5) { float4 f = forward(q, o.p * t, place.c + 0.04); r.at.z = mix(f.z / f.w, own, 0.0002) * r.at.w; }
        return r;
    }
    fragment float4 wellFragment(Well in [[stage_in]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Mouth* mouths [[buffer(4)]], constant float& shown [[buffer(3)]]) {
        Mouth m = mouths[in.well];
        float h = m.height * place.rise + place.offset.z + 0.03;
        if (h > -0.5) discard_fragment();
        float2 q = in.p.xy * min(1.0, h / min(in.p.z, h)), d = q - (m.middle * place.scale + place.offset.xy);
        float2 a = abs(float2(dot(d, m.along), dot(d, float2(-m.along.y, m.along.x)))) / place.scale;
        if (a.x > m.size.x || a.y > m.size.y || dithered(in.at, abs(shown))) discard_fragment();
        Out o = { in.at, in.p, in.n, float2(0, 3200), in.shade, 1, in.tone, 0 };
        float3 c = stationColour(o, w);
        // darker the deeper it is
        float deep = max(0.0, (h - in.p.z) / max(place.rise, 0.05));
        return float4(c * mix(0.42, 1.0, exp(-deep / 3.2)), 1);
    }

    // Letters: from their picture, as sharp as it has them.
    struct Letter { float4 at [[position]]; float3 p, n; float2 uv; };
    vertex Letter letterVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Out o = cornerOut(corners[i], w, place);
        return { forward(clipOf(w, o.p), o.p, place.c + 0.01), o.p, o.n, o.uv / 32000 };
    }
    fragment float4 letterFragment(Letter in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]], texture2d<float> letters [[texture(4)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(4));
        // (from behind it is the other side's)
        if (dot(in.n, in.p) > 0) discard_fragment();
        float a = letters.sample(s, in.uv).r * abs(shown);
        return float4(hazed(w, float3(w.dark > 0.5 ? 0.94 : 1.0), in.p), 1) * a;
    }

    fragment float4 glassFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        float3 n = normalize(in.n), e = normalize(in.p);
        float a = mix(0.20, 0.55, pow(1 - abs(dot(n, e)), 3.0)) * abs(shown);
        return float4(hazed(w, tones[w.dark > 0.5][kGlass], in.p), 1) * a;
    }

    struct Wire { float4 at [[position]]; float3 p; float share; };
    vertex Wire wireVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Corner c = corners[i];
        Out o = cornerOut(c, w, place);
        float3 d = float3(c.nx, c.ny, c.nz) / 127, side = normalize(cross(d, o.p));
        // 1.4 cm, but at least 0.7 pixels: thinner ones are paler instead
        float one = length(o.p) / w.focal, wide = max(0.007, 0.35 * one);
        o.p += side * wide * (c.v < 0 ? -1 : 1);
        return { forward(clipOf(w, o.p), o.p, place.c), o.p, clamp(0.007 / wide, 0.12, 1.0) * saturate(1.6 - length(o.p) / 220) };
    }
    fragment float4 wireFragment(Wire in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        return float4(hazed(w, tones[w.dark > 0.5][16] * 0.8, in.p), 1) * in.share * abs(shown);
    }
    """
}
