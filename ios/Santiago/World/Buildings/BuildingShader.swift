enum BuildingShader {
    static let source = """
    struct Corner { short x, y, z; ushort building; char nx, ny, nz; uchar spare; };
    struct Info { float foot, top; uint key, flags; };
    constant uint station = 1, hidden = 4;

    /// `Place.a`: how much of it is there, 0…1 of the pixels; below 0: the other pixels, of a level that goes.
    struct Out {
        float4 at [[position]];
        float3 p, n;
        /// Metres above the building's foot.
        float height;
        float tint [[flat]], isStation [[flat]];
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
        o.n = float3(c.nx, c.ny, c.nz) / 127;
        // Walls stand a little back, 40 cm in a kilometre: those inside a building end in its roof and would draw a dotted line through it.
        if (abs(o.n.z) < 0.25) o.at.z *= 0.9996;
        o.isStation = info.flags & station ? 1 : 0;
        o.height = c.z * 0.1 - info.foot;
        o.tint = float((info.key * 2654435761u) >> 24) / 255 - 0.5;
        return o;
    }

    // A station is of a light petrol, all of it, greener than water: the colour of the house, times this.
    inline float3 petrol(constant World& w) { return w.dark > 0 ? float3(0.84, 1.06, 1.12) : float3(0.915, 0.965, 0.972); }

    inline float4 buildingColour(Out in, constant World& w) {
        // (a wall's direction is known but for its side: the one that is seen)
        float3 n = normalize(in.n);
        if (n.z < 0.25 && dot(n, in.p) > 0) n = -n;
        // Light from all of the sky, more from the sun's side: walls in the shade differ from each other too, and the two sides of a roof.
        float isRoof = smoothstep(0.25, 0.4, n.z), light = 0.5 + 0.5 * dot(n, w.sun.xyz);
        // Houses of a few pixels would flicker between white roofs and grey walls: far away the two come closer to each other.
        float calm = 0.6 * smoothstep(0.5, 2.0, length(in.p) / w.focal);
        isRoof = mix(isRoof, 0.6, calm);
        light = mix(light, 0.5 + 0.5 * w.sun.z, calm);
        float3 c = mix(w.wall.rgb, w.roof.rgb, isRoof) * (1 + in.tint * 0.02);
        c *= mix(float3(1), petrol(w), in.isStation);
        // (what looks straight at the sun has the colour it is given; a flat roof a little less, so that a slope beside it is another tone)
        c *= 1 - w.sun.w * (1 - light);
        // It is darker where a wall meets the ground: that is what makes a house stand on it.
        c *= 1 - w.shade * (1 - isRoof) * exp(-max(0.0, in.height) / 3.5);
        return float4(hazed(w, c, in.p), 1);
    }

    fragment float4 buildingFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) { return buildingColour(in, w); }

    fragment float4 buildingFading(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        if (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown)) discard_fragment();
        return buildingColour(in, w);
    }
    """
}
