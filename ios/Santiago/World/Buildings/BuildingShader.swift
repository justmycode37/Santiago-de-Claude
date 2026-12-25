/// Behind `GroundShader.source`: over the aerial pictures the houses have their colours from there.
enum BuildingShader {
    static let source = """
    struct Corner { short x, y, z; ushort building; char nx, ny, nz; uchar way; };
    struct Info { float foot, top; uint key, flags; };
    constant uint station = 1, hidden = 4, canopy = 8;

    /// Fast vertex-lit output for drawn mode (no ground textures, minimal half-precision fragment ALU).
    struct LitOut {
        float4 at [[position]];
        half3 colour;
        half wallShade;
        half heightDiv;
        half haze;
    };

    /// Full output for satellite mode (`trueColour` samples aerial roof photo) and canopies.
    struct Out {
        float4 at [[position]];
        float3 p, n;
        /// Metres above the building's foot.
        float height;
        float tint [[flat]], isStation [[flat]];
    };

    /// As `BuildingFaces.way` has written it.
    inline float3 wayOut(float3 n, uint way) {
        float3 u = normalize(abs(n.z) < 0.9f ? float3(-n.y, n.x, 0.0f) : float3(0.0f, -n.z, n.y));
        float a = way * (2.0f * M_PI_F / 254.0f);
        return u * cos(a) + cross(n, u) * sin(a);
    }

    inline Out cornerOut(Corner c, Info info, bool isLeftOut, constant World& w, constant Place& place) {
        Out o;
        if (isLeftOut) {
            o.at = float4(NAN); o.p = 0; o.n = float3(0, 0, 1); o.height = 0; o.tint = 0; o.isStation = 0;
            return o;
        }
        o.n = float3(c.nx, c.ny, c.nz) / 127.0f;
        o.height = (c.z * 0.1f - info.foot) * (1.0f - place.b);
        o.p = place.at(float3(c.x * 0.1f, c.y * 0.1f, info.foot + o.height));
        float pixel = length(o.p) / w.focal, back = abs(o.n.z) < 0.25f ? (c.way == 254 ? 5.0f : 1.5f) : 0.0f;
        if (c.way < 254) o.p += wayOut(normalize(o.n), c.way) * (0.5f * pixel);
        o.at = clipOf(w, o.p);
        o.at.z *= 1.0f - back / w.focal;
        o.isStation = info.flags & station ? 1.0f : 0.0f;
        o.tint = float((info.key * 2654435761u) >> 24) / 255.0f - 0.5f;
        return o;
    }

    /// Drawn-mode vertex shader: computes planar face lighting, tint, station petrol, and haze once per vertex.
    vertex LitOut buildingLitVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                                    device const Corner* corners [[buffer(3)]], device const Info* infos [[buffer(4)]]) {
        Corner c = corners[i];
        Info info = infos[c.building & 0x7fff];
        LitOut o;
        if (info.flags & (hidden | canopy)) {
            o.at = float4(NAN); o.colour = 0; o.wallShade = 0; o.heightDiv = 0; o.haze = 0;
            return o;
        }
        float3 n = normalize(float3(c.nx, c.ny, c.nz));
        float h = (c.z * 0.1f - info.foot) * (1.0f - place.b);
        float3 p = place.at(float3(c.x * 0.1f, c.y * 0.1f, info.foot + h));
        float away = length(p);
        float pixel = away / w.focal, back = abs(n.z) < 0.25f ? (c.way == 254 ? 5.0f : 1.5f) : 0.0f;
        if (c.way < 254) {
            p += wayOut(n, c.way) * (0.5f * pixel);
            away = length(p);
            pixel = away / w.focal;
        }
        o.at = clipOf(w, p);
        o.at.z *= 1.0f - back / w.focal;
        if (n.z < 0.25f && dot(n, p) > 0.0f) n = -n;
        float isRoof = smoothstep(0.25f, 0.4f, n.z), light = 0.5f + 0.5f * dot(n, w.sun.xyz);
        float calm = 0.6f * smoothstep(0.5f, 2.0f, pixel);
        isRoof = mix(isRoof, 0.6f, calm);
        light = mix(light, 0.5f + 0.5f * w.sun.z, calm);
        float tint = float((info.key * 2654435761u) >> 24) * (1.0f / 255.0f) - 0.5f;
        float3 col = mix(w.wall.rgb, w.roof.rgb, isRoof) * (1.0f + tint * 0.02f);
        if (info.flags & station) col *= mix(float3(1.0f), petrol(w), mix(1.0f, kRoofPetrol, isRoof));
        col *= 1.0f - w.sun.w * (1.0f - light);
        o.colour = half3(col);
        o.wallShade = half(w.shade * (1.0f - isRoof));
        o.heightDiv = half(h * (1.0f / 2.8f));
        o.haze = hazeFactor(w, away);
        return o;
    }

    fragment half4 buildingLitFragment(LitOut in [[stage_in]], constant World& w [[buffer(0)]]) {
        half3 c = in.colour * (1.0h - in.wallShade * exp(-max(0.0h, in.heightDiv)));
        return softlyHalf(mix(c, half3(w.haze.rgb), in.haze), 1.0h);
    }

    fragment half4 buildingLitFading(LitOut in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        if (shown >= 0.0f ? dithered(in.at, shown) : !dithered(in.at, 1.0f + shown)) discard_fragment();
        half3 c = in.colour * (1.0h - in.wallShade * exp(-max(0.0h, in.heightDiv)));
        return softlyHalf(mix(c, half3(w.haze.rgb), in.haze), 1.0h);
    }

    vertex Out buildingVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                              device const Corner* corners [[buffer(3)]], device const Info* infos [[buffer(4)]]) {
        Corner c = corners[i];
        Info info = infos[c.building & 0x7fff];
        return cornerOut(c, info, info.flags & (hidden | canopy), w, place);
    }

    // Over the aerial pictures: a roof is what the photo has there, a wall is plaster with a little of its own roof's colour, for no photo shows it.
    inline float3 trueColour(Out in, constant World& w, const device Ground& g, texture2d_array<float> pages, texture2d<float> sight, float3 n, float isRoof) {
        float pixel = length(in.p) / w.focal, soft = mix(max(12.0f, 3.0f / pixel), max(1.0f, (in.height - 15.0f) * 0.15f / pixel), isRoof);
        float3 photo = groundPicture(g, pages, sight, in.p - float3(n.xy * 2.0f * (1.0f - isRoof), 0.0f), soft).rgb;
        return mix(mix(float3(0.80f, 0.785f, 0.75f), photo, 0.35f), photo, isRoof);
    }

    inline half4 buildingColour(Out in, constant World& w, const device Ground& g, texture2d_array<float> pages, texture2d<float> sight) {
        float3 n = normalize(in.n);
        if (n.z < 0.25f && dot(n, in.p) > 0.0f) n = -n;
        float away = length(in.p);
        float isRoof = smoothstep(0.25f, 0.4f, n.z), light = 0.5f + 0.5f * dot(n, w.sun.xyz);
        float calm = 0.6f * smoothstep(0.5f, 2.0f, away / w.focal);
        isRoof = mix(isRoof, 0.6f, calm);
        light = mix(light, 0.5f + 0.5f * w.sun.z, calm);
        float3 c = mix(w.wall.rgb, w.roof.rgb, isRoof) * (1.0f + in.tint * 0.02f);
        c *= mix(float3(1.0f), petrol(w), in.isStation * mix(1.0f, kRoofPetrol, isRoof));
        if (w.satellite > 0.0f) {
            c = trueColour(in, w, g, pages, sight, n, isRoof);
            light = mix(light, 1.0f, 0.65f * isRoof);
        }
        c *= 1.0f - w.sun.w * (1.0f - light);
        c *= 1.0f - w.shade * (1.0f - isRoof) * exp(-max(0.0f, in.height) / 2.8f);
        return softlyHalf(hazedHalf(w, half3(c), away), half(1.0f - 0.8f * w.satellite * isRoof));
    }

    fragment half4 buildingFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]]) { return buildingColour(in, w, g, pages, sight); }

    // Roofs without walls, those of glass too: a thin sheet of light grey, one of four samples of each pixel left open, on its posts, and a soft shadow under it.
    vertex Out canopyVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                            device const Corner* corners [[buffer(3)]], device const Info* infos [[buffer(4)]]) {
        Corner c = corners[i];
        Info info = infos[c.building & 0x7fff];
        return cornerOut(c, info, (info.flags & hidden) || !(info.flags & canopy), w, place);
    }

    fragment Sheet canopyFragment(Out in [[stage_in]], constant World& w [[buffer(0)]], constant float& shown [[buffer(2)]]) {
        if (shown != 1.0f && (shown >= 0.0f ? dithered(in.at, shown) : !dithered(in.at, 1.0f + shown))) discard_fragment();
        float3 n = normalize(in.n);
        if (n.z < 0.25f && dot(n, in.p) > 0.0f) n = -n;
        return sheetOf(w, n, in.p);
    }

    /// All four samples, for the depth (`WorldPass.moving`).
    fragment void canopyCover(Out in [[stage_in]], constant float& shown [[buffer(2)]]) {
        if (shown != 1.0f && (shown >= 0.0f ? dithered(in.at, shown) : !dithered(in.at, 1.0f + shown))) discard_fragment();
    }

    struct Shadow { float4 at [[position]]; half much; };

    // Four times, each a little to another side: that makes its edge soft.
    vertex Shadow canopyShadowVertex(uint i [[vertex_id]], uint copy [[instance_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                                     device const Corner* corners [[buffer(3)]], device const Info* infos [[buffer(4)]]) {
        Corner c = corners[i];
        Info info = infos[c.building & 0x7fff];
        float3 n = float3(c.nx, c.ny, c.nz) / 127.0f;
        float high = c.z * 0.1f - info.foot;
        float3 p = float3(c.x * 0.1f, c.y * 0.1f, info.foot);
        p.xy -= w.sun.xy / w.sun.z * high * 0.4f;
        p.xy += float2(copy & 1 ? 0.8f : -0.8f, copy & 2 ? 0.8f : -0.8f);
        float3 eye = place.at(p);
        Shadow o;
        bool isOut = (info.flags & hidden) || !(info.flags & canopy) || n.z < 0.25f || high < 1.0f;
        float away = length(eye);
        o.at = isOut ? float4(NAN) : clipOf(w, eye);
        o.at.z *= 1.0f + 1.5f * orderOf(w) / max(away, 10.0f);
        o.much = half(w.shade * 0.13f * (1.0f - smoothstep(600.0f, 1500.0f, away)) * w.rise);
        return o;
    }

    fragment half4 canopyShadowFragment(Shadow in [[stage_in]]) { return half4(0.0h, 0.0h, 0.0h, in.much); }

    fragment half4 buildingFading(Out in [[stage_in]], constant World& w [[buffer(0)]], const device Ground& g [[buffer(1)]], constant float& shown [[buffer(2)]], texture2d_array<float> pages [[texture(0)]], texture2d<float> sight [[texture(1)]]) {
        if (shown >= 0.0f ? dithered(in.at, shown) : !dithered(in.at, 1.0f + shown)) discard_fragment();
        return buildingColour(in, w, g, pages, sight);
    }
    """
}
