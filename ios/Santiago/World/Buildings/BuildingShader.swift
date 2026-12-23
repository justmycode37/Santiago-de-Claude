enum BuildingShader {
    static let source = """
    struct Corner { short x, y, z; ushort building; char nx, ny, nz; uchar way; };
    struct Info { float foot, top; uint key, flags; };
    constant uint station = 1, hidden = 4, canopy = 8;

    /// `Place.a`: how much of it is there, 0…1 of the pixels; below 0: the other pixels, of a level that goes.
    struct Out {
        float4 at [[position]];
        /// Pre-lit, pre-tinted, pre-petrol base colour (without foot shade or haze).
        half3 colour;
        /// Foot shade strength: `w.shade * (1 - isRoof)`.
        half wallShade;
        /// Raw `(c.z * 0.1 - info.foot) / 3.5` (unclamped so underground walls cross 0 at ground level).
        half height;
        half haze;
    };

    struct CanopyOut {
        float4 at [[position]];
        half3 colour;
        uint samples [[flat]];
    };

    inline float3 cornerOf(constant Place& place, Corner c) { return place.at(float3(c.x, c.y, c.z) * 0.1f); }

    /// As `BuildingFaces.way` has written it.
    inline float3 wayOut(float3 n, uint way) {
        float3 u = normalize(abs(n.z) < 0.9f ? float3(-n.y, n.x, 0) : float3(0, -n.z, n.y));
        float a = way * (2.0f * M_PI_F / 254.0f);
        return u * cos(a) + cross(n, u) * sin(a);
    }

    inline void cornerPos(Corner c, constant World& w, constant Place& place, thread float3& p, thread float3& n, thread float& away, thread float4& at) {
        n = normalize(float3(c.nx, c.ny, c.nz));
        p = cornerOf(place, c);
        away = length(p);
        // A roof is a hair wider than it is, half a pixel: nothing shines through where houses, or parts of one, only nearly meet.
        // Walls stand back by the breadth of a pixel, and those that are partly indoors by some more: they end exactly in a roof or a front
        // and would draw a dotted line through it.
        float pixel = away / w.focal, back = abs(n.z) < 0.25f ? (c.way == 254 ? 5.0f : 1.5f) : 0.0f;
        if (c.way < 254) p += wayOut(n, c.way) * (0.5f * pixel);
        at = clipOf(w, p);
        // (reversed: what is further away by a part of its distance has a depth smaller by that part)
        at.z *= 1.0f - back / w.focal;
    }

    vertex Out buildingVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                              device const Corner* corners [[buffer(3)]], device const Info* infos [[buffer(4)]]) {
        Corner c = corners[i];
        Info info = infos[c.building & 0x7fff];
        Out o;
        if (info.flags & (hidden | canopy)) {
            o.at = float4(NAN); o.colour = 0; o.wallShade = 0; o.height = 0; o.haze = 0;
            return o;
        }
        float3 p, n;
        float away;
        cornerPos(c, w, place, p, n, away, o.at);
        // (a wall's direction is known but for its side: the one that is seen — constant sign over a planar face)
        if (n.z < 0.25f && dot(n, p) > 0) n = -n;
        // Light from all of the sky, more from the sun's side: walls in the shade differ from each other too, and the two sides of a roof.
        float isRoof = smoothstep(0.25f, 0.4f, n.z), light = 0.5f + 0.5f * dot(n, w.sun.xyz);
        // Houses of a few pixels would flicker between white roofs and grey walls: far away the two come closer to each other.
        float calm = 0.6f * smoothstep(0.5f, 2.0f, away / w.focal);
        isRoof = mix(isRoof, 0.6f, calm);
        light = mix(light, 0.5f + 0.5f * w.sun.z, calm);
        float tint = float((info.key * 2654435761u) >> 24) * (1.0f / 255.0f) - 0.5f;
        float3 col = mix(w.wall.rgb, w.roof.rgb, isRoof) * (1.0f + tint * 0.02f);
        if (info.flags & station) col *= mix(float3(1.0f), petrol(w), mix(1.0f, kRoofPetrol, isRoof));
        // (what looks straight at the sun has the colour it is given; a flat roof a little less, so that a slope beside it is another tone)
        col *= 1.0f - w.sun.w * (1.0f - light);
        o.colour = half3(col);
        o.wallShade = half(w.shade * (1.0f - isRoof));
        o.height = half((c.z * 0.1f - info.foot) * (1.0f / 2.8f));
        o.haze = hazeFactor(w, away);
        return o;
    }

    inline half4 buildingColour(Out in, constant World& w) {
        // It is darker where a wall meets the ground: that is what makes a house stand on it.
        half3 c = in.colour * (1.0h - in.wallShade * exp(-max(0.0h, in.height)));
        return softlyHalf(mix(c, half3(w.haze.rgb), in.haze), 1.0h);
    }

    fragment half4 buildingFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) { return buildingColour(in, w); }

    // Roofs without walls, those of glass too: a thin sheet of light grey, one of four samples of each pixel left open, on its posts, and a soft shadow under it.
    vertex CanopyOut canopyVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                                  device const Corner* corners [[buffer(3)]], device const Info* infos [[buffer(4)]]) {
        Corner c = corners[i];
        Info info = infos[c.building & 0x7fff];
        CanopyOut o;
        if ((info.flags & hidden) || !(info.flags & canopy)) {
            o.at = float4(NAN); o.colour = 0; o.samples = 0;
            return o;
        }
        float3 p, n;
        float away;
        cornerPos(c, w, place, p, n, away, o.at);
        if (n.z < 0.25f && dot(n, p) > 0) n = -n;
        half3 col = (w.dark > 0 ? half3(0.235h, 0.24h, 0.245h) : half3(0.875h, 0.885h, 0.89h)) * half(1.0f - w.sun.w * (1.0f - (0.5f + 0.5f * dot(n, w.sun.xyz))));
        o.colour = hazedHalf(w, col, away);
        o.samples = n.z > 0.25f ? 0b0111u : 0b1111u;
        return o;
    }

    fragment Sheet canopyFragment(CanopyOut in [[stage_in]], constant Place& place [[buffer(2)]]) {
        float shown = place.a;
        if (shown != 1 && (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown))) discard_fragment();
        return { softlyHalf(in.colour, 0.6h), in.samples };
    }

    struct Shadow { float4 at [[position]]; half much; };

    // Four times, each a little to another side: that makes its edge soft.
    vertex Shadow canopyShadowVertex(uint i [[vertex_id]], uint copy [[instance_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                                     device const Corner* corners [[buffer(3)]], device const Info* infos [[buffer(4)]]) {
        Corner c = corners[i];
        Info info = infos[c.building & 0x7fff];
        float high = c.z * 0.1f - info.foot;
        Shadow o;
        if ((info.flags & hidden) || !(info.flags & canopy) || c.nz < 32 || high < 1.0f) {
            o.at = float4(NAN); o.much = 0;
            return o;
        }
        float3 p = float3(c.x * 0.1f, c.y * 0.1f, info.foot);
        p.xy -= w.sun.xy / w.sun.z * high * 0.4f;
        p.xy += float2(copy & 1 ? 0.8f : -0.8f, copy & 2 ? 0.8f : -0.8f);
        float3 eye = place.at(p);
        float away = length(eye);
        o.at = clipOf(w, eye);
        // (the land may lie a little higher than the survey says: the shadow is on it all the same)
        o.at.z *= 1.0f + 1.5f / max(away, 10.0f);
        o.much = half(w.shade * 0.13f * (1.0f - smoothstep(600.0f, 1500.0f, away)) * place.rise);
        return o;
    }

    // (its lower and its upper side both draw it)
    fragment half4 canopyShadowFragment(Shadow in [[stage_in]]) { return half4(0, 0, 0, in.much); }

    fragment half4 buildingFading(Out in [[stage_in]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]]) {
        float shown = place.a;
        if (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown)) discard_fragment();
        return buildingColour(in, w);
    }
    """
}
