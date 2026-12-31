// What all that is built for ways has in common: concrete, and what runs on it, painted as the ground's picture has it on the
// land (crates/works).
module works;
import world;

/// `kante_works::bridge::Way`, of which the first are `tunnel::Way`; and `STONE`.
public static const uint RAIL = 0, NARROW = 1, MOTORWAY = 2, LANE = 4, TRAM = 7, STONE = 8;

/// How a way looks on the light map, and on the dark one.
float3 tone(float day, float night) { return float3(light.kind.x > 0.5 ? night : day); }
public float3 road(uint way) { return way == MOTORWAY ? tone(1, 0.267) : tone(1, 0.22); }

/// How much of a pixel a line has that lies `off` from its middle and is `wide`; never thinner than `least` pixels, but paler.
float lineOf(float off, float wide, float pixel, float least)
{
    float w = max(wide, least * pixel);
    return saturate((w / 2 - abs(off)) / pixel + 0.5) * min(1.0, wide / w + 0.35);
}

/// Concrete and stone, in the houses' tones.
public float3 stone()
{
    return light.kind.y > 0.5 ? float3(0.62, 0.61, 0.59) : light.wall.rgb * (light.kind.x > 0.5 ? 1.45 : 1);
}
/// How light something is that looks this way, and against the land where that is flat: what is painted has its light in it.
public float lit(float3 n) { return 1 - light.sun.w * (0.5 - 0.5 * dot(n, light.sun.xyz)); }
public float onLand(float3 n) { return lit(n) / lit(float3(0, 0, 1)); }

/// - n: which way it looks, to the eye. high: metres over its foot.
public float3 concrete(float3 n, float high)
{
    float isRoof = smoothstep(0.25, 0.4, n.z);
    float3 c = lerp(stone(), light.kind.y > 0.5 ? stone() : light.roof.rgb, isRoof) * lit(n);
    // (what looks down has its light from the ground, and little of it)
    return c * (1 - 0.3 * saturate(-n.z)) * (1 - light.wall.w * (1 - isRoof) * exp(-max(0.0, high) / 3.5));
}

/// What runs somewhere, and how much of it there is there.
/// - beside: metres to the right of its middle. wide: what a pixel has of these. edge: metres to its own edge, and `line` how much
///   there is of the line along that
public float4 painted(uint way, float beside, float wide, float edge, float line)
{
    float x = abs(beside), pixel = max(wide, 0.002);
    if (way <= NARROW)
    {
        // A pale bed with two rails.
        float gauge = way == RAIL ? 0.7175 : 0.5;
        float rail = lineOf(x - gauge, 0.09, pixel, 1.1) * (1 - 0.75 * smoothstep(0.12, 0.7, pixel));
        return float4(lerp(tone(0.78, 0.145), tone(0.64, 0.55), rail), saturate((edge + 0.25 - x) / pixel + 0.5));
    }
    if (way == TRAM)
    {
        // Rails in a road.
        float rail = lineOf(x - 0.5, 0.07, pixel, 1.0) * (1 - 0.6 * smoothstep(0.12, 0.7, pixel));
        return float4(lerp(road(way), tone(0.68, 0.45), rail), 1);
    }
    if (way > LANE) return float4(0);
    // White between two fine grey lines.
    float side = lineOf(x - edge, 0.12, pixel, 1.0) * (way == LANE ? 0.7 : 1) * line;
    float3 c = lerp(road(way), way == MOTORWAY ? tone(0.737, 0.065) : tone(0.808, 0.065), side);
    return float4(c, saturate((edge + 0.06 - x) / pixel + 0.5));
}

/// Dusk right behind an opening, and then night: one of the map's own greys, not black.
public float3 dusk()
{
    return light.kind.y > 0.5 ? float3(0.12) : light.kind.x > 0.5 ? float3(0.035) : float3(0.33, 0.335, 0.345);
}
