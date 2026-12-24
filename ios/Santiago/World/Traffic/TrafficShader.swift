enum TrafficShader {
    /// Corners of the outline seen from above, and from further away; the triangles of one part.
    static let round = 16, rough = 8
    static func triangles(_ round: Int) -> Int { 4 * round + round - 2 }
    /// How much is seen of what is hidden, 0…1; with Increase Contrast.
    static let hidden: Float = 0.5, strong: Float = 0.75

    static let source = """
    struct Coach { packed_float3 rear; float width; packed_float3 front; float height; uint colour, flags; float before, link; float4 doors; };
    constant uint kCabFront = 1, kCabRear = 2, kDisc = 4, kAside = 8, kFaded = 16;

    struct Out {
        float4 at [[position]];
        float3 p, n;
        /// Metres from its rear, and to its right; how high, 0…1 of it.
        float along, right, high;
        /// Metres to where the joint begins.
        float len [[flat]];
        float3 colour [[flat]];
        float there [[flat]];
        float4 doors [[flat]];
        uint flags [[flat]];
    };

    /// A box whose upright edges are round, more so where a cab is, and whose roof goes over into its sides: all of it worked out from the number of the corner.
    vertex Out coachVertex(uint v [[vertex_id]], uint i [[instance_id]], constant World& w [[buffer(0)]], constant Place& t [[buffer(2)]], const device Coach* coaches [[buffer(3)]], constant uint& round [[buffer(4)]]) {
        Coach c = coaches[i];
        float3 a = t.at(c.rear), b = t.at(c.front), way = b - a;
        float len = max(length(way), 0.01);
        float3 u = way / len, r = normalize(float3(u.y, -u.x, 0) + float3(1e-6, 0, 0)), up = cross(r, u);
        // (a little into the next part, so that nothing opens between them in a bend)
        float whole = len + (c.link > 0 ? c.link + 0.3 : 0), half_ = c.width / 2, bevel = min(0.17 * c.width, 0.3 * c.height);

        // Which corner: of the sides, of the round edge above them, or of the roof.
        uint tri = v / 3, k = v % 3, point, ring;
        if (tri < 4 * round) {
            uint band = tri / (2 * round), q = tri % (2 * round), side = q / 2;
            // (0, 1, 2 and 0, 2, 3 of the four corners, against the clock seen from outside)
            uint n = q & 1 ? (k == 0 ? 0 : k + 1) : k;
            point = (side + (n == 1 || n == 2 ? 1 : 0)) % round;
            ring = band * 2 + (n >= 2 ? 1 : 0);
        } else {
            uint f = tri - 4 * round;
            point = k == 0 ? 0 : f + k;
            ring = 4;
        }
        uint each = round / 4, corner = point / each;
        bool isFront = corner < 2, isCab = c.flags & (isFront ? kCabFront : kCabRear);
        float round_ = c.flags & kDisc ? half_ : min(isCab ? 0.4 * c.width : 0.07 * c.width, min(half_, whole / 2));
        float turn = (corner + float(point % each) / (each - 1)) * M_PI_2_F;
        float2 out = float2(cos(turn), sin(turn));
        // rings: 0 foot, 1 top of the sides, 2 the same with the roof's edge, 3 and 4 the roof
        bool isRoof = ring >= 3;
        float in = isRoof ? bevel : 0;
        float2 at = float2(corner == 0 || corner == 3 ? half_ - round_ : round_ - half_, isFront ? whole - round_ : round_) + out * (round_ - min(in, round_));
        // (what is not round enough to be drawn in by its corner goes in along both sides)
        float rest = max(in - round_, 0.0);
        at -= float2(corner == 0 || corner == 3 ? rest : -rest, isFront ? rest : -rest);
        // A cab's front leans back.
        if (isCab && ring > 0) at.y += (isFront ? -1 : 1) * 0.14 * c.height * smoothstep(0.0, 1.0, abs(out.y));
        float high = ring == 0 ? 0 : isRoof ? c.height : c.height - bevel;

        Out o;
        o.p = a + u * at.y + r * at.x + up * (high * t.rise);
        o.n = isRoof ? up : r * out.x + u * out.y;
        o.along = at.y; o.right = at.x; o.high = high / c.height;
        o.len = len;
        o.colour = float3(c.colour >> 16 & 255, c.colour >> 8 & 255, c.colour & 255) / 255;
        o.there = float(c.colour >> 24) / 255;
        o.flags = c.flags; o.doors = c.doors;
        o.at = clipOf(w, o.p);
        // It stands on the land, whose mesh is a little off, or on tracks that do the same.
        o.at = forward(o.at, o.p, c.before);
        return o;
    }

    struct Seen { float4 colour [[color(0)]]; uint samples [[sample_mask]]; };

    /// `hidden`: this draw is of what something stands before, and how much of that is seen; 0: of what is in the open.
    fragment Seen coachFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& hidden [[buffer(2)]]) {
        float3 n = normalize(in.n), c = in.colour;
        float isRoof = smoothstep(0.5, 0.9, n.z), light = 0.5 + 0.5 * dot(n, w.sun.xyz);
        c = mix(c, float3(1), 0.12 * isRoof);
        c *= 1 - w.sun.w * (1 - light);
        // A band of windows all round, but not where two parts meet.
        float up = fwidth(in.high) + 1e-4, on = fwidth(in.along) + 1e-3;
        float band = smoothstep(0.44 - up, 0.44 + up, in.high) * (1 - smoothstep(0.76 - up, 0.76 + up, in.high)) * (1 - isRoof);
        if (!(in.flags & kCabRear)) band *= smoothstep(0.7 - on, 0.7 + on, in.along);
        if (!(in.flags & kCabFront)) band *= 1 - smoothstep(in.len - 0.7 - on, in.len - 0.7 + on, in.along);
        if (in.flags & kDisc) band = 0;
        c = mix(c, float3(0.08), 0.5 * band);
        for (int k = 0; k < 4; k++) if (in.doors[k] >= 0) {
            float d = (1 - smoothstep(0.65 - on, 0.65 + on, abs(in.along - in.doors[k]))) * smoothstep(0.08 - up, 0.08 + up, in.high) * (1 - smoothstep(0.8 - up, 0.8 + up, in.high));
            c = mix(c, float3(0.97), 0.85 * d * (1 - isRoof) * step(0.0, in.right));
        }
        // The joint to the next part.
        if (!(in.flags & (kCabFront | kDisc))) c *= mix(1.0, 0.55, smoothstep(in.len - on, in.len + on, in.along));
        float there = in.there;
        if (hidden > 0) {
            // Much paler: near one of the map's greys, that of no roof and no street, with a fifth of the line's colour. A dark line and a bright one are as easy to find.
            float grey = mix(dot(c, float3(0.3, 0.59, 0.11)), w.dark > 0 ? 0.54 : 0.55, 0.75);
            c = mix(float3(grey), c, 0.2);
            // (one strength for all, also for those that are only half there in the open; those that step back stay as faint as they are)
            if (!(in.flags & kAside)) there = min(1.0, in.flags & kFaded ? 2 * there : there) * hidden;
        }
        // What is only partly there covers some of a pixel's four samples: the same for all, so that nothing adds up where a train lies over itself; the first, which roofs have, is the last to go.
        const uint m[16] = {0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5}, masks[5] = {0, 0b0100, 0b0110, 0b1110, 0b1111};
        uint2 px = uint2(in.at.xy) & 3;
        return { softly(hazed(w, c, in.p), 0.35), masks[min(4u, uint(there * 4 + (float(m[px.x + px.y * 4]) + 0.5) / 16 - 0.001))] };
    }
    """
}
