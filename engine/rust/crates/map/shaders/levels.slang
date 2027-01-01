// A level of a station, open above and seen through the land (src/levels, crates/station/src/architecture/levels): one even tone
// a face, the light from where it comes for the houses. The rules' mesh has no light of its own.
import world;

// `place.own` of a level: 1 for the one that comes or is, 0 for the one that was, and twice the picture that says how far it is
// from a place to the next thing on its floor; how far it steps back; how high its floor is over the station's level 0; and that
// above the sea. Of a cut, the picture of its outline and how high the ground beside its floor is; of a plane only the first and
// the last.

static const int FLOOR = 0, PLATFORM = 1, SIDE = 2, WALL = 3, ROOM = 5, STEP = 7, RISER = 8, BELT = 9, TRACK = 12, LINE = 13, PANE = 15,
                 PILLAR = 16, RIM = 17, SOIL = 18, LIP = 20;
/// In the order of `levels::mesh::Tone`, on the light map and on the dark one.
static const uint LIGHT[21] = { 0xFFFFFF, 0xFBFBFB, 0xC9CCCE, 0xE3E5E7, 0xB3B7BA, 0xCFD0D1, 0xDCDDDE, 0xF6F7F7, 0xC1C3C4, 0xB0B3B4, 0xFFFFFF,
                                0x8D9295, 0xBABCBC, 0xFFFFFF, 0x9A9EA1, 0xD5DDE1, 0xBCC0C3, 0xDADCDD, 0xC8C9CA, 0xD0D1D2, 0xFAFAFA };
static const uint DARK[21] = { 0x55585A, 0x505355, 0x303234, 0x494C4E, 0x7A7E80, 0x3C3F41, 0x45484A, 0x5E6163, 0x383B3D, 0x2A2D2F, 0xB9BDBF,
                               0x8C9093, 0x1D1E1E, 0xB4B6B8, 0x8A8D90, 0x8A9BA3, 0x65686A, 0x2C2E2F, 0x1C1D1E, 0x2A2C2D, 0x56595B };
/// Over the pictures from the air it is the light one: none of them shows what lies under the ground.
bool isDark() { return light.kind.x > 0.5 && light.kind.y < 0.5; }
float sunlight() { return isDark() ? 0.44 : 0.29; }
float shade() { return isDark() ? 0.4 : 0.19; }
float3 toned(int tone)
{
    uint c = isDark() ? DARK[tone] : LIGHT[tone];
    return float3(uint3(c >> 16, c >> 8, c) & 255u) / 255.0;
}
float3 back(float3 c, float by) { return lerp(c, toned(SOIL) * (isDark() ? 0.8 : 0.86), by); }

bool isNow() { return (int(place.own.x + 0.5) & 1) == 1; }
int maskOwn() { return int(place.own.x + 0.5) >> 1; }
/// While one level goes over into another each pixel is of the one or of the other.
bool isOther(float4 position) { return dithered(position, 1 - light.open.x) != isNow(); }
static const float EDGE = 128.0 / 255;
/// Metres from one end of what a mask tells to the other.
static const float REACH = 255.0 / 127 * 6;
float maskAt(float2 p, int mask) { return masks.SampleLevel(soft, float3((p - place.cut.xy) * place.cut.zw, float(mask)), 0); }
/// Metres a point of the screen is wide, so far away.
float pointAt(float far) { return far * light.kind.z / length(place.clip[0].xyz); }

struct Corner
{
    /// 1/32 m round the station and over its level 0; what it is of, and over that the side it is on of what is long and thin,
    /// 256ths of a turn from the east; of the side of a floor how much of it is seen, 1/32 m.
    [[vk::location(0)]] int4 at : PLACE;
    /// The last: half as wide as that is, 1/256 m over 127; below 0: it is of stairs. Of the side of a floor
    /// 1 at its upper edge, and 2 more where nothing lies against it.
    [[vk::location(1)]] float4 normal : NORMAL;
    /// Of a track 1/32 m along and 1/512 of half the gauge across; of all else the second is the height over the floor, 1/32 m.
    /// Of the cut the first is how high the land is over what the second counts from, and of its edge how far it is turned; the
    /// second of what goes down into the land is that of where it begins.
    [[vk::location(2)]] int2 uv : UV;
};
struct Seen
{
    float4 position : SV_Position;
    /// Metres above the sea, and under the floor it leads down from.
    [[vk::location(0)]] float4 at;
    [[vk::location(1)]] float3 normal;
    [[vk::location(2)]] float2 uv;
    [[vk::location(3)]] nointerpolation int tone;
    [[vk::location(4)]] float far;
    /// How much of what is seen of a thin thing is really there; below 0: it is of stairs.
    [[vk::location(5)]] float share;
};
Seen seen(Corner c, float3 at, float deep)
{
    Seen o;
    o.at = float4(at.xy, at.z + place.own.w, deep);
    o.normal = c.normal.xyz;
    o.uv = float2(c.uv);
    o.tone = c.at.w & 255;
    o.position = mul(place.clip, float4(o.at.xyz, 1));
    o.far = o.position.w;
    o.share = c.normal.w < 0 ? -1 : 1;
    return o;
}

[shader("vertex")]
Seen levelVertex(Corner c)
{
    float3 at = float3(c.at.xyz) / 32;
    float deep = place.own.z - at.z, share = c.normal.w < 0 ? -1 : 1;
    at.z *= place.lift;
    int more = (c.at.w >> 8) & 255;
    if ((c.at.w & 255) == SIDE)
    {
        // (where one sees less of it than a line it is laid down, as wide as that: over the bed of a track beside it, else on the
        // floor's own edge, as land may lie beside that)
        if (more > 0)
        {
            float high = float(more) / 32 * place.lift, top = at.z - float(c.uv.y) / 32 * place.lift + place.own.w;
            float4 p = mul(place.clip, float4(at.xy, top, 1));
            float2 n = across(p, mul(place.clip, float4(-c.normal.y, c.normal.x, 0, 0)));
            share = apart(p, mul(place.clip, float4(0, 0, high, 0)), n) / least();
            if (share < 1.3 && dot(c.normal.xy, at.xy - place.eye.xy) < 0)
            {
                float wide = min(least() / max(apart(p, mul(place.clip, float4(c.normal.xy, 0, 0)), n), 1e-4), 3.0);
                int kind = int(c.normal.w * 127 + 0.5);
                bool isUp = (kind & 1) == 1, isFree = kind > 1;
                float out = isFree ? (isUp ? 0.0 : wide) : isUp ? -wide : 0.0;
                float3 laid = float3(at.xy + c.normal.xy * out, top - place.own.w + (!isFree ? 0.02 : isUp ? 0.0 : -0.3 * high));
                at = lerp(laid, at, saturate((share - 1) / 0.3));
            }
            share = min(share, 1);
        }
    }
    else if (c.normal.w > 0)
    {
        float turn = float(more) * (6.2831853 / 256), half = c.normal.w * 127 / 256;
        float2 side = float2(cos(turn), sin(turn));
        float4 p = mul(place.clip, float4(at.xy, at.z + place.own.w, 1));
        float2 n = across(p, mul(place.clip, float4(-side.y, side.x, 0, 0)));
        float wide = clamp(least() / 2 / max(apart(p, mul(place.clip, float4(side, 0, 0)), n), 1e-4), half, 3.0);
        at.xy += side * (wide - half);
        share = half / wide;
    }
    Seen o = seen(c, at, deep);
    o.share = share;
    return o;
}
/// Below the street as deep as all else, over it as high as the land is.
float3 cutAt(Corner c)
{
    float3 at = float3(c.at.xyz) / 32;
    if (at.z < 0) at.z *= place.lift;
    return at;
}
float farOf(float3 at) { return mul(place.clip, float4(at.xy, at.z + place.own.w, 1)).w; }
/// The cut round the level and the edge on it.
[shader("vertex")]
Seen rimVertex(Corner c)
{
    int tone = c.at.w & 255;
    float3 at = cutAt(c);
    // (over the last pixel of the ground, which is there or not)
    if (tone == RIM || c.uv.x < 1000) at.xy += c.normal.xy * max(0.0, 1.2 * pointAt(farOf(at)) - 0.15);
    Seen o = seen(c, at, 0);
    // (before the platforms, the ballast and what else lies a little higher than the land there: src/stations.rs, `BEFORE`)
    if (tone == LIP) o.position = forward(o.position, o.at.xyz, 5.5);
    return o;
}
/// The side of the cut between the eye and the level: a little into the land, which hides it there.
[shader("vertex")]
Seen frontVertex(Corner c)
{
    float3 at = cutAt(c);
    at.xy -= c.normal.xy * (0.5 + 2 * pointAt(farOf(at)));
    return seen(c, at, 0);
}

float stripe(float x, float a, float b, float d) { return saturate((min(x + d / 2, b) - max(x - d / 2, a)) / d); }
/// Sleepers and rails, as the stations have them. - `at`: metres along, and across in halves of the gauge
float3 trackOf(float2 at, float2 d, float3 bed)
{
    float across = abs(at.y), period = 0.6, x = frac(at.x / period) * period, dx = max(d.x, 0.004), dy = max(d.y, 0.004);
    float s = dx > period ? 0.26 / period : stripe(x, 0.17, 0.43, dx) + stripe(x + period, 0.17, 0.43, dx) + stripe(x - period, 0.17, 0.43, dx);
    s *= stripe(across, -1, 1.68, dy) * (1 - smoothstep(0.12, 0.5, dx));
    return lerp(lerp(bed, float3(isDark() ? 0.202 : 0.668), s), float3(0.55), stripe(across, 0.952, 1.048, dy) * lerp(1.0, 0.5, smoothstep(0.15, 1.2, dy)));
}
float3 coloured(Seen p)
{
    float3 c = toned(p.tone), n = p.normal, way = p.at.xyz - place.eye;
    float2 at = p.uv / float2(32, 512), wide = fwidth(at);
    if (p.tone == RIM || p.tone == LIP)
        // One tone all along it, whichever way it goes: darker the deeper down the cut, and where its edge is round.
        return c * (1 - shade() * (p.tone == RIM ? 0.3 + 1.9 * (1 - exp(-max(0.0, p.uv.x - p.uv.y) / 32 / 7)) : 0.35 * (1 - saturate(sin(p.uv.x / 1000)))));
    // (steps and arrows that are finer than the picture: their mean, not a pattern of dots)
    float pixel = pointAt(p.far), far = smoothstep(0.05, 0.16, pixel), back = place.own.y;
    if (p.tone == STEP || p.tone == RISER || p.share < 0)
    {
        c = lerp(c, lerp(toned(STEP), toned(RISER), 0.4), far);
        n = lerp(n, float3(0, 0, 1), far);
    }
    // (what is drawn wider than it is, is fainter)
    if (p.share >= 0) c = lerp(toned(p.tone == LINE ? PLATFORM : FLOOR), c, sqrt(saturate(p.share)));
    n = normalize(n);
    n = dot(n, way) > 0 ? -n : n;
    if (p.tone == TRACK) c = trackOf(at, wide, c);
    c *= 1 - sunlight() * (0.5 - 0.5 * dot(n, light.sun.xyz)) * (n.z > 0.9 ? 0.6 : 1.0);
    c *= 1 - 0.22 * saturate(-n.z);
    // (darker where a wall meets its floor, and the floor along its walls, blocks and stairs: a room, not a sheet of paper)
    if (p.tone == WALL || p.tone == ROOM || p.tone == PILLAR) c *= 1 - shade() * 0.8 * exp(-max(0.0, p.uv.y / 32) / 0.7);
    if (maskOwn() > 0 && back == 0 && (p.tone == FLOOR || p.tone == PLATFORM))
        c *= 1 - shade() * 0.75 * exp(-max(0.0, maskAt(p.at.xy, maskOwn()) - EDGE) * REACH / 0.8);
    // (what leads down gets darker on its way)
    if (back == 0 && p.tone != TRACK) c *= 1 - 0.38 * (1 - exp(-max(0.0, p.at.w - 0.5) / 3.5));
    return ::back(c, back);
}

[shader("fragment")]
float4 levelFragment(Seen p) : SV_Target
{
    float3 c = coloured(p);
    if (isOther(p.position)) discard;
    return float4(c, 1) * light.roof.w;
}
bool isNoRim(Seen p)
{
    float3 way = p.at.xyz - place.eye;
    float side = dot(p.normal, way);
    if (isOther(p.position)) return true;
    // (the side of the cut before the floor is `frontFragment`'s)
    if (p.tone == RIM) return side > 0;
    if (p.uv.x <= 2250) return false;
    // (the edge's outer side goes down into the land: across the level it stands behind the wall, and before it there is no land it
    // would go into)
    // (asked for all of its height at once, from where it begins, as rim.rs has it: a strip as wide as a pixel, of which a part is
    // left out, is dots)
    float begins = place.own.z + p.uv.y / 32;
    if (begins < 0) begins *= place.lift;
    float3 q = float3(way.xy + p.normal.xy * (0.35 * (p.uv.x - 2200) / 400 - 0.6), begins + place.own.w - place.eye.z);
    float top = place.own.z * place.lift + place.own.w - place.eye.z;
    return side < 0 || top < -0.5 && q.z > top + 0.1 && q.z < -0.1 && maskAt(place.eye.xy + q.xy * (top / q.z), maskOwn()) > EDGE;
}
[shader("fragment")]
float4 rimFragment(Seen p) : SV_Target
{
    float3 c = coloured(p);
    if (isNoRim(p)) discard;
    return float4(c, 1) * light.roof.w;
}
/// Over all that is behind it: the land goes on to the edge and hides what a pit's edge does, but the floor shines through a
/// little. It has the land's own picture, where the eye has it.
[shader("fragment")]
float4 frontFragment(Seen p) : SV_Target
{
    float3 way = p.at.xyz - place.eye;
    float over = place.own.z * place.lift + place.own.w + p.uv.x / 32 - place.eye.z;
    float3 q = place.eye + way * min(1.0, over / min(way.z, -0.01));
    float2 cell = (q.xy - place.cell.xy) * place.cell.zw;
    float4 land = groundAt(q.xy);
    if (isOther(p.position) || p.tone != RIM || dot(p.normal, way) <= 0 || over > -0.1 || any(cell < 0) || any(cell >= 1)) discard;
    // (all of it at its foot: there it goes over into the land without a line)
    float up = saturate(p.uv.y / max(p.uv.x, 1.0));
    return hazed(q, land.rgb) * lerp(lerp(0.66, 0.8, up), 1.0, 1 - smoothstep(0.0, 0.22, up));
}
[shader("fragment")]
float4 paneFragment(Seen p) : SV_Target
{
    if (isOther(p.position)) discard;
    float a = lerp(0.16, 0.5, pow(1 - abs(dot(normalize(p.normal), normalize(p.at.xyz - place.eye))), 3.0));
    return float4(toned(PANE), 1) * a;
}

/// The ground between the corridors: a plane, there where the outline is, and open where stairs lead down.
struct Plane
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    /// The masks of its outline and of where it is not, its tone, and whether it is darker towards its edge.
    [[vk::location(1)]] nointerpolation int4 kind;
    [[vk::location(2)]] nointerpolation float back;
};
[shader("vertex")]
Plane planeVertex([[vk::location(0)]] float4 at : PLACE, [[vk::location(1)]] uint4 kind : KIND)
{
    Plane o;
    o.at = float3(at.xy, at.z * place.lift + place.own.w);
    o.kind = int4(kind);
    o.back = at.w;
    o.position = mul(place.clip, float4(o.at, 1));
    return o;
}
bool isNoPlane(Plane p)
{
    return isOther(p.position) || maskAt(p.at.xy, p.kind.x) <= EDGE - 0.02 || p.kind.y > 0 && maskAt(p.at.xy, p.kind.y) > EDGE;
}
[shader("fragment")]
float4 planeFragment(Plane p) : SV_Target
{
    if (isNoPlane(p)) discard;
    float3 c = toned(p.kind.z) * (1 - sunlight() * (0.5 - 0.5 * light.sun.z) * 0.6);
    // (a little darker towards its edge: it lies lower than all round it)
    if (p.kind.w > 0) c *= 1 - shade() * 0.5 * exp(-max(0.0, maskAt(p.at.xy, p.kind.x) - EDGE) * REACH / 1.6);
    return float4(back(c, p.back), 1) * light.roof.w;
}
