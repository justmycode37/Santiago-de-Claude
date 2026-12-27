/// Behind `GroundShader.source`: over the aerial pictures the houses have their colours from there.
enum BuildingShader {
    static let source = """
    struct Corner { short x, y, z; ushort building; char nx, ny, nz; uchar way; };
    struct Info { float foot, top; uint key, flags; };
    constant uint station = 1, hidden = 4, canopy = 8;

    /// `Place.a`: how much of it is there, 0…1 of the pixels; below 0: the other pixels, of a level that goes. `Place.b`: how much of its height it still lacks.
    struct Out {
        float4 at [[position]];
        float3 p, n;
        /// Metres above the building's foot.
        float height;
        float tint [[flat]], isStation [[flat]];
        /// The levels of a station that reach under it (`cutWhole`).
        uint floors [[flat]];
    };

    /// As `BuildingFaces.way` has written it.
    inline float3 wayOut(float3 n, uint way) {
        float3 u = normalize(abs(n.z) < 0.9 ? float3(-n.y, n.x, 0) : float3(0, -n.z, n.y));
        float a = way * (2 * M_PI_F / 254);
        return u * cos(a) + cross(n, u) * sin(a);
    }

    inline Out cornerOut(Corner c, Info info, bool isLeftOut, constant World& w, constant Place& place) {
        Out o;
        o.n = float3(c.nx, c.ny, c.nz) / 127;
        o.height = (c.z * 0.1 - info.foot) * (1 - place.b);
        o.p = place.at(float3(c.x * 0.1, c.y * 0.1, info.foot + o.height));
        // A roof is a hair wider than it is, half a pixel: nothing shines through where houses, or parts of one, only nearly meet.
        // Walls stand back by the breadth of a pixel, and those that are partly indoors by some more: they end exactly in a roof or a front
        // and would draw a dotted line through it.
        float pixel = length(o.p) / w.focal, back = abs(o.n.z) < 0.25 ? (c.way == 254 ? 5 : 1.5) : 0;
        if (c.way < 254) o.p += wayOut(normalize(o.n), c.way) * (0.5 * pixel);
        // (what is not drawn now has all its corners in one point)
        o.at = isLeftOut ? float4(0, 0, 0, 1) : clipOf(w, o.p);
        // (reversed: what is further away by a part of its distance has a depth smaller by that part)
        o.at.z *= 1 - back / w.focal;
        o.isStation = info.flags & station ? 1 : 0;
        o.floors = info.flags >> 16;
        o.tint = float((info.key * 2654435761u) >> 24) / 255 - 0.5;
        return o;
    }

    vertex Out buildingVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                              device const Corner* corners [[buffer(3)]], device const Info* infos [[buffer(4)]]) {
        Corner c = corners[i];
        Info info = infos[c.building & 0x7fff];
        return cornerOut(c, info, info.flags & (hidden | canopy), w, place);
    }

    // Over the aerial pictures: a roof is what the photo has there, a wall is plaster with a little of its own roof's colour, for no photo shows it.
    // The photo is taken from above the middle of a picture: a high roof lies beside its place there, so it gets only the colour around, the softer the higher.
    inline float3 trueColour(Out in, constant World& w, const device Ground& g, texture2d_array<float> pages, texture2d<float> sight, float3 n, float isRoof) {
        float pixel = length(in.p) / w.focal, soft = mix(max(12.0, 3 / pixel), max(1.0, (in.height - 15) * 0.15 / pixel), isRoof);
        float3 photo = groundPicture(g, pages, sight, in.p - float3(n.xy * 2 * (1 - isRoof), 0), soft).rgb;
        return mix(mix(float3(0.80, 0.785, 0.75), photo, 0.35), photo, isRoof);
    }

    inline float4 buildingColour(Out in, constant World& w, const device Ground& g, texture2d_array<float> pages, texture2d<float> sight) {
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
        c *= mix(float3(1), petrol(w), in.isStation * mix(1.0, kRoofPetrol, isRoof));
        if (w.satellite > 0) {
            c = trueColour(in, w, g, pages, sight, n, isRoof);
            // (the sun is in the photo already)
            light = mix(light, 1, 0.65 * isRoof);
        }
        // (what looks straight at the sun has the colour it is given; a flat roof a little less, so that a slope beside it is another tone)
        c *= 1 - w.sun.w * (1 - light);
        // It is darker where a wall meets the ground: that is what makes a house stand on it.
        c *= 1 - w.shade * (1 - isRoof) * exp(-max(0.0, in.height) / 2.8);
        return softly(hazed(w, c, in.p), 1 - 0.8 * w.satellite * isRoof);
    }

    fragment float4 buildingFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]]) { return buildingColour(in, w, g, pages, sight); }

    // Roofs without walls, those of glass too: a thin sheet of light grey, one of four samples of each pixel left open, on its posts, and a soft shadow under it.
    vertex Out canopyVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                            device const Corner* corners [[buffer(3)]], device const Info* infos [[buffer(4)]]) {
        Corner c = corners[i];
        Info info = infos[c.building & 0x7fff];
        return cornerOut(c, info, (info.flags & hidden) || !(info.flags & canopy), w, place);
    }

    fragment Sheet canopyFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutWhole(w, in.at, in.floors) || cutAway(w, cut, in.at, in.p)) discard_fragment();
        if (shown != 1 && (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown))) discard_fragment();
        float3 n = normalize(in.n);
        if (n.z < 0.25 && dot(n, in.p) > 0) n = -n;
        return sheetOf(w, n, in.p);
    }

    /// All four samples, for the depth (`WorldPass.moving`).
    fragment void canopyCover(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutWhole(w, in.at, in.floors) || cutAway(w, cut, in.at, in.p)) discard_fragment();
        if (shown != 1 && (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown))) discard_fragment();
    }

    struct Shadow { float4 at [[position]]; float3 p; float much; uint floors [[flat]]; };

    // Four times, each a little to another side: that makes its edge soft.
    vertex Shadow canopyShadowVertex(uint i [[vertex_id]], uint copy [[instance_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                                     device const Corner* corners [[buffer(3)]], device const Info* infos [[buffer(4)]]) {
        Corner c = corners[i];
        Info info = infos[c.building & 0x7fff];
        float3 n = float3(c.nx, c.ny, c.nz) / 127;
        float high = c.z * 0.1 - info.foot;
        float3 p = float3(c.x * 0.1, c.y * 0.1, info.foot);
        p.xy -= w.sun.xy / w.sun.z * high * 0.4;
        p.xy += float2(copy & 1 ? 0.8 : -0.8, copy & 2 ? 0.8 : -0.8);
        float3 eye = place.at(p);
        Shadow o;
        o.p = eye;
        o.floors = info.flags >> 16;
        bool isOut = (info.flags & hidden) || !(info.flags & canopy) || n.z < 0.25 || high < 1;
        o.at = isOut ? float4(0, 0, 0, 1) : clipOf(w, eye);
        // (the land may lie a little higher than the survey says: the shadow is on it all the same)
        o.at.z *= 1 + 1.5 * orderOf(w) / max(length(eye), 10.0);
        o.much = w.shade * 0.13 * (1 - smoothstep(600.0, 1500.0, length(eye))) * w.rise;
        return o;
    }

    // (its lower and its upper side both draw it)
    fragment float4 canopyShadowFragment(Shadow in [[stage_in]], constant World& w [[buffer(0)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutWhole(w, in.at, in.floors) || cutAway(w, cut, in.at, in.p)) discard_fragment();
        return float4(0, 0, 0, in.much);
    }

    fragment float4 buildingFading(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], constant float& shown [[buffer(2)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutWhole(w, in.at, in.floors) || cutAway(w, cut, in.at, in.p)) discard_fragment();
        if (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown)) discard_fragment();
        return buildingColour(in, w, g, pages, sight);
    }
    """
}
