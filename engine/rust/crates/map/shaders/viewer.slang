// A station by itself (src/viewer.rs): its floors, the way through it, trains at its platforms and what one sees at eye height.
// Everything is in the scene's own metres: x to the east, y up, z to the south, from the middle of the station.
import world;

struct Values
{
    /// Where the picture of the cut lies: its corner, and 1 through its size.
    float4 frame;
    /// What one looks at, and how wide the view of it is kept free; 0: it is not.
    float4 sight;
    /// Nothing over the first is drawn, and nothing between the eye and what one looks at over the second; a clock; and whether
    /// one stands in the station.
    float4 heights;
    /// What far things go over into, and whether it is dark.
    float4 fog;
    /// The kind, how much it glows, how much of it is seen, and whether it is seen through everything.
    float4 own;
    /// Where it stands, and how far it is turned about the upward axis.
    float4 at;
    /// How large it is.
    float4 size;
};
[[vk::binding(0, 1)]] ConstantBuffer<Values> values;

static const int BODY = 0, FLOOR = 1, WALL = 2, BED = 3, CEILING = 4, FRONT = 5, ROOM = 6, PLAIN = 7, CASE = 8, WAY = 9, GLASS = 10, OWN_GLASS = 11, FLAT = 12;
int kind() { return int(values.own.x + 0.5); }
bool isInside() { return values.heights.w > 0.5; }
bool isDark() { return values.fog.w > 0.5; }
/// It is opened, and stays not whole over the way.
bool isCut() { return !isInside() && (kind() <= ROOM || kind() == GLASS); }

float3 linear(float3 c) { return lerp(c / 12.92, pow((c + 0.055) / 1.055, 2.4), step(0.04045, c)); }
float3 shown(float3 c) { return lerp(c * 12.92, 1.055 * pow(max(c, 0.0001), 1 / 2.4) - 0.055, step(0.0031308, c)); }
float3 hex(uint c) { return float3(uint3(c >> 16, c >> 8, c) & 255u) / 255.0; }

struct Corner
{
    [[vk::location(0)]] float3 at : PLACE;
    /// The last: it is solid, so that it is seen where it is cut.
    [[vk::location(1)]] float4 normal : NORMAL;
    [[vk::location(2)]] float4 colour : COLOUR;
    [[vk::location(3)]] float2 uv : UV;
    /// The height the cut goes by.
    [[vk::location(4)]] float height : HEIGHT;
};
struct Seen
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    [[vk::location(1)]] float4 normal;
    [[vk::location(2)]] float4 colour;
    [[vk::location(3)]] float2 uv;
    [[vk::location(4)]] float height;
};
/// The eye in the scene.
float3 eye() { return float3(place.eye.x, place.eye.z, -place.eye.y); }
float4 onScreen(float3 p) { return mul(place.clip, float4(p.x, -p.z, p.y, 1)); }
float3 turned(float3 v)
{
    float s = sin(values.at.w), c = cos(values.at.w);
    return float3(c * v.x + s * v.z, v.y, c * v.z - s * v.x);
}
[shader("vertex")]
Seen viewerVertex(Corner c)
{
    Seen o;
    o.at = turned(c.at * values.size.xyz) + values.at.xyz;
    o.normal = float4(turned(c.normal.xyz), c.normal.w);
    o.colour = float4(linear(c.colour.rgb), c.colour.a);
    o.uv = c.uv;
    o.height = c.height;
    o.position = onScreen(o.at);
    if (values.own.w > 0.5) o.position.z = 0;
    return o;
}

/// Both ends of a line, for each of four corners: which end, and which side of it.
struct Ends
{
    [[vk::location(0)]] float2 corner : CORNER;
    [[vk::location(1)]] float3 a : FROM;
    [[vk::location(2)]] float4 colour : COLOUR;
    /// How wide it is, metres; 0: as thin as a line can be.
    [[vk::location(3)]] float wide : WIDE;
    [[vk::location(4)]] float heightA : HEIGHT_FROM;
    [[vk::location(5)]] float3 b : TO;
    [[vk::location(6)]] float heightB : HEIGHT_TO;
    /// The upright face whose upper edge it is: how high, metres; 0: there is none; below 0: seen from the right of it only.
    [[vk::location(7)]] float high : HIGH;
    [[vk::location(8)]] float4 face : FACE;
};
/// What is wider than a line can be anyway, as `Line.face` has it.
static const float NONE = 100;
/// How much a line stands for the face under it, by how wide that is, a line being 1. Below 1 the face itself is not drawn.
float goesOver(float wide) { return 1 - smoothstep(1, 1.5, wide); }
struct Line
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    [[vk::location(1)]] float height;
    [[vk::location(2)]] float4 colour;
    /// Pixels from its middle, and 1, both by how far away it is: their share goes evenly over the screen. Then half its width.
    [[vk::location(3)]] float3 aside;
    /// The colour of the face it stands for, and how wide that is, a line being 1, by how far away it is.
    [[vk::location(4)]] float4 face;
};
[shader("vertex")]
Line lineVertex(Ends e)
{
    float3 a = turned(e.a * values.size.xyz), b = turned(e.b * values.size.xyz), way = b - a;
    Line o;
    o.at = (e.corner.x < 0.5 ? a : b) + values.at.xyz;
    o.height = e.corner.x < 0.5 ? e.heightA : e.heightB;
    // (lines lie on edges: a hair nearer to the eye than those, as wide as they are)
    float nearer = 0.0012 + 2 * least() * light.kind.w / length(float3(place.clip[0].y, place.clip[1].y, place.clip[2].y));
    float4 p = onScreen(o.at + (eye() - o.at) * nearer);
    float2 n = across(p, mul(place.clip, float4(way.x, -way.z, way.y, 0)));
    float wide = least(), alpha = 1;
    if (e.wide > 0)
    {
        // (it lies flat)
        float2 side = float2(way.z, -way.x) / max(length(way.xz), 0.001) * e.wide;
        float is = apart(p, mul(place.clip, float4(side.x, -side.y, 0, 0)), n);
        alpha = sqrt(saturate(is / wide));
        // (at eye height rails are there as they are, and this only where they get too thin)
        if (isInside()) alpha *= 1 - smoothstep(1, 2, is / wide);
        wide = max(wide, is);
    }
    o.face = float4(0, 0, 0, NONE * p.w);
    if (e.high != 0)
    {
        float3 n3 = normalize(float3(-way.z, 0, way.x) + float3(0, 1e-6, 0));
        // (to the right of the line, as it is from above)
        bool isLeft = dot(n3, eye() - o.at) < 0;
        float is = apart(p, mul(place.clip, float4(0, 0, e.high, 0)), n) / least();
        if (!(isLeft && e.high < 0))
        {
            o.face = float4(linear(e.face.rgb) * lit(isLeft ? -n3 : n3), is * p.w);
            // (where it is all there is of the face it lies on the middle of that)
            p += mul(place.clip, float4(0, 0, -abs(e.high) / 2 * goesOver(is), 0));
        }
    }
    float pixels = light.tops.z, half = wide * pixels / 2, out = e.corner.y * (half + 0.5);
    p.xy += n * out / pixels * light.kind.zw * p.w;
    o.position = p;
    o.colour = float4(linear(e.colour.rgb), e.colour.a * alpha);
    o.aside = float3(out * p.w, p.w, half);
    return o;
}

bool isAway(float3 at, float height)
{
    if (!isCut()) return false;
    if (height > values.heights.x) return true;
    float2 q = (at.xz - values.frame.xy) * values.frame.zw;
    if (all(q > 0) && all(q < 1))
    {
        // (the layer's own picture: over which height nothing is drawn there, and how many metres that is outside of the cut)
        float2 c = laid.SampleLevel(slanted, q, 0).xy;
        if (c.y < 0 && height > c.x) return true;
    }
    if (values.sight.w > 0 && height > values.heights.y)
    {
        float3 r = eye() - values.sight.xyz, way = at - values.sight.xyz;
        float l = length(r);
        float3 d = r / max(l, 0.001);
        float s = dot(way, d);
        if (s > 0 && s < l && length(way - d * s) < values.sight.w) return true;
    }
    return false;
}

// ---------- Light ----------

/// A sky above, the ground below and a low sun from the south-west.
float3 lit(float3 n)
{
    float3 ground = linear(hex(isInside() ? (isDark() ? 0x747474 : 0xDEDEDE) : 0x8F8F8F));
    float k = isInside() ? 0.73 : 0.7, sun = isInside() ? 0.175 : 0.445;
    return lerp(ground * k, float3(k), n.y * 0.5 + 0.5) + sun * max(0, dot(n, float3(-0.384, 0.768, 0.512)));
}
float hazeAt(float3 at) { return isInside() ? smoothstep(16, 110, length(eye() - at)) : 0; }
float4 finished(float3 at, float3 colour, float alpha)
{
    return float4(shown(lerp(colour, values.fog.rgb, hazeAt(at))) * alpha, alpha);
}

// ---------- What surfaces at eye height are made of ----------

float dice(float2 p) { return frac(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453); }
/// How much of a pixel lies in a band that comes again with every whole number; far away as much as it is wide.
float band(float x, float from, float to)
{
    float wide = max(fwidth(x), 1e-5), y = frac(x);
    float is = saturate((y - from) / wide + 0.5) - saturate((y - to) / wide + 0.5);
    return lerp(max(is, 0), to - from, saturate(wide * 2 - 0.6));
}
/// The same where it does not come again.
float span(float x, float from, float to)
{
    float wide = max(fwidth(x), 1e-5);
    return max(saturate((x - from) / wide + 0.5) - saturate((x - to) / wide + 0.5), 0);
}
float3 over(float3 c, float3 with, float alpha) { return lerp(c, with, alpha); }

/// Tiles of 60 cm.
float3 floorOf(float2 st)
{
    float2 q = st * 4;
    float fine = 1 - saturate(length(fwidth(st)) * 170 - 0.4);
    float3 c = float3((240 + 9 * dice(fmod(floor(q), 4) + 64)) / 255);
    float speck = dice(floor(st * 170));
    c = over(c, float3(speck > 0.99 ? 1.0 : 0.35), step(0.975, speck) * 0.09 * fine);
    return over(c, hex(0x747476), 0.28 * max(band(q.x, 0, 1.0 / 64), band(q.y, 0, 1.0 / 64)));
}
float3 wallOf(float2 st)
{
    float3 c = over(hex(0xF2F2F3), hex(0x232324), 0.30 * saturate(1 - st.y / 0.258));
    c = over(c, hex(0x232324), 0.22 * saturate((st.y - 0.863) / 0.137));
    c = over(c, hex(0x555558), 0.35 * band(st.x, 0, 1.0 / 64));
    return over(c, hex(0x76767A), span(st.y, -1, 0.035));
}
float lampAt(float2 st)
{
    return band(st.x, 0.125, 0.875) * band(st.y, 0.47, 0.53);
}
float3 ceilingOf(float2 st)
{
    float3 c = over(hex(0xF4F4F5), hex(0x8C8C8F), 0.45 * max(band(st.x * 4, 0, 1.0 / 64), band(st.y * 4, 0, 1.0 / 64)));
    return over(c, float3(1), lampAt(st));
}
/// A lamp and the light round it.
float3 lampOf(float2 st)
{
    float2 q = frac(st) - 0.5, d = max(abs(q) - float2(0.375, 0.03), 0);
    float glow = 0.6 * exp(-dot(d, d) * 900) + 0.25 * exp(-dot(d, d) * 220);
    return lerp(linear(hex(0xFFFAF0)) * glow, linear(hex(0xFFFDF8)), lampAt(st));
}
float3 bedOf(float2 st)
{
    float fine = 1 - saturate(length(fwidth(st)) * 60 - 0.3);
    float2 q = st * 40;
    float stones = dice(floor(q)) * 0.5 + dice(floor(q * 2.3 + 0.5)) * 0.5;
    return over(hex(0xC7C7C9), hex(0x39393B), lerp(0.16, 0.05 + 0.26 * stones, fine));
}
/// A shop front, 2 m wide: glass under a fascia; a room has a door.
float3 frontOf(float2 st, bool isRoom)
{
    float3 c = over(hex(0xEEEEF0), hex(0x545457), span(st.y, -1, 0.05));
    float glass = span(st.y, 0.05, 0.72);
    if (!isRoom)
    {
        float k = saturate((st.y - 0.05) / 0.67), x = frac(st.x) - lerp(0.156, 0.508, k);
        c = over(c, lerp(hex(0xB2B6BC), hex(0xE1E3E7), k), glass);
        c = over(c, float3(1), 0.28 * glass * span(x, 0, 0.273));
        c = over(c, hex(0x35383D), max(glass * band(st.x, 0, 0.031), span(st.y, 0.72, 0.75)));
    }
    else
    {
        c = over(c, hex(0xDBDBDE), span(st.y, 0.05, 0.75) * band(st.x, 0.023, 0.977));
        c = over(c, hex(0x555558), 0.35 * span(st.y, 0.05, 0.75) * band(st.x, 0, 1.0 / 128));
    }
    c = over(c, hex(0x7C7C80), span(st.y, 0.75, 0.88));
    c = over(c, float3(1), 0.75 * span(st.y, 0.81, 0.818));
    return over(c, hex(0x232324), 0.28 * saturate(1 - st.y / 0.16));
}
float3 windowOf(float2 st, bool isRoom)
{
    float3 c = lerp(linear(hex(0x626266)), linear(hex(0x353538)), saturate((st.y - 0.05) / 0.67));
    c *= isRoom ? 0 : span(st.y, 0.05, 0.72) * band(st.x, 0.031, 1);
    return lerp(c, linear(hex(0x2A2A2A)), span(st.y, 0.75, 0.88));
}

[shader("fragment")]
float4 viewerFragment(Seen p) : SV_Target
{
    int k = kind();
    // (what a face is made of is worked out before anything is left out: neighbours have to be asked)
    float2 st = p.uv;
    float3 made = float3(1), glow = float3(0);
    if (k == FLOOR) made = floorOf(st);
    else if (k == WALL) made = wallOf(st);
    else if (k == BED) made = bedOf(st);
    else if (k == CEILING) { made = ceilingOf(st); glow = lampOf(st) * 1.1; }
    else if (k == FRONT || k == ROOM) { made = frontOf(st, k == ROOM); glow = windowOf(st, k == ROOM) * 0.9; }
    // (`uv.y` goes from 0 to 1 over what has a line on its edge: see `Mesh::rim`)
    float once = length(float2(ddx(st.y), ddy(st.y))) * least() * light.tops.z;
    if (isAway(p.at, p.height) || k == BODY && p.colour.a < 0.5 && once > 1) discard;
    float3 n = normalize(p.normal.xyz);
    bool isBack = dot(n, eye() - p.at) < 0;
    // (the ceiling of the floor below is not seen from the street; the case is seen from inside only, so that it rims the line)
    if (k == CEILING && isBack || k == CASE && !isBack) discard;
    if (k == PLAIN || k == CASE || k == WAY && isInside()) return finished(p.at, p.colour.rgb, 1);
    float3 light = lit(isBack ? -n : n);
    if (values.own.y > 0) light = min(light + values.own.y, 1);
    float3 c = p.colour.rgb * light;
    if (k > BODY && k <= ROOM) c = c * linear(made) + glow;
    if (isBack && p.normal.w > 0.5 && !isInside()) c = linear(hex(isDark() ? 0x080808 : 0x555555));
    return finished(p.at, c, 1);
}

/// What one sees through: panes, what lies flat on something, and the signs of people.
[shader("fragment")]
float4 paneFragment(Seen p) : SV_Target
{
    if (isAway(p.at, p.height)) discard;
    float alpha = p.colour.a * values.own.z;
    if (kind() == FLAT) return finished(p.at, p.colour.rgb, alpha);
    float3 n = normalize(p.normal.xyz);
    bool isBack = dot(n, eye() - p.at) < 0;
    // (from inside a lift its glass is not seen)
    if (isBack && isInside()) discard;
    return finished(p.at, p.colour.rgb * lit(isBack ? -n : n), alpha);
}
[shader("fragment")]
float4 lineFragment(Line p) : SV_Target
{
    if (isAway(p.at, p.height)) discard;
    float edge = saturate(p.aside.z + 0.5 - abs(p.aside.x / p.aside.y));
    float4 c = finished(p.at, p.colour.rgb, p.colour.a * values.own.z * edge);
    float wide = p.face.w / p.aside.y;
    return c + finished(p.at, p.face.rgb, goesOver(wide) * sqrt(saturate(wide)) * values.own.z * edge) * (1 - c.a);
}

/// A vehicle as a picture of light: brighter at its rims, with lines that run down it. What is on its skin (windows, doors) is
/// a face of its own over it. The height the cut goes by is a metre over its foot.
[shader("fragment")]
float4 trainFragment(Seen p) : SV_Target
{
    if (!isInside() && p.height > values.heights.x) discard;
    float3 toEye = eye() - p.at;
    float facing = dot(normalize(p.normal.xyz), normalize(toEye)), rim = (1 - abs(facing)) * (1 - abs(facing));
    float h = p.at.y - p.height + 1, clock = values.heights.z, strength = values.own.z;
    float scan = 0.6 + 0.4 * sin(h * 10 - clock * 2.6), sweep = smoothstep(0.92, 1.0, frac(h * 0.22 - clock * 0.35));
    float alpha;
    float3 c;
    if (p.normal.w > 0.5)
    {
        alpha = saturate(0.85 * p.colour.a * (facing > 0 ? 1 : 0.28) * strength);
        c = p.colour.rgb;
    }
    else
    {
        alpha = saturate(strength * p.colour.a * (((isDark() ? 0.08 : 0.26) + 0.7 * rim) * scan + 0.35 * sweep));
        c = p.colour.rgb * (0.75 + 0.7 * rim) + sweep * 0.35;
    }
    if (isInside()) alpha *= 1 - smoothstep(16, 110, length(toEye));
    // (in the dark light comes to what is behind it, by day it covers that)
    return float4(shown(saturate(c)) * alpha, isDark() ? 0 : alpha);
}
