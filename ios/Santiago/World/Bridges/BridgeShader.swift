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
        /// How much of it there is: of what lies on the land, and of a railing.
        float share;
        /// How much there is of the lines along a road's edges, and of what is beyond them.
        float line;
        int tone [[flat]];
    };
    constant int kBody = \(BridgeMesh.body), kFence = \(BridgeMesh.fence), kRope = \(BridgeMesh.rope), kRailing = \(BridgeMesh.railing), kEarth = \(BridgeMesh.earth), kMouth = \(BridgeMesh.mouth), kShade = \(BridgeMesh.shade), kLaid = \(BridgeMesh.laid);

    // `Place.a`: metres of a corner's unit.
    vertex Out bridgeVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const Corner* corners [[buffer(3)]]) {
        Corner c = corners[i];
        Out o;
        o.p = place.at(float3(c.x, c.y, c.z) * place.a);
        o.n = float3(c.nx, c.ny, c.nz) / 127;
        o.beside = c.beside * 0.01;
        o.high = c.high * 0.1;
        o.edge = c.edge * 0.01;
        o.tone = c.tone & (kLaid - 1);
        o.share = 1;
        o.line = 1;
        float away = length(o.p), before = 0.7;
        if (o.tone == kFence || o.tone == kRailing || o.tone == kRope && o.edge > 0) {
            // (out of the deck and into it again, for from afar it is thinner than a pixel)
            float far = o.tone == kFence ? \(Float(BridgePart.near)) : \(Float(BridgePart.veil)), there = 1 - smoothstep(far * 0.7, far, away);
            o.p.z -= o.edge * (1 - there) * place.rise;
            o.share = there;
        }
        if (o.tone == kRope) {
            // (at least so many pixels wide, or it would come and go)
            // (a handrail goes with its railing, or its strip would lie on the deck)
            float wide = max(abs(o.beside), min(0.65 * away / w.focal, abs(o.beside) * 5)) * o.share;
            float3 side = normalize(cross(o.n, o.p / max(away, 0.01)) + float3(0, 0, 1e-4));
            o.p += side * wide * sign(o.beside);
            // (as light as what looks up to the side)
            o.n = normalize(cross(side, o.n));
            if (o.n.z < 0) o.n = -o.n;
        }
        if (c.tone >= kLaid) {
            // (in front of the deck, too: it lies on the end of that)
            before = 1;
            o.share = c.high * 0.01 * (1 - smoothstep(\(Float(BridgePart.laid) * 0.7), \(Float(BridgePart.laid)), away));
            o.high = 0;
            o.line = 1 - o.n.x;
            o.n = float3(0, 0, 1);
        }
        // (it lies on a house's wall, and has to hide only that: more, and it would come through the eaves over it)
        // (`line`: how high it is; `BridgeMesh.size`)
        if (o.tone == kMouth) { before = 0.35; o.edge = (c.edge & 1023) * \(Float(BridgeMesh.fine)); o.line = (c.edge >> 10) * \(Float(BridgeMesh.coarse)); }
        o.at = clipOf(w, o.p);
        // (where it comes down to the land it is in front of that, however roughly the land is known)
        o.at.z *= 1 + before * orderOf(w) / max(away, 10.0);
        // (from behind it is not there: further than all there is, and cut off. The house may be missing, too)
        if (o.tone == kMouth && dot(o.n.xy, o.p.xy) > 0) o.at.z = -abs(o.at.w);
        return o;
    }

    // How much of a pixel a line has that lies `off` from its middle and is `wide`; never thinner than `least` pixels, but paler.
    inline float lineOf(float off, float wide, float pixel, float least) {
        float w = max(wide, least * pixel);
        return saturate((w / 2 - abs(off)) / pixel + 0.5) * min(1.0, wide / w + 0.35);
    }

    // An opening in a covered bridge's wall is one face. What one would see behind it is worked out here, as of a box as wide as that: its floor, its two sides, its roof, and the dusk further in, as in a tunnel's mouth (`tunnelColour`).
    inline float4 mouthColour(Out in, constant World& w) {
        float2 n = normalize(in.n.xy);
        float away = max(length(in.p), 0.01), pixel = away / w.focal;
        float3 d = in.p / away;
        // Metres along the ray to the floor, the roof and the side; and how far in the nearest of them is. (`p` is as high as `orderOf` says, the metres of the box are whole. Where there is none it is further than any side, also straight ahead.)
        float aside = dot(d.xy, float2(-n.y, n.x)), up = d.z / orderOf(w);
        float toFloor = up < -1e-4 ? max(in.high, 0.0) / -up : 1e9, toRoof = up > 1e-4 ? max(in.line - in.high, 0.0) / up : 1e9, toSide = max(in.edge - in.beside * sign(aside), 0.0) / max(abs(aside), 1e-4);
        float deep = min(min(toFloor, toRoof), toSide) * max(-dot(d.xy, n), 0.02), through = in.n.z * \(Float(BridgeMesh.deep));
        bool isDark = w.dark > 0.5, isPhoto = w.satellite > 0;
        float3 wall = (isPhoto ? float3(0.62, 0.61, 0.59) : bridgeWall(w)) * 0.9, way = (isPhoto ? float3(0.55, 0.54, 0.53) : wayTone(kRoad, isDark)) * wayLight(w, 0.5 + 0.5 * w.sun.z);
        // (from afar the edges between them would come and go)
        float soft = max(pixel, 0.05), blur = smoothstep(0.15, 0.5, pixel), isFloor = mix(saturate((toSide - toFloor) / soft + 0.5), 0.5, blur), isRoof = mix(saturate((toSide - toRoof) / soft + 0.5), 0.0, blur);
        float3 c = mix(wall * (1 - 0.3 * isRoof), way, isFloor);
        float3 dusk = isPhoto ? float3(0.12) : mix(float3(0.33, 0.335, 0.345), float3(0.035), w.dark);
        // (the way goes in as light as it is outside: a strip of the deck lies before the opening's foot)
        c = mix(c, dusk, 1 - mix(0.78, 1.0, isFloor) * exp(-deep / 9.0));
        // Daylight at the other end, where one looks straight through.
        if (through > 0) c = mix(c, mix(dusk, w.haze.rgb, 0.6), smoothstep(through - 0.5, through + 0.5, deep));
        // (far away it goes over into the wall, before it is not drawn any more)
        float light = 0.5 + 0.5 * dot(float3(n, 0), w.sun.xyz);
        c = mix(c, (isPhoto ? float3(0.62, 0.61, 0.59) : w.wall.rgb) * (1 - w.sun.w * (1 - light)), smoothstep(\(Float(BridgePart.near) * 0.7), \(Float(BridgePart.near)), away));
        return softly(hazed(w, c, in.p), 1);
    }

    inline float4 bridgeColour(Out in, constant World& w, const device Ground& g, texture2d_array<float> pages, texture2d<float> sight) {
        if (in.tone == kMouth) return mouthColour(in, w);
        float3 n = normalize(in.n);
        bool isTop = n.z > 0.25;
        if (abs(n.z) < 0.25 && dot(n, in.p) > 0) n = -n;
        int dark = w.dark > 0.5;
        float isRoof = smoothstep(0.25, 0.4, n.z), light = 0.5 + 0.5 * dot(n, w.sun.xyz), full = 0.5 + 0.5 * w.sun.z;
        float3 c = (w.satellite > 0 ? float3(0.62, 0.61, 0.59) : mix(bridgeWall(w), w.roof.rgb, isRoof)) * (1 - w.sun.w * (1 - light));
        if (in.tone == kEarth) {
            // A bank is ground: flat it would have the colour of that.
            c = w.satellite > 0 ? groundPicture(g, pages, sight, in.p).rgb : g.plain.rgb * (1 - w.sun.w * (1 - light)) / (1 - w.sun.w * (1 - full));
            return softly(hazed(w, c, in.p), 1);
        }
        // (what looks down has its light from the ground, and little of it)
        c *= 1 - 0.3 * saturate(-n.z);
        c *= 1 - w.shade * (1 - isRoof) * exp(-max(0.0, in.high) / 3.5);
        // Concrete is as soft as a house; what is painted on a deck is as sharp as the ground's picture.
        float soft = 1;
        if (isTop && in.tone < kBody) {
            float x = abs(in.beside), pixel = max(fwidth(in.beside), 0.002);
            float3 way = c;
            float on = 0;
            if (w.satellite > 0) {
                way = groundPicture(g, pages, sight, in.p).rgb;
                on = 1;
            } else if (in.tone < 2) {
                // A pale bed with two rails.
                float gauge = in.tone == 0 ? 0.7175 : 0.5;
                way = wayTone(kBed, dark);
                float rail = lineOf(x - gauge, 0.09, pixel, 1.1) * (1 - 0.75 * smoothstep(0.12, 0.7, pixel));
                way = mix(way, wayTone(kRail, dark), rail);
                on = saturate((in.edge + 0.25 - x) / pixel + 0.5);
            } else if (in.tone == 7) {
                // Rails in a road.
                way = wayTone(kRoad, dark);
                way = mix(way, wayTone(kRailInRoad, dark), lineOf(x - 0.5, 0.07, pixel, 1.0) * (1 - 0.6 * smoothstep(0.12, 0.7, pixel)));
                on = 1;
            } else if (in.tone < 5) {
                // White between two fine grey lines.
                way = wayTone(in.tone == 2 ? kMotorway : kRoad, dark);
                float line = lineOf(x - in.edge, 0.12, pixel, 1.0) * (in.tone == 4 ? 0.7 : 1) * in.line;
                way = mix(way, wayTone(in.tone == 2 ? kMotorwayEdge : kRoadEdge, dark), line);
                on = saturate((in.edge + 0.06 - x) / pixel + 0.5);
            }
            // Flat it has the colour it is given, as the land has.
            way *= wayLight(w, light);
            c = mix(c, way, on);
            soft = 1 - on;
        }
        return softly(hazed(w, c, in.p), soft);
    }

    fragment float4 bridgeFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]]) { return bridgeColour(in, w, g, pages, sight); }

    fragment float4 bridgeFading(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], constant float& shown [[buffer(2)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutAway(w, cut, in.at, in.p)) discard_fragment();
        if (dithered(in.at, shown)) discard_fragment();
        return bridgeColour(in, w, g, pages, sight);
    }

    // On the land, over the ground's own picture: a road goes over into that, and it is darker under a deck.
    fragment float4 bridgeLaid(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], constant float& shown [[buffer(2)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutAway(w, cut, in.at, in.p)) discard_fragment();
        float share = saturate(in.share) * shown;
        if (in.tone == kShade) return float4(0, 0, 0, share * saturate(w.shade * 2) * w.rise);
        // (the aerial picture has its own)
        if (w.satellite > 0) share = 0;
        // (where its own line has faded it leaves the ground's free)
        if (in.tone > 1 && in.tone < 5) share *= mix(in.line, 1.0, saturate((in.edge - 0.15 - abs(in.beside)) / max(fwidth(in.beside), 0.002) + 0.5));
        return float4(bridgeColour(in, w, g, pages, sight).rgb * share, share);
    }

    // A railing: one sees through it.
    fragment float4 bridgeVeil(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutAway(w, cut, in.at, in.p)) discard_fragment();
        float3 n = normalize(in.n);
        if (dot(n, in.p) > 0) n = -n;
        float3 c = (w.satellite > 0 ? float3(0.62, 0.61, 0.59) : bridgeWall(w)) * (1 - w.sun.w * (0.5 - 0.5 * dot(n, w.sun.xyz)));
        float share = 0.42 * saturate(in.share) * shown;
        return float4(hazed(w, c, in.p) * share, share);
    }
    """
}
