enum LandmarkShader {
    static let source = """
    struct Corner { short x, y, z; uchar material, shade; char nx, ny, nz; uchar tone; };
    struct Material { float4 colour; float gloss, course, a, b; };
    /// `LandmarkPlace`: the model's own numbers to metres round its origin.
    struct Model { float4 middle; float4 scale; };
    static_assert(sizeof(Model) == \(MemoryLayout<LandmarkPart.Placing>.size) && sizeof(Model) == \(MemoryLayout<LandmarkPart.Placing>.stride), "Placing layout");

    struct Out {
        float4 at [[position]];
        float3 p, n, colour;
        /// Metres above its foot; how open to the sky; how much it mirrors; metres between two joints.
        float height, open, gloss [[flat]], course [[flat]];
        /// 1: wall and roof as the houses have them, and `colour` is only how much lighter or darker than those.
        float plain [[flat]];
    };

    vertex Out landmarkVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], constant Model& model [[buffer(3)]],
                              device const Corner* corners [[buffer(4)]], device const Material* materials [[buffer(5)]]) {
        Corner c = corners[i];
        Material m = materials[min(uint(c.material), 127u)];
        float3 local = (model.middle.xyz + float3(c.x, c.y, c.z) * model.scale.z) * float3(model.scale.xy, 1);
        Out o;
        o.p = place.at(local);
        o.at = clipOf(w, o.p);
        o.n = float3(c.nx, c.ny, c.nz) / 127;
        o.colour = m.colour.rgb * (1 + (float(c.tone) - 128) / 250);
        o.height = local.z;
        o.open = c.shade / 255.0;
        o.gloss = m.gloss;
        o.course = m.course;
        o.plain = m.a;
        return o;
    }

    inline half4 landmarkColour(Out in, constant World& w) {
        half3 n = half3(normalize(in.n)), view = half3(normalize(in.p));
        half light = 0.5h + 0.5h * dot(n, half3(w.sun.xyz));
        // The houses' own walls, roofs and light, and a little less of it in a corner; what is darker is a window, a door or metal.
        half isRoof = smoothstep(0.25h, 0.4h, n.z), plain = half(in.plain);
        half3 c = mix(half3(in.colour), half3(in.colour) * mix(half3(w.wall.rgb), half3(w.roof.rgb), isRoof), plain);
        c = min(c * (1.0h - half(w.sun.w) * (1.0h - light)), 1.0h) * (1.0h - (1.0h - half(in.open)) * mix(0.5h, 0.3h, plain));
        c *= 1.0h - plain * half(w.shade) * (1.0h - isRoof) * exp(-max(0.0h, half(in.height * (1.0f / 2.8f))));
        // The joints between two rows of stones, gone before they are finer than the pixels. In true colours only: drawn buildings have no lines.
        if (w.satellite > 0 && in.course > 0 && abs(n.z) < 0.5h) {
            float at = in.height / in.course, wide = fwidth(at), joint = 1.0f - smoothstep(0.0f, max(0.07f, wide), abs(fract(at + 0.5f) - 0.5f));
            c *= half(1.0f - 0.13f * joint * saturate(1.3f - wide * 2.6f));
        }
        half e1 = 1.0h - saturate(dot(n, -view)), e2 = e1 * e1;
        half edge = e2 * e2;
        c = mix(c, half3(w.sky.rgb), half(w.satellite * in.gloss) * (0.35h + 0.65h * edge));
        return softlyHalf(hazedHalf(w, min(c, 1.0h), length(in.p)), 0.4h);
    }

    fragment half4 landmarkFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) { return landmarkColour(in, w); }

    fragment half4 landmarkFading(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        if (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown)) discard_fragment();
        return landmarkColour(in, w);
    }
    """
}
