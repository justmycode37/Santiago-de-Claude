// What all shaders of things that stand on the land share: the light, where a thing stands, and how it goes over into the
// ground far away (src/world.rs).
module world;

public struct Light
{
    /// Which way the sun is, and how much darker a side is that it does not reach.
    public float4 sun;
    /// The colour of walls, and how much darker they are at their foot.
    public float4 wall;
    /// The colour of roofs, and how much of a thing covers what is behind it.
    public float4 roof;
    /// The bare ground, and how much of it there is in what is furthest away.
    public float4 ground;
    /// Whether the map is dark, and whether it has pictures from the air: 0 or 1.
    public float4 kind;
};

/// Metres east and north of a place, and above the sea.
public struct Place
{
    public float4x4 clip;
    public float3 eye;
    /// How much of its height a thing has: it grows out of the flat map.
    public float lift;
    /// The middle of the map, and how far from there things stand.
    public float2 middle;
    public float reach;
    /// Points from the eye to the nearest there can be.
    public float nearest;
    /// What the layer itself says (`World::own`).
    public float4 own;
};

[[vk::binding(0, 0)]] public ConstantBuffer<Light> light;
[[vk::binding(1, 0)]] public ConstantBuffer<Place> place;

public struct Pixel
{
    public float4 position : SV_Position;
    [[vk::location(0)]] public float3 at;
    /// Metres over the ground it stands on.
    [[vk::location(1)]] public float height;
    /// Points from the eye, along the way it looks.
    [[vk::location(2)]] public float far;
};

public Pixel stand(float3 at, float height)
{
    Pixel p;
    p.position = mul(place.clip, float4(at, 1));
    p.at = at;
    p.height = height;
    p.far = p.position.w;
    return p;
}

/// The same as if it stood `by` metres higher, but only for what hides what: the land is drawn simpler than it is, flattens
/// the steps between platforms and tracks, and would poke through. The way a ray saves by that depends on the ray alone, so
/// what stands together keeps its order.
public float4 forward(float4 position, float3 at, float by)
{
    float3 way = at - place.eye;
    float d = max(length(way), 0.01), nearer = min(by * d / max(-way.z, 0.02 * d), 4 * by);
    float4 q = mul(place.clip, float4(place.eye + way * max(1 - nearer / d, 0.5), 1));
    if (position.w > 0.01 && q.w > 0.01) position.z = max(q.z / q.w, 0) * position.w;
    return position;
}

/// For what comes and goes: whether a pixel is dropped, in an even pattern that stands still on the screen.
public bool dithered(float4 position, float shown)
{
    uint2 p = uint2(position.xy) & 3;
    uint x = p.x ^ p.y, m = ((x & 1) << 3) | ((p.y & 1) << 2) | ((x & 2)) | ((p.y & 2) >> 1);
    return (float(m) + 0.5) / 16 >= shown;
}

/// The way a face looks, on the side it is seen from.
public float3 facing(Pixel p)
{
    float3 n = cross(ddx(p.at), ddy(p.at));
    float size = length(n);
    n = size > 1e-10 ? n / size : float3(0, 0, 1);
    return dot(n, place.eye - p.at) < 0 ? -n : n;
}

/// As if of clay: one calm tone for walls and one for roofs, light from all of the sky and more from the sun's side, and
/// darker where a wall meets the ground. Far away, where houses of a few pixels would flicker, the tones come together.
public float3 clay(Pixel p)
{
    float3 n = facing(p);
    float roof = smoothstep(0.2, 0.7, n.z), lit = 0.5 + 0.5 * dot(n, light.sun.xyz);
    float calm = 0.6 * smoothstep(0.5, 2.0, length(place.eye - p.at) / 1300);
    roof = lerp(roof, 0.6, calm);
    lit = lerp(lit, 0.5 + 0.5 * light.sun.z, calm);
    float foot = light.wall.w * (1 - roof) * exp(-max(p.height, 0) / 5);
    return lerp(light.wall.rgb, light.roof.rgb, roof) * (1 - light.sun.w * (1 - lit)) * (1 - foot);
}

/// The last of what stands goes over into the ground.
public float4 hazed(float3 at, float3 colour)
{
    float haze = light.ground.w * smoothstep(0.5, 1.0, length(at.xy - place.middle) / place.reach);
    return float4(lerp(colour, light.ground.rgb, haze), 1) * light.roof.w;
}
public float4 hazed(Pixel p, float3 colour) { return hazed(p.at, colour); }

/// How far away it is, in three colours: what the nearest is of it, 0…1.
public float4 distance(Pixel p) { return distance(p.far); }
public float4 distance(float far)
{
    uint n = uint(saturate(place.nearest / far) * 16777215.0);
    return float4(float3(uint3(n >> 16, n >> 8, n) & 255u) / 255.0, 1);
}
