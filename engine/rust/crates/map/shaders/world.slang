// What all shaders of things that stand on the land share: the light, where a thing stands, what is left out of it, and how
// it goes over into the ground far away (src/world.rs, src/cut.rs).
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
    /// Whether the map is dark, and whether it has pictures from the air: 0 or 1; and how much of the picture's half a point is,
    /// across and down.
    public float4 kind;
    /// A place one looks into: how far it has gone over, 0…1, from which mask to which, and how far all round it steps back.
    public float4 open;
    /// How high the ground of both is, metres above the sea; and pixels a point.
    public float4 tops;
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
    /// Where the masks lie: their corner in the south-west, and 1 through their size.
    public float4 cut;
    /// A piece of the ground whose picture is seen there: its corner in the north-west, and 1 through its size (south: < 0).
    public float4 cell;
};

[[vk::binding(0, 0)]] public ConstantBuffer<Light> light;
[[vk::binding(1, 0)]] public ConstantBuffer<Place> place;
[[vk::binding(2, 0)]] public Texture2DArray<float> masks;
[[vk::binding(3, 0)]] public SamplerState soft;
/// The picture of a piece of the ground; where the land has a hole nothing of it covers what is behind.
[[vk::binding(0, 2)]] public Texture2D<float4> laid;
[[vk::binding(1, 2)]] public SamplerState slanted;

/// Whether anything may be left out where this is drawn: only then is each pixel asked, which costs a chip that hides what
/// lies behind before it colours anything.
[[vk::constant_id(0)]] public const bool ASKS = false;


public struct Pixel
{
    public float4 position : SV_Position;
    [[vk::location(0)]] public float3 at;
    /// Metres over the ground it stands on.
    [[vk::location(1)]] public float height;
};

public Pixel stand(float3 at, float height)
{
    Pixel p;
    p.position = mul(place.clip, float4(at, 1));
    p.at = at;
    p.height = height;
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

// ---------- What is thinner than a pixel ----------
// The chip draws only what lies over one of a pixel's four samples: of a thing thinner than that it leaves dots. So what is
// long and thin gets no thinner on the screen than `LEAST`, and fainter instead.

/// Points, and never less than so many pixels.
static const float LEAST = 0.6, PIXELS = 1.25;
public float least() { return max(LEAST, PIXELS / light.tops.z); }
/// On the screen, a point long: across a line that goes through `p` along `way`, both as `place.clip` has them. It stays on the
/// same side of a line that goes past the eye.
public float2 across(float4 p, float4 way)
{
    float2 t = (way.xy * p.w - p.xy * way.w) / light.kind.zw;
    float l = length(t);
    return l > 1e-9 ? float2(-t.y, t.x) / l : float2(0, 1);
}
/// How many points it is that way from `p` to `p + side`.
public float apart(float4 p, float4 side, float2 across)
{
    return abs(dot((side.xy * p.w - p.xy * side.w) / light.kind.zw, across)) / max(p.w * p.w, 1e-4);
}

/// For what comes and goes: whether a pixel is dropped, in an even pattern that stands still on the screen.
public bool dithered(float4 position, float shown)
{
    uint2 p = uint2(position.xy) & 3;
    uint x = p.x ^ p.y, m = ((x & 1) << 3) | ((p.y & 1) << 2) | ((x & 2)) | ((p.y & 2) >> 1);
    return (float(m) + 0.5) / 16 >= shown;
}

// ---------- What is left out ----------

/// The mask a pixel is of; 0: none, one sees all of what stands there.
public int maskOf(float2 pixel)
{
    return place.cut.z <= 0 ? 0 : int(dithered(float4(pixel, 0, 1), 1 - light.open.x) ? light.open.z : light.open.y);
}
static const float EDGE = 128.0 / 255;
bool holds(float2 p, int mask)
{
    float2 q = (p - place.cut.xy) * place.cut.zw;
    return all(q > 0) && all(q < 1) && masks.SampleLevel(soft, float3(q, float(mask)), 0) > EDGE;
}
/// Whether a mask leaves out what is at a place: what is within the outline, and what stands between that and the eye.
public bool leaves(int mask, float3 at)
{
    if (mask == 0) return false;
    if (holds(at.xy, mask)) return true;
    float top = (mask == int(light.open.z) ? light.tops.y : light.tops.x) - place.eye.z;
    float3 p = at - place.eye;
    return top < -0.5 && p.z > top + 0.1 && p.z < -0.1 && holds(place.eye.xy + p.xy * (top / p.z), mask);
}
/// Every shader of a solid thing's pixels begins with `if (isOut(p)) discard;`.
public bool isOut(Pixel p) { return isOut(p.position, p.at); }
public bool isOut(float4 position, float3 at) { return ASKS && leaves(maskOf(position.xy), at); }

/// The same of what hangs over a whole station, its roofs and signs: all of it goes with the first level one looks at.
public bool isOver(float4 position, float3 at)
{
    if (!ASKS) return false;
    int mask = maskOf(position.xy);
    float2 q = (at.xy - place.cut.xy) * place.cut.zw;
    return mask > 0 && all(q > 0) && all(q < 1) || leaves(mask, at);
}

// ---------- Its colours ----------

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

/// The last of what stands goes over into the ground, and all of it a little beside a place one looks into.
public float4 hazed(float3 at, float3 colour)
{
    float haze = light.ground.w * smoothstep(0.5, 1.0, length(at.xy - place.middle) / place.reach);
    return float4(lerp(lerp(colour, light.ground.rgb, haze), light.ground.rgb, light.open.w), 1) * light.roof.w;
}
public float4 hazed(Pixel p, float3 colour) { return hazed(p.at, colour); }

/// The picture of the ground at a place, as the land has it there.
public float4 groundAt(float2 at)
{
    return laid.Sample(slanted, (at - place.cell.xy) * place.cell.zw);
}
