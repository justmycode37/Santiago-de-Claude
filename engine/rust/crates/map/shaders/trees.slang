// swisstopo's trees (src/trees.rs): a few forms, drawn many times. Each is a soft figure as if of clay, with a soft shade round
// its foot; far away it is a lid that always looks at the eye.
import world;

/// Every form of a fineness, one after the other: the place (east, north, up; whether it is trunk) in halves, and the way up.
struct Shapes { uint4 points[1024]; };
[[vk::binding(0, 1)]] ConstantBuffer<Shapes> shapes;

/// As crates/scenery has it (`tree::Stand`, `tree_shape`).
static const uint FIRS = 4, BUSHES = 6;
static const float LID = 12, TURN = 6.28318;
static const float HIGH = 4.2, LOW = 0.42, TIP_FROM = (1 - 0.27) / (HIGH - 0.27 - LOW);
/// How far the drawn land may be off for each metre from the eye, and at most.
static const float SLACK = 0.0025, SLACKEST = 3;

struct Tree
{
    /// Hundredths of a metre round the middle of its square.
    [[vk::location(1)]] int2 at : AT;
    /// Fourteenths of a metre above the sea, and hundredths of one from there up.
    [[vk::location(2)]] uint2 up : UP;
    /// Sixteenths of a metre for half the crown; the form, its turn, and by chance from how near it is seen.
    [[vk::location(3)]] uint4 shape : SHAPE;
    /// The ground's in a picture from the air; and whether it may not be drawn any wider.
    [[vk::location(4)]] float4 colour : COLOUR;
    /// The way up of the land, and how much deeper than that the foot is, eighths of a metre.
    [[vk::location(5)]] float4 lean : LEAN;
};
struct Standing { float3 foot; float height, broad, away, grown; };

/// `place.own`: points of a form, how much of it has come in, 1 / how far there is shade, how far there are trees.
Standing standing(Tree t)
{
    Standing s;
    s.foot = float3(float2(t.at) / 100, float(t.up.x) / 14);
    s.away = distance(s.foot, place.eye);
    float far = s.away / place.own.w;
    // (seen from 0.3 to all of the way, by chance; and there it grows over a tenth of it)
    float g = saturate((0.3 + 0.7 * float(t.shape.w) / 255 - far) * 10);
    s.grown = g * g * (3 - 2 * g) * place.own.y;
    // (no two are alike: the heights are measured, so they differ less than the crowns, and those only get smaller, or one
    // would grow into a house)
    float2 own = frac(float2(t.shape.wz) * float2(0.137, 0.219));
    s.height = float(t.up.y) / 100 * s.grown * (0.96 + 0.08 * own.x) * place.lift;
    // (where only some of them are left the crowns are wider: a wood stays closed)
    float wider = t.colour.w > 0 ? 1.0 : min(1.5, rsqrt(max(0.3, 1 - max(0.0, far - 0.3) / 0.7)));
    s.broad = float(t.shape.x) / 16 * s.grown * (0.84 + 0.16 * own.y) * wider;
    // (from afar the land is drawn coarser: the foot goes that much deeper, so that nothing hovers)
    s.foot.z -= min(SLACKEST, s.away * SLACK);
    return s;
}

/// One soft, matte tone. - z: 0 its foot … 1 its tip
float3 tone(Tree t, float z)
{
    float third = frac(float(t.shape.z) * 0.37);
    float3 plain = light.kind.x > 0 ? float3(0.215, 0.235, 0.215) : float3(0.862, 0.888, 0.848);
    float3 colour = light.kind.y > 0 ? t.colour.rgb * (0.96 + 0.12 * third) + 0.03 : plain * (0.98 + 0.04 * third);
    return colour * lerp(0.94, 1.0, smoothstep(0.0, 0.6, z));
}

struct Leaf
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    [[vk::location(1)]] float3 up;
    [[vk::location(2)]] float3 colour;
    [[vk::location(3)]] float far;
};
Leaf leaf(float3 at, float3 up, float3 colour, bool isThere)
{
    Pixel p = stand(at, 0);
    Leaf l;
    l.position = isThere ? p.position : float4(2, 2, 2, 1);
    l.at = at;
    l.up = up;
    l.colour = colour;
    l.far = p.far;
    return l;
}

[shader("vertex")]
Leaf treeVertex([[vk::location(0)]] uint2 corner : CORNER, Tree t)
{
    Standing s = standing(t);
    uint4 packed = shapes.points[t.shape.y * uint(place.own.x) + corner.x];
    float2 across = unpackSnorm2x16ToFloat(packed.x) * 2, up = unpackSnorm2x16ToFloat(packed.y) * 2;
    float2 sideways = unpackSnorm2x16ToFloat(packed.z);
    float upwards = unpackSnorm2x16ToFloat(packed.w).x;
    float a = float(t.shape.z) / 256 * TURN, c = cos(a), d = sin(a);
    float2x2 turn = float2x2(c, -d, d, c);
    float3 at = s.foot + float3(mul(turn, across) * s.broad, up.x * s.height);
    float3 way = float3(mul(turn, sideways) / max(0.01, s.broad), upwards / max(0.01, s.height));
    return leaf(at, normalize(way), tone(t, up.x) * (up.y > 0 ? 0.93 : 1.0), s.grown > 0);
}

/// The half of the crown that one sees. It reaches the ground, for the trunk is too small to be seen.
[shader("vertex")]
Leaf treeFarVertex([[vk::location(0)]] uint2 corner : CORNER, Tree t)
{
    Standing s = standing(t);
    bool isBush = t.shape.y >= BUSHES, isFir = t.shape.y >= FIRS && !isBush;
    float mid = s.height * (isBush ? 1.0 : 0.5), from = isBush || isFir ? 0.0 : 0.08;
    float3 size = max(0.01, float3(s.broad, s.broad, mid * (1 - from)));
    float3 middle = s.foot + float3(0, 0, isBush ? 0.0 : mid * (1 + from));
    // (the rounded cone: where its two balls are round, its outline is found; the upper one is a little larger, or so few
    // points would make a spike of it)
    if (isFir) size.z = max(0.01, 2 * mid / HIGH);
    float3 look = normalize((place.eye - middle) / size);
    float3 side = normalize(cross(look, abs(look.z) < 0.9 ? float3(0, 0, 1) : float3(1, 0, 0))), top = cross(side, look);
    float a = float(corner.x) / LID * TURN;
    float3 q = corner.x == 0 ? look : side * cos(a) + top * sin(a), up = normalize(q / size);
    float z = q.z * 0.5 + 0.5;
    if (isFir)
    {
        bool isTip = q.z > TIP_FROM;
        float ball = isTip ? 0.35 : 1.0;
        z = isTip ? 1 - (1 - q.z) * ball / HIGH : (LOW + q.z * ball * (q.z < 0 ? 0.5 : 1)) / HIGH;
        q = float3(q.xy * ball, (z * 2 - 1) * HIGH / 2);
    }
    return leaf(middle + q * size, up, tone(t, z), s.grown > 0);
}

Pixel pixel(Leaf l)
{
    Pixel p;
    p.position = l.position;
    p.at = l.at;
    p.height = 0;
    p.far = l.far;
    return p;
}

/// Light from above, a little from the sun's side, a gentle darker underside.
[shader("fragment")]
float4 treeFragment(Leaf l) : SV_Target
{
    Pixel p = pixel(l);
    if (isOut(p)) discard;
    float3 up = normalize(l.up);
    float sun = dot(up, light.sun.xyz) * 0.5 + 0.5, isDark = light.kind.x * (1 - light.kind.y);
    float much = lerp(0.79, 0.72, isDark) + lerp(0.17, 0.24, isDark) * (up.z * 0.5 + 0.5) + 0.08 * sun * sun;
    return hazed(p, l.colour * much);
}

[shader("fragment")]
float4 treeDistance(Leaf l) : SV_Target
{
    Pixel p = pixel(l);
    if (isOut(p)) discard;
    return distance(p);
}

struct Shade
{
    float4 position : SV_Position;
    [[vk::location(0)]] float2 at;
    [[vk::location(1)]] float much;
    [[vk::location(2)]] float3 ground;
};

/// The soft shade on the ground under a tree: it is what makes it stand.
[shader("vertex")]
Shade treeShadeVertex([[vk::location(0)]] uint2 corner : CORNER, Tree t)
{
    Standing s = standing(t);
    float a = float(corner.x) / 8 * TURN;
    Shade o;
    o.at = corner.x == 0 ? float2(0, 0) : float2(cos(a), sin(a)) * 1.08;
    float most = light.kind.y > 0 ? 0.16 : light.kind.x > 0 ? 0.42 : 0.24;
    o.much = s.grown * most * place.lift * (1 - smoothstep(0.6, 1.0, s.away * place.own.z));
    float2 lean = t.lean.xy;
    float steep = rsqrt(max(0.15, 1 - dot(lean, lean)));
    float2 q = o.at * s.broad * 1.3;
    // (the land in the tree's own middle: the foot is taken from the lower side)
    float sunk = min(SLACKEST, s.away * SLACK);
    float3 at = s.foot + float3(q, t.lean.z * 127 / 8 + sunk - dot(lean, q) * steep);
    // (away from the trunk it is a little nearer to the eye, or the land it lies on would hide it; at the trunk it would climb it)
    float nearer = 0.2 + 1.5 * sunk + (corner.x == 0 ? 0.0 : 0.5 * s.away / max(1.0, max(place.eye.z - s.foot.z, s.away / 4)));
    at = lerp(at, place.eye, min(0.08, nearer / max(1.0, s.away)));
    o.ground = at;
    o.position = o.much > 0 ? stand(at, 0).position : float4(2, 2, 2, 1);
    return o;
}

[shader("fragment")]
float4 treeShadeFragment(Shade s) : SV_Target
{
    Pixel p;
    p.position = s.position;
    p.at = s.ground;
    p.height = p.far = 0;
    if (isOut(p)) discard;
    float r = saturate(1 - dot(s.at, s.at));
    return float4(0, 0, 0, s.much * r * r);
}
