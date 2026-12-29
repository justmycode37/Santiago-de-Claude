import simd

/// What every shader of the world knows of the frame: `WorldUniforms` below and in the shaders' own language, field by field.
struct WorldUniforms {
    var clip = matrix_identity_float4x4
    /// Towards the sun; w: how much of the light is its.
    var sun = SIMD4<Float>()
    var sky = SIMD4<Float>()
    /// w: metres.
    var haze = SIMD4<Float>()
    var wall = SIMD4<Float>(), roof = SIMD4<Float>(), edge = SIMD4<Float>()
    /// The pixels drawn into now.
    var pixels = SIMD2<Float>()
    var time: Float = 0, eyeHeight: Float = 0
    /// Pixels something of one metre is wide, one metre away.
    var focal: Float = 0
    /// 1 or 0.
    var dark: Float = 0, satellite: Float = 0
    /// How dark shade is.
    var shade: Float = 0
    /// How far the heights have grown, 0…1.
    var rise: Float = 0
    /// How much of what `forward` gives it does give: less in films made frame by frame, whose land is as fine as it comes.
    var forward: Float = 1
    /// Metres the land is drawn lower there, so that none of it pokes through a station.
    var sink: Float = 0
    /// Nothing of the ground's picture is on land that looks up less than this, the cosine of its slope (a film's: the map's paths and lines would be grey bands across a cliff), and none of its lines on a lake. 0: all of it is there.
    var bareCliffs: Float = 0
    /// What is left out while a level of a station is looked at (`WorldCut`): where its picture's corner in the south-west is, metres round the eye, and 1 / how far it goes (0: nothing is left out).
    var cutAt = SIMD4<Float>()
    /// How far it has gone from one picture to the next, which these two are, and how far all else steps back.
    var cutBy = SIMD4<Float>()
    /// How high the tops of these two are over the eye.
    var cutUp = SIMD4<Float>()
}

/// What the picture is put into the map with (`WorldShaders.compose`): `Soft` there.
struct WorldSoftness {
    /// From a place in the picture, 0…1, to the way from the eye that is one metre long along the middle of the view.
    var from = SIMD4<Float>(), right = SIMD4<Float>(), down = SIMD4<Float>()
    /// The picture's pixels.
    var size = SIMD2<Float>()
    var near: Float = 0, focal: Float = 0, blend: Float = 0
    /// How many places round a pixel are looked at.
    var taps: Int32 = 0
    /// Explicit tail padding so `size == stride == sizeof(Soft)` in Metal (80 B).
    var pad0: Int32 = 0, pad1: Int32 = 0

    init() {}
    /// - Parameter part: the share of the picture that is drawn into
    init(clip c: simd_float4x4, part: SIMD2<Float>, size: SIMD2<Float>, focal: Float, blend: Float, taps: Int) {
        // (x and y on the screen and the depth along the view are three rows of `clip`: their inverse leads back)
        let rows = simd_float3x3(rows: [
            SIMD3(c.columns.0.x, c.columns.1.x, c.columns.2.x),
            SIMD3(c.columns.0.y, c.columns.1.y, c.columns.2.y),
            SIMD3(c.columns.0.w, c.columns.1.w, c.columns.2.w)
        ])
        let back = rows.inverse
        (from, right, down) = (
            SIMD4(back * SIMD3(-1, 1, 1), 0),
            SIMD4(back.columns.0 * 2 / part.x, 0),
            SIMD4(back.columns.1 * -2 / part.y, 0)
        )
        (self.size, near, self.focal, self.blend, self.taps) = (size, c.columns.3.z, focal, blend, Int32(taps))
    }
}

/// The shaders are text in the app, made into programs in the background as it starts: that takes no Metal toolchain to
/// build the app (Xcode 26 has it as a download of its own), and the system keeps them from then on. `WorldRenderTests` makes all of them.
enum WorldShaders {
    /// Metres round the edge of a house in which the light goes over from one side to the other: the style of the whole world. Others have a share of it (`softly`).
    nonisolated static let soft: Float = 0.6
    /// Where the picture of what is left out is bound, for all of a frame (`WorldCut.mask`).
    nonisolated static let cut = 30

    /// Before the source of each part.
    static let common = """
    #include <metal_stdlib>
    using namespace metal;

    struct World {
        float4x4 clip;
        float4 sun, sky, haze, wall, roof, edge;
        float2 pixels;
        float time, eyeHeight, focal, dark, satellite, shade, rise, forward, sink, bareCliffs;
        float4 cutAt, cutBy, cutUp;
    };

    /// `WorldPlace`: how a tile's own metres get to the eye.
    struct Place {
        float3 offset;
        float scale, rise, a, b, c;
        float3 at(float3 local) const constant { return float3(local.xy * scale, local.z * rise) + offset; }
    };
    static_assert(sizeof(World) == \(MemoryLayout<WorldUniforms>.size) && sizeof(World) == \(MemoryLayout<WorldUniforms>.stride), "WorldUniforms layout");
    static_assert(sizeof(Place) == \(MemoryLayout<WorldPlace>.size) && sizeof(Place) == \(MemoryLayout<WorldPlace>.stride), "WorldPlace layout");

    /// How much of its height everything has here (`WorldFrame.order`).
    inline float orderOf(constant World& w) { return max(w.rise, \(Float(WorldFrame.least))); }

    /// `p`: metres round the eye, as everywhere in the world's shaders. On a map that lies flat, or nearly, it is where that is, with the depth it has at `orderOf`:
    /// seen from up there, a metre higher is a metre nearer. (Linear in `p`, so that it is right all over a triangle of many kilometres: some of its corners may be beside the eye, or behind it.)
    inline float4 clipOf(constant World& w, float3 p) {
        float4 at = w.clip * float4(p, 1);
        float order = orderOf(w);
        if (w.rise >= order) return at;
        float4 flat = w.clip * float4(p.xy, (p.z + w.eyeHeight) * (w.rise / order) - w.eyeHeight, 1);
        flat.z += (flat.w - at.w) * (flat.z / max(w.eyeHeight, 60.0));
        return flat;
    }

    /// How 1 / distance changes over the screen (-1…1) on level ground, whichever ground: `dot(groundOf(w), float3(x, y, 1))`, but for a factor.
    inline float3 groundOf(constant World& w) {
        float2 x = float2(w.clip[0][0], w.clip[1][0]), y = float2(w.clip[0][1], w.clip[1][1]), away = float2(w.clip[0][3], w.clip[1][3]);
        return float3(y.x * away.y - y.y * away.x, away.x * x.y - away.y * x.x, x.x * y.y - x.y * y.x);
    }

    /// As if it stood this much higher, metres, but only for what hides what: the land is drawn simpler than it is, flattens the steps between
    /// platforms and tracks, and would poke through. The way a ray saves by that depends on the ray alone: so a station's own things, and
    /// the vehicles on it, keep their order. On flatter land it is off by less: by as much less as the heights are. (`Place.c`: `StationPart.before`, more where the land is still coarse)
    inline float4 forward(constant World& w, float4 at, float3 p, float by) {
        by *= orderOf(w) * w.forward;
        float d = max(length(p), 0.01), nearer = min(by * d / max(-p.z, 0.02 * d), 4 * by);
        at.z *= d / max(d - nearer, d * 0.5);
        return at;
    }

    /// A colour, and how much of a house's softness the edges of this thing get: the picture's alpha is 1 less the metres
    /// (1 stays as sharp as it is drawn: the ground, tracks, letters, whatever does not ask for it).
    constant float kSoft = \(soft);
    inline float4 softly(float3 colour, float share) { return float4(colour, 1 - saturate(kSoft * share)); }

    /// Far things take the colour of the air.
    inline float3 aired(constant World& w, float3 colour, float3 p) {
        float d = length(p) / w.haze.w;
        return mix(colour, w.haze.rgb, 1 - exp(-d * d));
    }
    /// So does all that is there besides a level of a station that is looked at.
    inline float3 hazed(constant World& w, float3 colour, float3 p) { return mix(aired(w, colour, p), w.haze.rgb, w.cutBy.w); }

    /// For what comes and goes: drops a share of the pixels, in an even pattern that stands still on the screen.
    inline bool dithered(float4 at, float shown) {
        const uint m[16] = {0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5};
        uint2 p = uint2(at.xy) & 3;
        return (float(m[p.x + p.y * 4]) + 0.5) / 16 >= shown;
    }

    /// Whether this pixel is left out, since one looks into a station there (`WorldCut`). While one level goes over into another each pixel is of the one or of the other, and all that is drawn there knows by the
    /// same pattern of which: so there is never a hole.
    constexpr sampler cutSampler(filter::linear, address::clamp_to_edge);
    constant float kCutEdge = 128.0 / 255;
    /// The level a pixel is of (1…; 0: the station as it is seen from outside).
    inline int cutLevel(constant World& w, float4 at) { return w.cutAt.z <= 0 ? 0 : int(dithered(at, 1 - w.cutBy.x) ? w.cutBy.z : w.cutBy.y); }
    inline bool inCut(constant World& w, texture2d_array<float> cut, float2 p, int level) {
        float2 q = (p - w.cutAt.xy) * w.cutAt.zw;
        return all(q > 0) && all(q < 1) && cut.sample(cutSampler, q, uint(level)).r > kCutEdge;
    }
    /// So is what stands before the level, as the eye has it: from every side and from low down one sees all of its floor.
    inline bool cutAway(constant World& w, texture2d_array<float> cut, float4 at, float3 p) {
        int level = cutLevel(w, at);
        if (level == 0) return false;
        if (inCut(w, cut, p.xy, level)) return true;
        float top = level == int(w.cutBy.z) ? w.cutUp.y : w.cutUp.x;
        return top < -0.5 && p.z > top + 0.1 && p.z < -0.1 && inCut(w, cut, p.xy * (top / p.z), level);
    }
    /// A house or a roof the level reaches under goes whole, not in slices. `floors`: a bit for each level it stands on.
    inline bool cutWhole(constant World& w, float4 at, uint floors) { int level = cutLevel(w, at); return level > 0 && (floors >> (level - 1) & 1); }
    constant float kFieldReach = \(255.0 / 127 * Double(LevelField.reach));
    /// How much there is of what goes away softly at a level's rim, the vehicles: all of it up to `LevelField.soft` metres before the rim, none from the rim on. `more`: metres it goes on inside.
    inline float rimOf(constant World& w, texture2d_array<float> cut, float2 p, int level, float more) {
        float2 q = (p - w.cutAt.xy) * w.cutAt.zw;
        if (level == 0 || any(q <= 0) || any(q >= 1)) return 1;
        return 1 - smoothstep(-\(LevelField.soft), 0.0, (cut.sample(cutSampler, q, uint(level)).r - kCutEdge) * kFieldReach - more);
    }
    inline float outOfLevel(constant World& w, texture2d_array<float> cut, float3 foot, int level, float top, float more) {
        float out = rimOf(w, cut, foot.xy, level, more);
        // (what stands on higher ground before the level: as far as its foot does, or it would be cut aslant)
        return top < -0.5 && foot.z > top && foot.z < -0.1 ? min(out, rimOf(w, cut, foot.xy * (top / foot.z), level, more)) : out;
    }
    /// The same while one level goes over into another. `foot`: the place on the ground, or the rails, under what is drawn there; `by`: how much the level leaves it out, 0 for a train that is on it.
    inline float outOf(constant World& w, texture2d_array<float> cut, float3 foot, float by, float more) {
        if (w.cutAt.z <= 0 || by <= 0) return 1;
        return 1 - by * (1 - mix(outOfLevel(w, cut, foot, int(w.cutBy.y), w.cutUp.x, more), outOfLevel(w, cut, foot, int(w.cutBy.z), w.cutUp.y, more), w.cutBy.x));
    }
    /// All that hangs over a station's platforms goes with the first level one looks at.
    inline bool cutOver(constant World& w, texture2d_array<float> cut, float4 at, float3 p) {
        float2 q = (p.xy - w.cutAt.xy) * w.cutAt.zw;
        return cutLevel(w, at) > 0 && ((all(q > 0) && all(q < 1)) || cutAway(w, cut, at, p));
    }

    // Stations, whether the houses' part draws them or the stations' own.
    // A station's walls have a breath of petrol, the colour of the house times this; its roofs are like everybody's.
    inline float3 petrol(constant World& w) { return w.dark > 0 ? float3(0.97, 1.01, 1.03) : float3(0.97, 0.99, 0.995); }
    constant float kRoofPetrol = 0;

    /// On a dark map a bridge's walls are so many times as light as a house's: no light roof lies beside them, and they would be all but black.
    constant float kBridgeWall = 1.45;
    /// The walls of a bridge, one that is built from the survey and one that has a model of its own. (Over the aerial pictures they have their own colours, whether the phone is dark or not.)
    inline float3 bridgeWall(constant World& w) { return w.wall.rgb * (w.dark > 0.5 && w.satellite == 0 ? kBridgeWall : 1.0); }

    /// What runs over a bridge, in the colour the ground's picture has it on the land; in the order of `LandmarkIndex.ways`.
    constant int kBed = 1, kRail = 2, kRoad = 3, kRoadEdge = 4, kMotorway = 5, kMotorwayEdge = 6, kRailInRoad = 7;
    inline float3 wayTone(int way, bool dark) {
        const float tones[7][2] = {{0.78, 0.145}, {0.64, 0.55}, {1, 0.22}, {0.808, 0.065}, {1, 0.267}, {0.737, 0.065}, {0.68, 0.45}};
        return float3(tones[way - 1][dark]);
    }
    /// Flat it has the colour it is given, as the land has. `light`: how much a face looks to the sun, 0…1.
    inline float wayLight(constant World& w, float light) {
        return (1 - w.sun.w * (1 - light)) / (1 - w.sun.w * (0.5 - 0.5 * w.sun.z)) * (w.dark > 0.5 || w.satellite > 0 ? 1 : 1 - 0.022 * w.rise);
    }

    /// A roof without walls, one of glass too: a thin sheet, one of four samples of each pixel left open. `n`: towards the eye.
    struct Sheet { float4 colour [[color(0)]]; uint samples [[sample_mask]]; };
    inline Sheet sheetOf(constant World& w, float3 n, float3 p) {
        // (over the aerial pictures as grey as such roofs are there)
        float3 c = (w.satellite > 0 ? float3(0.60, 0.60, 0.59) : w.dark > 0 ? float3(0.235, 0.24, 0.245) : float3(0.875, 0.885, 0.89)) * (1 - w.sun.w * (1 - (0.5 + 0.5 * dot(n, w.sun.xyz))));
        return { softly(hazed(w, c, p), 0.6), n.z > 0.25 ? 0b0111u : 0b1111u };
    }

    """

    static let compose = """
    struct Out { float4 at [[position]]; float2 uv; };
    vertex Out composeVertex(uint i [[vertex_id]], constant float2& part [[buffer(0)]]) {
        float2 p = float2(i & 1, i >> 1) * 2;
        return { float4(p.x * 2 - 1, 1 - p.y * 2, 1, 1), p * part };
    }
    struct Soft { float4 from, right, down; float2 size; float near, focal, blend; int taps; };
    static_assert(sizeof(Soft) == \(MemoryLayout<WorldSoftness>.size) && sizeof(Soft) == \(MemoryLayout<WorldSoftness>.stride), "WorldSoftness layout");

    // Soft edges, as if the world were cast in plaster: where a wall meets a roof, or two walls each other, the light goes over from one to the
    // other within some decimetres. Every face has one calm tone, so the mean of the tones on the thing itself, within a small ball round the
    // place of a pixel, is what a rounded edge would show. It takes no triangles, and all parts of the world have it in the same way. What lies
    // behind is outside of the ball: an outline stays where it is, and as sharp.
    constexpr sampler even(filter::linear, address::clamp_to_edge), one(filter::nearest, address::clamp_to_edge);
    // (a sunflower's seeds: evenly over a disc, no two in a row)
    inline float2 seed(int i, float of, float turn) { float a = 2.39996 * i + turn; return float2(cos(a), sin(a)) * sqrt((i + 0.6) / of); }

    fragment float4 composeFragment(Out in [[stage_in]], texture2d<float> picture [[texture(0)]], depth2d<float> depth [[texture(1)]], constant Soft& s [[buffer(0)]], constant float2& last [[buffer(1)]]) {
        // (what lies beyond the share that is drawn into is an older frame's: nothing is read there)
        float2 uv = min(in.uv, last);
        float4 c = picture.sample(even, uv);
        float ball = 1 - c.a, z = ball > 0.02 ? depth.sample(one, uv) : 0;
        if (z <= 0) return float4(c.rgb, 1) * s.blend;
        float2 pixel = 1 / s.size;
        float away = s.near / z, metre = away / s.focal, wide = clamp(ball / metre, 1.2, 24.0);
        // In the middle of a face there is nothing to do: that is most of the picture.
        float most = 0;
        for (int i = 0; i < 6; i++) { float t = i * M_PI_F / 3 + 0.2; float3 d = abs(picture.sample(even, min(uv + float2(cos(t), sin(t)) * wide * 0.9 * pixel, last)).rgb - c.rgb); most = max(most, max3(d.x, d.y, d.z)); }
        if (most < 0.006) return float4(c.rgb, 1) * s.blend;
        // On an outline the pixel is part this, part what is behind: it is left as it is, or the outline would fray.
        float2 bend = abs(float2(depth.sample(one, min(uv + float2(pixel.x, 0), last)) + depth.sample(one, uv - float2(pixel.x, 0)),
                                 depth.sample(one, min(uv + float2(0, pixel.y), last)) + depth.sample(one, uv - float2(0, pixel.y))) - 2 * z) / z * away;
        if (max(bend.x, bend.y) > 0.4 + 10 * metre) return float4(c.rgb, 1) * s.blend;
        float3 p = (s.from + uv.x * s.right + uv.y * s.down).xyz * away;
        float reach = 1 / (wide * metre);
        float4 sum = float4(c.rgb, 1);
        int taps = min(s.taps, int(6 + wide * 2));
        for (int i = 0; i < taps; i++) {
            float2 at = min(uv + seed(i, taps, 0.6) * wide * pixel, last);
            float4 o = picture.sample(even, at);
            float3 q = (s.from + at.x * s.right + at.y * s.down).xyz * (s.near / max(depth.sample(one, at), 1e-9)) - p;
            // (less and less to the rim: no steps)
            float d = length(q) * reach, w = saturate(1.15 - d * d) * saturate((1 - o.a) / ball);
            sum += float4(o.rgb, 1) * w;
        }
        return float4(sum.rgb / sum.w, 1) * s.blend;
    }
    """
}
