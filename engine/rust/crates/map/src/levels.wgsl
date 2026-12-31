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
struct Seen_0
{
    @builtin(position) position_0 : vec4<f32>,
    @location(0) at_0 : vec4<f32>,
    @location(1) normal_0 : vec3<f32>,
    @location(2) uv_0 : vec2<f32>,
    @interpolate(flat) @location(3) tone_0 : i32,
    @location(4) far_0 : f32,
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
    var _S1 : vec4<f32> = vec4<f32>(at_2.xy, at_2.z + place_0.own_0.w, deep_0);
    o_0.at_0 = _S1;
    o_0.normal_0 = c_0.normal_1.xyz;
    o_0.uv_0 = vec2<f32>(c_0.uv_1);
    o_0.tone_0 = ((c_0.at_1.w) & (i32(255)));
    var _S2 : vec4<f32> = (((vec4<f32>(_S1.xyz, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
    o_0.position_0 = _S2;
    o_0.far_0 = _S2.w;
    return o_0;
}

struct vertexInput_0
{
    @interpolate(flat) @location(0) at_3 : vec4<i32>,
    @location(1) normal_2 : vec4<f32>,
    @interpolate(flat) @location(2) uv_2 : vec2<i32>,
};

@vertex
fn levelVertex( _S3 : vertexInput_0) -> Seen_0
{
    var _S4 : Corner_0 = Corner_0( _S3.at_3, _S3.normal_2, _S3.uv_2 );
    var at_4 : vec3<f32> = vec3<f32>(_S3.at_3.xyz) / vec3<f32>(32.0f);
    var _S5 : f32 = at_4.z;
    return seen_0(_S4, vec3<f32>(at_4.xy, _S5 * place_0.lift_0), place_0.own_0.z - _S5);
}

fn isDark_0() -> bool
{
    var _S6 : bool;
    if(((light_0.kind_0.x) > 0.5f))
    {
        _S6 = ((light_0.kind_0.y) < 0.5f);
    }
    else
    {
        _S6 = false;
    }
    return _S6;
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
    var _S7 : f32;
    if(isDark_0())
    {
        _S7 = 0.40000000596046448f;
    }
    else
    {
        _S7 = 0.18999999761581421f;
    }
    return _S7;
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
    var across_0 : f32 = abs(at_5.y);
    var x_1 : f32 = fract(at_5.x / 0.60000002384185791f) * 0.60000002384185791f;
    var _S8 : f32 = max(d_1.x, 0.0040000001899898052f);
    var _S9 : f32 = max(d_1.y, 0.0040000001899898052f);
    var s_0 : f32;
    if((_S8 > 0.60000002384185791f))
    {
        s_0 = 0.43333330750465393f;
    }
    else
    {
        s_0 = stripe_0(x_1, 0.17000000178813934f, 0.43000000715255737f, _S8) + stripe_0(x_1 + 0.60000002384185791f, 0.17000000178813934f, 0.43000000715255737f, _S8) + stripe_0(x_1 - 0.60000002384185791f, 0.17000000178813934f, 0.43000000715255737f, _S8);
    }
    var s_1 : f32 = s_0 * (stripe_0(across_0, -1.0f, 1.6799999475479126f, _S9) * (1.0f - smoothstep(0.11999999731779099f, 0.5f, _S8)));
    if(isDark_0())
    {
        s_0 = 0.20200000703334808f;
    }
    else
    {
        s_0 = 0.6679999828338623f;
    }
    return mix(mix(bed_0, vec3<f32>(s_0), vec3<f32>(s_1)), vec3<f32>(0.55000001192092896f), vec3<f32>((stripe_0(across_0, 0.95200002193450928f, 1.0479999780654907f, _S9) * mix(1.0f, 0.5f, smoothstep(0.15000000596046448f, 1.2000000476837158f, _S9)))));
}

fn sunlight_0() -> f32
{
    var _S10 : f32;
    if(isDark_0())
    {
        _S10 = 0.43999999761581421f;
    }
    else
    {
        _S10 = 0.28999999165534973f;
    }
    return _S10;
}

fn maskOwn_0() -> i32
{
    return (i32(place_0.own_0.x + 0.5f) >> (u32(1)));
}

fn maskAt_0( p_0 : vec2<f32>,  mask_0 : i32) -> f32
{
    var _S11 : vec3<f32> = vec3<f32>((p_0 - place_0.cut_0.xy) * place_0.cut_0.zw, f32(mask_0));
    return (textureSampleLevel((masks_0), (soft_0), ((_S11)).xy, i32(((_S11)).z), (0.0f)).x);
}

fn back_0( c_2 : vec3<f32>,  by_0 : f32) -> vec3<f32>
{
    var _S12 : vec3<f32> = toned_0(i32(18));
    var _S13 : f32;
    if(isDark_0())
    {
        _S13 = 0.80000001192092896f;
    }
    else
    {
        _S13 = 0.86000001430511475f;
    }
    return mix(c_2, _S12 * vec3<f32>(_S13), vec3<f32>(by_0));
}

fn coloured_0( p_1 : Seen_0) -> vec3<f32>
{
    var c_3 : vec3<f32> = toned_0(p_1.tone_0);
    var way_0 : vec3<f32> = p_1.at_0.xyz - place_0.eye_0;
    var at_6 : vec2<f32> = p_1.uv_0 / vec2<f32>(32.0f, 512.0f);
    var wide_0 : vec2<f32> = (fwidth((at_6)));
    var _S14 : bool = (p_1.tone_0) == i32(17);
    var _S15 : bool;
    if(_S14)
    {
        _S15 = true;
    }
    else
    {
        _S15 = (p_1.tone_0) == i32(20);
    }
    var _S16 : f32;
    if(_S15)
    {
        var _S17 : f32 = shade_0();
        if(_S14)
        {
            _S16 = 0.30000001192092896f + 1.8999999761581421f * (1.0f - exp(- max(0.0f, p_1.uv_0.x - p_1.uv_0.y) / 32.0f / 7.0f));
        }
        else
        {
            _S16 = 0.34999999403953552f * (1.0f - saturate(sin(p_1.uv_0.x / 1000.0f)));
        }
        return c_3 * vec3<f32>((1.0f - _S17 * _S16));
    }
    var pixel_0 : f32 = pointAt_0(p_1.far_0);
    var far_2 : f32 = smoothstep(0.05000000074505806f, 0.15999999642372131f, pixel_0);
    var back_1 : f32 = place_0.own_0.y;
    if((p_1.tone_0) == i32(7))
    {
        _S15 = true;
    }
    else
    {
        _S15 = (p_1.tone_0) == i32(8);
    }
    var n_0 : vec3<f32>;
    var c_4 : vec3<f32>;
    if(_S15)
    {
        var _S18 : vec3<f32> = vec3<f32>(far_2);
        var _S19 : vec3<f32> = mix(c_3, mix(toned_0(i32(7)), toned_0(i32(8)), vec3<f32>(0.40000000596046448f)), _S18);
        n_0 = mix(p_1.normal_0, vec3<f32>(0.0f, 0.0f, 1.0f), _S18);
        c_4 = _S19;
    }
    else
    {
        n_0 = p_1.normal_0;
        c_4 = c_3;
    }
    if((p_1.tone_0) == i32(10))
    {
        c_4 = mix(c_4, mix(toned_0(i32(9)), c_4, vec3<f32>(0.25f)), vec3<f32>(smoothstep(0.079999998211860657f, 0.25f, pixel_0)));
    }
    var n_1 : vec3<f32> = normalize(n_0);
    if(((dot(n_1, way_0)) > 0.0f))
    {
        n_0 = (vec3<f32>(0) - n_1);
    }
    else
    {
        n_0 = n_1;
    }
    if((p_1.tone_0) == i32(12))
    {
        c_4 = trackOf_0(at_6, wide_0, c_4);
    }
    var _S20 : f32 = sunlight_0() * (0.5f - 0.5f * dot(n_0, light_0.sun_0.xyz));
    var _S21 : f32 = n_0.z;
    if((_S21 > 0.89999997615814209f))
    {
        _S16 = 0.60000002384185791f;
    }
    else
    {
        _S16 = 1.0f;
    }
    var c_5 : vec3<f32> = c_4 * vec3<f32>((1.0f - _S20 * _S16)) * vec3<f32>((1.0f - 0.2199999988079071f * saturate(- _S21)));
    if((p_1.tone_0) == i32(3))
    {
        _S15 = true;
    }
    else
    {
        _S15 = (p_1.tone_0) == i32(5);
    }
    if(_S15)
    {
        _S15 = true;
    }
    else
    {
        _S15 = (p_1.tone_0) == i32(16);
    }
    if(_S15)
    {
        c_4 = c_5 * vec3<f32>((1.0f - shade_0() * 0.80000001192092896f * exp(- max(0.0f, p_1.uv_0.y / 32.0f) / 0.69999998807907104f)));
    }
    else
    {
        c_4 = c_5;
    }
    var _S22 : i32 = maskOwn_0();
    if((_S22 > i32(0)))
    {
        _S15 = back_1 == 0.0f;
    }
    else
    {
        _S15 = false;
    }
    if(_S15)
    {
        if((p_1.tone_0) == i32(0))
        {
            _S15 = true;
        }
        else
        {
            _S15 = (p_1.tone_0) == i32(1);
        }
    }
    else
    {
        _S15 = false;
    }
    if(_S15)
    {
        c_4 = c_4 * vec3<f32>((1.0f - shade_0() * 0.75f * exp(- max(0.0f, maskAt_0(p_1.at_0.xy, _S22) - 0.50196081399917603f) * 12.047244071960449f / 0.80000001192092896f)));
    }
    if(back_1 == 0.0f)
    {
        _S15 = (p_1.tone_0) != i32(12);
    }
    else
    {
        _S15 = false;
    }
    if(_S15)
    {
        c_4 = c_4 * vec3<f32>((1.0f - 0.37999999523162842f * (1.0f - exp(- max(0.0f, p_1.at_0.w - 0.5f) / 3.5f))));
    }
    return back_0(c_4, back_1);
}

fn dithered_0( position_1 : vec4<f32>,  shown_0 : f32) -> bool
{
    var p_2 : vec2<u32> = (vec2<u32>(position_1.xy) & (vec2<u32>(u32(3))));
    var _S23 : u32 = p_2.y;
    var x_2 : u32 = ((p_2.x) ^ (_S23));
    return (((f32((((((((((x_2 & (u32(1)))) << (u32(3)))) | (((((_S23 & (u32(1)))) << (u32(2))))))) | (((x_2 & (u32(2))))))) | (((((_S23 & (u32(2)))) >> (u32(1))))))) + 0.5f) / 16.0f) >= shown_0);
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
};

@fragment
fn levelFragment( _S24 : pixelInput_0, @builtin(position) position_3 : vec4<f32>) -> pixelOutput_0
{
    var _S25 : Seen_0 = Seen_0( position_3, _S24.at_7, _S24.normal_3, _S24.uv_3, _S24.tone_2, _S24.far_3 );
    var c_6 : vec3<f32> = coloured_0(_S25);
    if(isOther_0(position_3))
    {
        discard;
    }
    var _S26 : pixelOutput_0 = pixelOutput_0( vec4<f32>(c_6, 1.0f) * vec4<f32>(light_0.roof_0.w) );
    return _S26;
}

fn distance_0( far_4 : f32) -> vec4<f32>
{
    var n_2 : u32 = u32(saturate(place_0.nearest_0 / far_4) * 1.6777215e+07f);
    return vec4<f32>(vec3<f32>((vec3<u32>((n_2 >> (u32(16))), (n_2 >> (u32(8))), n_2) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f), 1.0f);
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_8 : vec4<f32>,
    @location(1) normal_4 : vec3<f32>,
    @location(2) uv_4 : vec2<f32>,
    @interpolate(flat) @location(3) tone_3 : i32,
    @location(4) far_5 : f32,
};

@fragment
fn levelDistance( _S27 : pixelInput_1, @builtin(position) position_4 : vec4<f32>) -> pixelOutput_1
{
    if(isOther_0(position_4))
    {
        discard;
    }
    var _S28 : pixelOutput_1 = pixelOutput_1( distance_0(_S27.far_5) );
    return _S28;
}

fn cutAt_0( c_7 : Corner_0) -> vec3<f32>
{
    var _S29 : vec3<f32> = vec3<f32>(c_7.at_1.xyz) / vec3<f32>(32.0f);
    var at_9 : vec3<f32> = _S29;
    if(((_S29.z) < 0.0f))
    {
        at_9[i32(2)] = at_9[i32(2)] * place_0.lift_0;
    }
    return at_9;
}

fn farOf_0( at_10 : vec3<f32>) -> f32
{
    return (((vec4<f32>(at_10.xy, at_10.z + place_0.own_0.w, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)])))).w;
}

fn forward_0( position_5 : vec4<f32>,  at_11 : vec3<f32>,  by_1 : f32) -> vec4<f32>
{
    var _S30 : vec4<f32> = position_5;
    var way_1 : vec3<f32> = at_11 - place_0.eye_0;
    var _S31 : f32 = max(length(way_1), 0.0099999997764825821f);
    var q_0 : vec4<f32> = (((vec4<f32>(place_0.eye_0 + way_1 * vec3<f32>(max(1.0f - min(by_1 * _S31 / max(- way_1.z, 0.019999999552965164f * _S31), 4.0f * by_1) / _S31, 0.5f)), 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
    var _S32 : bool;
    if(((position_5.w) > 0.0099999997764825821f))
    {
        _S32 = ((q_0.w) > 0.0099999997764825821f);
    }
    else
    {
        _S32 = false;
    }
    if(_S32)
    {
        _S30[i32(2)] = max(q_0.z / q_0.w, 0.0f) * _S30.w;
    }
    return _S30;
}

struct vertexInput_1
{
    @interpolate(flat) @location(0) at_12 : vec4<i32>,
    @location(1) normal_5 : vec4<f32>,
    @interpolate(flat) @location(2) uv_5 : vec2<i32>,
};

@vertex
fn rimVertex( _S33 : vertexInput_1) -> Seen_0
{
    var _S34 : Corner_0 = Corner_0( _S33.at_12, _S33.normal_5, _S33.uv_5 );
    var tone_4 : i32 = ((_S33.at_12.w) & (i32(255)));
    var at_13 : vec3<f32> = cutAt_0(_S34);
    var _S35 : bool;
    if(tone_4 == i32(17))
    {
        _S35 = true;
    }
    else
    {
        _S35 = ((_S33.uv_5.x) < i32(1000));
    }
    if(_S35)
    {
        var _S36 : vec2<f32> = at_13.xy + _S33.normal_5.xy * vec2<f32>(max(0.0f, 1.2000000476837158f * pointAt_0(farOf_0(at_13)) - 0.15000000596046448f));
        at_13.x = _S36.x;
        at_13.y = _S36.y;
    }
    var o_1 : Seen_0 = seen_0(_S34, at_13, 0.0f);
    if(tone_4 == i32(20))
    {
        o_1.position_0 = forward_0(o_1.position_0, o_1.at_0.xyz, 5.5f);
    }
    return o_1;
}

fn isNoRim_0( p_3 : Seen_0) -> bool
{
    var way_2 : vec3<f32> = p_3.at_0.xyz - place_0.eye_0;
    var side_0 : f32 = dot(p_3.normal_0, way_2);
    if(isOther_0(p_3.position_0))
    {
        return true;
    }
    if((p_3.tone_0) == i32(17))
    {
        return (side_0 > 0.0f);
    }
    if(((p_3.uv_0.x) <= 2250.0f))
    {
        return false;
    }
    var q_1 : vec3<f32> = way_2 - vec3<f32>(p_3.normal_0.xy * vec2<f32>(0.60000002384185791f), 0.0f);
    var top_0 : f32 = place_0.own_0.z * place_0.lift_0 + place_0.own_0.w - place_0.eye_0.z;
    var _S37 : bool;
    if((side_0 < 0.0f))
    {
        _S37 = true;
    }
    else
    {
        if((top_0 < -0.5f))
        {
            _S37 = ((q_1.z) > (top_0 + 0.10000000149011612f));
        }
        else
        {
            _S37 = false;
        }
        if(_S37)
        {
            _S37 = ((q_1.z) < -0.10000000149011612f);
        }
        else
        {
            _S37 = false;
        }
        if(_S37)
        {
            _S37 = ((maskAt_0(place_0.eye_0.xy + q_1.xy * vec2<f32>((top_0 / q_1.z)), maskOwn_0())) > 0.50196081399917603f);
        }
        else
        {
            _S37 = false;
        }
    }
    return _S37;
}

struct pixelOutput_2
{
    @location(0) output_2 : vec4<f32>,
};

struct pixelInput_2
{
    @location(0) at_14 : vec4<f32>,
    @location(1) normal_6 : vec3<f32>,
    @location(2) uv_6 : vec2<f32>,
    @interpolate(flat) @location(3) tone_5 : i32,
    @location(4) far_6 : f32,
};

@fragment
fn rimFragment( _S38 : pixelInput_2, @builtin(position) position_6 : vec4<f32>) -> pixelOutput_2
{
    var _S39 : Seen_0 = Seen_0( position_6, _S38.at_14, _S38.normal_6, _S38.uv_6, _S38.tone_5, _S38.far_6 );
    var c_8 : vec3<f32> = coloured_0(_S39);
    if(isNoRim_0(_S39))
    {
        discard;
    }
    var _S40 : pixelOutput_2 = pixelOutput_2( vec4<f32>(c_8, 1.0f) * vec4<f32>(light_0.roof_0.w) );
    return _S40;
}

struct pixelOutput_3
{
    @location(0) output_3 : vec4<f32>,
};

struct pixelInput_3
{
    @location(0) at_15 : vec4<f32>,
    @location(1) normal_7 : vec3<f32>,
    @location(2) uv_7 : vec2<f32>,
    @interpolate(flat) @location(3) tone_6 : i32,
    @location(4) far_7 : f32,
};

@fragment
fn rimDistance( _S41 : pixelInput_3, @builtin(position) position_7 : vec4<f32>) -> pixelOutput_3
{
    var _S42 : Seen_0 = Seen_0( position_7, _S41.at_15, _S41.normal_7, _S41.uv_7, _S41.tone_6, _S41.far_7 );
    if(isNoRim_0(_S42))
    {
        discard;
    }
    var _S43 : pixelOutput_3 = pixelOutput_3( distance_0(_S41.far_7) );
    return _S43;
}

struct vertexInput_2
{
    @interpolate(flat) @location(0) at_16 : vec4<i32>,
    @location(1) normal_8 : vec4<f32>,
    @interpolate(flat) @location(2) uv_8 : vec2<i32>,
};

@vertex
fn frontVertex( _S44 : vertexInput_2) -> Seen_0
{
    var _S45 : Corner_0 = Corner_0( _S44.at_16, _S44.normal_8, _S44.uv_8 );
    var _S46 : vec3<f32> = cutAt_0(_S45);
    var at_17 : vec3<f32> = _S46;
    var _S47 : vec2<f32> = _S46.xy - _S44.normal_8.xy * vec2<f32>((0.5f + 2.0f * pointAt_0(farOf_0(_S46))));
    at_17.x = _S47.x;
    at_17.y = _S47.y;
    return seen_0(_S45, at_17, 0.0f);
}

fn groundAt_0( at_18 : vec2<f32>) -> vec4<f32>
{
    return (textureSample((laid_0), (slanted_0), ((at_18 - place_0.cell_0.xy) * place_0.cell_0.zw)));
}

fn hazed_0( at_19 : vec3<f32>,  colour_0 : vec3<f32>) -> vec4<f32>
{
    return vec4<f32>(mix(mix(colour_0, light_0.ground_0.xyz, vec3<f32>((light_0.ground_0.w * smoothstep(0.5f, 1.0f, length(at_19.xy - place_0.middle_0) / place_0.reach_0)))), light_0.ground_0.xyz, vec3<f32>(light_0.open_0.w)), 1.0f) * vec4<f32>(light_0.roof_0.w);
}

struct pixelOutput_4
{
    @location(0) output_4 : vec4<f32>,
};

struct pixelInput_4
{
    @location(0) at_20 : vec4<f32>,
    @location(1) normal_9 : vec3<f32>,
    @location(2) uv_9 : vec2<f32>,
    @interpolate(flat) @location(3) tone_7 : i32,
    @location(4) far_8 : f32,
};

@fragment
fn frontFragment( _S48 : pixelInput_4, @builtin(position) position_8 : vec4<f32>) -> pixelOutput_4
{
    var way_3 : vec3<f32> = _S48.at_20.xyz - place_0.eye_0;
    var _S49 : f32 = _S48.uv_9.x;
    var over_0 : f32 = place_0.own_0.z * place_0.lift_0 + place_0.own_0.w + _S49 / 32.0f - place_0.eye_0.z;
    var q_2 : vec3<f32> = place_0.eye_0 + way_3 * vec3<f32>(min(1.0f, over_0 / min(way_3.z, -0.0099999997764825821f)));
    var _S50 : vec2<f32> = q_2.xy;
    var cell_1 : vec2<f32> = (_S50 - place_0.cell_0.xy) * place_0.cell_0.zw;
    var land_0 : vec4<f32> = groundAt_0(_S50);
    var _S51 : bool;
    if(isOther_0(position_8))
    {
        _S51 = true;
    }
    else
    {
        _S51 = (_S48.tone_7) != i32(17);
    }
    if(_S51)
    {
        _S51 = true;
    }
    else
    {
        _S51 = ((dot(_S48.normal_9, way_3)) <= 0.0f);
    }
    if(_S51)
    {
        _S51 = true;
    }
    else
    {
        _S51 = (over_0 > -0.10000000149011612f);
    }
    if(_S51)
    {
        _S51 = true;
    }
    else
    {
        _S51 = (any(((cell_1 < vec2<f32>(0.0f)))));
    }
    if(_S51)
    {
        _S51 = true;
    }
    else
    {
        _S51 = (any(((cell_1 >= vec2<f32>(1.0f)))));
    }
    if(_S51)
    {
        discard;
    }
    var up_0 : f32 = saturate(_S48.uv_9.y / max(_S49, 1.0f));
    var _S52 : pixelOutput_4 = pixelOutput_4( hazed_0(q_2, land_0.xyz) * vec4<f32>(mix(mix(0.6600000262260437f, 0.80000001192092896f, up_0), 1.0f, 1.0f - smoothstep(0.0f, 0.2199999988079071f, up_0))) );
    return _S52;
}

struct pixelOutput_5
{
    @location(0) output_5 : vec4<f32>,
};

struct pixelInput_5
{
    @location(0) at_21 : vec4<f32>,
    @location(1) normal_10 : vec3<f32>,
    @location(2) uv_10 : vec2<f32>,
    @interpolate(flat) @location(3) tone_8 : i32,
    @location(4) far_9 : f32,
};

@fragment
fn paneFragment( _S53 : pixelInput_5, @builtin(position) position_9 : vec4<f32>) -> pixelOutput_5
{
    if(isOther_0(position_9))
    {
        discard;
    }
    var _S54 : pixelOutput_5 = pixelOutput_5( vec4<f32>(toned_0(i32(15)), 1.0f) * vec4<f32>(mix(0.15999999642372131f, 0.5f, pow(1.0f - abs(dot(normalize(_S53.normal_10), normalize(_S53.at_21.xyz - place_0.eye_0))), 3.0f))) );
    return _S54;
}

struct Plane_0
{
    @builtin(position) position_10 : vec4<f32>,
    @location(0) at_22 : vec3<f32>,
    @interpolate(flat) @location(1) kind_1 : vec4<i32>,
    @interpolate(flat) @location(2) back_2 : f32,
    @location(3) far_10 : f32,
};

struct vertexInput_3
{
    @location(0) at_23 : vec4<f32>,
    @interpolate(flat) @location(1) kind_2 : vec4<u32>,
};

@vertex
fn planeVertex( _S55 : vertexInput_3) -> Plane_0
{
    var o_2 : Plane_0;
    var _S56 : vec3<f32> = vec3<f32>(_S55.at_23.xy, _S55.at_23.z * place_0.lift_0 + place_0.own_0.w);
    o_2.at_22 = _S56;
    o_2.kind_1 = vec4<i32>(_S55.kind_2);
    o_2.back_2 = _S55.at_23.w;
    var _S57 : vec4<f32> = (((vec4<f32>(_S56, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
    o_2.position_10 = _S57;
    o_2.far_10 = _S57.w;
    return o_2;
}

fn isNoPlane_0( p_4 : Plane_0) -> bool
{
    var _S58 : bool;
    if(isOther_0(p_4.position_10))
    {
        _S58 = true;
    }
    else
    {
        _S58 = ((maskAt_0(p_4.at_22.xy, p_4.kind_1.x)) <= 0.48196080327033997f);
    }
    if(_S58)
    {
        _S58 = true;
    }
    else
    {
        var _S59 : i32 = p_4.kind_1.y;
        if((_S59 > i32(0)))
        {
            _S58 = ((maskAt_0(p_4.at_22.xy, _S59)) > 0.50196081399917603f);
        }
        else
        {
            _S58 = false;
        }
    }
    return _S58;
}

struct pixelOutput_6
{
    @location(0) output_6 : vec4<f32>,
};

struct pixelInput_6
{
    @location(0) at_24 : vec3<f32>,
    @interpolate(flat) @location(1) kind_3 : vec4<i32>,
    @interpolate(flat) @location(2) back_3 : f32,
    @location(3) far_11 : f32,
};

@fragment
fn planeFragment( _S60 : pixelInput_6, @builtin(position) position_11 : vec4<f32>) -> pixelOutput_6
{
    var _S61 : Plane_0 = Plane_0( position_11, _S60.at_24, _S60.kind_3, _S60.back_3, _S60.far_11 );
    if(isNoPlane_0(_S61))
    {
        discard;
    }
    var c_9 : vec3<f32> = toned_0(_S60.kind_3.z) * vec3<f32>((1.0f - sunlight_0() * (0.5f - 0.5f * light_0.sun_0.z) * 0.60000002384185791f));
    var c_10 : vec3<f32>;
    if(((_S60.kind_3.w) > i32(0)))
    {
        c_10 = c_9 * vec3<f32>((1.0f - shade_0() * 0.5f * exp(- max(0.0f, maskAt_0(_S60.at_24.xy, _S60.kind_3.x) - 0.50196081399917603f) * 12.047244071960449f / 1.6000000238418579f)));
    }
    else
    {
        c_10 = c_9;
    }
    var _S62 : pixelOutput_6 = pixelOutput_6( vec4<f32>(back_0(c_10, _S60.back_3), 1.0f) * vec4<f32>(light_0.roof_0.w) );
    return _S62;
}

struct pixelOutput_7
{
    @location(0) output_7 : vec4<f32>,
};

struct pixelInput_7
{
    @location(0) at_25 : vec3<f32>,
    @interpolate(flat) @location(1) kind_4 : vec4<i32>,
    @interpolate(flat) @location(2) back_4 : f32,
    @location(3) far_12 : f32,
};

@fragment
fn planeDistance( _S63 : pixelInput_7, @builtin(position) position_12 : vec4<f32>) -> pixelOutput_7
{
    var _S64 : Plane_0 = Plane_0( position_12, _S63.at_25, _S63.kind_4, _S63.back_4, _S63.far_12 );
    if(isNoPlane_0(_S64))
    {
        discard;
    }
    var _S65 : pixelOutput_7 = pixelOutput_7( distance_0(_S63.far_12) );
    return _S65;
}

