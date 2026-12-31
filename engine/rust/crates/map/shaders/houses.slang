// swisstopo's buildings (src/houses.rs).
import world;

/// Metres above the sea of the ground under each house of a part; one that is not there now is at `GONE`.
struct Ground { float4 heights[240]; };
[[vk::binding(0, 1)]] ConstantBuffer<Ground> ground;

static const uint FOOT = 1024;
static const float GONE = 1e5;
/// Metres a wall goes down into the ground, which is not flat under it.
static const float SKIRT = 15;

[shader("vertex")]
Pixel houseVertex([[vk::location(0)]] int4 v : PLACE)
{
    uint number = uint(v.w);
    bool isFoot = number >= FOOT;
    uint house = number & (FOOT - 1);
    float base = ground.heights[house >> 2][house & 3];
    float height = isFoot ? -SKIRT : float(v.z) * 0.1 * place.lift;
    Pixel p = stand(float3(float2(v.xy) * 0.1, base + height), height);
    if (base >= GONE) p.position = float4(2, 2, 2, 1);
    return p;
}

[shader("fragment")]
float4 houseFragment(Pixel p) : SV_Target
{
    if (isOut(p)) discard;
    return hazed(p, clay(p));
}

[shader("fragment")]
float4 houseDistance(Pixel p) : SV_Target
{
    if (isOut(p)) discard;
    return distance(p);
}
