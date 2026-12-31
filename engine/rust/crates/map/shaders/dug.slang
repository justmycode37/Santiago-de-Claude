// What is dug into the ground (src/dug.rs): tunnels' mouths, galleries, quays and retaining walls, and the land round them.
import world;
import works;

/// Metres of a corner's unit, and above the sea of the square's middle.
struct Own { float4 unit; };
[[vk::binding(0, 1)]] ConstantBuffer<Own> own;

/// As crates/works has it (`dug::Vertex`).
static const uint LINING = 10, LAND = 12, INNER = 16;
struct Corner
{
    [[vk::location(0)]] int4 at : AT;
    [[vk::location(1)]] float4 normal : NORMAL;
    [[vk::location(2)]] uint4 tone : TONE;
    [[vk::location(3)]] float4 face : FACE;
    [[vk::location(4)]] int2 beside : BESIDE;
    [[vk::location(5)]] int2 high : HIGH;
};
struct Dug
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    [[vk::location(1)]] float3 normal;
    /// Metres to the right of its middle, and to its edge.
    [[vk::location(2)]] float2 beside;
    /// Metres inside; outside less than nothing. And how far before a face one is that is seen from there only.
    [[vk::location(3)]] float2 inside;
    /// Metres over the floor, and points from the eye.
    [[vk::location(4)]] float2 away;
    [[vk::location(5)]] nointerpolation uint tone;
};

[shader("vertex")]
Dug dugVertex(Corner c)
{
    float3 at = float3(c.at.xyz) * own.unit.x;
    // (it rises out of the map's own land)
    at.z = lerp(float(c.at.w) * own.unit.x, at.z, place.lift) + own.unit.y;
    uint tone = c.tone.w & (INNER - 1);
    bool isInner = c.tone.w >= INNER;
    float high = float(c.high.x) * 0.1;
    Dug o;
    Pixel p = stand(at, isInner ? 100 : high);
    o.position = p.position;
    o.at = at;
    o.away = float2(p.height, p.far);
    o.normal = c.normal.xyz;
    o.beside = float2(c.beside.x, uint(c.beside.y) & 65535u) * 0.01;
    o.inside = float2(isInner ? high : -1, 1);
    o.tone = tone;
    if (tone == LINING)
    {
        // (up to 3° from behind it stays, as exactly as its corners are known: rather that than a slit)
        float3 way = at - place.eye;
        o.inside.y = 0.05 * length(way) - dot(c.face.xyz, way);
        o.tone = STONE;
    }
    return o;
}

bool isHidden(Dug d) { return d.inside.y < 0 || isOut(d.position, d.at); }

[shader("fragment")]
float4 dugFragment(Dug d) : SV_Target
{
    float wide = fwidth(d.beside.x);
    if (isHidden(d)) discard;
    float3 n = normalize(d.normal);
    if (abs(n.z) < 0.25 && dot(n, d.at - place.eye) > 0) n = -n;
    float3 c = concrete(n, d.away.x);
    // (a picture from the air shows what is over the tunnel, not what is in it)
    if (d.tone < STONE && light.kind.y < 0.5)
    {
        float4 way = painted(d.tone, d.beside.x, wide, d.beside.y, 1);
        c = lerp(c, way.rgb * onLand(n), way.a);
    }
    if (d.inside.x >= 0) c = lerp(c, dusk(), 0.22 + 0.78 * (1 - exp(-d.inside.x / 9)));
    return hazed(d.at, c);
}

bool isBeyond(float3 at)
{
    float2 q = (at.xy - place.cell.xy) * place.cell.zw;
    return any(q < 0) || any(q >= 1);
}
/// The land, and what has its picture on it.
[shader("fragment")]
float4 laidFragment(Dug d) : SV_Target
{
    float3 c = groundAt(d.at.xy).rgb;
    if (isBeyond(d.at) || isOut(d.position, d.at)) discard;
    if (d.tone == LAND) return float4(lerp(c, light.ground.rgb, light.open.w), 1);
    float3 n = normalize(d.normal);
    // (a picture from the air shows a gallery's roof as it is)
    return hazed(d.at, d.tone == LAND - 1 && light.kind.y < 0.5 ? concrete(n, d.away.x) : c * onLand(n));
}

[shader("fragment")]
float4 dugDistance(Dug d) : SV_Target
{
    if (isHidden(d)) discard;
    return distance(d.away.y);
}
[shader("fragment")]
float4 laidDistance(Dug d) : SV_Target
{
    if (isBeyond(d.at) || isOut(d.position, d.at)) discard;
    return distance(d.away.y);
}
