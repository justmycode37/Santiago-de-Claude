// The buildings and bridges people know (src/landmarks.rs), of the same clay as the houses round them.
import world;

/// A material: `Tone` in crates/scenery/src/landmark.rs.
struct Tone { float4 colour; float4 other; };
struct Model
{
    /// Metres from its origin, up: above its foot. Metres of a step.
    float4 middle;
    /// To the map's metres; its foot above the sea; 1: it stands for a bridge.
    float4 scale;
    Tone tones[128];
};
[[vk::binding(0, 1)]] ConstantBuffer<Model> model;

static const float3 SKY = float3(0.914, 0.937, 0.953);
/// How much lighter than a house's a bridge's wall is on the dark map, where its piers stand before dark ground.
static const float BRIDGE = 1.45;
/// What runs over a bridge, in the colour the ground's picture has it on the land, light and dark: ballast, rail, road, its
/// edge, motorway, its edge, a rail in a road.
static const float2 WAYS[7] = { float2(0.78, 0.145), float2(0.64, 0.55), float2(1, 0.22), float2(0.808, 0.065),
                                float2(1, 0.267), float2(0.737, 0.065), float2(0.68, 0.45) };

struct Corner
{
    /// Steps from the middle; the material, and times 256 how open to the sky it is.
    [[vk::location(0)]] int4 at : AT;
    /// Where the face looks, 127: 1; the tone: 128 as the material is, a step is 1/250 of its brightness.
    [[vk::location(1)]] int4 normal : NORMAL;
};
struct Face
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    /// And metres over its foot.
    [[vk::location(1)]] float4 normal;
    /// And how open to the sky it is.
    [[vk::location(2)]] float4 colour;
    [[vk::location(3)]] float far;
    /// How much it mirrors, metres between two joints, 1: of the houses' own walls and roofs; which way over a bridge it is.
    [[vk::location(4)]] nointerpolation float4 other;
};

/// `place.own.x`: how much of it is there; below 0 it goes, in the pattern that fits.
[shader("vertex")]
Face landmarkVertex(Corner c)
{
    Tone tone = model.tones[uint(c.at.w) & 127];
    float3 at = model.middle.xyz + float3(c.at.xyz) * model.middle.w;
    float height = at.z;
    // (it grows out of the flat map as the houses do; what is under its foot stays there)
    at = float3(at.xy * model.scale.xy, model.scale.z + (height > 0 ? height * place.lift : height));
    Pixel p = stand(at, height);
    Face f;
    // (where a deck comes down to the land it is in front of that)
    f.position = model.scale.w > 0 ? forward(p.position, at, 0.7) : p.position;
    f.at = at;
    f.normal = float4(float3(c.normal.xyz) / 127, height);
    f.colour = float4(tone.colour.rgb * (1 + (float(c.normal.w & 255) - 128) / 250), float((c.at.w >> 8) & 255) / 255);
    f.far = p.far;
    f.other = float4(tone.colour.w, tone.other.xyz);
    return f;
}

bool isGone(Face f)
{
    float shown = place.own.x;
    return isOut(f.position, f.at) || (shown >= 0 ? dithered(f.position, shown) : !dithered(f.position, 1 + shown));
}

[shader("fragment")]
float4 landmarkFragment(Face f) : SV_Target
{
    // (before anything is left out, or its neighbours would not know)
    float gloss = f.other.x, course = f.other.y, plain = f.other.z, rows = f.normal.w / max(course, 0.01), wide = fwidth(rows);
    if (isGone(f)) discard;
    float3 n = normalize(f.normal.xyz), view = normalize(place.eye - f.at);
    float shade = light.sun.w, lit = 1 - shade * (0.5 - 0.5 * dot(n, light.sun.xyz));
    float roof = smoothstep(0.25, 0.4, n.z);
    bool isDark = light.kind.x > 0 && light.kind.y <= 0;
    int way = int(f.other.w);
    if (way > 0 && roof > 0)
    {
        // (lying flat it is as light as on the land)
        float flat = 1 - shade * (0.5 - 0.5 * light.sun.z);
        return hazed(f.at, float3(isDark ? WAYS[way - 1].y : WAYS[way - 1].x) * (lit / flat) * (isDark ? 1.0 : 0.978));
    }
    // The houses' own walls, roofs and light, and a little less of it in a corner; what is darker is a window, a door or metal,
    // and on a bridge the steel of a truss, as much lighter there as its stone is.
    float3 wall = light.wall.rgb * (model.scale.w > 0 && isDark ? BRIDGE : 1.0);
    float3 c = f.colour.rgb * lerp(lerp(wall / light.wall.rgb, float3(1), roof), lerp(wall, light.roof.rgb, roof), plain);
    c = min(c * lit, 1.0) * (1 - (1 - f.colour.w) * lerp(0.5, 0.3, plain));
    c *= 1 - plain * light.wall.w * (1 - roof) * exp(-max(f.normal.w, 0) / 2.8);
    if (light.kind.y > 0)
    {
        // The joints between two rows of stones, gone before they are finer than the pixels. In true colours only: drawn
        // buildings have no lines.
        if (course > 0 && abs(n.z) < 0.5)
        {
            float joint = 1 - smoothstep(0.0, max(0.07, wide), abs(frac(rows + 0.5) - 0.5));
            c *= 1 - 0.13 * joint * saturate(1.3 - wide * 2.6);
        }
        float edge = 1 - saturate(dot(n, view));
        c = lerp(c, SKY, gloss * (0.35 + 0.65 * edge * edge * edge * edge));
    }
    return hazed(f.at, min(c, 1.0));
}

[shader("fragment")]
float4 landmarkDistance(Face f) : SV_Target
{
    if (isGone(f)) discard;
    return distance(f.far);
}
