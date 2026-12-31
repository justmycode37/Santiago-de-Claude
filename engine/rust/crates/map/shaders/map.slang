// The ground (areas and lines of a tile, in one draw) and the signs on it (letters and icons, in one draw).
import table;

struct Frame
{
    /// Points of the picture.
    float2 size;
    /// How strongly the relief is shaded.
    float relief;
    float pad;
    /// Pixels of the sprite and of the letters.
    float2 sprite;
    float2 letters;
    /// The relief's shadow, light and steep ground.
    float4 shadow;
    float4 light;
    float4 steep;
};

struct Tile
{
    float4x4 clip;
    /// The part of the tile that is drawn, in its own units: x0, y0, x1, y1.
    float4 part;
    /// Points one unit of the tile takes in the middle of the picture.
    float points;
    /// Pixels a point, and the distance from the eye to the middle as `w` of the clip space has it.
    float ratio;
    float middle;
};

[[vk::binding(0, 0)]] ConstantBuffer<Frame> frame;
[[vk::binding(1, 0)]] Texture2D<float4> looks;
[[vk::binding(2, 0)]] Texture2D<float4> sprite;
[[vk::binding(3, 0)]] Texture2D<float4> letters;
[[vk::binding(4, 0)]] SamplerState smooth;
[[vk::binding(5, 0)]] Texture2D<float4> art;
/// Pixels of its side (art.rs, `SIDE`).
static const float ART = 2048;
[[vk::binding(0, 1)]] ConstantBuffer<Tile> tile;

// ---------- The ground ----------

struct GroundVertex
{
    /// Units of the tile.
    [[vk::location(0)]] int2 place : PLACE;
    /// Which way a line goes out from there, in half widths; 0 for an area.
    [[vk::location(1)]] float2 out : OUT;
    /// The same across the line (y) and along it (x), whose length says how far out a pixel is.
    [[vk::location(2)]] float2 across : ACROSS;
    /// Its look, and units of the tile along the line (`AREA`: it is an area).
    [[vk::location(3)]] uint2 look : LOOK;
};

struct GroundPixel
{
    float4 position : SV_Position;
    [[vk::location(0)]] float2 place;
    /// Points from the middle of the line.
    [[vk::location(1)]] float2 across;
    [[vk::location(2)]] float along;
    [[vk::location(3)]] nointerpolation float4 colour;
    /// Half of the width in points, below 0 for an area; the soft edge; whether a pattern is laid.
    [[vk::location(4)]] nointerpolation float4 shape;
    [[vk::location(5)]] nointerpolation float4 dash;
    [[vk::location(6)]] nointerpolation float4 pattern;
};

/// Snorm16 holds -1…1; a corner goes out up to so many half widths.
static const float FARTHEST = 4;
static const uint AREA = 0xffff;

[shader("vertex")]
GroundPixel groundVertex(GroundVertex v)
{
    Look look = readLook(looks, v.look.x);
    GroundPixel o;
    float2 place = float2(v.place), out = v.out * FARTHEST, across = v.across * FARTHEST;
    bool isLine = v.look.y != AREA;
    float half = look.width * 0.5;
    o.shape = float4(isLine ? half : -1, look.blur, look.patterned, 0);
    if (isLine)
    {
        // (half a pixel more, for the edge: more points further away, where a point is smaller)
        float4 at = mul(tile.clip, float4(place, 0, 1));
        float edge = 0.5 / tile.ratio * max(1, at.w / tile.middle);
        float wide = half + edge;
        // The offset moves along the line's own normal, which `across.y` gives the side of.
        float side = across.y < 0 ? -1 : 1;
        place += (out * wide + out * side * look.offset) / tile.points;
        across *= wide;
    }
    o.place = place;
    o.across = across;
    o.along = float(v.look.y) * tile.points;
    o.colour = look.colour;
    o.dash = look.dash;
    o.pattern = look.pattern;
    o.position = mul(tile.clip, float4(place, 0, 1));
    // What is not seen takes no pixels.
    if (look.colour.a <= 0 || (isLine && look.width <= 0)) o.position = float4(2, 2, 2, 1);
    return o;
}

[shader("fragment")]
float4 groundFragment(GroundPixel p) : SV_Target
{
    // (everything that takes a derivative, before the first pixel may go)
    float far = length(p.across), pixel = max(fwidth(far), 1e-5), step = max(fwidth(p.along), 1e-5);
    if (any(p.place < tile.part.xy) || any(p.place >= tile.part.zw)) discard;
    float4 colour = p.colour;
    if (p.shape.x >= 0)
    {
        float share = saturate((p.shape.x + pixel * 0.5 - far) / (p.shape.y + pixel));
        float whole = p.dash.x + p.dash.y + p.dash.z + p.dash.w;
        if (whole > 0)
        {
            float at = p.along - floor(p.along / whole) * whole;
            // How far inside a drawn part it is, points; both parts of the dash, and the first again after the last.
            float second = p.dash.x + p.dash.y;
            float in0 = min(at, p.dash.x - at), in1 = min(at - second, second + p.dash.z - at), in2 = at - whole;
            share *= saturate(max(in0, max(in1, in2)) / step + 0.5);
        }
        colour *= share;
    }
    else if (p.shape.z > 0)
    {
        // (a tile's side is a whole number of every pattern we have, so they meet at its edges)
        float2 at = p.place * tile.points * p.shape.z / p.pattern.zw;
        float2 cell = (at - floor(at)) * p.pattern.zw;
        // (half a pixel off the edge: beside it lies another picture)
        float2 uv = p.pattern.xy + clamp(cell, 0.5, p.pattern.zw - 0.5);
        colour = sprite.SampleLevel(smooth, uv / frame.sprite, 0) * p.colour.a;
    }
    return colour;
}

// ---------- The signs ----------

struct SignVertex
{
    /// The middle of the quad, points from the top left; half of its size; how it is turned.
    [[vk::location(0)]] float2 middle : MIDDLE;
    [[vk::location(1)]] float2 half : HALF;
    [[vk::location(2)]] float2 turn : TURN;
    /// Pixels in the letters or the sprite: x, y, width, height.
    [[vk::location(3)]] uint4 picture : PICTURE;
    /// Not premultiplied.
    [[vk::location(4)]] float4 colour : COLOUR;
    /// Where the edge of the letter is in its distances, how soft it is; -1: a picture of the sprite as it is; -2: a plain triangle and -3: a
    /// parallelogram with a picture of the app's (art.rs), whose first corners are `middle`, `half` and `turn`.
    [[vk::location(5)]] float2 edge : EDGE;
};

struct SignPixel
{
    float4 position : SV_Position;
    [[vk::location(0)]] float2 uv;
    [[vk::location(1)]] nointerpolation float4 colour;
    [[vk::location(2)]] nointerpolation float2 edge;
};

[shader("vertex")]
SignPixel signVertex(SignVertex s, uint corner : SV_VertexID)
{
    float2 c = float2(float(corner & 1u), float(corner >> 1u));
    float2 at = (c * 2 - 1) * s.half;
    at = s.middle + float2(at.x * s.turn.x - at.y * s.turn.y, at.x * s.turn.y + at.y * s.turn.x);
    // Solid app triangles share this strip so text and artwork keep their order.
    if (s.edge.x <= -2) at = corner == 0 ? s.middle : (corner == 1 ? s.half : s.turn);
    if (s.edge.x == -3 && corner == 3) at = s.half + s.turn - s.middle;
    SignPixel o;
    o.position = float4(at.x / frame.size.x * 2 - 1, 1 - at.y / frame.size.y * 2, 0, 1);
    float2 sheet = s.edge.x == -3 ? float2(ART) : (s.edge.x < 0 ? frame.sprite : frame.letters);
    o.uv = (float2(s.picture.xy) + c * float2(s.picture.zw)) / sheet;
    o.colour = s.colour;
    o.edge = s.edge;
    return o;
}

[shader("fragment")]
float4 signFragment(SignPixel p) : SV_Target
{
    if (p.edge.x == -2) return float4(p.colour.rgb * p.colour.a, p.colour.a);
    if (p.edge.x == -3) return art.SampleLevel(smooth, p.uv, 0) * p.colour.a;
    float4 picture = sprite.SampleLevel(smooth, p.uv, 0);
    float far = letters.SampleLevel(smooth, p.uv, 0).r;
    if (p.edge.x < 0) return picture * p.colour.a;
    float share = smoothstep(p.edge.x - p.edge.y, p.edge.x + p.edge.y, far) * p.colour.a;
    return float4(p.colour.rgb * share, share);
}

// ---------- Aerial pictures ----------
[[vk::binding(1, 1)]] Texture2D<float4> photo;

struct PhotoVertex {
    [[vk::location(0)]] float4 place : PLACE;
    [[vk::location(1)]] float2 uv : UV;
};
struct PhotoPixel {
    float4 position : SV_Position;
    [[vk::location(0)]] float2 uv;
};

[shader("vertex")]
PhotoPixel photoVertex(PhotoVertex v) {
    PhotoPixel p;
    p.position = v.place;
    p.uv = v.uv;
    return p;
}

[shader("fragment")]
float4 photoFragment(PhotoPixel p) : SV_Target {
    return photo.SampleLevel(smooth, p.uv, 0);
}

// ---------- The land ----------
// Tilted over land with heights, the ground is first drawn flat into a picture of each of its cells, with the relief
// between its areas and its lines, and the pictures are laid over the cells' meshes (land.slang).
[[vk::binding(0, 2)]] Texture2D<float4> laid;
[[vk::binding(1, 2)]] SamplerState slanted;

struct ShadePixel {
    float4 position : SV_Position;
    [[vk::location(0)]] float2 uv;
};

[shader("vertex")]
ShadePixel shadeVertex(uint corner : SV_VertexID) {
    float2 c = float2(float(corner & 1u), float(corner >> 1u));
    ShadePixel p;
    p.position = float4(c.x * 2 - 1, 1 - c.y * 2, 0, 1);
    p.uv = lerp(tile.part.xy, tile.part.zw, c);
    return p;
}

static const float PI = 3.14159265;
/// Where the light comes from, clockwise from the north.
static const float LIGHT = 335.0 / 180.0 * PI;

/// The relief as MapLibre shades it, `laid` being the slopes (src/land.rs).
[shader("fragment")]
float4 shadeFragment(ShadePixel p) : SV_Target {
    float2 rises = (laid.SampleLevel(slanted, p.uv, 0).rg - 0.5) * 8;
    float slope = atan(1.25 * length(rises));
    float aspect = rises.x != 0 ? atan2(rises.y, -rises.x) : PI / 2 * (rises.y > 0 ? 1 : -1);
    float much = frame.relief, all = saturate(much * 2);
    float base = 1.875 - much * 1.75;
    float leans = abs(much - 0.5) < 0.001 ? slope : (pow(base, slope) - 1) / (pow(base, PI / 2) - 1) * PI / 2;
    float4 steep = (1 - cos(leans)) * frame.steep * all;
    float turned = (aspect + LIGHT + PI) / PI + 0.5;
    float faces = abs(turned - floor(turned / 2) * 2 - 1);
    float4 shade = lerp(frame.shadow, frame.light, faces) * sin(leans) * all;
    return steep * (1 - shade.a) + shade;
}

/// Where the land is left out (src/cut.rs): the picture keeps its colours, which a floor down there may go on in, and covers
/// nothing.
[shader("vertex")]
float4 holeVertex([[vk::location(0)]] float2 place : PLACE) : SV_Position {
    return float4(place, 0, 1);
}
[shader("fragment")]
float4 holeFragment() : SV_Target {
    return float4(0);
}
