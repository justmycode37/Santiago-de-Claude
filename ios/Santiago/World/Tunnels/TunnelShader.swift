/// The mouths of tunnels: walls and what runs in them as `BridgeShader` has them, darker the further in. Behind `GroundShader.source` and `BridgeShader.source`.
enum TunnelShader {
    static let source = """
    static_assert(sizeof(Corner) == \(MemoryLayout<TunnelMesh.Vertex>.stride), "as in Swift");
    struct TunnelOut {
        float4 at [[position]];
        float3 p, n;
        float beside, high;
        /// Metres inside; outside less than nothing.
        float inside;
        float edge;
        int tone [[flat]];
    };
    struct TunnelPoint { TunnelOut out; float cut [[clip_distance]] [1]; };

    // `Place.a`: metres of a corner's unit.
    vertex TunnelPoint tunnelVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Corner c = corners[i];
        bool isInside = c.tone >= \(TunnelMesh.inside);
        TunnelPoint all;
        thread TunnelOut& o = all.out;
        o.p = place.at(float3(c.x, c.y, c.z) * place.a);
        o.at = clipOf(w, o.p);
        // (in front of the land, however roughly that is known)
        o.at.z *= 1 + 0.7 * orderOf(w) * w.forward / max(length(o.p), 10.0);
        o.n = float3(c.nx, c.ny, c.nz) / 127;
        o.beside = c.beside * 0.01;
        o.high = isInside ? 100 : c.high * 0.1;
        o.inside = isInside ? c.high * 0.1 : -1;
        o.edge = c.edge * 0.01;
        o.tone = isInside ? c.tone - \(TunnelMesh.inside) : c.tone;
        all.cut[0] = 1;
        if (o.tone == \(TunnelMesh.lining)) {
            // (it is not there for whoever looks at it from outside, through the land over it: `TunnelMesh.Vertex.face`)
            int y = ((int(c.beside) + 128) & 255) - 128;
            // (up to 3° from behind it stays, as exactly as its corners are known: rather that than a slit)
            all.cut[0] = 0.05 * length(o.p) - dot(float3((int(c.beside) - y) / 256, y, -float(c.edge)) / 127, o.p);
            o.tone = \(TunnelMesh.wall);
            o.beside = o.edge = 0;
        }
        return all;
    }

    inline float4 tunnelColour(TunnelOut in, constant World& w, const device Ground& g, texture2d_array<float> pages, texture2d<float> sight) {
        if (in.tone == \(TunnelMesh.earth) || (in.tone == \(TunnelMesh.roof) && w.satellite > 0)) {
            // The slope round a tube that goes into it: as the land, without a way. And a photo from the air shows a gallery's roof as it is.
            float light = 0.5 + 0.5 * dot(normalize(in.n), w.sun.xyz), full = 0.5 + 0.5 * w.sun.z;
            float3 c = w.satellite > 0 ? groundPicture(g, pages, sight, in.p).rgb : g.plain.rgb * (w.dark > 0.5 ? 1 : 1 - 0.022 * w.rise);
            return softly(hazed(w, c * (1 - w.sun.w * (1 - light)) / (1 - w.sun.w * (1 - full)), in.p), 0);
        }
        Out o;
        o.at = in.at; o.p = in.p; o.n = in.n; o.beside = in.beside; o.high = in.high; o.edge = in.edge;
        // (a photo from the air shows what is over the tunnel, not what is in it)
        o.tone = in.tone == \(TunnelMesh.roof) || (w.satellite > 0 && in.inside >= 0) ? \(TunnelMesh.wall) : in.tone;
        float4 c = bridgeColour(o, w, g, pages, sight);
        if (in.inside < 0) return c;
        // Dusk right behind the front, and then night: one of the style's own greys, not black.
        float night = 0.22 + 0.78 * (1 - exp(-in.inside / 9.0));
        float3 dark = w.satellite > 0 ? float3(0.12) : mix(float3(0.33, 0.335, 0.345), float3(0.035), w.dark);
        c.rgb = mix(c.rgb, hazed(w, dark, in.p), night);
        return c;
    }

    fragment float4 tunnelFragment(TunnelOut in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]]) { return tunnelColour(in, w, g, pages, sight); }

    fragment float4 tunnelFading(TunnelOut in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], constant float& shown [[buffer(2)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutAway(w, cut, in.at, in.p)) discard_fragment();
        if (dithered(in.at, shown)) discard_fragment();
        return tunnelColour(in, w, g, pages, sight);
    }
    """
}
