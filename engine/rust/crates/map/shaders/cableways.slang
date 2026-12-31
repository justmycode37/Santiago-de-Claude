// Cableways (src/cableways.rs): what they stand on, of beams, each made a bar with four sides or eight here; and their ropes, as
// lines as wide as they are, never thinner than a pixel but paler instead.
import world;

/// As crates/scenery has it (`cable::{Beam, Piece}`).
static const float FINE = 0.02, SLIM = 0.36;
static const uint NEAR = 128, TALL = 64, THIN = 32, OWN = 16;
static const uint IS_THIN = 1u << 30, IS_MARK = 1u << 29, IS_OWN = 1u << 31, IS_SHUT = 1u << 28;
/// How much there is of the ropes of a closed lift.
static const float CLOSED = 0.3;
/// As src/cableways.rs has it: the share of the way to where a mast ends on which nothing of it fades, metres from which on a
/// cableway is a line too, and the sides of a round beam.
static const float SOLIDLY = 0.7, MARKED = 1500;
static const uint SIDES = 8;

/// How much there is of what gives its place to a line of the host's on the ground: of all, and of what is thin.
struct Hangs { float4 share; };
[[vk::binding(0, 1)]] ConstantBuffer<Hangs> hangs;

struct Beam
{
    [[vk::location(1)]] float3 a : A;
    [[vk::location(2)]] float3 b : B;
    /// Half of its width and its thickness, at both ends.
    [[vk::location(3)]] uint4 half4 : HALF;
    /// Which way it is wide, what it is, and metres its mast is seen from.
    [[vk::location(4)]] uint4 look : LOOK;
};
struct Bar
{
    float3 a, b, u, v;
    float2 from, to;
    float share;
};
/// `place.own` of beams: metres to which the smallest parts are seen, to which anything is, how much of what is a metre away a
/// pixel shows, and how much of them is there.
Bar barOf(Beam b)
{
    Bar r;
    r.a = b.a;
    r.b = b.b;
    float turn = float(b.look.x) * (3.14159265 / 256);
    float3 d = normalize(r.b - r.a), wide = float3(cos(turn), sin(turn), 0);
    r.u = normalize(wide - d * dot(wide, d));
    r.v = cross(d, r.u);
    bool isThin = (b.look.y & THIN) != 0;
    float away = distance((r.a + r.b) / 2, place.eye), there = 1;
    float end = min(place.own.y * (isThin ? SLIM : 1.0), float(b.look.z | b.look.w << 8));
    // (never thinner than most of a pixel, or it would flicker; and what is only seen from near is gone before it is left out)
    if ((b.look.y & NEAR) != 0)
    {
        float to = min(place.own.x * ((b.look.y & TALL) != 0 ? 1.7 : isThin ? 0.5 : 1.0), SOLIDLY * end);
        there = 1 - smoothstep(0.7 * to, to, away);
    }
    float4 h = max(float4(b.half4) * FINE, 0.42 * away * place.own.z) * there;
    r.from = h.xy;
    r.to = h.zw;
    r.share = (1 - smoothstep(0.75, 1.0, away / end)) * place.own.w;
    if ((b.look.y & OWN) != 0) r.share *= isThin ? hangs.share.y : hangs.share.x;
    return r;
}

struct Side
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    [[vk::location(1)]] float3 normal;
    /// How much of it is there, and its tone.
    [[vk::location(2)]] float2 look;
    [[vk::location(3)]] float far;
};
Side side(Bar b, uint look, float3 at, float3 normal)
{
    Pixel p = stand(at, 0);
    Side s;
    s.position = p.position;
    s.at = at;
    s.normal = normal;
    s.look = float2(b.share, float(look & 15));
    s.far = p.far;
    return s;
}
/// The corners of two triangles, along and across.
static const float2 QUAD[6] = { float2(0, -1), float2(1, -1), float2(0, 1), float2(0, 1), float2(1, -1), float2(1, 1) };

[shader("vertex")]
Side boxVertex([[vk::location(0)]] uint2 corner : CORNER, Beam beam)
{
    Bar b = barOf(beam);
    uint n = corner.x / 6;
    float2 q = QUAD[corner.x % 6];
    // (two sides across, two along the thickness, and the two ends)
    float3 c = float3(q.x * 2 - 1, q.y, n == 4 ? 1.0 : 0.0);
    if (n < 2) c = float3(n == 0 ? 1.0 : -1.0, q.y, q.x);
    else if (n < 4) c = float3(q.y, n == 2 ? 1.0 : -1.0, q.x);
    float2 h = lerp(b.from, b.to, c.z);
    float3 normal = n < 2 ? b.u * c.x : n < 4 ? b.v * c.y : normalize(b.b - b.a) * (c.z * 2 - 1);
    return side(b, beam.look.y, lerp(b.a, b.b, c.z) + b.u * (c.x * h.x) + b.v * (c.y * h.y), normal);
}

/// Its sides, then the lid on its head.
[shader("vertex")]
Side tubeVertex([[vk::location(0)]] uint2 corner : CORNER, Beam beam)
{
    static const float2 LID[3] = { float2(0, 1), float2(1, 1), float2(-1, 1) };
    Bar b = barOf(beam);
    bool isLid = corner.x >= SIDES * 6;
    uint n = isLid ? (corner.x - SIDES * 6) / 3 : corner.x / 6;
    float2 q = QUAD[corner.x % 6];
    q = isLid ? LID[(corner.x - SIDES * 6) % 3] : float2(q.x, q.y * 0.5 + 0.5);
    float turn = (float(n) + max(q.x, 0.0)) * (6.2831853 / SIDES);
    float3 way = b.u * cos(turn) + b.v * sin(turn);
    float3 at = lerp(b.a, b.b, q.y) + way * ((q.x < 0 ? 0.0 : 1.0) * lerp(b.from.x, b.to.x, q.y));
    return side(b, beam.look.y, at, isLid ? normalize(b.b - b.a) : way);
}

bool isGone(Side s, bool fades) { return isOut(s.position, s.at) || fades && dithered(s.position, s.look.x); }

float4 colourOf(Side s)
{
    // (steel, concrete, and what is dark)
    float3 steel = float3(0.76, 0.77, 0.78), wall = light.wall.rgb * 0.96, dark = float3(0.55, 0.56, 0.57);
    if (light.kind.y > 0) { steel = float3(0.60, 0.61, 0.62); wall = float3(0.62, 0.61, 0.59); dark = float3(0.35, 0.35, 0.35); }
    else if (light.kind.x > 0) { steel = float3(0.42, 0.43, 0.44); wall = light.wall.rgb; dark = float3(0.30, 0.31, 0.32); }
    float3 colour = s.look.y < 0.5 ? steel : s.look.y < 1.5 ? wall : dark;
    float lit = 0.5 + 0.5 * dot(normalize(s.normal), light.sun.xyz);
    return hazed(s.at, colour * (1 - light.sun.w * (1 - lit)));
}
[shader("fragment")]
float4 beamFragment(Side s) : SV_Target
{
    if (isGone(s, false)) discard;
    return colourOf(s);
}
[shader("fragment")]
float4 beamDistance(Side s) : SV_Target
{
    if (isGone(s, false)) discard;
    return distance(s.far);
}
/// The same of what comes and goes.
[shader("fragment")]
float4 fadingFragment(Side s) : SV_Target
{
    if (isGone(s, true)) discard;
    return colourOf(s);
}
[shader("fragment")]
float4 fadingDistance(Side s) : SV_Target
{
    if (isGone(s, true)) discard;
    return distance(s.far);
}

struct Piece
{
    [[vk::location(1)]] float3 a : A;
    [[vk::location(2)]] float3 b : B;
    [[vk::location(3)]] uint look : LOOK;
};
struct Rope
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    /// Pixels from its middle, half of its width, and 1, all times the way to the eye: divided by that they go evenly along the
    /// screen, however far away its ends are.
    [[vk::location(1)]] float3 across;
    [[vk::location(2)]] float share;
};
/// `place.own` of ropes: metres to which a cableway is a line, to which its ropes are seen, how much of a metre a pixel shows
/// for each point to the eye, and how much of them is there.
[shader("vertex")]
Rope ropeVertex([[vk::location(0)]] uint2 corner : CORNER, Piece piece)
{
    float2 q = QUAD[corner.x];
    float3 p = q.x > 0 ? piece.b : piece.a;
    // (along the whole piece it is the same: the eye and the piece lie in one plane)
    float3 side = cross(piece.b - piece.a, piece.a - place.eye);
    side = length(side) > 1e-4 ? normalize(side) : float3(0, 0, 1);
    float away = distance(p, place.eye), thick = float(piece.look & 0xffff) * 1e-4;
    float pixel = max(mul(place.clip, float4(p, 1)).w, place.nearest * 0.1) * place.own.z;
    bool isMark = (piece.look & IS_MARK) != 0;
    float size = (piece.look & IS_THIN) != 0 ? SLIM : 1.0, wide = isMark ? pixel : max(thick, 0.5 * pixel);
    Rope o;
    o.at = p + side * (q.y * (wide + 0.75 * pixel));
    o.position = stand(o.at, 0).position;
    o.across = float3(q.y * (wide / pixel + 0.75), wide / pixel, 1) * o.position.w;
    // (thinner than a pixel it is paler, but by less than it is thinner: against the sky or the snow one sees a rope from far
    // away, and over white land it has to be a little more than over dark; its line comes as the ropes go)
    bool isWhite = light.kind.x + light.kind.y < 0.5;
    o.share = place.own.w * (isMark
        ? (isWhite ? 0.75 : 0.6) * smoothstep(MARKED, 3 * MARKED, away) * (1 - smoothstep(0.88, 1.0, away / place.own.x))
        : pow(thick / wide, isWhite ? 0.45 : 0.6) * (1 - smoothstep(0.5, 1.0, away / (place.own.y * size))));
    if ((piece.look & IS_OWN) != 0) o.share *= size < 1 ? hangs.share.y : hangs.share.x;
    if ((piece.look & IS_SHUT) != 0) o.share *= CLOSED;
    return o;
}
[shader("fragment")]
float4 ropeFragment(Rope o) : SV_Target
{
    if (isOut(o.position, o.at)) discard;
    float3 colour = light.kind.y > 0 ? float3(0.24, 0.25, 0.26) : light.kind.x > 0 ? float3(0.62, 0.63, 0.64) : float3(0.30, 0.31, 0.33);
    float2 across = o.across.xy / o.across.z;
    return hazed(o.at, colour) * (saturate(across.y + 0.5 - abs(across.x)) * o.share);
}
