// Bridges (src/bridges.rs): what runs on a deck is painted there as the ground's picture has it on the land, and the rest has the
// houses' tones.
import world;
import works;

/// Metres of a corner's unit, and above the sea of the square's middle.
struct Own { float4 unit; };
[[vk::binding(0, 1)]] ConstantBuffer<Own> own;

/// As crates/works has it (`bridge::Vertex`); what it lies on has `LAID` more. (A rope is one with a line's direction.)
static const uint FENCE = 9, ROPE = 10, EARTH = 11, SHADE = 12, RAILING = 13, MOUTH = 14, LAID = 16;
/// Metres from the eye to where there are parapets, and railings; and how a road goes over into the land. (src/bridges.rs)
static const float NEAR = 1800, VEIL = 1100;

struct Corner
{
    [[vk::location(0)]] int4 at : AT;
    [[vk::location(1)]] float4 normal : NORMAL;
    [[vk::location(2)]] uint4 tone : TONE;
    [[vk::location(3)]] int2 more : MORE;
};
struct Bridge
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    [[vk::location(1)]] float3 normal;
    /// Metres to the right of its middle, above the land, and from its middle to its edge.
    [[vk::location(2)]] float3 beside;
    /// How much of it there is, of what lies on the land and of a railing; how much of the lines along a road's edges and of what
    /// is beyond them (of a mouth: how high it is); and points from the eye.
    [[vk::location(3)]] float3 share;
    [[vk::location(4)]] nointerpolation uint tone;
};

/// - `place.own`: pixels a metre has that is one away
[shader("vertex")]
Bridge bridgeVertex(Corner c)
{
    uint tone = c.tone.w & (LAID - 1), edge = uint(c.more.x) & 65535u;
    float3 at = float3(c.at.xyz) * own.unit.x, n = c.normal.xyz;
    at.z += own.unit.y;
    float beside = float(c.at.w) * 0.01, high = float(c.more.y) * 0.1, there = 1, line = 1, before = 0.7;
    float side = float(edge) * 0.01, away = max(length(at - place.eye), 0.01);
    bool isLaid = c.tone.w >= LAID;
    // (it grows out of the land)
    if (!isLaid) at.z -= (1 - place.lift) * max(high, 0.0);
    if (tone == FENCE || tone == RAILING || tone == ROPE && side > 0)
    {
        // (out of the deck and into it again, for from afar it is thinner than a pixel)
        float far = tone == FENCE ? NEAR : VEIL;
        there = 1 - smoothstep(far * 0.7, far, away);
        at.z -= side * (1 - there) * place.lift;
    }
    if (tone == ROPE)
    {
        // (at least so many pixels wide, or it would come and go; a handrail goes with its railing, or its strip would lie on the deck)
        float wide = max(abs(beside), min(0.65 * away / place.own.x, abs(beside) * 5)) * there;
        float3 across = normalize(cross(n, (at - place.eye) / away) + float3(0, 0, 1e-4));
        at += across * wide * sign(beside);
        // (as light as what looks up to the side)
        n = normalize(cross(across, n));
        if (n.z < 0) n = -n;
    }
    if (isLaid)
    {
        // (in front of the deck, too: it lies on the end of that)
        before = 1;
        there = float(c.more.y) * 0.01 * (1 - smoothstep(NEAR * 0.7, NEAR, away));
        high = 0;
        line = 1 - n.x;
        n = float3(0, 0, 1);
    }
    if (tone == MOUTH)
    {
        // (it lies on a house's wall, and has to hide only that: more, and it would come through the eaves over it)
        before = 0.35;
        side = float(edge & 1023) * 0.02;
        line = float(edge >> 10) * 0.2;
    }
    Bridge o;
    Pixel p = stand(at, high);
    // (where it comes down to the land it is in front of that, however roughly the land is known)
    o.position = forward(p.position, at, before);
    // (from behind it is not there: the house may be missing, too)
    if (tone == MOUTH && dot(n.xy, at.xy - place.eye.xy) > 0) o.position = float4(2, 2, 2, 1);
    o.at = at;
    o.normal = n;
    o.beside = float3(beside, high, side);
    o.share = float3(there, line, p.far);
    o.tone = tone;
    return o;
}

/// An opening in a covered bridge's wall is one face. What one would see behind it is worked out here, as of a box as wide as
/// that: its floor, its two sides, its roof, and the dusk further in, as in a tunnel's mouth.
float3 mouth(Bridge b)
{
    float2 n = normalize(b.normal.xy);
    float3 d = b.at - place.eye;
    float away = max(length(d), 0.01), pixel = away / place.own.x;
    d /= away;
    // Metres along the ray to the floor, the roof and the side; and how far in the nearest of them is.
    float aside = dot(d.xy, float2(-n.y, n.x)), high = b.beside.y;
    float toFloor = d.z < -1e-4 ? max(high, 0.0) / -d.z : 1e9, toRoof = d.z > 1e-4 ? max(b.share.y - high, 0.0) / d.z : 1e9;
    float toSide = max(b.beside.z - b.beside.x * sign(aside), 0.0) / max(abs(aside), 1e-4);
    float deep = min(min(toFloor, toRoof), toSide) * max(-dot(d.xy, n), 0.02), through = b.normal.z * 254;
    float3 way = light.kind.y > 0.5 ? float3(0.55, 0.54, 0.53) : road(LANE);
    // (from afar the edges between them would come and go)
    float soft = max(pixel, 0.05), blur = smoothstep(0.15, 0.5, pixel);
    float isFloor = lerp(saturate((toSide - toFloor) / soft + 0.5), 0.5, blur);
    float isRoof = lerp(saturate((toSide - toRoof) / soft + 0.5), 0.0, blur);
    float3 c = lerp(stone() * 0.9 * (1 - 0.3 * isRoof), way, isFloor);
    // (the way goes in as light as it is outside: a strip of the deck lies before the opening's foot)
    c = lerp(c, dusk(), 1 - lerp(0.78, 1.0, isFloor) * exp(-deep / 9));
    // Daylight at the other end, where one looks straight through.
    if (through > 0) c = lerp(c, lerp(dusk(), light.ground.rgb, 0.6), smoothstep(through - 0.5, through + 0.5, deep));
    // (far away it goes over into the wall, before it is not drawn any more)
    float3 wall = light.kind.y > 0.5 ? stone() : light.wall.rgb;
    return lerp(c, wall * lit(float3(n, 0)), smoothstep(NEAR * 0.7, NEAR, away));
}

/// - wide: metres `beside` changes by from one pixel to the next. land: the ground, or its picture
float3 colourOf(Bridge b, float wide, float3 land)
{
    if (b.tone == MOUTH) return mouth(b);
    float3 n = normalize(b.normal);
    bool isTop = n.z > 0.25, isPhoto = light.kind.y > 0.5;
    if (abs(n.z) < 0.25 && dot(n, b.at - place.eye) > 0) n = -n;
    // A bank is ground: flat it would have the colour of that.
    if (b.tone == EARTH) return isPhoto ? land : land * onLand(n);
    float3 c = concrete(n, b.beside.y);
    if (!isTop || b.tone >= STONE) return c;
    if (isPhoto) return land * onLand(n);
    float4 way = painted(b.tone, b.beside.x, wide, b.beside.z, b.share.y);
    return lerp(c, way.rgb * onLand(n), way.a);
}

[shader("fragment")]
float4 bridgeFragment(Bridge b) : SV_Target
{
    float wide = fwidth(b.beside.x);
    if (isOut(b.position, b.at)) discard;
    return hazed(b.at, colourOf(b, wide, light.ground.rgb));
}
[shader("fragment")]
float4 bridgeDistance(Bridge b) : SV_Target
{
    if (isOut(b.position, b.at)) discard;
    return distance(b.share.z);
}

bool isBeyond(float3 at)
{
    float2 q = (at.xy - place.cell.xy) * place.cell.zw;
    return any(q < 0) || any(q >= 1);
}
/// The same over pictures from the air: they show what is on the deck, too.
[shader("fragment")]
float4 photoFragment(Bridge b) : SV_Target
{
    float3 land = groundAt(b.at.xy).rgb;
    float wide = fwidth(b.beside.x);
    if (isBeyond(b.at) || isOut(b.position, b.at)) discard;
    return hazed(b.at, colourOf(b, wide, land));
}
[shader("fragment")]
float4 photoDistance(Bridge b) : SV_Target
{
    if (isBeyond(b.at) || isOut(b.position, b.at)) discard;
    return distance(b.share.z);
}

/// On the land, over the ground's own picture: a road goes over into that, and it is darker under a deck.
[shader("fragment")]
float4 laidFragment(Bridge b) : SV_Target
{
    float wide = fwidth(b.beside.x);
    if (isOut(b.position, b.at)) discard;
    float share = saturate(b.share.x);
    if (b.tone == SHADE) return float4(0, 0, 0, share * saturate(light.wall.w * 2) * place.lift);
    // (a picture from the air has its own)
    if (light.kind.y > 0.5) discard;
    // (where its own line has faded it leaves the ground's free)
    if (b.tone >= MOTORWAY && b.tone <= LANE)
        share *= lerp(b.share.y, 1, saturate((b.beside.z - 0.15 - abs(b.beside.x)) / max(wide, 0.002) + 0.5));
    return hazed(b.at, colourOf(b, wide, light.ground.rgb)) * share;
}
/// A railing: one sees through it.
[shader("fragment")]
float4 veilFragment(Bridge b) : SV_Target
{
    if (isOut(b.position, b.at)) discard;
    float3 n = normalize(b.normal);
    if (dot(n, b.at - place.eye) > 0) n = -n;
    return hazed(b.at, stone() * lit(n)) * (0.42 * saturate(b.share.x));
}
