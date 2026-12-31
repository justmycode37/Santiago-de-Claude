// The bodies of vehicles (src/vehicles/solid.rs): their own shapes, their pictures on a box from further away, plain boxes for
// those that have neither, the soft shade under them, and what lets those that are hidden be seen.
import world;

/// A part of a vehicle. Its floor is told by its middle at its rear and at its front, metres round the place and above the sea.
struct Part
{
    /// ... and how wide it is.
    [[vk::location(0)]] float4 rear : REAR;
    /// ... and how high.
    [[vk::location(1)]] float4 front : FRONT;
    /// Its line's colour, and how much of it is there.
    [[vk::location(2)]] float4 colour : COLOUR;
    [[vk::location(3)]] uint flags : FLAGS;
    /// Metres to the next part it is joined to, and how much of it has this shape: below 0 it has what another shape leaves.
    [[vk::location(4)]] float2 more : MORE;
    /// Metres from its rear, below 0: none.
    [[vk::location(5)]] float4 doors : DOORS;
};
static const uint CAB_FRONT = 1, CAB_REAR = 2, DISC = 4, TURNED = 32, JOINT = 64, TAIL = 128, DARK = 256, HANGS = 512;

/// What all cars of a kind share. A plain shape has none of it.
struct Car
{
    /// Where its faces are in its page: left, top, right, bottom.
    float4 side, left, front, rear, roof;
    /// Length, width, height, and how high its floor is.
    float4 size;
    /// The axles some of it turns about to stay level: metres before its middle.
    float4 turns;
    /// How far its front leans back, and how high those axles are.
    float4 more;
};
[[vk::binding(0, 1)]] ConstantBuffer<Car> car;
[[vk::binding(1, 1)]] Texture2D page;
[[vk::binding(2, 1)]] SamplerState paints;

/// How a part lies: along it, to its left, and up from its floor.
struct Way
{
    float3 along, left, up;
    float length;
};
Way wayOf(Part c)
{
    Way w;
    float3 to = c.front.xyz - c.rear.xyz;
    w.length = max(length(to), 0.01);
    w.along = to / w.length;
    w.left = normalize(float3(-w.along.y, w.along.x, 0) + float3(1e-6, 0, 0));
    w.up = cross(w.along, w.left);
    return w;
}

/// The land it stands on is drawn a little off: it counts as nearer to the eye by so many metres, more where one looks along
/// the ground.
float4 clipOf(float3 at, uint flags)
{
    float4 p = mul(place.clip, float4(at, 1));
    float3 to = place.eye - at;
    float far = max(length(to), 0.01), by = (flags & HANGS) != 0 ? 0 : 1.2;
    by = min(min(by * far / max(to.z, 0.02 * far), 4 * by), 0.5 * far);
    float4 q = mul(place.clip, float4(at + to / far * by, 1));
    if (p.w > 0 && q.w > 0) p.z = q.z / q.w * p.w;
    return p;
}

/// What is only partly there covers some of a pixel's samples; between that and one more a pattern of pixels decides.
float pattern(float2 at)
{
    static const float m[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
    uint2 p = uint2(at) & 3;
    return (m[p.x + p.y * 4] + 0.5) / 16;
}
/// Where another shape is in its place.
bool isOther(float share, float2 at)
{
    return share >= 0 ? pattern(at) > share : pattern(at) <= -share;
}
float samplesOf(float there, float2 at)
{
    return min(floor(there * 4 + pattern(at)), 4) / 4;
}

/// Paint in the map's light: colours a little calmer than they are, matte like clay, and panes that have some of the sky in
/// them, in the dark some of the light behind them.
float3 painted(float3 c, float glass, float3 n, float3 at, float open, bool dark)
{
    c = lerp(float3(dot(c, float3(0.3, 0.59, 0.11))), c, 0.88);
    c = dark ? c * 0.86 + 0.02 : c * 0.96 + 0.03;
    float lit = 0.5 + 0.5 * dot(n, light.sun.xyz), edge = 1 - saturate(dot(n, normalize(place.eye - at)));
    float3 paint = c * (1 - light.sun.w * (1 - lit)) * (0.45 + 0.55 * open) + (dark ? 0.05 : 0.04) * saturate(n.z);
    float3 pane = dark ? lerp(c, float3(0.62, 0.53, 0.38), 0.42)
                       : lerp(c, float3(0.914, 0.937, 0.953), 0.10 + 0.5 * edge * edge * edge);
    return lerp(paint, pane, glass);
}
/// In a page paint has 1 and glass a half, or a browser would make the paint black.
float glassOf(float alpha) { return saturate(2 - 2 * alpha); }

float4 shown(float3 colour, float3 at, float there, float2 pixel)
{
    Pixel p;
    p.position = float4(0);
    p.at = at;
    p.height = 0;
    p.far = 1;
    return float4(hazed(p, colour).rgb, samplesOf(there, pixel));
}
float4 awayOf(float w)
{
    Pixel p;
    p.position = float4(0);
    p.at = float3(0);
    p.height = 0;
    p.far = w;
    return distance(p);
}

// ---- A car's own shape ------------------------------------------------------------------------------------------------
struct Corner
{
    /// Millimetres to the front, to the left and above the rail. Then what it is of (0 painted, 1 one colour, 2 a lamp ahead, 3 one
    /// behind) and, times 256, how open to the sky it is.
    [[vk::location(6)]] int4 at : AT;
    /// The way it looks, and which axle it turns about, if any.
    [[vk::location(7)]] int4 normal : LOOKS;
    /// Its place in the page; or its colour.
    [[vk::location(8)]] uint2 paint : PAINT;
};
struct Shaped
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    [[vk::location(1)]] float3 normal;
    [[vk::location(2)]] float2 uv;
    [[vk::location(3)]] float open;
    /// Its colour, and 0 where that is in the page, 1 where it is this, 2 where it shines by itself.
    [[vk::location(4)]] nointerpolation float4 plain;
    [[vk::location(5)]] nointerpolation float2 share;
    [[vk::location(6)]] nointerpolation uint flags;
};

[shader("vertex")]
Shaped modelVertex(Part c, Corner q)
{
    Way w = wayOf(c);
    float turn = (c.flags & TURNED) != 0 ? -1 : 1;
    // (as long as the stretch of the way it lies on; wider than it is only from further away)
    float3 by = float3(turn * w.length / car.size.x, turn * c.rear.w / car.size.y, c.front.w / car.size.z);
    float3 at = float3(q.at.xyz) / 1000 * by, n = float3(q.normal.xyz) / 127 * float3(turn, turn, 1);
    float3 from = (c.rear.xyz + c.front.xyz) / 2;
    if (q.normal.w > 0)
    {
        // (it stays level: from its axle on there is no slope)
        float2 axle = float2(car.turns[(q.normal.w - 1) & 3] * by.x, car.more.y * by.z);
        from += w.along * axle.x + w.up * axle.y;
        at -= float3(axle.x, 0, axle.y);
        w.up = float3(0, 0, 1);
        w.along = cross(w.left, w.up);
    }
    Shaped o;
    o.at = from + w.along * at.x + w.left * at.y + w.up * at.z;
    o.normal = w.along * n.x + w.left * n.y + w.up * n.z;
    o.uv = float2(q.paint) / 65535;
    uint what = uint(q.at.w) & 255;
    o.open = float((uint(q.at.w) >> 8) & 255) / 255;
    o.plain = float4(float3(q.paint.x & 255, q.paint.x >> 8, q.paint.y & 255) / 255, min(what, 2));
    if (what >= 2)
    {
        // (white ahead and red behind; dark where the vehicle goes on)
        bool isAhead = (what == 2) == (turn > 0), isLit = (c.flags & (isAhead ? CAB_FRONT : TAIL)) != 0;
        o.plain.rgb = !isLit ? float3(0.32, 0.33, 0.34) : isAhead ? float3(1, 0.98, 0.90) : float3(0.86, 0.09, 0.07);
    }
    o.share = float2(c.more.y, c.colour.a);
    o.flags = c.flags;
    o.position = clipOf(o.at, c.flags);
    return o;
}
[shader("fragment")]
float4 modelFragment(Shaped p) : SV_Target
{
    // (asked for everywhere, or its size on the screen would not be known at the edges)
    float4 t = page.Sample(paints, p.uv);
    if (isOther(p.share.x, p.position.xy)) discard;
    bool isPage = p.plain.w < 0.5;
    float3 c = p.plain.rgb;
    if (p.plain.w < 1.5)
        c = painted(isPage ? t.rgb : c, isPage ? glassOf(t.a) : 0, normalize(p.normal), p.at, p.open, (p.flags & DARK) != 0);
    return shown(c, p.at, p.share.y, p.position.xy);
}
[shader("fragment")]
float4 modelDistance(Shaped p) : SV_Target
{
    if (isOther(p.share.x, p.position.xy) || p.share.y < 0.5) discard;
    return awayOf(1 / p.position.w);
}

// ---- A box ------------------------------------------------------------------------------------------------------------
/// Corners of its outline seen from above (src/vehicles/solid.rs has the same number).
static const uint ROUND = 12;
struct Boxed
{
    float4 position : SV_Position;
    [[vk::location(0)]] float3 at;
    [[vk::location(1)]] float3 normal;
    /// Metres from its rear and to its right, how high, 0…1 of it, and how far it looks ahead.
    [[vk::location(2)]] float4 place;
    [[vk::location(3)]] nointerpolation float2 size;
    [[vk::location(4)]] nointerpolation float4 colour;
    [[vk::location(5)]] nointerpolation float4 doors;
    [[vk::location(6)]] nointerpolation uint flags;
    [[vk::location(7)]] nointerpolation float share;
};

/// Its upright edges are round, more so where a cab is, and its roof goes over into its sides: all worked out from the number of
/// the corner.
[shader("vertex")]
Boxed boxVertex(Part c, uint v : SV_VertexID)
{
    Way w = wayOf(c);
    bool isModel = car.size.x > 0;
    float width = c.rear.w, height = c.front.w, link = c.more.x;
    // (a little into the next part, so that nothing opens between them in a bend)
    float whole = w.length + (link > 0 ? link + 0.3 : 0), across = width / 2, bevel = min(0.17 * width, 0.3 * height);
    uint tri = v / 3, k = v % 3, point, ring;
    if (tri < 4 * ROUND)
    {
        uint band = tri / (2 * ROUND), q = tri % (2 * ROUND), side = q / 2;
        uint n = (q & 1) == 1 ? (k == 0 ? 0 : k + 1) : k;
        point = (side + (n == 1 || n == 2 ? 1 : 0)) % ROUND;
        ring = band * 2 + (n >= 2 ? 1 : 0);
    }
    else
    {
        point = k == 0 ? 0 : tri - 4 * ROUND + k;
        ring = 4;
    }
    uint each = ROUND / 4, corner = point / each;
    bool isFront = corner < 2, isCab = (c.flags & (isFront ? CAB_FRONT : CAB_REAR)) != 0;
    float edge = (c.flags & DISC) != 0 ? across : min(isCab ? 0.4 * width : 0.07 * width, min(across, whole / 2));
    float turn = (corner + float(point % each) / (each - 1)) * 1.5707963;
    float2 o = float2(cos(turn), sin(turn)), sign = float2(corner == 0 || corner == 3 ? 1 : -1, isFront ? 1 : -1);
    // (rings: 0 foot, 1 top of the sides, 2 the same with the roof's edge, 3 and 4 the roof)
    bool isRoof = ring >= 3;
    float inward = isRoof ? bevel : 0;
    float2 at = float2(sign.x * (across - edge), isFront ? whole - edge : edge) + o * (edge - min(inward, edge)) -
        sign * max(inward - edge, 0);
    float lean = isModel ? min(car.more.x, 0.3 * w.length) : 0.14 * height;
    if (isCab && ring > 0) at.y -= sign.y * lean * smoothstep(0, 1, abs(o.y));
    float high = ring == 0 ? 0 : isRoof ? height : height - bevel;

    Boxed b;
    b.at = c.rear.xyz + w.along * at.y - w.left * at.x + w.up * high;
    b.normal = isRoof ? w.up : w.along * o.y - w.left * o.x;
    b.place = float4(at.y, at.x, high / height, isRoof ? 0 : o.y);
    b.size = float2(w.length, width);
    b.colour = c.colour;
    b.doors = c.doors;
    b.flags = c.flags;
    b.share = c.more.y;
    b.position = clipOf(b.at, c.flags);
    return b;
}

/// The rubber between two cars, and the bar a cabin hangs on.
float3 rubber(float3 n, bool dark)
{
    return (dark ? float3(0.15, 0.155, 0.16) : float3(0.30, 0.31, 0.32)) *
        (1 - light.sun.w * (0.5 - 0.5 * dot(n, light.sun.xyz)));
}

/// A model from far away: its pictures on the box. `dots`: metres a pixel.
float3 pictured(Boxed p, float3 n, float dots)
{
    bool dark = (p.flags & DARK) != 0;
    if (p.place.x > p.size.x) return rubber(n, dark);
    float turn = (p.flags & TURNED) != 0 ? -1 : 1, ahead = p.place.w * turn;
    // Along it from its own rear, across to its left, and down from the roof: 0…1.
    float3 at = float3(turn * (p.place.x / p.size.x - 0.5) + 0.5, 0.5 - turn * p.place.y / p.size.y,
        (1 - p.place.z) * car.size.z / (car.size.z - car.size.w));
    float2 q;
    float4 r = ahead > 0 ? car.front : car.rear;
    if (n.z > 0.72) { r = car.roof; q = float2(at.x, 1 - at.y); }
    else if (abs(ahead) > 0.7 && r.z > 0) q = float2(ahead > 0 ? at.y : 1 - at.y, at.z);
    else { r = p.place.y * turn > 0 ? car.side : car.left; q = at.xz; }
    // (a little inside the picture: beyond its edge begins another one)
    float2 size, rim = min(float2(1.0 / 1024), (r.zw - r.xy) / 2);
    page.GetDimensions(size.x, size.y);
    float points = dots * (car.side.z - car.side.x) * size.x / car.size.x;
    float4 t = page.SampleLevel(paints, clamp(lerp(r.xy, r.zw, q), r.xy + rim, r.zw - rim), log2(max(points, 1e-3)));
    return painted(t.rgb, glassOf(t.a), n, p.at, 1, dark);
}

[shader("fragment")]
float4 boxFragment(Boxed p) : SV_Target
{
    float dots = sqrt(length(ddx(p.at)) * length(ddy(p.at)));
    float up = fwidth(p.place.z) + 1e-4, on = fwidth(p.place.x) + 1e-3;
    if (isOther(p.share, p.position.xy)) discard;
    float3 n = normalize(p.normal), c = p.colour.rgb;
    if ((p.flags & JOINT) != 0) c = rubber(n, (p.flags & DARK) != 0);
    else if (car.size.x > 0) c = pictured(p, n, dots);
    else
    {
        float roof = smoothstep(0.5, 0.9, n.z), high = p.place.z, along = p.place.x;
        c = lerp(c, float3(1), 0.12 * roof) * (1 - light.sun.w * (0.5 - 0.5 * dot(n, light.sun.xyz)));
        if ((p.flags & DISC) == 0)
        {
            // A band of windows all round, but not where two parts meet.
            float band = smoothstep(0.44 - up, 0.44 + up, high) * (1 - smoothstep(0.76 - up, 0.76 + up, high)) * (1 - roof);
            if ((p.flags & CAB_REAR) == 0) band *= smoothstep(0.7 - on, 0.7 + on, along);
            if ((p.flags & CAB_FRONT) == 0) band *= 1 - smoothstep(p.size.x - 0.7 - on, p.size.x - 0.7 + on, along);
            c = lerp(c, float3(0.08), 0.5 * band);
            for (int k = 0; k < 4; k++)
                if (p.doors[k] >= 0 && p.place.y > 0)
                {
                    float door = (1 - smoothstep(0.65 - on, 0.65 + on, abs(along - p.doors[k]))) *
                        smoothstep(0.08 - up, 0.08 + up, high) * (1 - smoothstep(0.8 - up, 0.8 + up, high));
                    c = lerp(c, float3(0.97), 0.85 * door * (1 - roof));
                }
            // The joint to the next part.
            if ((p.flags & CAB_FRONT) == 0) c *= lerp(1, 0.55, smoothstep(p.size.x - on, p.size.x + on, along));
        }
    }
    return shown(c, p.at, p.colour.a, p.position.xy);
}
[shader("fragment")]
float4 boxDistance(Boxed p) : SV_Target
{
    if (isOther(p.share, p.position.xy) || p.colour.a < 0.5) discard;
    return awayOf(1 / p.position.w);
}

// ---- The soft shade it has under it: it is what makes it stand on the ground --------------------------------------------
struct Shade
{
    float4 position : SV_Position;
    [[vk::location(0)]] float2 at;
    [[vk::location(1)]] nointerpolation float4 size;
};
[shader("vertex")]
Shade shadeVertex(Part c, uint v : SV_VertexID)
{
    Way w = wayOf(c);
    float link = max(c.more.x, 0);
    float2 s = float2((v & 1) == 1 ? 1 : -1, (v & 2) == 2 ? 1 : -1), h = float2((w.length + link) / 2, c.rear.w / 2);
    Shade o;
    o.at = s * (h + 0.7);
    float dark = ((c.flags & DARK) != 0 ? 0.5 : 0.3) * c.colour.a;
    // (nothing on land is as wide as a ship)
    o.size = float4(h, c.rear.w > 4.5 ? 1 : 0, (c.flags & (DISC | HANGS)) != 0 ? 0 : dark);
    float3 at = (c.rear.xyz + c.front.xyz) / 2 + w.along * (o.at.x + link / 2) + w.left * o.at.y + float3(0, 0, 0.06);
    o.position = clipOf(at, c.flags);
    return o;
}
[shader("fragment")]
float4 shadeFragment(Shade p) : SV_Target
{
    float2 at = abs(p.at), h = p.size.xy;
    // A ship's gets narrow towards its bow and its stern.
    if (p.size.z > 0) h.y *= 1 - 0.85 * pow(saturate(at.x / h.x * 1.6 - 0.6), 2);
    return float4(0, 0, 0, (1 - smoothstep(0, 0.95, length(max(at - h + 0.25, 0)))) * p.size.w);
}

// ---- What stands before a vehicle lets it through -----------------------------------------------------------------------
// Wherever something is before the far side of the room a part takes up, some of the pixel's samples get the depth of that far
// side, and no colour. The vehicles are drawn once, all alike, and what of them was hidden comes through in those samples: the
// same vehicle, only paler. The room is larger than need be, which does no harm: only the vehicle is ever seen in it.
struct Mark
{
    float4 position : SV_Position;
    [[vk::location(0)]] nointerpolation float share;
};
[shader("vertex")]
Mark markVertex(Part c, uint v : SV_VertexID)
{
    Way w = wayOf(c);
    // (a strip of 14 corners round all six sides)
    bool isAhead = ((0x287a >> v) & 1) != 0, isRight = ((0x31e3 >> v) & 1) != 0, isTop = ((0x02af >> v) & 1) != 0;
    // (bogies two cars share; pantographs and a bus's poles, a steamer's funnel)
    float along = isAhead ? w.length + max(c.more.x, 0) + 1 : -1, aside = c.rear.w / 2 + 0.3;
    float high = isTop ? c.front.w + (c.rear.w > 4.5 ? 7 : 3) : -0.1;
    Mark o;
    o.share = c.more.y;
    o.position = clipOf(c.rear.xyz + w.along * along - w.left * (isRight ? aside : -aside) + w.up * high, c.flags);
    return o;
}
[shader("fragment")]
float4 markFragment(Mark p) : SV_Target
{
    return float4(0, 0, 0, p.share);
}
