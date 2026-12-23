enum BuildingShader {
    static let source = """
    struct Corner { short x, y, z; ushort building; };
    struct Info { float foot, top; uint key, flags; };
    constant uint station = 1, hidden = 4;

    /// `Place.a`: how much of it is there, 0…1 of the pixels; below 0: the other pixels, of a level that goes.
    struct Out {
        float4 at [[position]];
        float3 p;
        /// Metres above the building's foot.
        float height;
        float tint [[flat]];
    };

    inline float3 cornerOf(constant Place& place, Corner c) { return place.at(float3(c.x, c.y, c.z) * 0.1); }

    vertex Out buildingVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                              device const Corner* corners [[buffer(3)]], device const Info* infos [[buffer(4)]]) {
        Corner c = corners[i];
        Info info = infos[c.building & 0x7fff];
        Out o;
        o.p = cornerOf(place, c);
        // (one that a landmark stands for: all its corners in one point)
        o.at = info.flags & hidden ? float4(0, 0, 0, 1) : clipOf(w, o.p);
        o.height = c.z * 0.1 - info.foot;
        o.tint = float((info.key * 2654435761u) >> 24) / 255 - 0.5;
        return o;
    }

    inline float3 petrol(constant World& w) { return w.dark > 0 ? float3(0.396, 0.710, 0.808) : float3(0.090, 0.420, 0.529); }

    inline float4 buildingColour(Out in, constant World& w) {
        // The faces are flat: their direction is that of the pixels next to each other, with the heights as they really are.
        float3 up = float3(1, 1, 1 / max(w.rise, 0.05)), n = normalize(cross(dfdx(in.p) * up, dfdy(in.p) * up));
        n = dot(n, in.p * up) > 0 ? -n : n;
        // (light from all of the sky, more from the sun's side: walls in the shade differ from each other too)
        float isRoof = smoothstep(0.25, 0.4, n.z), light = 0.5 + 0.5 * dot(n, w.sun.xyz);
        // Houses of a few pixels would flicker between white roofs and grey walls: far away the two come closer to each other.
        float calm = 0.6 * smoothstep(0.5, 2.0, length(in.p) / w.focal);
        isRoof = mix(isRoof, 0.6, calm);
        light = mix(light, 0.5 + 0.5 * w.sun.z, calm);
        float3 c = mix(w.wall.rgb, w.roof.rgb, isRoof) * (1 + in.tint * 0.035);
        // (a flat roof has the colour it is given)
        c = min(c * (1 - w.sun.w * (1 - light)) / (1 - w.sun.w * (0.5 - 0.5 * w.sun.z)), 1.0);
        // It is darker where a wall meets the ground: that is what makes a house stand on it.
        c *= 1 - w.shade * (1 - isRoof) * exp(-max(0.0, in.height) / 3.5);
        return float4(hazed(w, c, in.p), 1);
    }

    fragment float4 buildingFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) { return buildingColour(in, w); }

    fragment float4 buildingFading(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        if (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown)) discard_fragment();
        return buildingColour(in, w);
    }

    struct Line { float4 at [[position]]; float3 p; float shown; float isStation [[flat]]; };

    /// The edges of roofs and walls, close by. A station has them in petrol; its faces stay neutral, as blue roofs beside a river look like water.
    vertex Line edgeVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                           device const Corner* corners [[buffer(3)]], device const Info* infos [[buffer(4)]]) {
        Corner c = corners[i];
        Line o;
        o.p = cornerOf(place, c);
        uint flags = infos[c.building & 0x7fff].flags;
        o.at = flags & hidden ? float4(0, 0, 0, 1) : clipOf(w, o.p);
        // (a little nearer than the faces it lies between)
        o.at.z *= 1.0012;
        o.isStation = flags & station ? 1 : 0;
        // (a station's are seen from further away)
        o.shown = place.a * saturate(1.4 - length(o.p) / mix(550.0, 1100.0, o.isStation));
        return o;
    }
    fragment float4 edgeFragment(Line in [[stage_in]], constant World& w [[buffer(0)]]) { return float4(hazed(w, mix(w.edge.rgb, petrol(w), in.isStation), in.p), 1) * in.shown; }
    """
}
