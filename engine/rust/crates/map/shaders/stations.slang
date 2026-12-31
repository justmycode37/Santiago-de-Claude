// The country's stations and stops (src/stations.rs, crates/station). Every face has one calm tone; what is painted along a
// ribbon, the sleepers and rails of a track and the white line of a platform, is drawn here, as soft as a pixel is wide.
import world;

/// Through which one looks into a flight under the ground (`kante_station::mesh::Mouth`).
struct Mouth { float2 middle; float2 along; float2 half; float height; float pad; };
/// Metres of a step, and the station's wells.
struct Station { float4 step; Mouth mouths[256]; };
[[vk::binding(0, 1)]] ConstantBuffer<Station> station;

// `place.own`: how much of it is there (0…1; below 0, the other pixels), how much nearer it counts than the land that would
// hide it, and metres above the sea its heights are counted from.

static const int PLATFORM = 0, BED = 2, RAIL = 4, POST = 5, ROOF = 6, WALL = 7, SIGN = 10, INK = 11, FACE = 12, GLASS = 15, WIRE = 16,
                 TRACK = 17, STREET = 18, KERB = 19;
/// `kante_station::mesh::Tone`'s order, on the light map and on the dark one.
static const uint LIGHT[21] = { 0xE6E6E6, 0xD2D2D2, 0xCDCDCC, 0xE0E0E0, 0xA3A4A5, 0xE4E4E4, 0xFFFFFF, 0xE5E5E5, 0xE2E2E2, 0xC8C8C8, 0x176B87,
                                0x3A4246, 0xFFFFFF, 0xC6C6C6, 0xD6D3CC, 0xD9DBDC, 0x8E9091, 0xCDCDCC, 0xE4E4E4, 0xEBEBEB, 0xDFE2E3 };
static const uint DARK[21] = { 0x2B2C2D, 0x242526, 0x1D1E1E, 0x434445, 0x8C8D8E, 0x5C5D5E, 0x4A4C4E, 0x323436, 0x434445, 0x2A2B2C, 0x2C7D99,
                               0x202324, 0xF1F3F4, 0x525354, 0x5A5B5B, 0x8A8D8F, 0x7B7D7E, 0x1D1E1E, 0x292A2B, 0x323334, 0x3C3D3E };
bool isDark() { return light.kind.x > 0.5 && light.kind.y < 0.5; }
bool isPhoto() { return light.kind.y > 0.5; }
float3 toned(int tone)
{
    uint c = isDark() ? DARK[tone] : LIGHT[tone];
    return float3(uint3(c >> 16, c >> 8, c) & 255u) / 255.0;
}

struct Corner
{
    /// Steps round the station's middle and over its level; the tone and, in the upper byte, the shade.
    [[vk::location(0)]] int4 at : PLACE;
    /// Where the face looks, and how much of it is there.
    [[vk::location(1)]] float4 normal : NORMAL;
    /// Ribbons: 1/32 m along, 1/512 of half the gauge across. Solids: the height over the ground, 1/32 m. Wells: which.
    [[vk::location(2)]] int2 uv : UV;
};
int toneOf(Corner c) { return c.at.w & 255; }
float3 placeOf(Corner c) { return float3(c.at.xyz) * station.step.x + float3(0, 0, place.own.z); }

struct Seen
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    [[vk::location(1)]] float3 normal;
    [[vk::location(2)]] float2 uv;
    [[vk::location(3)]] float shade;
    [[vk::location(4)]] float share;
    [[vk::location(5)]] nointerpolation int tone;
    /// Points from the eye, along the way it looks.
    [[vk::location(6)]] float far;
};
/// What lies on the ground, as the lines of the map do: these are seen over it.
bool isGround(int tone) { return tone <= RAIL || tone >= TRACK && tone <= KERB; }

[shader("vertex")]
Seen stationVertex(Corner c)
{
    Seen o;
    o.tone = toneOf(c);
    o.at = placeOf(c);
    o.normal = c.normal.xyz;
    o.uv = float2(c.uv);
    o.shade = float((c.at.w >> 8) & 255) / 255.0;
    o.share = c.normal.w;
    float4 p = mul(place.clip, float4(o.at, 1));
    o.far = p.w;
    // (the safety line lies on a platform that is not quite even)
    o.position = forward(p, o.at, place.own.y + (o.tone == KERB ? 0.15 : 0));
    if (light.roof.w < 1 && isGround(o.tone)) o.position = float4(2, 2, 2, 1);
    return o;
}

/// How much of a pixel a stripe from `a` to `b` covers, where `x` is and `d` is how wide the pixel is there.
float stripe(float x, float a, float b, float d) { return saturate((min(x + d / 2, b) - max(x - d / 2, a)) / d); }

/// What is painted along a track. - `at`: metres along, and across in halves of the gauge
float3 track(float2 at, float2 d, int tone)
{
    float3 c = toned(tone), sleeper = isDark() ? float3(0.20, 0.202, 0.203) : float3(0.745, 0.745, 0.74);
    float across = abs(at.y), dy = max(d.y, 0.004);
    if (tone == TRACK)
    {
        float period = 0.6, x = frac(at.x / period) * period, dx = max(d.x, 0.004);
        // (as wide as the pattern itself: its mean)
        float s = dx > period ? 0.26 / period
                              : stripe(x, 0.17, 0.43, dx) + stripe(x + period, 0.17, 0.43, dx) + stripe(x - period, 0.17, 0.43, dx);
        // (seen one by one or not at all: from afar they would be a grey haze)
        s *= stripe(across, -1, 1.68, dy) * (1 - smoothstep(0.12, 0.5, dx));
        c = lerp(c, sleeper, s);
    }
    return lerp(c, toned(RAIL), stripe(across, 0.952, 1.048, dy) * lerp(1.0, 0.5, smoothstep(0.15, 1.2, dy)));
}

/// - `uv`, `d`: as in a corner, and how much of that a pixel is. `photo`: what the picture from the air has there, if there is one
float3 coloured(float3 at, float3 normal, float2 uv, float2 d, float shade, int tone, float4 photo)
{
    float3 c = tone == ROOF ? light.roof.rgb : (tone == WALL ? light.wall.rgb : toned(tone));
    float3 n = normalize(normal);
    n = dot(n, at - place.eye) > 0 ? -n : n;
    if (tone == TRACK || tone == STREET) c = track(uv / float2(32, 512), d / float2(32, 512), tone);
    if (tone == KERB)
    {
        float v = uv.y / 512, w = max(d.y / 512, 0.002);
        // (from afar a white line of 15 cm shines more than it is wide: it gets fainter, and is gone where it is a tenth of a pixel)
        float from = lerp(1.0, 0.35, smoothstep(0.05, 0.4, w));
        c = lerp(c, isDark() ? float3(0.80) : float3(1.12), stripe(v, 0.78, 0.93, w) * from * (isDark() ? 0.8 : 1));
        // (white on white is only seen by the shade beside it)
        if (!isDark()) c *= 1 - 0.10 * from * (stripe(v, 0.72, 0.78, w) + stripe(v, 0.93, 0.99, w));
    }
    float roof = smoothstep(0.25, 0.4, n.z), lit = 0.5 + 0.5 * dot(n, light.sun.xyz);
    // (signs and clocks keep their colours over it; the sun is in the picture already)
    if (isPhoto() && !(tone >= SIGN && tone <= FACE))
    {
        if (tone != ROOF && tone != WALL) c = min(c, float3(1)) * 0.72;
        c = lerp(c, photo.rgb, photo.a * roof);
        lit = lerp(lit, 1, 0.65 * photo.a * roof);
    }
    c *= 1 - light.sun.w * (1 - lit);
    // What looks down only gets light from the ground.
    c *= 1 - 0.22 * saturate(-n.z);
    c *= 0.45 + 0.55 * shade;
    if (tone == WALL)
    {
        c *= 1 - light.wall.w * (1 - roof) * exp(-max(0.0, uv.y / 32) / 2.8);
        // (a breath of petrol)
        c *= isDark() ? float3(0.97, 1.01, 1.03) : float3(0.97, 0.99, 0.995);
    }
    return c;
}
float3 coloured(Seen p, float4 photo = 0) { return coloured(p.at, p.normal, p.uv, fwidth(p.uv), p.shade, p.tone, photo); }
/// It is not there yet or no more, or lies over a place one looks into.
bool isAway(float4 position, float3 at, int tone)
{
    bool hangs = tone >= POST && tone <= WALL || tone >= SIGN && tone <= FACE;
    return (hangs ? isOver(position, at) : isOut(position, at)) || (place.own.x >= 0 ? dithered(position, place.own.x) : !dithered(position, 1 + place.own.x));
}

[shader("fragment")]
float4 stationFragment(Seen p) : SV_Target
{
    float3 c = coloured(p);
    if (isAway(p.position, p.at, p.tone)) discard;
    return hazed(p.at, c);
}
/// The same with the picture from the air on what lies flat, for each piece of the ground on its own (`World::lie`).
[shader("fragment")]
float4 photoStationFragment(Seen p) : SV_Target
{
    float3 c = coloured(p, float4(groundAt(p.at.xy).rgb, 1));
    float2 cell = (p.at.xy - place.cell.xy) * place.cell.zw;
    if (any(cell < 0) || any(cell >= 1) || isAway(p.position, p.at, p.tone)) discard;
    return hazed(p.at, c);
}
[shader("fragment")]
float4 stationDistance(Seen p) : SV_Target
{
    if (isAway(p.position, p.at, p.tone)) discard;
    return distance(p.far);
}

/// A roof without walls, or of glass: a thin sheet, a quarter of what is under it is seen.
[shader("fragment")]
float4 paneFragment(Seen p) : SV_Target
{
    if (isAway(p.position, p.at, ROOF)) discard;
    float3 n = normalize(p.normal), c = isPhoto() ? float3(0.60, 0.60, 0.59) : (isDark() ? float3(0.235, 0.24, 0.245) : float3(0.875, 0.885, 0.89));
    n = dot(n, p.at - place.eye) > 0 ? -n : n;
    c *= 1 - light.sun.w * (1 - (0.5 + 0.5 * dot(n, light.sun.xyz)));
    return hazed(p.at, c) * (n.z > 0.25 ? 0.75 : 1.0);
}

/// The end of a track: thinner and thinner, over the lines of the ground.
[shader("fragment")]
float4 tailFragment(Seen p) : SV_Target
{
    float3 c = coloured(p);
    if (isOut(p.position, p.at)) discard;
    return hazed(p.at, c) * smoothstep(0, 1, p.share) * abs(place.own.x);
}

[shader("fragment")]
float4 glassFragment(Seen p) : SV_Target
{
    if (isOver(p.position, p.at)) discard;
    float3 n = normalize(p.normal), e = normalize(p.at - place.eye);
    return hazed(p.at, toned(GLASS)) * lerp(0.20, 0.55, pow(1 - abs(dot(n, e)), 3.0)) * abs(place.own.x);
}

// ---------- Stairs under the ground ----------
// Seen through their mouth. The land has no hole there: so each corner gets the depth its ray has in the mouth's plane (that is
// even over a triangle on the screen, as a plane's depth is), a hair behind it by how deep it lies. It is in front of the land and
// of the platform round it, and rays that do not pass the mouth are dropped.

struct InWell
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    [[vk::location(1)]] float3 normal;
    [[vk::location(2)]] float shade;
    [[vk::location(3)]] nointerpolation int2 which;
    [[vk::location(4)]] float far;
};
/// How high a mouth is over the eye.
float mouthOver(int which) { return station.mouths[which].height + 0.03 + place.own.z - place.eye.z; }

[shader("vertex")]
InWell wellVertex(Corner c)
{
    InWell o;
    o.at = placeOf(c);
    o.normal = c.normal.xyz;
    o.shade = float((c.at.w >> 8) & 255) / 255.0;
    o.which = int2(clamp(c.uv.x, 0, 255), toneOf(c));
    float4 p = mul(place.clip, float4(o.at, 1));
    o.far = p.w;
    float3 way = o.at - place.eye;
    // (the eye is above the mouth, or there is nothing to see)
    float h = mouthOver(o.which.x), t = h < -0.5 && way.z < h ? h / way.z : 1;
    float3 q = place.eye + way * t;
    float own = p.z / max(p.w, 0.01);
    float4 there = forward(mul(place.clip, float4(q, 1)), q, place.own.y + 0.04);
    // (a corner behind the eye keeps its own depth)
    if (p.w > 0.5 && there.w > 0.01) p.z = lerp(there.z / there.w, own, 0.0002) * p.w;
    o.position = light.roof.w < 1 ? float4(2, 2, 2, 1) : p;
    return o;
}
bool isBeside(InWell p)
{
    Mouth m = station.mouths[p.which.x];
    float h = mouthOver(p.which.x);
    float3 way = p.at - place.eye;
    float2 d = place.eye.xy + way.xy * min(1.0, h / min(way.z, h)) - m.middle;
    float2 a = abs(float2(dot(d, m.along), dot(d, float2(-m.along.y, m.along.x))));
    return isOut(p.position, p.at) || h > -0.5 || a.x > m.half.x || a.y > m.half.y || dithered(p.position, abs(place.own.x));
}
[shader("fragment")]
float4 wellFragment(InWell p) : SV_Target
{
    if (isBeside(p)) discard;
    float3 c = coloured(p.at, p.normal, float2(0, 3200), float2(1), p.shade, p.which.y, 0);
    // (darker the deeper it is)
    float deep = max(0.0, mouthOver(p.which.x) - (p.at.z - place.eye.z));
    return hazed(p.at, c * lerp(0.42, 1.0, exp(-deep / 3.2)));
}
[shader("fragment")]
float4 wellDistance(InWell p) : SV_Target
{
    if (isBeside(p)) discard;
    return distance(p.far);
}

// ---------- What lies over all that is solid ----------

struct Shadow
{
    float4 position : SV_Position;
    [[vk::location(0)]] float much;
    [[vk::location(1)]] float3 at;
};
/// The soft shadow of a sheet on the platform: four times, each a little to another side.
[shader("vertex")]
Shadow shadowVertex(Corner c, uint copy : SV_InstanceID)
{
    float high = float(c.uv.y) / 32.0;
    float3 p = placeOf(c);
    p.z -= high - 0.03;
    p.xy += float2((copy & 1) != 0 ? 0.8 : -0.8, (copy & 2) != 0 ? 0.8 : -0.8) - light.sun.xy / light.sun.z * high * 0.4;
    Shadow o;
    o.at = p;
    o.position = c.normal.z < 0.25 || high < 1 ? float4(2, 2, 2, 1) : forward(mul(place.clip, float4(p, 1)), p, place.own.y + 0.2);
    o.much = light.wall.w * 0.24 * (1 - smoothstep(600.0, 1500.0, length(p - place.eye))) * abs(place.own.x);
    return o;
}
[shader("fragment")]
float4 shadowFragment(Shadow p) : SV_Target 
{
    if (isOver(p.position, p.at)) discard;
    return float4(0, 0, 0, p.much);
}

struct Wire
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    [[vk::location(1)]] float share;
};
[shader("vertex")]
Wire wireVertex(Corner c)
{
    Wire o;
    float3 p = placeOf(c), way = p - place.eye, side = normalize(cross(c.normal.xyz, way));
    // 1.4 cm, but at least 0.7 of a point: thinner ones are paler instead.
    float one = length(way) / place.own.w, wide = max(0.007, 0.35 * one);
    o.at = p + side * wide * (c.uv.y < 0 ? -1 : 1);
    o.position = forward(mul(place.clip, float4(o.at, 1)), o.at, place.own.y);
    // (from afar the many wires of a station would be a haze over its tracks)
    o.share = clamp(0.007 / wide, 0.08, 1.0) * saturate((180 - length(way)) / 110) * abs(place.own.x);
    return o;
}
[shader("fragment")]
float4 wireFragment(Wire p) : SV_Target 
{
    if (isOver(p.position, p.at)) discard;
    return hazed(p.at, toned(WIRE) * 0.8) * p.share;
}

struct Word
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    [[vk::location(1)]] float3 normal;
    [[vk::location(2)]] float2 uv;
};
[shader("vertex")]
Word wordVertex([[vk::location(0)]] float3 at : PLACE, [[vk::location(1)]] float4 normal : NORMAL, [[vk::location(2)]] uint2 uv : UV)
{
    Word o;
    o.at = at + float3(0, 0, place.own.z);
    o.normal = normal.xyz;
    // (the sheet's side, src/letters.rs)
    o.uv = float2(uv) / 1024;
    o.position = forward(mul(place.clip, float4(o.at, 1)), o.at, place.own.y + 0.01);
    return o;
}
[shader("fragment")]
float4 wordFragment(Word p) : SV_Target
{
    // (distances to the letter's edge, which is at 0.75)
    float far = laid.Sample(slanted, p.uv).r, soft = clamp(fwidth(p.uv.x) * 1024 / 8 * 0.8, 0.01, 0.4);
    // (from behind it is the other side's)
    if (isOver(p.position, p.at) || dot(p.normal, p.at - place.eye) > 0) discard;
    float share = smoothstep(0.75 - soft, 0.75 + soft, far) * abs(place.own.x);
    return hazed(p.at, float3(isDark() ? 0.94 : 1.0)) * share;
}
