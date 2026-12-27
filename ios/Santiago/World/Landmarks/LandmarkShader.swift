enum LandmarkShader {
    static let source = """
    struct Corner { short x, y, z; uchar material, shade; char nx, ny, nz; uchar tone; };
    struct Material { float4 colour; float gloss, course, a, b; };
    /// `LandmarkPlace`: the model's own numbers to metres round its origin; `scale.w` 1: it stands for a bridge.
    struct Model { float4 middle; float4 scale; };
    static_assert(sizeof(Model) == \(MemoryLayout<LandmarkPart.Placing>.size) && sizeof(Model) == \(MemoryLayout<LandmarkPart.Placing>.stride), "Placing layout");

    struct Out {
        float4 at [[position]];
        float3 p, n, colour;
        /// Metres above its foot; how open to the sky; how much it mirrors; metres between two joints.
        float height, open, gloss [[flat]], course [[flat]];
        /// 1: wall and roof as the houses have them, and `colour` is only how much lighter or darker than those.
        float plain [[flat]];
        /// What runs over a bridge (`wayTone`), else 0; and whether this is a bridge.
        int way [[flat]], bridge [[flat]];
    };

    vertex Out landmarkVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], constant Model& model [[buffer(3)]],
                              device const Corner* corners [[buffer(4)]], device const Material* materials [[buffer(5)]]) {
        Corner c = corners[i];
        Material m = materials[min(uint(c.material), 127u)];
        float3 local = (model.middle.xyz + float3(c.x, c.y, c.z) * model.scale.z) * float3(model.scale.xy, 1);
        Out o;
        o.p = place.at(local);
        o.at = clipOf(w, o.p);
        o.bridge = model.scale.w > 0;
        // (where its deck comes down to the land it is in front of that, as every bridge: `BridgeShader`)
        if (o.bridge) o.at.z *= 1 + 0.7 * orderOf(w) / max(length(o.p), 10.0);
        o.n = float3(c.nx, c.ny, c.nz) / 127;
        o.colour = m.colour.rgb * (1 + (float(c.tone) - 128) / 250);
        o.height = local.z;
        o.open = c.shade / 255.0;
        o.gloss = m.gloss;
        o.course = m.course;
        o.plain = m.a;
        o.way = int(m.b);
        return o;
    }

    inline float4 landmarkColour(Out in, constant World& w) {
        float3 n = normalize(in.n), view = normalize(in.p);
        float light = 0.5 + 0.5 * dot(n, w.sun.xyz);
        // The houses' own walls, roofs and light, and a little less of it in a corner; what is darker is a window, a door or metal.
        float isRoof = smoothstep(0.25, 0.4, n.z), plain = in.plain;
        // (as sharp as the ground's picture, too)
        if (in.way > 0 && isRoof > 0) return softly(hazed(w, wayTone(in.way, w.dark > 0.5) * wayLight(w, light), in.p), 0);
        float3 wall = in.bridge ? bridgeWall(w) : w.wall.rgb;
        // What is no stone, the steel of a truss, is as much lighter there as that is.
        float3 c = mix(in.colour * mix(wall / w.wall.rgb, float3(1), isRoof), in.colour * mix(wall, w.roof.rgb, isRoof), plain);
        c = min(c * (1 - w.sun.w * (1 - light)), 1.0) * (1 - (1 - in.open) * mix(0.5, 0.3, plain));
        c *= 1 - plain * w.shade * (1 - isRoof) * exp(-max(0.0, in.height) / 2.8);
        // The joints between two rows of stones, gone before they are finer than the pixels. In true colours only: drawn buildings have no lines.
        if (w.satellite > 0 && in.course > 0 && abs(n.z) < 0.5) {
            float at = in.height / in.course, wide = fwidth(at), joint = 1 - smoothstep(0.0, max(0.07, wide), abs(fract(at + 0.5) - 0.5));
            c *= 1 - 0.13 * joint * saturate(1.3 - wide * 2.6);
        }
        float edge = pow(1 - saturate(dot(n, -view)), 4.0);
        c = mix(c, w.sky.rgb, w.satellite * in.gloss * (0.35 + 0.65 * edge));
        return softly(hazed(w, min(c, 1.0), in.p), 0.4);
    }

    fragment float4 landmarkFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) { return landmarkColour(in, w); }

    fragment float4 landmarkFading(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]], texture2d_array<float> cut [[texture(\(WorldShaders.cut))]]) {
        if (cutAway(w, cut, in.at, in.p)) discard_fragment();
        if (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown)) discard_fragment();
        return landmarkColour(in, w);
    }
    """
}
