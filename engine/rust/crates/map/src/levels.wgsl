struct _MatrixStorage_float4x4_ColMajorstd140_0
{
    @align(16) data_0 : array<vec4<f32>, i32(4)>,
};

struct Place_std140_0
{
    @align(16) clip_0 : _MatrixStorage_float4x4_ColMajorstd140_0,
    @align(16) eye_0 : vec3<f32>,
    @align(4) lift_0 : f32,
    @align(16) middle_0 : vec2<f32>,
    @align(8) reach_0 : f32,
    @align(4) nearest_0 : f32,
    @align(16) own_0 : vec4<f32>,
    @align(16) cut_0 : vec4<f32>,
    @align(16) cell_0 : vec4<f32>,
};

@binding(1) @group(0) var<uniform> place_0 : Place_std140_0;
struct Light_std140_0
{
    @align(16) sun_0 : vec4<f32>,
    @align(16) wall_0 : vec4<f32>,
    @align(16) roof_0 : vec4<f32>,
    @align(16) ground_0 : vec4<f32>,
    @align(16) kind_0 : vec4<f32>,
    @align(16) open_0 : vec4<f32>,
    @align(16) tops_0 : vec4<f32>,
};

@binding(0) @group(0) var<uniform> light_0 : Light_std140_0;
@binding(2) @group(0) var masks_0 : texture_2d_array<f32>;

@binding(3) @group(0) var soft_0 : sampler;

@binding(0) @group(2) var laid_0 : texture_2d<f32>;

@binding(1) @group(2) var slanted_0 : sampler;

const LIGHT_0 : array<u32, i32(21)> = array<u32, i32(21)>( u32(16777215), u32(16514043), u32(13225166), u32(14935527), u32(11777978), u32(13619409), u32(14474718), u32(16185335), u32(12698564), u32(11580340), u32(16777215), u32(9278101), u32(12238012), u32(16777215), u32(10133153), u32(14015969), u32(12370115), u32(14343389), u32(13158858), u32(13685202), u32(16448250) );
const DARK_0 : array<u32, i32(21)> = array<u32, i32(21)>( u32(5593178), u32(5264213), u32(3158580), u32(4803662), u32(8027776), u32(3948353), u32(4540490), u32(6185315), u32(3685181), u32(2764079), u32(12172735), u32(9212051), u32(1908254), u32(11843256), u32(9080208), u32(9083811), u32(6645866), u32(2895407), u32(1842462), u32(2763821), u32(5658971) );
fn across_0( p_0 : vec4<f32>,  way_0 : vec4<f32>) -> vec2<f32>
{
    var t_0 : vec2<f32> = (way_0.xy * vec2<f32>(p_0.w) - p_0.xy * vec2<f32>(way_0.w)) / light_0.kind_0.zw;
    var l_0 : f32 = length(t_0);
    var _S1 : vec2<f32>;
    if((l_0 > 9.99999971718068537e-10f))
    {
        _S1 = vec2<f32>(- t_0.y, t_0.x) / vec2<f32>(l_0);
    }
    else
    {
        _S1 = vec2<f32>(0.0f, 1.0f);
    }
    return _S1;
}

fn apart_0( p_1 : vec4<f32>,  side_0 : vec4<f32>,  across_1 : vec2<f32>) -> f32
{
    var _S2 : f32 = p_1.w;
    return abs(dot((side_0.xy * vec2<f32>(_S2) - p_1.xy * vec2<f32>(side_0.w)) / light_0.kind_0.zw, across_1)) / max(_S2 * _S2, 9.9999997473787516e-05f);
}

fn least_0() -> f32
{
    return max(0.60000002384185791f, 1.25f / light_0.tops_0.z);
}

struct Seen_0
{
    @builtin(position) position_0 : vec4<f32>,
    @location(0) at_0 : vec4<f32>,
    @location(1) normal_0 : vec3<f32>,
    @location(2) uv_0 : vec2<f32>,
    @interpolate(flat) @location(3) tone_0 : i32,
    @location(4) far_0 : f32,
    @location(5) share_0 : f32,
};

struct Corner_0
{
     at_1 : vec4<i32>,
     normal_1 : vec4<f32>,
     uv_1 : vec2<i32>,
};

fn seen_0( c_0 : Corner_0,  at_2 : vec3<f32>,  deep_0 : f32) -> Seen_0
{
    var o_0 : Seen_0;
    var _S3 : vec4<f32> = vec4<f32>(at_2.xy, at_2.z + place_0.own_0.w, deep_0);
    o_0.at_0 = _S3;
    o_0.normal_0 = c_0.normal_1.xyz;
    o_0.uv_0 = vec2<f32>(c_0.uv_1);
    o_0.tone_0 = ((c_0.at_1.w) & (i32(255)));
    var _S4 : vec4<f32> = (((vec4<f32>(_S3.xyz, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
    o_0.position_0 = _S4;
    o_0.far_0 = _S4.w;
    var _S5 : i32;
    if(((c_0.normal_1.w) < 0.0f))
    {
        _S5 = i32(-1);
    }
    else
    {
        _S5 = i32(1);
    }
    o_0.share_0 = f32(_S5);
    return o_0;
}

struct vertexInput_0
{
    @interpolate(flat) @location(0) at_3 : vec4<i32>,
    @location(1) normal_2 : vec4<f32>,
    @interpolate(flat) @location(2) uv_2 : vec2<i32>,
};

@vertex
fn levelVertex( _S6 : vertexInput_0) -> Seen_0
{
    var _S7 : Corner_0 = Corner_0( _S6.at_3, _S6.normal_2, _S6.uv_2 );
    var _S8 : vec3<f32> = vec3<f32>(_S6.at_3.xyz) / vec3<f32>(32.0f);
    var at_4 : vec3<f32> = _S8;
    var deep_1 : f32 = place_0.own_0.z - _S8.z;
    var _S9 : f32 = _S6.normal_2.w;
    var _S10 : i32;
    if((_S9 < 0.0f))
    {
        _S10 = i32(-1);
    }
    else
    {
        _S10 = i32(1);
    }
    var _S11 : f32 = f32(_S10);
    at_4[i32(2)] = at_4[i32(2)] * place_0.lift_0;
    var _S12 : i32 = _S6.at_3.w;
    var more_0 : i32 = (((_S12 >> (u32(8)))) & (i32(255)));
    var share_1 : f32;
    if(((_S12 & (i32(255)))) == i32(2))
    {
        if((more_0 > i32(0)))
        {
            var high_0 : f32 = f32(more_0) / 32.0f * place_0.lift_0;
            var top_0 : f32 = at_4.z - f32(_S6.uv_2.y) / 32.0f * place_0.lift_0 + place_0.own_0.w;
            var p_2 : vec4<f32> = (((vec4<f32>(at_4.xy, top_0, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
            var n_0 : vec2<f32> = across_0(p_2, (((vec4<f32>(- _S6.normal_2.y, _S6.normal_2.x, 0.0f, 0.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)])))));
            var _S13 : f32 = least_0();
            var share_2 : f32 = apart_0(p_2, (((vec4<f32>(0.0f, 0.0f, high_0, 0.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)])))), n_0) / _S13;
            var _S14 : bool;
            if((share_2 < 1.2999999523162842f))
            {
                _S14 = ((dot(_S6.normal_2.xy, at_4.xy - place_0.eye_0.xy)) < 0.0f);
            }
            else
            {
                _S14 = false;
            }
            if(_S14)
            {
                var _S15 : vec2<f32> = _S6.normal_2.xy;
                var _S16 : f32 = min(_S13 / max(apart_0(p_2, (((vec4<f32>(_S15, 0.0f, 0.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)])))), n_0), 9.9999997473787516e-05f), 3.0f);
                var kind_1 : i32 = i32(_S9 * 127.0f + 0.5f);
                var isUp_0 : bool = ((kind_1 & (i32(1)))) == i32(1);
                var isFree_0 : bool = (kind_1 > i32(1));
                if(isFree_0)
                {
                    if(isUp_0)
                    {
                        share_1 = 0.0f;
                    }
                    else
                    {
                        share_1 = _S16;
                    }
                }
                else
                {
                    if(isUp_0)
                    {
                        share_1 = - _S16;
                    }
                    else
                    {
                        share_1 = 0.0f;
                    }
                }
                var _S17 : vec2<f32> = at_4.xy + _S15 * vec2<f32>(share_1);
                var _S18 : f32 = top_0 - place_0.own_0.w;
                if(!isFree_0)
                {
                    share_1 = 0.019999999552965164f;
                }
                else
                {
                    if(isUp_0)
                    {
                        share_1 = 0.0f;
                    }
                    else
                    {
                        share_1 = -0.30000001192092896f * high_0;
                    }
                }
                at_4 = mix(vec3<f32>(_S17, _S18 + share_1), at_4, vec3<f32>(saturate((share_2 - 1.0f) / 0.30000001192092896f)));
            }
            share_1 = min(share_2, 1.0f);
        }
        else
        {
            share_1 = _S11;
        }
    }
    else
    {
        if((_S9 > 0.0f))
        {
            var turn_0 : f32 = f32(more_0) * 0.024543693289160728f;
            var half_0 : f32 = _S9 * 127.0f / 256.0f;
            var _S19 : f32 = cos(turn_0);
            var _S20 : f32 = sin(turn_0);
            var side_1 : vec2<f32> = vec2<f32>(_S19, _S20);
            var p_3 : vec4<f32> = (((vec4<f32>(at_4.xy, at_4.z + place_0.own_0.w, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
            var wide_0 : f32 = clamp(least_0() / 2.0f / max(apart_0(p_3, (((vec4<f32>(side_1, 0.0f, 0.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)])))), across_0(p_3, (((vec4<f32>(- _S20, _S19, 0.0f, 0.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)])))))), 9.9999997473787516e-05f), half_0, 3.0f);
            var _S21 : vec2<f32> = at_4.xy + side_1 * vec2<f32>((wide_0 - half_0));
            at_4.x = _S21.x;
            at_4.y = _S21.y;
            share_1 = half_0 / wide_0;
        }
        else
        {
            share_1 = _S11;
        }
    }
    var o_1 : Seen_0 = seen_0(_S7, at_4, deep_1);
    o_1.share_0 = share_1;
    return o_1;
}

fn isDark_0() -> bool
{
    var _S22 : bool;
    if(((light_0.kind_0.x) > 0.5f))
    {
        _S22 = ((light_0.kind_0.y) < 0.5f);
    }
    else
    {
        _S22 = false;
    }
    return _S22;
}

fn toned_0( tone_1 : i32) -> vec3<f32>
{
    var c_1 : u32;
    if(isDark_0())
    {
        c_1 = DARK_0[tone_1];
    }
    else
    {
        c_1 = LIGHT_0[tone_1];
    }
    return vec3<f32>((vec3<u32>((c_1 >> (u32(16))), (c_1 >> (u32(8))), c_1) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f);
}

fn shade_0() -> f32
{
    var _S23 : f32;
    if(isDark_0())
    {
        _S23 = 0.40000000596046448f;
    }
    else
    {
        _S23 = 0.18999999761581421f;
    }
    return _S23;
}

fn pointAt_0( far_1 : f32) -> f32
{
    return far_1 * light_0.kind_0.z / length(vec3<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)]));
}

fn stripe_0( x_0 : f32,  a_0 : f32,  b_0 : f32,  d_0 : f32) -> f32
{
    return saturate((min(x_0 + d_0 / 2.0f, b_0) - max(x_0 - d_0 / 2.0f, a_0)) / d_0);
}

fn trackOf_0( at_5 : vec2<f32>,  d_1 : vec2<f32>,  bed_0 : vec3<f32>) -> vec3<f32>
{
    var across_2 : f32 = abs(at_5.y);
    var x_1 : f32 = fract(at_5.x / 0.60000002384185791f) * 0.60000002384185791f;
    var _S24 : f32 = max(d_1.x, 0.0040000001899898052f);
    var _S25 : f32 = max(d_1.y, 0.0040000001899898052f);
    var s_0 : f32;
    if((_S24 > 0.60000002384185791f))
    {
        s_0 = 0.43333330750465393f;
    }
    else
    {
        s_0 = stripe_0(x_1, 0.17000000178813934f, 0.43000000715255737f, _S24) + stripe_0(x_1 + 0.60000002384185791f, 0.17000000178813934f, 0.43000000715255737f, _S24) + stripe_0(x_1 - 0.60000002384185791f, 0.17000000178813934f, 0.43000000715255737f, _S24);
    }
    var s_1 : f32 = s_0 * (stripe_0(across_2, -1.0f, 1.6799999475479126f, _S25) * (1.0f - smoothstep(0.11999999731779099f, 0.5f, _S24)));
    if(isDark_0())
    {
        s_0 = 0.20200000703334808f;
    }
    else
    {
        s_0 = 0.6679999828338623f;
    }
    return mix(mix(bed_0, vec3<f32>(s_0), vec3<f32>(s_1)), vec3<f32>(0.55000001192092896f), vec3<f32>((stripe_0(across_2, 0.95200002193450928f, 1.0479999780654907f, _S25) * mix(1.0f, 0.5f, smoothstep(0.15000000596046448f, 1.2000000476837158f, _S25)))));
}

fn sunlight_0() -> f32
{
    var _S26 : f32;
    if(isDark_0())
    {
        _S26 = 0.43999999761581421f;
    }
    else
    {
        _S26 = 0.28999999165534973f;
    }
    return _S26;
}

fn maskOwn_0() -> i32
{
    return (i32(place_0.own_0.x + 0.5f) >> (u32(1)));
}

fn maskAt_0( p_4 : vec2<f32>,  mask_0 : i32) -> f32
{
    var _S27 : vec3<f32> = vec3<f32>((p_4 - place_0.cut_0.xy) * place_0.cut_0.zw, f32(mask_0));
    return (textureSampleLevel((masks_0), (soft_0), ((_S27)).xy, i32(((_S27)).z), (0.0f)).x);
}

fn back_0( c_2 : vec3<f32>,  by_0 : f32) -> vec3<f32>
{
    var _S28 : vec3<f32> = toned_0(i32(18));
    var _S29 : f32;
    if(isDark_0())
    {
        _S29 = 0.80000001192092896f;
    }
    else
    {
        _S29 = 0.86000001430511475f;
    }
    return mix(c_2, _S28 * vec3<f32>(_S29), vec3<f32>(by_0));
}

fn coloured_0( p_5 : Seen_0) -> vec3<f32>
{
    var c_3 : vec3<f32> = toned_0(p_5.tone_0);
    var way_1 : vec3<f32> = p_5.at_0.xyz - place_0.eye_0;
    var at_6 : vec2<f32> = p_5.uv_0 / vec2<f32>(32.0f, 512.0f);
    var wide_1 : vec2<f32> = (fwidth((at_6)));
    var _S30 : bool = (p_5.tone_0) == i32(17);
    var _S31 : bool;
    if(_S30)
    {
        _S31 = true;
    }
    else
    {
        _S31 = (p_5.tone_0) == i32(20);
    }
    var _S32 : f32;
    if(_S31)
    {
        var _S33 : f32 = shade_0();
        if(_S30)
        {
            _S32 = 0.30000001192092896f + 1.8999999761581421f * (1.0f - exp(- max(0.0f, p_5.uv_0.x - p_5.uv_0.y) / 32.0f / 7.0f));
        }
        else
        {
            _S32 = 0.34999999403953552f * (1.0f - saturate(sin(p_5.uv_0.x / 1000.0f)));
        }
        return c_3 * vec3<f32>((1.0f - _S33 * _S32));
    }
    var far_2 : f32 = smoothstep(0.05000000074505806f, 0.15999999642372131f, pointAt_0(p_5.far_0));
    var back_1 : f32 = place_0.own_0.y;
    if((p_5.tone_0) == i32(7))
    {
        _S31 = true;
    }
    else
    {
        _S31 = (p_5.tone_0) == i32(8);
    }
    if(_S31)
    {
        _S31 = true;
    }
    else
    {
        _S31 = ((p_5.share_0) < 0.0f);
    }
    var n_1 : vec3<f32>;
    var c_4 : vec3<f32>;
    if(_S31)
    {
        var _S34 : vec3<f32> = vec3<f32>(far_2);
        var _S35 : vec3<f32> = mix(c_3, mix(toned_0(i32(7)), toned_0(i32(8)), vec3<f32>(0.40000000596046448f)), _S34);
        n_1 = mix(p_5.normal_0, vec3<f32>(0.0f, 0.0f, 1.0f), _S34);
        c_4 = _S35;
    }
    else
    {
        n_1 = p_5.normal_0;
        c_4 = c_3;
    }
    if(((p_5.share_0) >= 0.0f))
    {
        var _S36 : i32;
        if((p_5.tone_0) == i32(13))
        {
            _S36 = i32(1);
        }
        else
        {
            _S36 = i32(0);
        }
        c_4 = mix(toned_0(_S36), c_4, vec3<f32>(sqrt(saturate(p_5.share_0))));
    }
    var n_2 : vec3<f32> = normalize(n_1);
    if(((dot(n_2, way_1)) > 0.0f))
    {
        n_1 = (vec3<f32>(0) - n_2);
    }
    else
    {
        n_1 = n_2;
    }
    if((p_5.tone_0) == i32(12))
    {
        c_4 = trackOf_0(at_6, wide_1, c_4);
    }
    var _S37 : f32 = sunlight_0() * (0.5f - 0.5f * dot(n_1, light_0.sun_0.xyz));
    var _S38 : f32 = n_1.z;
    if((_S38 > 0.89999997615814209f))
    {
        _S32 = 0.60000002384185791f;
    }
    else
    {
        _S32 = 1.0f;
    }
    var c_5 : vec3<f32> = c_4 * vec3<f32>((1.0f - _S37 * _S32)) * vec3<f32>((1.0f - 0.2199999988079071f * saturate(- _S38)));
    if((p_5.tone_0) == i32(3))
    {
        _S31 = true;
    }
    else
    {
        _S31 = (p_5.tone_0) == i32(5);
    }
    if(_S31)
    {
        _S31 = true;
    }
    else
    {
        _S31 = (p_5.tone_0) == i32(16);
    }
    if(_S31)
    {
        c_4 = c_5 * vec3<f32>((1.0f - shade_0() * 0.80000001192092896f * exp(- max(0.0f, p_5.uv_0.y / 32.0f) / 0.69999998807907104f)));
    }
    else
    {
        c_4 = c_5;
    }
    var _S39 : i32 = maskOwn_0();
    if((_S39 > i32(0)))
    {
        _S31 = back_1 == 0.0f;
    }
    else
    {
        _S31 = false;
    }
    if(_S31)
    {
        if((p_5.tone_0) == i32(0))
        {
            _S31 = true;
        }
        else
        {
            _S31 = (p_5.tone_0) == i32(1);
        }
    }
    else
    {
        _S31 = false;
    }
    if(_S31)
    {
        c_4 = c_4 * vec3<f32>((1.0f - shade_0() * 0.75f * exp(- max(0.0f, maskAt_0(p_5.at_0.xy, _S39) - 0.50196081399917603f) * 12.047244071960449f / 0.80000001192092896f)));
    }
    if(back_1 == 0.0f)
    {
        _S31 = (p_5.tone_0) != i32(12);
    }
    else
    {
        _S31 = false;
    }
    if(_S31)
    {
        c_4 = c_4 * vec3<f32>((1.0f - 0.37999999523162842f * (1.0f - exp(- max(0.0f, p_5.at_0.w - 0.5f) / 3.5f))));
    }
    return back_0(c_4, back_1);
}

fn dithered_0( position_1 : vec4<f32>,  shown_0 : f32) -> bool
{
    var p_6 : vec2<u32> = (vec2<u32>(position_1.xy) & (vec2<u32>(u32(3))));
    var _S40 : u32 = p_6.y;
    var x_2 : u32 = ((p_6.x) ^ (_S40));
    return (((f32((((((((((x_2 & (u32(1)))) << (u32(3)))) | (((((_S40 & (u32(1)))) << (u32(2))))))) | (((x_2 & (u32(2))))))) | (((((_S40 & (u32(2)))) >> (u32(1))))))) + 0.5f) / 16.0f) >= shown_0);
}

fn isNow_0() -> bool
{
    return ((i32(place_0.own_0.x + 0.5f) & (i32(1)))) == i32(1);
}

fn isOther_0( position_2 : vec4<f32>) -> bool
{
    return (dithered_0(position_2, 1.0f - light_0.open_0.x)) != (isNow_0());
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_7 : vec4<f32>,
    @location(1) normal_3 : vec3<f32>,
    @location(2) uv_3 : vec2<f32>,
    @interpolate(flat) @location(3) tone_2 : i32,
    @location(4) far_3 : f32,
    @location(5) share_3 : f32,
};

@fragment
fn levelFragment( _S41 : pixelInput_0, @builtin(position) position_3 : vec4<f32>) -> pixelOutput_0
{
    var _S42 : Seen_0 = Seen_0( position_3, _S41.at_7, _S41.normal_3, _S41.uv_3, _S41.tone_2, _S41.far_3, _S41.share_3 );
    var c_6 : vec3<f32> = coloured_0(_S42);
    if(isOther_0(position_3))
    {
        discard;
    }
    var _S43 : pixelOutput_0 = pixelOutput_0( vec4<f32>(c_6, 1.0f) * vec4<f32>(light_0.roof_0.w) );
    return _S43;
}

fn cutAt_0( c_7 : Corner_0) -> vec3<f32>
{
    var _S44 : vec3<f32> = vec3<f32>(c_7.at_1.xyz) / vec3<f32>(32.0f);
    var at_8 : vec3<f32> = _S44;
    if(((_S44.z) < 0.0f))
    {
        at_8[i32(2)] = at_8[i32(2)] * place_0.lift_0;
    }
    return at_8;
}

fn farOf_0( at_9 : vec3<f32>) -> f32
{
    return (((vec4<f32>(at_9.xy, at_9.z + place_0.own_0.w, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)])))).w;
}

fn forward_0( position_4 : vec4<f32>,  at_10 : vec3<f32>,  by_1 : f32) -> vec4<f32>
{
    var _S45 : vec4<f32> = position_4;
    var way_2 : vec3<f32> = at_10 - place_0.eye_0;
    var _S46 : f32 = max(length(way_2), 0.0099999997764825821f);
    var q_0 : vec4<f32> = (((vec4<f32>(place_0.eye_0 + way_2 * vec3<f32>(max(1.0f - min(by_1 * _S46 / max(- way_2.z, 0.019999999552965164f * _S46), 4.0f * by_1) / _S46, 0.5f)), 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
    var _S47 : bool;
    if(((position_4.w) > 0.0099999997764825821f))
    {
        _S47 = ((q_0.w) > 0.0099999997764825821f);
    }
    else
    {
        _S47 = false;
    }
    if(_S47)
    {
        _S45[i32(2)] = max(q_0.z / q_0.w, 0.0f) * _S45.w;
    }
    return _S45;
}

struct vertexInput_1
{
    @interpolate(flat) @location(0) at_11 : vec4<i32>,
    @location(1) normal_4 : vec4<f32>,
    @interpolate(flat) @location(2) uv_4 : vec2<i32>,
};

@vertex
fn rimVertex( _S48 : vertexInput_1) -> Seen_0
{
    var _S49 : Corner_0 = Corner_0( _S48.at_11, _S48.normal_4, _S48.uv_4 );
    var tone_3 : i32 = ((_S48.at_11.w) & (i32(255)));
    var at_12 : vec3<f32> = cutAt_0(_S49);
    var _S50 : bool;
    if(tone_3 == i32(17))
    {
        _S50 = true;
    }
    else
    {
        _S50 = ((_S48.uv_4.x) < i32(1000));
    }
    if(_S50)
    {
        var _S51 : vec2<f32> = at_12.xy + _S48.normal_4.xy * vec2<f32>(max(0.0f, 1.2000000476837158f * pointAt_0(farOf_0(at_12)) - 0.15000000596046448f));
        at_12.x = _S51.x;
        at_12.y = _S51.y;
    }
    var o_2 : Seen_0 = seen_0(_S49, at_12, 0.0f);
    if(tone_3 == i32(20))
    {
        o_2.position_0 = forward_0(o_2.position_0, o_2.at_0.xyz, 5.5f);
    }
    return o_2;
}

fn isNoRim_0( p_7 : Seen_0) -> bool
{
    var way_3 : vec3<f32> = p_7.at_0.xyz - place_0.eye_0;
    var side_2 : f32 = dot(p_7.normal_0, way_3);
    if(isOther_0(p_7.position_0))
    {
        return true;
    }
    if((p_7.tone_0) == i32(17))
    {
        return (side_2 > 0.0f);
    }
    var _S52 : f32 = p_7.uv_0.x;
    if((_S52 <= 2250.0f))
    {
        return false;
    }
    var begins_0 : f32 = place_0.own_0.z + p_7.uv_0.y / 32.0f;
    var begins_1 : f32;
    if((begins_0 < 0.0f))
    {
        begins_1 = begins_0 * place_0.lift_0;
    }
    else
    {
        begins_1 = begins_0;
    }
    var q_1 : vec3<f32> = vec3<f32>(way_3.xy + p_7.normal_0.xy * vec2<f32>((0.34999999403953552f * (_S52 - 2200.0f) / 400.0f - 0.60000002384185791f)), begins_1 + place_0.own_0.w - place_0.eye_0.z);
    var top_1 : f32 = place_0.own_0.z * place_0.lift_0 + place_0.own_0.w - place_0.eye_0.z;
    var _S53 : bool;
    if((side_2 < 0.0f))
    {
        _S53 = true;
    }
    else
    {
        if((top_1 < -0.5f))
        {
            _S53 = ((q_1.z) > (top_1 + 0.10000000149011612f));
        }
        else
        {
            _S53 = false;
        }
        if(_S53)
        {
            _S53 = ((q_1.z) < -0.10000000149011612f);
        }
        else
        {
            _S53 = false;
        }
        if(_S53)
        {
            _S53 = ((maskAt_0(place_0.eye_0.xy + q_1.xy * vec2<f32>((top_1 / q_1.z)), maskOwn_0())) > 0.50196081399917603f);
        }
        else
        {
            _S53 = false;
        }
    }
    return _S53;
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_13 : vec4<f32>,
    @location(1) normal_5 : vec3<f32>,
    @location(2) uv_5 : vec2<f32>,
    @interpolate(flat) @location(3) tone_4 : i32,
    @location(4) far_4 : f32,
    @location(5) share_4 : f32,
};

@fragment
fn rimFragment( _S54 : pixelInput_1, @builtin(position) position_5 : vec4<f32>) -> pixelOutput_1
{
    var _S55 : Seen_0 = Seen_0( position_5, _S54.at_13, _S54.normal_5, _S54.uv_5, _S54.tone_4, _S54.far_4, _S54.share_4 );
    var c_8 : vec3<f32> = coloured_0(_S55);
    if(isNoRim_0(_S55))
    {
        discard;
    }
    var _S56 : pixelOutput_1 = pixelOutput_1( vec4<f32>(c_8, 1.0f) * vec4<f32>(light_0.roof_0.w) );
    return _S56;
}

struct vertexInput_2
{
    @interpolate(flat) @location(0) at_14 : vec4<i32>,
    @location(1) normal_6 : vec4<f32>,
    @interpolate(flat) @location(2) uv_6 : vec2<i32>,
};

@vertex
fn frontVertex( _S57 : vertexInput_2) -> Seen_0
{
    var _S58 : Corner_0 = Corner_0( _S57.at_14, _S57.normal_6, _S57.uv_6 );
    var _S59 : vec3<f32> = cutAt_0(_S58);
    var at_15 : vec3<f32> = _S59;
    var _S60 : vec2<f32> = _S59.xy - _S57.normal_6.xy * vec2<f32>((0.5f + 2.0f * pointAt_0(farOf_0(_S59))));
    at_15.x = _S60.x;
    at_15.y = _S60.y;
    return seen_0(_S58, at_15, 0.0f);
}

fn groundAt_0( at_16 : vec2<f32>) -> vec4<f32>
{
    return (textureSample((laid_0), (slanted_0), ((at_16 - place_0.cell_0.xy) * place_0.cell_0.zw)));
}

fn hazed_0( at_17 : vec3<f32>,  colour_0 : vec3<f32>) -> vec4<f32>
{
    return vec4<f32>(mix(mix(colour_0, light_0.ground_0.xyz, vec3<f32>((light_0.ground_0.w * smoothstep(0.5f, 1.0f, length(at_17.xy - place_0.middle_0) / place_0.reach_0)))), light_0.ground_0.xyz, vec3<f32>(light_0.open_0.w)), 1.0f) * vec4<f32>(light_0.roof_0.w);
}

struct pixelOutput_2
{
    @location(0) output_2 : vec4<f32>,
};

struct pixelInput_2
{
    @location(0) at_18 : vec4<f32>,
    @location(1) normal_7 : vec3<f32>,
    @location(2) uv_7 : vec2<f32>,
    @interpolate(flat) @location(3) tone_5 : i32,
    @location(4) far_5 : f32,
    @location(5) share_5 : f32,
};

@fragment
fn frontFragment( _S61 : pixelInput_2, @builtin(position) position_6 : vec4<f32>) -> pixelOutput_2
{
    var way_4 : vec3<f32> = _S61.at_18.xyz - place_0.eye_0;
    var _S62 : f32 = _S61.uv_7.x;
    var over_0 : f32 = place_0.own_0.z * place_0.lift_0 + place_0.own_0.w + _S62 / 32.0f - place_0.eye_0.z;
    var q_2 : vec3<f32> = place_0.eye_0 + way_4 * vec3<f32>(min(1.0f, over_0 / min(way_4.z, -0.0099999997764825821f)));
    var _S63 : vec2<f32> = q_2.xy;
    var cell_1 : vec2<f32> = (_S63 - place_0.cell_0.xy) * place_0.cell_0.zw;
    var land_0 : vec4<f32> = groundAt_0(_S63);
    var _S64 : bool;
    if(isOther_0(position_6))
    {
        _S64 = true;
    }
    else
    {
        _S64 = (_S61.tone_5) != i32(17);
    }
    if(_S64)
    {
        _S64 = true;
    }
    else
    {
        _S64 = ((dot(_S61.normal_7, way_4)) <= 0.0f);
    }
    if(_S64)
    {
        _S64 = true;
    }
    else
    {
        _S64 = (over_0 > -0.10000000149011612f);
    }
    if(_S64)
    {
        _S64 = true;
    }
    else
    {
        _S64 = (any(((cell_1 < vec2<f32>(0.0f)))));
    }
    if(_S64)
    {
        _S64 = true;
    }
    else
    {
        _S64 = (any(((cell_1 >= vec2<f32>(1.0f)))));
    }
    if(_S64)
    {
        discard;
    }
    var up_0 : f32 = saturate(_S61.uv_7.y / max(_S62, 1.0f));
    var _S65 : pixelOutput_2 = pixelOutput_2( hazed_0(q_2, land_0.xyz) * vec4<f32>(mix(mix(0.6600000262260437f, 0.80000001192092896f, up_0), 1.0f, 1.0f - smoothstep(0.0f, 0.2199999988079071f, up_0))) );
    return _S65;
}

struct pixelOutput_3
{
    @location(0) output_3 : vec4<f32>,
};

struct pixelInput_3
{
    @location(0) at_19 : vec4<f32>,
    @location(1) normal_8 : vec3<f32>,
    @location(2) uv_8 : vec2<f32>,
    @interpolate(flat) @location(3) tone_6 : i32,
    @location(4) far_6 : f32,
    @location(5) share_6 : f32,
};

@fragment
fn paneFragment( _S66 : pixelInput_3, @builtin(position) position_7 : vec4<f32>) -> pixelOutput_3
{
    if(isOther_0(position_7))
    {
        discard;
    }
    var _S67 : pixelOutput_3 = pixelOutput_3( vec4<f32>(toned_0(i32(15)), 1.0f) * vec4<f32>(mix(0.15999999642372131f, 0.5f, pow(1.0f - abs(dot(normalize(_S66.normal_8), normalize(_S66.at_19.xyz - place_0.eye_0))), 3.0f))) );
    return _S67;
}

struct Plane_0
{
    @builtin(position) position_8 : vec4<f32>,
    @location(0) at_20 : vec3<f32>,
    @interpolate(flat) @location(1) kind_2 : vec4<i32>,
    @interpolate(flat) @location(2) back_2 : f32,
};

struct vertexInput_3
{
    @location(0) at_21 : vec4<f32>,
    @interpolate(flat) @location(1) kind_3 : vec4<u32>,
};

@vertex
fn planeVertex( _S68 : vertexInput_3) -> Plane_0
{
    var o_3 : Plane_0;
    var _S69 : vec3<f32> = vec3<f32>(_S68.at_21.xy, _S68.at_21.z * place_0.lift_0 + place_0.own_0.w);
    o_3.at_20 = _S69;
    o_3.kind_2 = vec4<i32>(_S68.kind_3);
    o_3.back_2 = _S68.at_21.w;
    o_3.position_8 = (((vec4<f32>(_S69, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
    return o_3;
}

fn isNoPlane_0( p_8 : Plane_0) -> bool
{
    var _S70 : bool;
    if(isOther_0(p_8.position_8))
    {
        _S70 = true;
    }
    else
    {
        _S70 = ((maskAt_0(p_8.at_20.xy, p_8.kind_2.x)) <= 0.48196080327033997f);
    }
    if(_S70)
    {
        _S70 = true;
    }
    else
    {
        var _S71 : i32 = p_8.kind_2.y;
        if((_S71 > i32(0)))
        {
            _S70 = ((maskAt_0(p_8.at_20.xy, _S71)) > 0.50196081399917603f);
        }
        else
        {
            _S70 = false;
        }
    }
    return _S70;
}

struct pixelOutput_4
{
    @location(0) output_4 : vec4<f32>,
};

struct pixelInput_4
{
    @location(0) at_22 : vec3<f32>,
    @interpolate(flat) @location(1) kind_4 : vec4<i32>,
    @interpolate(flat) @location(2) back_3 : f32,
};

@fragment
fn planeFragment( _S72 : pixelInput_4, @builtin(position) position_9 : vec4<f32>) -> pixelOutput_4
{
    var _S73 : Plane_0 = Plane_0( position_9, _S72.at_22, _S72.kind_4, _S72.back_3 );
    if(isNoPlane_0(_S73))
    {
        discard;
    }
    var c_9 : vec3<f32> = toned_0(_S72.kind_4.z) * vec3<f32>((1.0f - sunlight_0() * (0.5f - 0.5f * light_0.sun_0.z) * 0.60000002384185791f));
    var c_10 : vec3<f32>;
    if(((_S72.kind_4.w) > i32(0)))
    {
        c_10 = c_9 * vec3<f32>((1.0f - shade_0() * 0.5f * exp(- max(0.0f, maskAt_0(_S72.at_22.xy, _S72.kind_4.x) - 0.50196081399917603f) * 12.047244071960449f / 1.6000000238418579f)));
    }
    else
    {
        c_10 = c_9;
    }
    var _S74 : pixelOutput_4 = pixelOutput_4( vec4<f32>(back_0(c_10, _S72.back_3), 1.0f) * vec4<f32>(light_0.roof_0.w) );
    return _S74;
}

