package app.omniroute.santiago.rendering.glass

/**
 * GLSL ES 3.00 for the glass. Every pass draws one quad (a triangle strip of four vertices made from gl_VertexID) and
 * works out its sampling positions from gl_FragCoord, so no vertex data exists.
 *
 * Spaces: "screen" is MapView pixels, y down from the viewport's top left (the space of [GlassRegion]); the
 * framebuffer and every texture are GL's, y up. The maps from one to the other are uniforms (see [GlassPlan]).
 */
internal object GlassShaders {
    /** Uniforms of the composite program uploaded per region, in [GlassPlan]'s vector order. */
    val COMPOSITE_VECTORS = listOf(
        "uRect", "uShape", "uLens", "uTone", "uTone2", "uMix", "uTint", "uRim", "uRim2", "uGlow", "uSheen",
        "uShadow", "uContact", "uSharpMap", "uBlurMap", "uSharpClamp", "uBlurClamp", "uQuad",
    )
    val COMPOSITE_OTHERS = listOf("uView", "uSharp", "uBlurred")

    /** Uniforms of the blur program uploaded per region and pass, in [GlassPlan]'s vector order. */
    val BLUR_VECTORS = listOf("uQuad", "uMap", "uClamp", "uDir")
    val BLUR_OTHERS = listOf("uSrc", "uTap", "uTaps", "uCenter", "uDecode")

    /** Uniforms of the pre-downsample program uploaded per region (clip quad, then the readable capture texels). */
    val PRE_VECTORS = listOf("uQuad", "uBox")
    val PRE_OTHERS = listOf("uSrc", "uShift")

    const val VERTEX = """#version 300 es
// x0, y0, x1, y1 of the quad in clip space.
uniform vec4 uQuad;
void main() {
    vec2 c = vec2(float(gl_VertexID & 1), float((gl_VertexID >> 1) & 1));
    gl_Position = vec4(mix(uQuad.xy, uQuad.zw, c), 0.0, 1.0);
}
"""

    /**
     * The pre-downsample: each small texel is the mean, in linear light, of its pre × pre captured pixels (exact
     * texel reads, each decoded, clamped to the readable capture). The target is sRGB8_ALPHA8, so the passes after
     * it read and filter it in linear light.
     */
    const val PRE_FRAGMENT = """#version 300 es
precision highp float;
precision highp int;
uniform sampler2D uSrc;  // the captured map, sRGB-encoded
uniform ivec4 uBox;      // readable capture texels: min (xy), max (zw), inclusive
uniform ivec4 uShift;    // xy: the capture texel of the viewport's pixel (0, 0); z: the factor
out vec4 fragColor;

vec3 linear(vec3 c) {
    return c * (c * (c * 0.305306011 + 0.682171111) + 0.012522878);
}

void main() {
    int f = uShift.z;
    ivec2 base = ivec2(gl_FragCoord.xy) * f + uShift.xy;
    vec3 acc = vec3(0.0);
    for (int y = 0; y < f; ++y) {
        for (int x = 0; x < f; ++x) {
            acc += linear(texelFetch(uSrc, clamp(base + ivec2(x, y), uBox.xy, uBox.zw), 0).rgb);
        }
    }
    fragColor = vec4(acc / float(f * f), 1.0);
}
"""

    /**
     * One axis of the separable Gaussian. uDecode = 1 reads the captured map (sRGB-encoded RGBA8) and decodes it,
     * so the blur happens in linear light; the target is sRGB8_ALPHA8, which encodes on write and decodes on read.
     * uCenter = 0: the output sits on a texel boundary and every tap is a pair (no centre read).
     */
    val BLUR_FRAGMENT = """#version 300 es
precision highp float;
uniform mediump sampler2D uSrc;
uniform vec4 uMap;     // source uv = gl_FragCoord.xy * uMap.xy + uMap.zw
uniform vec4 uClamp;   // the readable source, uv min (xy) and max (zw)
uniform vec4 uDir;     // xy: uv of one source pixel along the pass
uniform vec2 uTap[${GlassBlur.MAX_PAIRS}]; // paired taps: offset (px), weight
uniform int uTaps;
uniform float uCenter;
uniform float uDecode;
out vec4 fragColor;

vec3 linear(vec3 c) {
    return c * (c * (c * 0.305306011 + 0.682171111) + 0.012522878);
}

void main() {
    vec2 uv = clamp(gl_FragCoord.xy * uMap.xy + uMap.zw, uClamp.xy, uClamp.zw);
    vec3 acc;
    if (uDecode > 0.5) {
        acc = uCenter > 0.0 ? linear(texture(uSrc, uv).rgb) * uCenter : vec3(0.0);
        for (int k = 0; k < uTaps; ++k) {
            vec2 d = uDir.xy * uTap[k].x;
            vec3 p = linear(texture(uSrc, min(uv + d, uClamp.zw)).rgb);
            vec3 m = linear(texture(uSrc, max(uv - d, uClamp.xy)).rgb);
            acc += uTap[k].y * (p + m);
        }
    } else {
        acc = uCenter > 0.0 ? texture(uSrc, uv).rgb * uCenter : vec3(0.0);
        for (int k = 0; k < uTaps; ++k) {
            vec2 d = uDir.xy * uTap[k].x;
            vec3 p = texture(uSrc, min(uv + d, uClamp.zw)).rgb;
            vec3 m = texture(uSrc, max(uv - d, uClamp.xy)).rgb;
            acc += uTap[k].y * (p + m);
        }
    }
    fragColor = vec4(acc, 1.0);
}
"""

    /**
     * The material (shader-reference.hlsl ps_main, backdrop mode, without the travelling lens and the popup bridge):
     * refraction with dispersion, crisp rim over the frost, saturation, adaptive luminance toning, tint, glow, sheen,
     * inner shadow, 135° rim, hairline, bevel Fresnel, ring, caustic, localized environmental mirror_rim, press light,
     * dither, then the analytical drop and contact shadows. Output is premultiplied sRGB, faded by uMix.z.
     */
    const val COMPOSITE_FRAGMENT = """#version 300 es
precision highp float;
uniform sampler2D uSharp;    // the captured map, sRGB-encoded
uniform mediump sampler2D uBlurred;  // the frosted map, linear (sRGB8 storage)
uniform vec4 uView;          // MapLibre's viewport: x, y, w, h (framebuffer px)
uniform vec4 uRect;          // left, top, width, height (screen px)
uniform vec4 uShape;         // corner radius, bevel, density, sheet (1) or bar (0)
uniform vec4 uLens;          // refraction, curve, dispersion, press
uniform vec4 uTone;          // saturation, luminance limit, knee, light theme (1)
uniform vec4 uTone2;         // peak limit, peak knee, clear edge, toning strength
uniform vec4 uMix;           // sharp edge, local average radius, alpha, frosted (1) or sharp only (0)
uniform vec4 uTint;          // sRGB, alpha
uniform vec4 uRim;           // lit, back, base, width
uniform vec4 uRim2;          // focus, hairline, hairline alpha, press light
uniform vec4 uGlow;          // glow, glow width, inner shadow, inner shadow width
uniform vec4 uSheen;         // sheen, sheen height, mirror reach, mirror strength
uniform vec4 uShadow;        // alpha, sigma, offset (drop shadow)
uniform vec4 uContact;       // alpha, sigma, offset (contact shadow)
uniform vec4 uSharpMap;      // uv = screen * xy + zw, for uSharp
uniform vec4 uBlurMap;       // the same for uBlurred
uniform vec4 uSharpClamp;    // readable part of uSharp: screen min (xy), max (zw)
uniform vec4 uBlurClamp;     // the same for uBlurred
out vec4 fragColor;

const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);
const vec2 LIGHT = vec2(-0.70710678, -0.70710678); // 135 degrees: from the top left, y down

// The signed distance to the rounded box (as GlassOptics.sdBox), without the normal: all a shadow needs.
float sdDist(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// The outward normal of the rounded box's nearest edge (as GlassOptics.sdBox), only for pixels of the surface.
vec2 boxNormal(vec2 p, vec2 b, float r) {
    vec2 s = vec2(p.x < 0.0 ? -1.0 : 1.0, p.y < 0.0 ? -1.0 : 1.0);
    vec2 q = abs(p) - b + r;
    if (q.x > 0.0 && q.y > 0.0) return normalize(q) * s;
    return q.x > q.y ? vec2(s.x, 0.0) : vec2(0.0, s.y);
}

float erfApprox(float x) {
    float x2 = x * x;
    float e = sqrt(1.0 - exp(-x2 * (1.27323954 + 0.147 * x2) / (1.0 + 0.147 * x2)));
    return x < 0.0 ? -e : e;
}

// The factor the soft limit multiplies a luminance l by: 1 up to the knee, so near black nothing is darkened.
float limitGain(float l, float cap, float knee) {
    float k = cap * knee;
    if (l <= k) return 1.0;
    float span = max(cap - k, 1e-4);
    float ln = k + span * (1.0 - exp(-(l - k) / span));
    return ln / max(l, 1e-5);
}

vec3 limitLum(vec3 c, float cap, float knee) {
    return c * limitGain(dot(c, LUMA), cap, knee);
}

vec3 toSrgb(vec3 c) {
    c = clamp(c, 0.0, 1.0);
    return mix(1.055 * pow(max(c, vec3(0.0031308)), vec3(1.0 / 2.4)) - 0.055, c * 12.92, step(c, vec3(0.0031308)));
}

vec3 linear(vec3 c) {
    return c * (c * (c * 0.305306011 + 0.682171111) + 0.012522878);
}

vec3 sharpAt(vec2 s) {
    vec2 uv = clamp(s, uSharpClamp.xy, uSharpClamp.zw) * uSharpMap.xy + uSharpMap.zw;
    return linear(texture(uSharp, uv).rgb);
}

vec3 blurAt(vec2 s) {
    vec2 uv = clamp(s, uBlurClamp.xy, uBlurClamp.zw) * uBlurMap.xy + uBlurMap.zw;
    return texture(uBlurred, uv).rgb;
}

vec3 backdrop(vec2 s, float sharp) {
    if (uMix.w < 0.5) return sharpAt(s);
    vec3 b = blurAt(s);
    if (sharp > 0.002) b = mix(b, sharpAt(s), sharp);
    return b;
}

vec3 refractRgb(vec2 base, vec2 bend, float split, float sharp) {
    vec2 at = base - bend;
    vec2 spread = bend * split;
    vec3 c = backdrop(at, sharp);
    if (dot(spread, spread) >= 0.04) {
        c.r = backdrop(at + spread * 0.7778, sharp).r;
        c.b = backdrop(at - spread * 0.7778, sharp).b;
    }
    return c;
}

// The local average brightness (about the adapt radius): five reads of the frosted map (reusing the centre when unbent).
float localLuma(vec2 s, vec3 center, bool hasCenter) {
    float a = uMix.y * 0.53;
    vec3 c;
    if (uMix.w > 0.5) {
        vec3 c0 = hasCenter ? center : blurAt(s);
        c = c0 + blurAt(s + vec2(a, a)) + blurAt(s + vec2(-a, a)) + blurAt(s + vec2(a, -a)) + blurAt(s + vec2(-a, -a));
    } else {
        vec3 c0 = hasCenter ? center : sharpAt(s);
        c = c0 + sharpAt(s + vec2(a, a)) + sharpAt(s + vec2(-a, a)) + sharpAt(s + vec2(a, -a)) + sharpAt(s + vec2(-a, -a));
    }
    return dot(c * 0.2, LUMA);
}

// Localized environmental colour reflection on the optical bevel (shader-reference.hlsl mirror_rim).
// Samples both sides of the rim from the same retained linear backdrop so uniform colours cancel exactly,
// and fades cleanly where the surface edge sits flush against the viewport boundary.
vec3 mirrorRim(vec3 col, vec2 s, vec2 n, float u, float width, float inside, float reach, float hair, float amount) {
    float into = clamp(u / max(width, 1e-3), 0.0, 1.0);
    float h = max(hair, 1e-3);
    float rimLine = 1.0 - smoothstep(0.0, 1.6 * h, abs(u - 1.8 * h));
    float band = (1.0 - into) * (1.0 - into) * smoothstep(0.0, 1.8 * h, u);
    float env = max(0.48 * rimLine, 0.36 * band) * amount;
    if (env <= 0.0005) return col;
    vec2 rim = s + n * u;
    vec4 clampBox = uMix.w > 0.5 ? uBlurClamp : uSharpClamp;
    vec2 availMin = max(clampBox.xy, vec2(0.0));
    vec2 availMax = min(clampBox.zw, uView.zw);
    if (availMin.x > availMax.x || availMin.y > availMax.y) return col;
    float avail = dot(clamp(rim + n * reach, availMin, availMax) - rim, n);
    if (avail <= 0.0) return col;
    env *= smoothstep(0.0, max(2.0 * h, 1.0), avail);
    if (env <= 0.0005) return col;

    float look = reach * (1.0 - into);
    float outLook = min(look, avail);
    vec3 seen;
    vec3 under;
    if (uMix.w > 0.5) {
        seen = 0.25 * blurAt(rim + n * (outLook * 0.4))
            + 0.35 * blurAt(rim + n * (outLook * 0.7))
            + 0.40 * blurAt(rim + n * outLook);
        under = 0.25 * blurAt(rim - n * min(look * 0.4, inside))
            + 0.35 * blurAt(rim - n * min(look * 0.7, inside))
            + 0.40 * blurAt(rim - n * min(look, inside));
    } else {
        seen = 0.25 * sharpAt(rim + n * (outLook * 0.4))
            + 0.35 * sharpAt(rim + n * (outLook * 0.7))
            + 0.40 * sharpAt(rim + n * outLook);
        under = 0.25 * sharpAt(rim - n * min(look * 0.4, inside))
            + 0.35 * sharpAt(rim - n * min(look * 0.7, inside))
            + 0.40 * sharpAt(rim - n * min(look, inside));
    }
    seen = toSrgb(seen);
    under = toSrgb(under);
    vec3 delta = (seen - under) * 2.2;
    float strength = max(abs(delta.r), max(abs(delta.g), abs(delta.b)));
    if (strength <= 1e-4) return col;
    vec3 hue = delta / strength;
    float weight = env * min(strength, 1.0);
    col *= 1.0 - max(-hue, 0.0) * (weight * 0.65);
    return col + max(clamp(under + hue, 0.0, 1.0) - col, 0.0) * weight;
}

float shadowCover(vec2 p, vec2 b, float r, float sigma, float off) {
    float s = max(sigma, 0.3);
    float d = sdDist(p - vec2(0.0, off), b, r);
    // Past 3.5 sigmas the cover is below 1/4000: the tail (and, deep under the box, the full cover) costs no erf.
    if (d >= 3.5 * s) return 0.0;
    if (d <= -3.5 * s) return 1.0;
    return 0.5 * (1.0 - erfApprox(d / (s * 1.41421356)));
}

// Black drop and contact shadow, premultiplied: only the alpha is not zero.
float shadowAlpha(vec2 p, vec2 hs, float r) {
    float sh = uShadow.x > 0.0 ? uShadow.x * shadowCover(p, hs, r, uShadow.y, uShadow.z) : 0.0;
    float ct = uContact.x > 0.0 ? uContact.x * shadowCover(p, hs, r, uContact.y, uContact.z) : 0.0;
    return 1.0 - (1.0 - sh) * (1.0 - ct);
}

vec4 over(vec4 acc, vec3 col, float a) {
    return vec4(col * a + acc.rgb * (1.0 - a), a + acc.a * (1.0 - a));
}

float hash(vec2 p) {
    return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

void main() {
    vec2 s = vec2(gl_FragCoord.x - uView.x, uView.y + uView.w - gl_FragCoord.y);
    vec2 hs = uRect.zw * 0.5;
    vec2 q = s - uRect.xy;
    vec2 p = q - hs;
    float r = uShape.x;
    float d = sdDist(p, hs, r);
    float cov = clamp(0.5 - d, 0.0, 1.0);
    if (cov <= 0.0) {
        float sa = shadowAlpha(p, hs, r);
        if (sa <= 0.0005) {
            fragColor = vec4(0.0);
            return;
        }
        float dither = (hash(gl_FragCoord.xy) - 0.5) / 255.0;
        // (premultiplied: the dither may lighten the black shadow, never push it below zero)
        fragColor = vec4(vec3(max(dither, 0.0) * sa), sa) * uMix.z;
        return;
    }

    vec2 n = boxNormal(p, hs, r);
    float u = max(-d, 0.0);
    float bevel = uShape.y;
    float t = clamp(u / max(bevel, 1e-3), 0.0, 1.0);
    float small = min(hs.x, hs.y);
    float press = uLens.w;
    float pull = uLens.x * (1.0 - 0.16 * press);
    vec2 bend = vec2(0.0);
    if (uShape.w > 0.5) {
        // A sheet bends towards its centre.
        float radial = clamp(1.0 - u / max(0.7 * small, 1.0), 0.0, 1.0);
        if (radial > 0.0) {
            vec2 dir = p * inversesqrt(max(dot(p, p), 1e-4));
            bend = dir * min(pull, small) * pow(radial, 4.0 * uLens.y);
        }
    } else if (u < bevel) {
        // A bar bends along the normal of its nearest edge.
        float slope = 1.0 - smoothstep(0.0, 0.70 + 0.16 * press, t);
        if (slope > 0.0) {
            bend = n * pull * pow(slope, uLens.y * (1.6 / 2.8));
        }
    }
    float sharp = u < bevel ? uMix.x * (1.0 - t) * (1.0 - t) : 0.0;
    // A bend under 0.05 px reads the backdrop straight; the local average (a wide mean) reuses the backdrop sample
    // as its centre while the bend stays under 2 px, instead of reading it again.
    float bent = dot(bend, bend);
    bool unbent = bent <= 0.0025 && sharp <= 0.002;
    bool hasCenter = bent <= 4.0 && sharp <= 0.002;
    vec3 baseSample = unbent
        ? (uMix.w > 0.5 ? blurAt(s) : sharpAt(s))
        : refractRgb(s, bend, uLens.z, sharp);
    vec3 c = baseSample;

    // Saturation, then the legibility: the local average is brought into range by a gain (detail keeps its
    // contrast), then single pixels are softly limited. Light glass does the same on the inverse.
    float l0 = dot(c, LUMA);
    c = max(l0 + (c - l0) * uTone.x, 0.0);
    vec3 raw = c;
    if (uTone2.w > 0.001) {
        float lm = localLuma(s, baseSample, hasCenter);
        if (uTone.w < 0.5) {
            float gain = limitGain(lm, uTone.y, uTone.z);
            c = limitLum(c * gain, uTone2.x, uTone2.y);
        } else {
            float im = 1.0 - lm;
            float gain = limitGain(im, 1.0 - uTone.y, uTone.z);
            c = 1.0 - limitLum(clamp(1.0 - c, 0.0, 1.0) * gain, 1.0 - uTone2.x, uTone2.y);
        }
        // No text sits on the rounded edge: there the glass stays clearer.
        float clearRim = u < bevel ? uTone2.z * (1.0 - t) * (1.0 - t) : 0.0;
        c = mix(raw, c, (1.0 - clearRim) * uTone2.w);
    }
    vec4 acc = vec4(toSrgb(c), 1.0);

    // Tint, then light, all in sRGB like the ink above. Skip all rim & bevel math inside the flat interior.
    acc = over(acc, uTint.rgb, uTint.a);
    float sheen = 0.0;
    if (q.y < uSheen.y && uSheen.x > 0.0) {
        float sh = 1.0 - clamp(q.y / max(uSheen.y, 1e-3), 0.0, 1.0);
        sheen = uSheen.x * sh * sh;
    }
    float hair = uRim2.y;
    float rw = uRim.w;
    float rimOffset = uRim2.z > 0.0 ? hair : 0.0;
    float rimReach = max(bevel, max(uGlow.y, max(hair * 1.5, rimOffset + rw + max(uGlow.w, 0.75))));
    if (u < rimReach) {
        float ndl = dot(n, LIGHT);
        float lit = ndl > 0.0 ? pow(min(ndl, 1.0), uRim2.x) : 0.0;
        float back = ndl < 0.0 ? pow(min(-ndl, 1.0), uRim2.x) : 0.0;
        float ur = u - rimOffset; // the rim sits just inside the hairline
        float glow = 0.0;
        if (u < uGlow.y && uGlow.x > 0.0) {
            float g = 1.0 - u / max(uGlow.y, 1e-3);
            glow = uGlow.x * g * g * (0.4 + 0.6 * clamp(lit + 0.6 * back, 0.0, 1.0));
        }
        float lightTop = clamp(glow + sheen, 0.0, 1.0);
        if (lightTop > 0.0) acc = over(acc, vec3(1.0), lightTop);
        if (ndl < 0.0 && ur > 0.0 && ur < rw + uGlow.w && uGlow.z > 0.0) {
            float b = 1.0 - clamp((ur - rw) / max(uGlow.w, 1e-3), 0.0, 1.0);
            float band = smoothstep(0.0, rw + 1.0, ur) * b * b;
            acc = over(acc, vec3(0.0), uGlow.z * min(-ndl, 1.0) * band);
        }
        if (ur < rw + 0.75) {
            float line = 1.0 - smoothstep(rw - 0.75, rw + 0.75, ur);
            acc = over(acc, vec3(1.0), clamp(line * (uRim.z + uRim.x * lit + uRim.y * back), 0.0, 1.0));
        }
        if (uRim2.z > 0.0 && hair > 0.0 && u < hair * 1.5) {
            float e = uRim2.z * (1.0 - smoothstep(hair * 0.5, hair * 1.5, u));
            acc = over(acc, vec3(0.0), e);
        }
        if (u < bevel) {
            float edge = 1.0 - smoothstep(0.0, 1.0, t);
            // The height of the rounded bevel gives its grazing angle and Fresnel light.
            float normalZ = sqrt(clamp((2.0 - t) * t, 0.0, 1.0));
            float f1 = 1.0 - normalZ;
            float f2 = f1 * f1;
            float fresnel = f2 * f2 * f2;
            float hx = (t - 0.45) / 0.26;
            float ring = exp(-hx * hx);
            acc.rgb *= 1.0 - uGlow.z * (0.9 * ring + edge * (0.6 + 0.4 * max(-n.x, 0.0)));
            acc.rgb += (0.28 * fresnel + 0.1 * press * edge) * clamp(0.35 + 0.65 * ndl, 0.0, 1.0);
            acc.rgb += vec3(1.0, 0.92, 0.86) * (0.12 * smoothstep(0.72, 0.98, edge) * clamp(n.y, 0.0, 1.0));
            if (uSheen.w > 0.0 && uSheen.z > 0.0) {
                acc.rgb = mirrorRim(acc.rgb, s, n, u, bevel, small, uSheen.z, hair, uSheen.w);
            }
        }
    } else if (sheen > 0.0) {
        acc = over(acc, vec3(1.0), clamp(sheen, 0.0, 1.0));
    }
    if (press > 0.0) acc.rgb = mix(acc.rgb, vec3(1.0), press * uRim2.w);
    float dither = (hash(gl_FragCoord.xy) - 0.5) / 255.0;
    acc.rgb += dither * acc.a;
    // Light and dither may leave the unit range: clamp before premultiplying, or the edge and a fade would glow.
    acc.rgb = clamp(acc.rgb, 0.0, 1.0);

    float alpha = cov * acc.a;
    vec4 outc = vec4(acc.rgb, 1.0);
    if (alpha < 1.0) {
        // The material over its shadow, both premultiplied (opaque pixels hide the shadow: skipped).
        float sa = shadowAlpha(p, hs, r);
        outc = vec4(acc.rgb * cov, alpha + sa * (1.0 - alpha));
    }
    fragColor = outc * uMix.z;
}
"""
}
