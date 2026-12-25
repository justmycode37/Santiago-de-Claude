/// Bridges: what runs on a deck is painted there as the ground's picture has it on the land, and the rest has the houses' tones. Behind `GroundShader.source`.
enum BridgeShader {
    static let source = """
    struct Corner { short x, y, z, beside; char nx, ny, nz; uchar tone; ushort edge; short high; };
    static_assert(sizeof(Corner) == \(MemoryLayout<BridgeMesh.Vertex>.stride), "as in Swift");
    struct Out {
        float4 at [[position]];
        float3 p, n;
        /// Metres to the right of the middle, and above the land.
        float beside, high;
        // (the same on both sides of a deck; along it, it changes where that gets wider)
        float edge;
        int tone [[flat]];
    };

    // `Place.a`: metres of a corner's unit.
    vertex Out bridgeVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Corner c = corners[i];
        Out o;
        o.p = place.at(float3(c.x, c.y, c.z) * place.a);
        o.at = clipOf(w, o.p);
        // (where it comes down to the land it is in front of that, however roughly the land is known)
        o.at.z *= 1 + 0.7 * orderOf(w) / max(length(o.p), 10.0);
        o.n = float3(c.nx, c.ny, c.nz) / 127;
        o.beside = c.beside * 0.01;
        o.high = c.high * 0.1;
        o.edge = c.edge * 0.01;
        o.tone = c.tone;
        return o;
    }

    // How much of a pixel a line has that lies `off` from its middle and is `wide`; never thinner than `least` pixels, but paler.
    inline float lineOf(float off, float wide, float pixel, float least) {
        float w = max(wide, least * pixel);
        return saturate((w / 2 - abs(off)) / pixel + 0.5) * min(1.0, wide / w + 0.35);
    }

    inline float4 bridgeColour(Out in, constant World& w, const device Ground& g, texture2d_array<float> pages, texture2d<float> sight) {
        float3 n = normalize(in.n);
        bool isTop = n.z > 0.25;
        if (abs(n.z) < 0.25 && dot(n, in.p) > 0) n = -n;
        int dark = w.dark > 0.5;
        float isRoof = smoothstep(0.25, 0.4, n.z), light = 0.5 + 0.5 * dot(n, w.sun.xyz), full = 0.5 + 0.5 * w.sun.z;
        float3 c = (w.satellite > 0 ? float3(0.62, 0.61, 0.59) : mix(w.wall.rgb, w.roof.rgb, isRoof)) * (1 - w.sun.w * (1 - light));
        // (what looks down has its light from the ground, and little of it)
        c *= 1 - 0.3 * saturate(-n.z);
        c *= 1 - w.shade * (1 - isRoof) * exp(-max(0.0, in.high) / 3.5);
        // Concrete is as soft as a house; what is painted on a deck is as sharp as the ground's picture.
        float soft = 1;
        if (isTop && in.tone < 8) {
            float x = abs(in.beside), pixel = max(fwidth(in.beside), 0.002);
            float3 way = c;
            float on = 0;
            if (w.satellite > 0) {
                way = groundPicture(g, pages, sight, in.p).rgb;
                on = 1;
            } else if (in.tone < 2) {
                // A pale bed with two rails.
                float gauge = in.tone == 0 ? 0.7175 : 0.5;
                way = dark ? float3(0.145) : float3(0.78);
                float rail = lineOf(x - gauge, 0.09, pixel, 1.1) * (1 - 0.75 * smoothstep(0.12, 0.7, pixel));
                way = mix(way, dark ? float3(0.55) : float3(0.64), rail);
                on = saturate((in.edge + 0.25 - x) / pixel + 0.5);
            } else if (in.tone == 7) {
                // Rails in a road.
                way = dark ? float3(0.22) : float3(1);
                way = mix(way, dark ? float3(0.45) : float3(0.68), lineOf(x - 0.5, 0.07, pixel, 1.0) * (1 - 0.6 * smoothstep(0.12, 0.7, pixel)));
                on = 1;
            } else if (in.tone < 5) {
                // White between two fine grey lines.
                way = dark ? (in.tone == 2 ? float3(0.267) : float3(0.22)) : float3(1);
                float line = lineOf(x - in.edge, 0.12, pixel, 1.0) * (in.tone == 4 ? 0.7 : 1);
                way = mix(way, dark ? float3(0.065) : float3(in.tone == 2 ? 0.737 : 0.808), line);
                on = saturate((in.edge + 0.06 - x) / pixel + 0.5);
            }
            // Flat it has the colour it is given, as the land has.
            way *= (1 - w.sun.w * (1 - light)) / (1 - w.sun.w * (1 - full)) * (dark || w.satellite > 0 ? 1 : 1 - 0.022 * w.rise);
            c = mix(c, way, on);
            soft = 1 - on;
        }
        return softly(hazed(w, c, in.p), soft);
    }

    fragment float4 bridgeFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]]) { return bridgeColour(in, w, g, pages, sight); }

    fragment float4 bridgeFading(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], constant float& shown [[buffer(2)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]]) {
        if (dithered(in.at, shown)) discard_fragment();
        return bridgeColour(in, w, g, pages, sight);
    }
    """
}
