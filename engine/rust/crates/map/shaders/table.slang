// What lies in a texture because the common feature set has no storage buffers (docs/map-engine.md, "Limits").
// Nothing else in the shaders knows how a row is packed; src/look.rs writes the same rows.
module table;

/// Rows of `Look::TEXELS` texels, `TABLE_WIDTH` texels to a line of the texture. src/look.rs has the same numbers.
public static const uint TABLE_WIDTH = 1024;
public static const uint LOOK_TEXELS = 4;

/// How one kind of area or line is drawn at the zoom of this frame.
public struct Look
{
    /// Premultiplied, the opacity in it.
    public float4 colour;
    /// Points.
    public float width;
    public float blur;
    public float offset;
    /// Above 0: a pattern is laid over the ground, so many of its pixels to a point. Below: it is a bridge, and not there where that
    /// stands on the land.
    public float patterned;
    /// Points drawn, left out, drawn, left out. All 0: a whole line.
    public float4 dash;
    /// Where the pattern lies in the sprite: x, y, width, height in pixels.
    public float4 pattern;
}

public Look readLook(Texture2D<float4> rows, uint index)
{
    uint at = index * LOOK_TEXELS;
    int3 p = int3(int(at % TABLE_WIDTH), int(at / TABLE_WIDTH), 0);
    float4 shape = rows.Load(p + int3(1, 0, 0));
    Look look;
    look.colour = rows.Load(p);
    look.width = shape.x;
    look.blur = shape.y;
    look.offset = shape.z;
    look.patterned = shape.w;
    look.dash = rows.Load(p + int3(2, 0, 0));
    look.pattern = rows.Load(p + int3(3, 0, 0));
    return look;
}
