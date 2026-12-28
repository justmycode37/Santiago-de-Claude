package app.omniroute.santiago.rendering.glass

/**
 * GLSL ES 3.00 for the glass. Every pass draws one quad (a triangle strip of four vertices made from gl_VertexID) and
 * works out its sampling positions from gl_FragCoord, so no vertex data exists.
 *
 * Spaces: "screen" is MapView pixels, y down from the viewport's top left (the space of [GlassRegion]); the framebuffer
 * and every texture are GL's, y up. The maps from one to the other are uniforms (see [GlassPlan]).
 */
internal object GlassShaders {
    /** Uniforms of the composite program packed into [COMPOSITE_DATA] (`uData[19]`), in [GlassPlan]'s vector order. */
    const val COMPOSITE_DATA = "uData"
    val COMPOSITE_VECTORS =
        listOf(
            "uRect",
            "uShape",
            "uLens",
            "uTone",
            "uTone2",
            "uMix",
            "uTint",
            "uRim",
            "uRim2",
            "uGlow",
            "uSheen",
            "uShadow",
            "uContact",
            "uSharpMap",
            "uBlurMap",
            "uSharpClamp",
            "uBlurClamp",
            "uQuad",
            "uPress",
        )
    val COMPOSITE_OTHERS = listOf("uView", "uSharp", "uBlurred")

    /** Uniforms of the blur program packed into [BLUR_PASS] (`uPass[4]`), in [GlassPlan]'s vector order. */
    const val BLUR_PASS = "uPass"
    val BLUR_VECTORS = listOf("uQuad", "uMap", "uClamp", "uDir")
    val BLUR_OTHERS = listOf("uSrc", "uTap", "uTaps", "uCenter", "uDecode")

    /** Uniforms of the pre-downsample program uploaded per region (clip quad, then the readable capture texels). */
    val PRE_VECTORS = listOf("uQuad", "uBox")
    val PRE_OTHERS = listOf("uSrc", "uShift")

    /** Uniforms of the hollow ring vertex shader ([RING_VERTEX]). */
    const val RING_OUTER = "uOuter"
    const val RING_INNER = "uInner"
    const val QUAD_UNIFORM = "uQuad"

    const val VERTEX =
        """#version 300 es
// x0, y0, x1, y1 of the quad in clip space.
uniform vec4 uQuad;
void main() {
    vec2 c = vec2(float(gl_VertexID & 1), float((gl_VertexID >> 1) & 1));
    gl_Position = vec4(mix(uQuad.xy, uQuad.zw, c), 0.0, 1.0);
}
"""

    /**
     * Watertight hollow rectangle between [RING_OUTER] and [RING_INNER] (each x0, y0, x1, y1 in clip space), drawn as a
     * 10-vertex triangle strip so the inner hole is never rasterized.
     */
    const val RING_VERTEX =
        """#version 300 es
uniform vec4 uOuter;
uniform vec4 uInner;
void main() {
    int idx = gl_VertexID >> 1;
    bool inner = (gl_VertexID & 1) == 1;
    vec4 box = inner ? uInner : uOuter;
    bool right = (idx == 1 || idx == 2);
    bool top = (idx == 2 || idx == 3);
    gl_Position = vec4(right ? box.z : box.x, top ? box.w : box.y, 0.0, 1.0);
}
"""

    val BLUR_VERTEX =
        """#version 300 es
// Packed blur pass vectors; uPass[${GlassPlan.P_QUAD}] is the quad (x0, y0, x1, y1 in clip space).
uniform vec4 uPass[${GlassPlan.BLUR}];
void main() {
    vec4 q = uPass[${GlassPlan.P_QUAD}];
    vec2 c = vec2(float(gl_VertexID & 1), float((gl_VertexID >> 1) & 1));
    gl_Position = vec4(mix(q.xy, q.zw, c), 0.0, 1.0);
}
"""

    /**
     * Drop and contact shadow outside the surface (d >= 0.5), drawn with [RING_VERTEX] to skip the opaque interior.
     * Exact partition with [COMPOSITE_FRAGMENT] (which keeps d < 0.5) using identical gl_FragCoord and sdDist math.
     */
    val SHADOW_FRAGMENT =
        """#version 300 es
precision highp float;
uniform vec4 uView;
uniform vec4 uData[${GlassPlan.COMPOSITE}];
out vec4 fragColor;

#define uRect    uData[${GlassPlan.V_RECT}]
#define uShape   uData[${GlassPlan.V_SHAPE}]
#define uMix     uData[${GlassPlan.V_MIX}]
#define uShadow  uData[${GlassPlan.V_SHADOW}]
#define uContact uData[${GlassPlan.V_CONTACT}]

float sdDist(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

float erfApprox(float x) {
    float x2 = x * x;
    float e = sqrt(1.0 - exp(-x2 * (1.27323954 + 0.147 * x2) / (1.0 + 0.147 * x2)));
    return x < 0.0 ? -e : e;
}

float shadowCover(vec2 p, vec2 b, float r, float sigma, float off) {
    float s = max(sigma, 0.3);
    float d = sdDist(p - vec2(0.0, off), b, r);
    if (d >= 3.5 * s) return 0.0;
    if (d <= -3.5 * s) return 1.0;
    return 0.5 * (1.0 - erfApprox(d / (s * 1.41421356)));
}

void main() {
    vec2 s = vec2(gl_FragCoord.x - uView.x, uView.y + uView.w - gl_FragCoord.y);
    vec2 hs = uRect.zw * 0.5;
    vec2 p = (s - uRect.xy) - hs;
    float r = uShape.x;
    float d = sdDist(p, hs, r);
    if (d < 0.5) discard;
    float sh = uShadow.x > 0.0 ? uShadow.x * shadowCover(p, hs, r, uShadow.y, uShadow.z) : 0.0;
    float ct = uContact.x > 0.0 ? uContact.x * shadowCover(p, hs, r, uContact.y, uContact.z) : 0.0;
    float sa = 1.0 - (1.0 - sh) * (1.0 - ct);
    if (sa <= 0.0005) discard;
    fragColor = vec4(0.0, 0.0, 0.0, sa * uMix.z);
}
"""

    /**
     * The pre-downsample: each small texel is the mean, in linear light, of its pre × pre captured pixels (exact texel
     * reads, each decoded, clamped to the readable capture). The target is sRGB8_ALPHA8, so the passes after it read
     * and filter it in linear light. Color accumulation uses mediump (max 0.09 level FP16 error).
     */
    const val PRE_FRAGMENT =
        """#version 300 es
precision mediump float;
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
     * One axis of the separable Gaussian. uDecode = 1 reads the captured map (sRGB-encoded RGBA8) and decodes it, so
     * the blur happens in linear light; the target is sRGB8_ALPHA8, which encodes on write and decodes on read. uCenter
     * = 0: the output sits on a texel boundary and every tap is a pair (no centre read). Coordinates stay highp; linear
     * colour accumulation uses mediump (max 0.09 level FP16 error).
     */
    val BLUR_FRAGMENT =
        """#version 300 es
precision highp float;
uniform mediump sampler2D uSrc;
uniform vec4 uPass[${GlassPlan.BLUR}]; // quad, map, clamp, dir
uniform vec2 uTap[${GlassBlur.MAX_PAIRS}]; // paired taps: offset (px), weight
uniform int uTaps;
uniform float uCenter;
uniform float uDecode;
out mediump vec4 fragColor;

#define uMap   uPass[${GlassPlan.P_MAP}]
#define uClamp uPass[${GlassPlan.P_CLAMP}]
#define uDir   uPass[${GlassPlan.P_DIR}]

mediump vec3 linear(mediump vec3 c) {
    return c * (c * (c * 0.305306011 + 0.682171111) + 0.012522878);
}

void main() {
    vec2 uv = clamp(gl_FragCoord.xy * uMap.xy + uMap.zw, uClamp.xy, uClamp.zw);
    mediump vec3 acc;
    if (uDecode > 0.5) {
        acc = uCenter > 0.0 ? linear(texture(uSrc, uv).rgb) * uCenter : vec3(0.0);
        for (int k = 0; k < uTaps; ++k) {
            vec2 d = uDir.xy * uTap[k].x;
            mediump vec3 p = linear(texture(uSrc, min(uv + d, uClamp.zw)).rgb);
            mediump vec3 m = linear(texture(uSrc, max(uv - d, uClamp.xy)).rgb);
            acc += uTap[k].y * (p + m);
        }
    } else {
        acc = uCenter > 0.0 ? texture(uSrc, uv).rgb * uCenter : vec3(0.0);
        for (int k = 0; k < uTaps; ++k) {
            vec2 d = uDir.xy * uTap[k].x;
            mediump vec3 p = texture(uSrc, min(uv + d, uClamp.zw)).rgb;
            mediump vec3 m = texture(uSrc, max(uv - d, uClamp.xy)).rgb;
            acc += uTap[k].y * (p + m);
        }
    }
    fragColor = vec4(acc, 1.0);
}
"""

    /**
     * The material. Its order is what keeps it both clear and readable:
     * 1. The lens: the backdrop is read through one smooth bend along the edge's normal that never folds back, with a
     *    trace of dispersion, crisper towards the edge, where the bend is what shows it is glass. A pressed bar or pill
     *    bulges around the contact: a soft dome that magnifies a little and looks crisper (by uShape.z, not by the
     *    quieter resting edge), gone again at its rim.
     * 2. Legibility: saturation, the broad highlight, the local average brought into range by a gain (so the map's own
     *    contrast survives), then every pixel softly limited. Night glass does this in linear light, day glass on the
     *    inverse of the encoded colour, a white veil that keeps a dark map's detail. The glass's own colour follows,
     *    always on the readable side of the limit. Nothing after this step reaches the content's inset.
     * 3. The light zone, uGlow.y wide: thickness shading, the caustic opposite the light (brighter where bright map
     *    passes under it), the surroundings reflected in the edge, and two glints that taper out along the outline.
     * 4. Press light, dither, and the analytical drop and contact shadows. Output is premultiplied sRGB, faded by
     *    uMix.z. On a bar or pill a press stays in its dome. By day it adds light there (here and in the highlight of
     *    2). At night added light would push the map into the limit and flatten it, so there the press lifts the map's
     *    own detail in 2 and shines only here, in the edge, where no text stands. Nothing depends on time: the light
     *    moves because the map or the surface does.
     */
    val COMPOSITE_FRAGMENT =
        """#version 300 es
precision highp float;
uniform sampler2D uSharp;    // the captured map, sRGB-encoded
uniform mediump sampler2D uBlurred;  // the frosted map, linear (sRGB8 storage)
uniform vec4 uView;          // MapLibre's viewport: x, y, w, h (framebuffer px)
uniform vec4 uData[${GlassPlan.COMPOSITE}]; // per-region vectors in GlassPlan.V_* order
out vec4 fragColor;

#define uRect       uData[${GlassPlan.V_RECT}]
#define uShape      uData[${GlassPlan.V_SHAPE}]
#define uLens       uData[${GlassPlan.V_LENS}]
#define uTone       uData[${GlassPlan.V_TONE}]
#define uTone2      uData[${GlassPlan.V_TONE2}]
#define uMix        uData[${GlassPlan.V_MIX}]
#define uTint       uData[${GlassPlan.V_TINT}]
#define uRim        uData[${GlassPlan.V_RIM}]
#define uRim2       uData[${GlassPlan.V_RIM2}]
#define uGlow       uData[${GlassPlan.V_GLOW}]
#define uSheen      uData[${GlassPlan.V_SHEEN}]
#define uShadow     uData[${GlassPlan.V_SHADOW}]
#define uContact    uData[${GlassPlan.V_CONTACT}]
#define uSharpMap   uData[${GlassPlan.V_SHARP_MAP}]
#define uBlurMap    uData[${GlassPlan.V_BLUR_MAP}]
#define uSharpClamp uData[${GlassPlan.V_SHARP_CLAMP}]
#define uBlurClamp  uData[${GlassPlan.V_BLUR_CLAMP}]
#define uPress      uData[${GlassPlan.V_PRESS}]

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

float toSrgb1(float c) {
    return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(min(c, 1.0), 1.0 / 2.4) - 0.055;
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

vec3 softAt(vec2 s) {
    return uMix.w > 0.5 ? blurAt(s) : sharpAt(s);
}

vec3 backdrop(vec2 s, float sharp) {
    vec3 b = softAt(s);
    return sharp > 0.002 && uMix.w > 0.5 ? mix(b, sharpAt(s), sharp) : b;
}

// The local average brightness (about the adapt radius): four reads of the frosted map around the one already made.
float localLuma(vec2 s, vec3 center) {
    float a = uMix.y * 0.53;
    vec3 c = center + softAt(s + vec2(a, a)) + softAt(s + vec2(-a, a)) + softAt(s + vec2(a, -a)) + softAt(s + vec2(-a, -a));
    return dot(c * 0.2, LUMA);
}

// Localized environmental colour reflection on the optical bevel (shader-reference.hlsl mirror_rim).
// Samples both sides of the rim from the same retained linear backdrop so uniform colours cancel exactly,
// and fades cleanly where the surface edge sits flush against the viewport boundary.
vec3 mirrorRim(vec3 col, vec2 s, vec2 n, float u, float width, float inside, float reach, float hair, float amount) {
    float into = clamp(u / max(width, 1e-3), 0.0, 1.0);
    float h = max(hair, 1e-3);
    float env = 0.5 * (1.0 - into) * (1.0 - into) * amount;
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
    // Exact partition with SHADOW_FRAGMENT (which draws d >= 0.5).
    if (d >= 0.5) discard;
    float cov = clamp(0.5 - d, 0.0, 1.0);

    float u = max(-d, 0.0);
    float bevel = uShape.y;
    float day = uTone.w;
    float press = uLens.w;
    // The normals of a box rounded at least as widely as the lens: they turn smoothly through a tight corner.
    vec2 n = boxNormal(p, hs, min(max(r, bevel), min(hs.x, hs.y)));

    // The lens. Its slope stays below 1, so the picture stretches towards the edge and never shows anything twice.
    vec2 bend = vec2(0.0);
    if (u < bevel) bend = n * (uLens.x * (1.0 - 0.16 * press) * pow(1.0 - u / bevel, uLens.y));
    // The light zone: 1 at the edge, 0 from uGlow.y on.
    float e = 1.0 - clamp(u / max(uGlow.y, 1e-3), 0.0, 1.0);
    float e2 = e * e;
    // The crisp map at the edge: a bar's reaches in evenly, a sheet's stays at the rim.
    float sharp = uMix.x * mix(e, e2, uShape.w);
    vec2 at = s - bend;
    // The press at this pixel. The dome pulls the read towards the focus, after the edge's lens and not added to it:
    // neither map folds alone, so one after the other cannot either. Its rim has no slope and no light, so no outline.
    float touch = press;
    if (press > 0.0 && uPress.z > 0.0) {
        vec2 off = at - uPress.xy;
        vec2 t = off * uPress.zw;
        float dome = max(1.0 - dot(t, t), 0.0);
        touch *= dome * dome;
        at -= off * (0.18 * touch);
        sharp += (uShape.z - sharp) * 0.5 * touch;
    }
    vec3 soft = softAt(at);
    vec3 c = sharp > 0.002 && uMix.w > 0.5 ? mix(soft, sharpAt(at), sharp) : soft;
    vec2 spread = bend * (uLens.z * 0.7778);
    // Under 0.2 px a fringe shows nothing and is not read. From there it grows in over the next 3 px of bend (more for a
    // stronger one, which goes with a steeper lens): switched on at full width it would throw red and blue back by 0.2 px,
    // further than a steep lens moves them on, and show a line twice.
    if (dot(spread, spread) >= 0.04) {
        float share = uLens.z * 0.7778;
        spread *= min((1.0 - 0.2 / length(spread)) * (1.0 + 0.2 / (250.0 * share * share)), 1.0);
        c.r = backdrop(at + spread, sharp).r;
        c.b = backdrop(at - spread, sharp).b;
    }
    float l0 = dot(c, LUMA);
    // The brightness around the point the lens shows, not around the pixel it shows it at.
    float lm = localLuma(at, soft);

    // Where on the outline: from 1.41 at the corner nearest the light to -1.41 opposite. On a long straight edge the
    // normal is constant; this is what lets a glint taper out along it.
    float sweep = dot(p / max(hs, vec2(1.0)), LIGHT);
    float ndl = dot(n, LIGHT);

    // The broad highlight: wide, soft, from the light's corner, a little stronger over brighter map.
    // Day glass also needs toSrgb1(lm) below, so compute it once when either path reads it.
    float srgbLm = (day >= 0.5 || (uSheen.x > 0.0 && q.y < uSheen.y)) ? toSrgb1(lm) : 0.0;
    float high = 0.0;
    if (uSheen.x > 0.0 && q.y < uSheen.y) {
        float fall = 1.0 - max(q.y, 0.0) / uSheen.y;
        high = uSheen.x * fall * fall * smoothstep(-0.3, 1.3, sweep) * (0.7 + 0.6 * srgbLm);
    }
    // A press swells it where it touches, still under the limits below. A night bar or pill has no room for that light:
    // its press lifts the map instead.
    float lift = day < 0.5 && uPress.z > 0.0 ? touch : 0.0;
    high += (touch - lift) * uRim2.w * (day < 0.5 ? 0.12 : 0.35);

    // Saturation, then the legibility.
    c = max(l0 + (c - l0) * uTone.x, 0.0);
    // No text stands in the light zone: there the glass stays clearer.
    float toned = (1.0 - uTone2.z * e2) * uTone2.w;
    vec3 acc;
    if (day < 0.5) {
        float gain = limitGain(lm, uTone.y, uTone.z);
        vec3 k = max(lm + (c - lm) * (1.0 + uContact.w * (1.0 - gain)), 0.0) * gain;
        // The lifted map: a little more light where the surroundings leave room for it, and more of what stands out from
        // them. One positive factor, so hues stay, black stays black, and no two tones meet or swap.
        if (lift > 0.0) {
            float room = max(1.0 - lm * gain / uTone.y, 0.0);
            k *= 1.0 + lift * (0.3 * room * room + 0.6 * (l0 - lm) / (l0 + lm + 1e-4));
        }
        k = limitLum(k + high, uTone2.x, uTone2.y);
        acc = toSrgb(mix(c, k, toned));
    } else {
        vec3 raw = toSrgb(c);
        float im = 1.0 - srgbLm;
        float gain = limitGain(im, 1.0 - uTone.y, uTone.z);
        vec3 k = max(im + (1.0 - raw - im) * (1.0 + uContact.w * (1.0 - gain)), 0.0) * gain;
        k = 1.0 - limitLum(k * (1.0 - high), 1.0 - uTone2.x, uTone2.y);
        acc = mix(raw, k, toned);
    }

    // The glass's own colour, in sRGB like the ink above: a touch warmer towards the light, cooler away from it.
    vec3 body = clamp(uTint.rgb + sweep * vec3(0.012, 0.002, -0.014), 0.0, 1.0);
    acc = mix(acc, body, uTint.a);

    if (e > 0.0) {
        float lit = smoothstep(0.25, 1.35, sweep) * max(ndl, 0.0);
        float back = smoothstep(0.25, 1.35, -sweep) * max(-ndl, 0.0);
        float hair = uRim2.y;

        // Thickness: more glass to look through at the edge, most of all away from the light. Light glass shades cool.
        float shade = uGlow.z * e2 * (0.45 + 0.55 * clamp(-ndl, 0.0, 1.0));
        float contour = uRim2.z * (1.0 - smoothstep(0.0, 2.5 * hair, u)) * (1.0 - 0.7 * lit);
        acc *= 1.0 - (shade + contour) * vec3(1.0, 0.94, 0.84);

        // The caustic: light gathered by the far edge, in the map's own colour, flaring where something bright passes.
        float x = (1.0 - e - 0.40) / 0.30;
        float pool = uGlow.x * back * exp(-x * x) * min(4.0 * e, 1.0);
        if (pool > 0.0) {
            float flare = 0.55 + 0.9 * clamp(dot(soft, LUMA) / (lm + 0.02) - 0.4, 0.0, 1.5);
            acc += pool * flare * (0.35 + 0.65 * acc) * vec3(1.0, 0.97, 0.92);
        }

        if (uSheen.w > 0.0 && uSheen.z > 0.0) {
            acc = mirrorRim(acc, s, n, u, uGlow.y, min(hs.x, hs.y), uSheen.z, hair, uSheen.w);
        }

        // The glints: a fine line that swells and thins with the light, over a soft bloom.
        // lit and back are mutually exclusive (opposite signs of sweep and ndl), so at most one pow runs.
        float rw = uRim.w;
        float gl = 0.0;
        if (lit > 0.0) gl = uRim.x * pow(lit, uRim2.x);
        else if (back > 0.0) gl = uRim.y * pow(back, uRim2.x);
        float line = 1.0 - smoothstep(0.35 * rw, rw * (1.1 + 0.9 * max(lit, back)), u);
        float glint = line * (uRim.z + gl) + 0.30 * gl * e2 * e;
        acc = mix(acc, vec3(1.0), clamp(glint, 0.0, 1.0));
    }
    // The rest of a press gathers in the edge, clear of the content. At night it is all the light there is: it reaches
    // further around the contact, but is never brighter than right at it.
    acc = mix(acc, vec3(1.0), (touch + lift * (1.0 - touch)) * uRim2.w * e);
    float dither = (hash(gl_FragCoord.xy) - 0.5) / 255.0;
    // Light and dither may leave the unit range: clamp before premultiplying, or the edge and a fade would glow.
    acc = clamp(acc + dither, 0.0, 1.0);

    vec4 outc = vec4(acc, 1.0);
    if (cov < 1.0) {
        // The material over its shadow, both premultiplied (opaque pixels hide the shadow: skipped).
        float sa = shadowAlpha(p, hs, r);
        outc = vec4(acc * cov, cov + sa * (1.0 - cov));
    }
    fragColor = outc * uMix.z;
}
"""
}
