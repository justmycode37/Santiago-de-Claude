import Foundation

enum StationShader {
    /// `StationTone`'s order: light, dark.
    private static let tones: [(UInt32, UInt32)] = [
        (0xE6E6E6, 0x2B2C2D), (0xD2D2D2, 0x242526), (0xCDCDCC, 0x1D1E1E), (0xE0E0E0, 0x434445), (0xA3A4A5, 0x8C8D8E), (0xE4E4E4, 0x5C5D5E), (0xFFFFFF, 0x4A4C4E), (0xE5E5E5, 0x323436), (0xE2E2E2, 0x434445), (0xC8C8C8, 0x2A2B2C),
        (0x176B87, 0x2C7D99), (0x3A4246, 0x202324), (0xFFFFFF, 0xF1F3F4), (0xC6C6C6, 0x525354), (0xD6D3CC, 0x5A5B5B), (0xD9DBDC, 0x8A8D8F), (0x8E9091, 0x7B7D7E), (0x3A3C3D, 0x202122),
        (0xCDCDCC, 0x1D1E1E), (0xEBEBEB, 0x323334), (0xE4E4E4, 0x292A2B), (0xDFE2E3, 0x3C3D3E),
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
        half3 n;
        float2 uv;
        half shade, share, haze;
        int tone [[flat]];
        int well [[flat]];
    };

    /// As if it stood this much higher, metres, but only for what hides what: the land is drawn simpler than it is, flattens the steps between
    /// platforms and tracks, and would poke through. The way a ray saves by that depends on the ray alone: so a station's own things, and
    /// vehicles that do the same, keep their order. (`Place.c`: `StationPart.before`, more where the land is still coarse)
    inline float4 forward(float4 at, float3 p, float d, float by) {
        float nearer = min(by * d / max(-p.z, 0.02f * d), 4.0f * by);
        at.z *= d / max(d - nearer, d * 0.5f);
        return at;
    }

    inline Out cornerOut(Corner c, constant World& w, constant Place& place) {
        Out o;
        o.p = place.at(float3(c.x, c.y, c.z) * place.b);
        float d = length(o.p);
        o.n = half3(float3(c.nx, c.ny, c.nz) * (1.0f / 127.0f));
        o.uv = float2(c.u, c.v);
        o.shade = half(c.shade * (1.0f / 255.0f));
        o.share = half(c.share * (1.0f / 127.0f));
        o.haze = hazeFactor(w, d);
        o.tone = c.tone;
        o.well = 0;
        // (the safety line lies on a platform that is not quite even)
        o.at = forward(clipOf(w, o.p), o.p, d, place.c + (c.tone == kKerb ? 0.15f : 0.0f));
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

    inline half3 stationColour(Out in, constant World& w) {
        int dark = w.dark > 0.5;
        // (roofs and walls have the tones of all houses)
        float3 c = in.tone == 6 ? w.roof.rgb : in.tone == 7 ? w.wall.rgb : tones[dark][in.tone], n = normalize(float3(in.n));
        n = dot(n, in.p) > 0 ? -n : n;
        if (in.tone == kTrack || in.tone == kStreet) {
            float2 at = in.uv / float2(32, 512);
            c = trackColour(at, fwidth(at), in.tone, w, dark);
        } else if (in.tone == kKerb) {
            float v = in.uv.y / 512, d = max(fwidth(v), 0.002f);
            // (from afar a white line of 15 cm shines more than it is wide: it gets fainter, and is gone where it is a tenth of a pixel)
            float from = mix(1.0f, 0.35f, smoothstep(0.05f, 0.4f, d));
            c = mix(c, dark ? float3(0.80f) : float3(1.12f), stripe(v, 0.78f, 0.93f, d) * from * (dark ? 0.8f : 1.0f));
            // (white on white is only seen by the shade beside it)
            if (!dark) c *= 1.0f - 0.10f * from * (stripe(v, 0.72f, 0.78f, d) + stripe(v, 0.93f, 0.99f, d));
        }
        half isRoof = half(smoothstep(0.25f, 0.4f, n.z)), light = 0.5h + 0.5h * half(dot(n, w.sun.xyz));
        half3 ch = half3(c);
        ch *= 1.0h - half(w.sun.w) * (1.0h - light);
        // what looks down only gets light from the ground
        ch *= 1.0h - 0.22h * saturate(half(-n.z));
        ch *= 0.45h + 0.55h * in.shade;
        if (in.tone == 7) ch *= 1.0h - half(w.shade) * (1.0h - isRoof) * exp(-max(0.0h, half(in.uv.y * (1.0f / 89.6f))));
        // A little petrol, the houses' own: their walls, and as good as nothing of it on roofs. What lies on the ground is as grey as the map.
        if (in.tone == 6 || in.tone == 7) ch *= mix(half3(1.0h), half3(petrol(w)), in.tone == 7 ? 1.0h : half(kRoofPetrol));
        return mix(ch, half3(w.haze.rgb), in.haze);
    }

    /// Roofs and walls as the houses, platforms and furniture half of it; what is painted on the ground, signs and letters stay sharp.
    inline half softness(int tone) { return tone == 6 || tone == 7 ? 1.0h : tone == kTrack || tone == kKerb || tone == kStreet || tone == kSign || tone == kInk || tone == kFace || tone == 4 ? 0.0h : 0.5h; }

    fragment half4 stationFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) { return softlyHalf(stationColour(in, w), softness(in.tone)); }

    fragment half4 stationFading(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        if (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown)) discard_fragment();
        return softlyHalf(stationColour(in, w), softness(in.tone));
    }

    /// The end of a track: thinner and thinner, over the lines of the ground.
    fragment half4 stationTail(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        half a = smoothstep(0.0h, 1.0h, in.share) * half(abs(shown));
        return half4(stationColour(in, w), 1.0h) * a;
    }

    // A flight under the ground, seen through its mouth. The land has no hole there: so each corner gets the depth its ray has in the mouth's
    // plane (that is even over a triangle on the screen, as a plane's depth is), a hair behind it by how deep it lies. It is in front of
    // the land and of the platform round it, and rays that do not pass the mouth are dropped.
    struct Well { float4 at [[position]]; float3 p; half3 n; half shade, haze; int tone [[flat]]; int well [[flat]]; };
    vertex Well wellVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]], device const Mouth* mouths [[buffer(4)]]) {
        Out o = cornerOut(corners[i], w, place);
        float d = length(o.p);
        Well r = { clipOf(w, o.p), o.p, o.n, o.shade, o.haze, o.tone, corners[i].u };
        float h = place.at(float3(0, 0, mouths[r.well].height)).z + 0.03f;
        // (the eye is above the mouth, or there is nothing to see)
        float t = h < -0.5f && o.p.z < h ? h / o.p.z : 1.0f;
        float4 q = clipOf(w, o.p * t);
        float own = r.at.z / r.at.w;
        // a corner in the plane or behind the eye keeps its own depth
        r.at = forward(r.at, o.p, d, place.c);
        if (r.at.w > 0.5f && q.w > 0.5f) { float4 f = forward(q, o.p * t, d * t, place.c + 0.04f); r.at.z = mix(f.z / f.w, own, 0.0002f) * r.at.w; }
        return r;
    }
    fragment half4 wellFragment(Well in [[stage_in]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Mouth* mouths [[buffer(4)]], constant float& shown [[buffer(3)]]) {
        Mouth m = mouths[in.well];
        float h = m.height * place.rise + place.offset.z + 0.03f;
        if (h > -0.5f) discard_fragment();
        float2 q = in.p.xy * min(1.0f, h / min(in.p.z, h)), d = q - (m.middle * place.scale + place.offset.xy);
        float2 a = abs(float2(dot(d, m.along), dot(d, float2(-m.along.y, m.along.x)))) / place.scale;
        if (a.x > m.size.x || a.y > m.size.y || dithered(in.at, abs(shown))) discard_fragment();
        Out o = { in.at, in.p, in.n, float2(0, 3200), in.shade, 1.0h, in.haze, in.tone, 0 };
        half3 c = stationColour(o, w);
        // darker the deeper it is
        half deep = half(max(0.0f, (h - in.p.z) / max(place.rise, 0.05f)));
        return half4(c * mix(0.42h, 1.0h, exp(-deep * (1.0h / 3.2h))), 1.0h);
    }

    // Letters: from their picture, as sharp as it has them.
    struct Letter { float4 at [[position]]; float3 p; half3 n; float2 uv; half haze; };
    vertex Letter letterVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Out o = cornerOut(corners[i], w, place);
        float d = length(o.p);
        return { forward(clipOf(w, o.p), o.p, d, place.c + 0.01f), o.p, o.n, o.uv * (1.0f / 32000.0f), o.haze };
    }
    fragment half4 letterFragment(Letter in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]], texture2d<half> letters [[texture(4)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(4));
        // (from behind it is the other side's)
        if (dot(float3(in.n), in.p) > 0) discard_fragment();
        half a = letters.sample(s, in.uv).r * half(abs(shown));
        return half4(mix(half3(w.dark > 0.5 ? 0.94h : 1.0h), half3(w.haze.rgb), in.haze), 1.0h) * a;
    }

    fragment half4 glassFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        float3 n = normalize(float3(in.n)), e = normalize(in.p);
        half f = 1.0h - half(abs(dot(n, e)));
        half a = mix(0.20h, 0.55h, f * f * f) * half(abs(shown));
        return half4(mix(half3(tones[w.dark > 0.5][kGlass]), half3(w.haze.rgb), in.haze), 1.0h) * a;
    }

    fragment Sheet sheetFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) {
        float3 n = normalize(float3(in.n));
        return sheetOf(w, dot(n, in.p) > 0 ? -n : n, in.p);
    }

    struct Shadow { float4 at [[position]]; half much; };
    /// The soft shadow of such a roof on the platform, as the houses' canopies have it: four times, each a little to another side. (`v`: how high over the platform)
    vertex Shadow sheetShadowVertex(uint i [[vertex_id]], uint copy [[instance_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Corner c = corners[i];
        float high = c.v * (1.0f / 32.0f);
        Shadow o;
        if (c.nz < 32 || high < 1.0f) { o.at = float4(NAN); o.much = 0; return o; }
        float3 p = float3(c.x, c.y, c.z) * place.b;
        p.z -= high - 0.03f;
        p.xy += float2(copy & 1 ? 0.8f : -0.8f, copy & 2 ? 0.8f : -0.8f) - w.sun.xy / w.sun.z * high * 0.4f;
        float3 eye = place.at(p);
        float d = length(eye);
        o.at = forward(clipOf(w, eye), eye, d, place.c + 0.2f);
        o.much = half(w.shade * 0.24f * (1.0f - smoothstep(600.0f, 1500.0f, d)) * place.rise);
        return o;
    }
    fragment half4 sheetShadowFragment(Shadow in [[stage_in]]) { return half4(0, 0, 0, in.much); }

    struct Wire { float4 at [[position]]; half3 colour; half share; };
    vertex Wire wireVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Corner c = corners[i];
        Out o = cornerOut(c, w, place);
        float3 d = float3(c.nx, c.ny, c.nz) * (1.0f / 127.0f), side = normalize(cross(d, o.p));
        float away = length(o.p);
        // 1.4 cm, but at least 0.7 pixels: thinner ones are paler instead
        float one = away / w.focal, wide = max(0.007f, 0.35f * one);
        o.p += side * wide * (c.v < 0 ? -1.0f : 1.0f);
        half share = half(clamp(0.007f / wide, 0.08f, 1.0f) * saturate((180.0f - away) * (1.0f / 110.0f)));
        half3 col = mix(half3(tones[w.dark > 0.5][16] * 0.8f), half3(w.haze.rgb), o.haze);
        return { forward(clipOf(w, o.p), o.p, away, place.c), col, share };
    }
    fragment half4 wireFragment(Wire in [[stage_in]], constant float& shown [[buffer(2)]]) {
        return half4(in.colour, 1.0h) * (in.share * half(abs(shown)));
    }
    """
}
