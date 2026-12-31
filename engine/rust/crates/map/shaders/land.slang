// The land: the picture of each piece of the ground over the piece's mesh (src/land.rs). Where the land has a hole, its
// picture covers nothing (`holeFragment` in map.slang).
import world;

[shader("vertex")]
Pixel landVertex([[vk::location(0)]] float3 v : PLACE)
{
    return stand(float3(place.cell.xy + v.xy / place.cell.zw, v.z), 0);
}

[shader("fragment")]
float4 landFragment(Pixel p) : SV_Target
{
    float4 colour = groundAt(p.at.xy);
    if (ASKS && (colour.a < 0.5 || isOut(p))) discard;
    return float4(lerp(colour.rgb, light.ground.rgb, light.open.w), 1);
}

[shader("fragment")]
float4 landDistance(Pixel p) : SV_Target
{
    return distance(p);
}
