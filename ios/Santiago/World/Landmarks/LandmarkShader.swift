enum LandmarkShader {
    static let source = """
    struct Corner { short x, y, z; uchar material, shade; char nx, ny, nz; uchar tone; };
    struct Material { float4 colour; float gloss, course, a, b; };
    /// `LandmarkPlace`: the model's own numbers to metres round its origin.
    struct Model { float4 middle; float4 scale; };

    struct Out {
        float4 at [[position]];
        float3 p;
        half3 n, colour;
        /// Metres above its foot; how open to the sky; haze factor; how much it mirrors; metres between two joints.
        float height;
        half open, haze;
        half gloss [[flat]];
        float course [[flat]];
        /// 1: wall and roof as the houses have them, and `colour` is only how much lighter or darker than those.
        half plain [[flat]];
    };

    vertex Out landmarkVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], constant Model& model [[buffer(3)]],
                              device const Corner* corners [[buffer(4)]], device const Material* materials [[buffer(5)]]) {
        Corner c = corners[i];
        Material m = materials[min(uint(c.material), 127u)];
        float3 local = (model.middle.xyz + float3(c.x, c.y, c.z) * model.scale.z) * float3(model.scale.xy, 1.0f);
        Out o;
        o.p = place.at(local);
        o.at = clipOf(w, o.p);
        o.n = half3(float3(c.nx, c.ny, c.nz) * (1.0f / 127.0f));
        o.colour = half3(m.colour.rgb * (1.0f + (float(c.tone) - 128.0f) * (1.0f / 250.0f)));
        o.height = local.z;
        o.open = half(c.shade * (1.0f / 255.0f));
        o.haze = hazeFactor(w, length(o.p));
        o.gloss = half(m.gloss);
        o.course = m.course;
        o.plain = half(m.a);
        return o;
    }

    inline half4 landmarkColour(Out in, constant World& w) {
        half3 n = normalize(in.n);
        half light = 0.5h + 0.5h * dot(n, half3(w.sun.xyz));
        // The houses' own walls, roofs and light, and a little less of it in a corner; what is darker is a window, a door or metal.
        half isRoof = smoothstep(0.25h, 0.4h, n.z), plain = in.plain;
        half3 c = mix(in.colour, in.colour * mix(half3(w.wall.rgb), half3(w.roof.rgb), isRoof), plain);
        c = min(c * (1.0h - half(w.sun.w) * (1.0h - light)), half3(1.0h)) * (1.0h - (1.0h - in.open) * mix(0.5h, 0.3h, plain));
        c *= 1.0h - plain * half(w.shade) * (1.0h - isRoof) * exp(-max(0.0h, half(in.height * (1.0f / 2.8f))));
        // The joints between two rows of stones, gone before they are finer than the pixels. In true colours only: drawn buildings have no lines.
        if (w.satellite > 0 && in.course > 0 && abs(n.z) < 0.5h) {
            float at = in.height / in.course, wide = fwidth(at), joint = 1.0f - smoothstep(0.0f, max(0.07f, wide), abs(fract(at + 0.5f) - 0.5f));
            c *= 1.0h - 0.13h * half(joint * saturate(1.3f - wide * 2.6f));
        }
        if (w.satellite > 0 && in.gloss > 0.0h) {
            half3 view = half3(normalize(in.p));
            half e = 1.0h - saturate(dot(n, -view));
            half e2 = e * e;
            c = mix(c, half3(w.sky.rgb), half(w.satellite) * in.gloss * (0.35h + 0.65h * e2 * e2));
        }
        return softlyHalf(mix(min(c, half3(1.0h)), half3(w.haze.rgb), in.haze), 0.4h);
    }

    fragment half4 landmarkFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) { return landmarkColour(in, w); }

    fragment half4 landmarkFading(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        if (shown >= 0 ? dithered(in.at, shown) : !dithered(in.at, 1 + shown)) discard_fragment();
        return landmarkColour(in, w);
    }
    """
}
