struct Mouth_std140_0
{
    @align(16) middle_0 : vec2<f32>,
    @align(8) along_0 : vec2<f32>,
    @align(16) half_0 : vec2<f32>,
    @align(8) height_0 : f32,
    @align(4) pad_0 : f32,
};

struct _Array_std140_Mouth256_0
{
    @align(16) data_0 : array<Mouth_std140_0, i32(256)>,
};

struct Station_std140_0
{
    @align(16) step_0 : vec4<f32>,
    @align(16) mouths_0 : _Array_std140_Mouth256_0,
};

@binding(0) @group(1) var<uniform> station_0 : Station_std140_0;
struct _MatrixStorage_float4x4_ColMajorstd140_0
{
    @align(16) data_1 : array<vec4<f32>, i32(4)>,
};

struct Place_std140_0
{
    @align(16) clip_0 : _MatrixStorage_float4x4_ColMajorstd140_0,
    @align(16) eye_0 : vec3<f32>,
    @align(4) lift_0 : f32,
    @align(16) middle_1 : vec2<f32>,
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

@id(0) override ASKS_0 : bool = false;

const LIGHT_0 : array<u32, i32(21)> = array<u32, i32(21)>( u32(15132390), u32(13816530), u32(13487564), u32(14737632), u32(10724517), u32(15000804), u32(16777215), u32(15066597), u32(14869218), u32(13158600), u32(1534855), u32(3818054), u32(16777215), u32(13027014), u32(14078924), u32(14277596), u32(9343121), u32(13487564), u32(15000804), u32(15461355), u32(14672611) );
const DARK_0 : array<u32, i32(21)> = array<u32, i32(21)>( u32(2829357), u32(2368806), u32(1908254), u32(4408389), u32(9211278), u32(6053214), u32(4869198), u32(3290166), u32(4408389), u32(2763564), u32(2915737), u32(2106148), u32(15856628), u32(5395284), u32(5921627), u32(9080207), u32(8093054), u32(1908254), u32(2697771), u32(3289908), u32(3947838) );
struct Corner_0
{
     at_0 : vec4<i32>,
     normal_0 : vec4<f32>,
     uv_0 : vec2<i32>,
};

fn toneOf_0( c_0 : Corner_0) -> i32
{
    return ((c_0.at_0.w) & (i32(255)));
}

fn placeOf_0( c_1 : Corner_0) -> vec3<f32>
{
    return vec3<f32>(c_1.at_0.xyz) * vec3<f32>(station_0.step_0.x) + vec3<f32>(0.0f, 0.0f, place_0.own_0.z);
}

fn forward_0( position_0 : vec4<f32>,  at_1 : vec3<f32>,  by_0 : f32) -> vec4<f32>
{
    var _S1 : vec4<f32> = position_0;
    var way_0 : vec3<f32> = at_1 - place_0.eye_0;
    var _S2 : f32 = max(length(way_0), 0.0099999997764825821f);
    var q_0 : vec4<f32> = (((vec4<f32>(place_0.eye_0 + way_0 * vec3<f32>(max(1.0f - min(by_0 * _S2 / max(- way_0.z, 0.019999999552965164f * _S2), 4.0f * by_0) / _S2, 0.5f)), 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)]))));
    var _S3 : bool;
    if(((position_0.w) > 0.0099999997764825821f))
    {
        _S3 = ((q_0.w) > 0.0099999997764825821f);
    }
    else
    {
        _S3 = false;
    }
    if(_S3)
    {
        _S1[i32(2)] = max(q_0.z / q_0.w, 0.0f) * _S1.w;
    }
    return _S1;
}

fn isGround_0( tone_0 : i32) -> bool
{
    var _S4 : bool;
    if((tone_0 <= i32(4)))
    {
        _S4 = true;
    }
    else
    {
        if((tone_0 >= i32(17)))
        {
            _S4 = (tone_0 <= i32(19));
        }
        else
        {
            _S4 = false;
        }
    }
    return _S4;
}

struct Seen_0
{
    @builtin(position) position_1 : vec4<f32>,
    @location(0) at_2 : vec3<f32>,
    @location(1) normal_1 : vec3<f32>,
    @location(2) uv_1 : vec2<f32>,
    @location(3) shade_0 : f32,
    @location(4) share_0 : f32,
    @interpolate(flat) @location(5) tone_1 : i32,
};

struct vertexInput_0
{
    @interpolate(flat) @location(0) at_3 : vec4<i32>,
    @location(1) normal_2 : vec4<f32>,
    @interpolate(flat) @location(2) uv_2 : vec2<i32>,
};

@vertex
fn stationVertex( _S5 : vertexInput_0) -> Seen_0
{
    var _S6 : Corner_0 = Corner_0( _S5.at_3, _S5.normal_2, _S5.uv_2 );
    var o_0 : Seen_0;
    var _S7 : i32 = toneOf_0(_S6);
    o_0.tone_1 = _S7;
    var _S8 : vec3<f32> = placeOf_0(_S6);
    o_0.at_2 = _S8;
    o_0.normal_1 = _S5.normal_2.xyz;
    o_0.uv_1 = vec2<f32>(_S5.uv_2);
    o_0.shade_0 = f32(((((_S5.at_3.w) >> (u32(8)))) & (i32(255)))) / 255.0f;
    o_0.share_0 = _S5.normal_2.w;
    var p_0 : vec4<f32> = (((vec4<f32>(_S8, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)]))));
    var _S9 : f32 = place_0.own_0.y;
    var _S10 : f32;
    if(_S7 == i32(19))
    {
        _S10 = 0.15000000596046448f;
    }
    else
    {
        _S10 = 0.0f;
    }
    o_0.position_1 = forward_0(p_0, _S8, _S9 + _S10);
    var _S11 : bool;
    if(((light_0.roof_0.w) < 1.0f))
    {
        _S11 = isGround_0(o_0.tone_1);
    }
    else
    {
        _S11 = false;
    }
    if(_S11)
    {
        o_0.position_1 = vec4<f32>(2.0f, 2.0f, 2.0f, 1.0f);
    }
    return o_0;
}

fn isDark_0() -> bool
{
    var _S12 : bool;
    if(((light_0.kind_0.x) > 0.5f))
    {
        _S12 = ((light_0.kind_0.y) < 0.5f);
    }
    else
    {
        _S12 = false;
    }
    return _S12;
}

fn toned_0( tone_2 : i32) -> vec3<f32>
{
    var c_2 : u32;
    if(isDark_0())
    {
        c_2 = DARK_0[tone_2];
    }
    else
    {
        c_2 = LIGHT_0[tone_2];
    }
    return vec3<f32>((vec3<u32>((c_2 >> (u32(16))), (c_2 >> (u32(8))), c_2) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f);
}

fn stripe_0( x_0 : f32,  a_0 : f32,  b_0 : f32,  d_0 : f32) -> f32
{
    return saturate((min(x_0 + d_0 / 2.0f, b_0) - max(x_0 - d_0 / 2.0f, a_0)) / d_0);
}

fn track_0( at_4 : vec2<f32>,  d_1 : vec2<f32>,  tone_3 : i32) -> vec3<f32>
{
    var c_3 : vec3<f32> = toned_0(tone_3);
    var sleeper_0 : vec3<f32>;
    if(isDark_0())
    {
        sleeper_0 = vec3<f32>(0.20000000298023224f, 0.20200000703334808f, 0.20299999415874481f);
    }
    else
    {
        sleeper_0 = vec3<f32>(0.74500000476837158f, 0.74500000476837158f, 0.74000000953674316f);
    }
    var across_0 : f32 = abs(at_4.y);
    var _S13 : f32 = max(d_1.y, 0.0040000001899898052f);
    var c_4 : vec3<f32>;
    if(tone_3 == i32(17))
    {
        var x_1 : f32 = fract(at_4.x / 0.60000002384185791f) * 0.60000002384185791f;
        var _S14 : f32 = max(d_1.x, 0.0040000001899898052f);
        var s_0 : f32;
        if((_S14 > 0.60000002384185791f))
        {
            s_0 = 0.43333330750465393f;
        }
        else
        {
            s_0 = stripe_0(x_1, 0.17000000178813934f, 0.43000000715255737f, _S14) + stripe_0(x_1 + 0.60000002384185791f, 0.17000000178813934f, 0.43000000715255737f, _S14) + stripe_0(x_1 - 0.60000002384185791f, 0.17000000178813934f, 0.43000000715255737f, _S14);
        }
        c_4 = mix(c_3, sleeper_0, vec3<f32>((s_0 * (stripe_0(across_0, -1.0f, 1.6799999475479126f, _S13) * (1.0f - smoothstep(0.11999999731779099f, 0.5f, _S14))))));
    }
    else
    {
        c_4 = c_3;
    }
    return mix(c_4, toned_0(i32(4)), vec3<f32>((stripe_0(across_0, 0.95200002193450928f, 1.0479999780654907f, _S13) * mix(1.0f, 0.5f, smoothstep(0.15000000596046448f, 1.2000000476837158f, _S13)))));
}

fn isPhoto_0() -> bool
{
    return ((light_0.kind_0.y) > 0.5f);
}

fn coloured_0( at_5 : vec3<f32>,  normal_3 : vec3<f32>,  uv_3 : vec2<f32>,  d_2 : vec2<f32>,  shade_1 : f32,  tone_4 : i32,  photo_0 : vec4<f32>) -> vec3<f32>
{
    var c_5 : vec3<f32>;
    if(tone_4 == i32(6))
    {
        c_5 = light_0.roof_0.xyz;
    }
    else
    {
        if(tone_4 == i32(7))
        {
            c_5 = light_0.wall_0.xyz;
        }
        else
        {
            c_5 = toned_0(tone_4);
        }
    }
    var n_0 : vec3<f32> = normalize(normal_3);
    var n_1 : vec3<f32>;
    if(((dot(n_0, at_5 - place_0.eye_0)) > 0.0f))
    {
        n_1 = (vec3<f32>(0) - n_0);
    }
    else
    {
        n_1 = n_0;
    }
    var _S15 : bool;
    if(tone_4 == i32(17))
    {
        _S15 = true;
    }
    else
    {
        _S15 = tone_4 == i32(18);
    }
    if(_S15)
    {
        const _S16 : vec2<f32> = vec2<f32>(32.0f, 512.0f);
        c_5 = track_0(uv_3 / _S16, d_2 / _S16, tone_4);
    }
    var lit_0 : f32;
    if(tone_4 == i32(19))
    {
        var v_0 : f32 = uv_3.y / 512.0f;
        var _S17 : f32 = max(d_2.y / 512.0f, 0.0020000000949949026f);
        var from_0 : f32 = mix(1.0f, 0.34999999403953552f, smoothstep(0.05000000074505806f, 0.40000000596046448f, _S17));
        var _S18 : bool = isDark_0();
        var _S19 : vec3<f32>;
        if(_S18)
        {
            _S19 = vec3<f32>(0.80000001192092896f);
        }
        else
        {
            _S19 = vec3<f32>(1.1200000047683716f);
        }
        var _S20 : f32 = stripe_0(v_0, 0.77999997138977051f, 0.93000000715255737f, _S17) * from_0;
        if(_S18)
        {
            lit_0 = 0.80000001192092896f;
        }
        else
        {
            lit_0 = 1.0f;
        }
        var c_6 : vec3<f32> = mix(c_5, _S19, vec3<f32>((_S20 * lit_0)));
        if(!_S18)
        {
            c_5 = c_6 * vec3<f32>((1.0f - 0.10000000149011612f * from_0 * (stripe_0(v_0, 0.72000002861022949f, 0.77999997138977051f, _S17) + stripe_0(v_0, 0.93000000715255737f, 0.99000000953674316f, _S17))));
        }
        else
        {
            c_5 = c_6;
        }
    }
    var _S21 : f32 = n_1.z;
    var roof_1 : f32 = smoothstep(0.25f, 0.40000000596046448f, _S21);
    var lit_1 : f32 = 0.5f + 0.5f * dot(n_1, light_0.sun_0.xyz);
    if(isPhoto_0())
    {
        if((tone_4 >= i32(10)))
        {
            _S15 = (tone_4 <= i32(12));
        }
        else
        {
            _S15 = false;
        }
        _S15 = !_S15;
    }
    else
    {
        _S15 = false;
    }
    if(_S15)
    {
        if(tone_4 != i32(6))
        {
            _S15 = tone_4 != i32(7);
        }
        else
        {
            _S15 = false;
        }
        if(_S15)
        {
            c_5 = min(c_5, vec3<f32>(vec3<i32>(i32(1)))) * vec3<f32>(0.72000002861022949f);
        }
        var _S22 : f32 = photo_0.w;
        var _S23 : vec3<f32> = mix(c_5, photo_0.xyz, vec3<f32>((_S22 * roof_1)));
        lit_0 = mix(lit_1, 1.0f, 0.64999997615814209f * _S22 * roof_1);
        c_5 = _S23;
    }
    else
    {
        lit_0 = lit_1;
    }
    var c_7 : vec3<f32> = c_5 * vec3<f32>((1.0f - light_0.sun_0.w * (1.0f - lit_0))) * vec3<f32>((1.0f - 0.2199999988079071f * saturate(- _S21))) * vec3<f32>((0.44999998807907104f + 0.55000001192092896f * shade_1));
    if(tone_4 == i32(7))
    {
        var c_8 : vec3<f32> = c_7 * vec3<f32>((1.0f - light_0.wall_0.w * (1.0f - roof_1) * exp(- max(0.0f, uv_3.y / 32.0f) / 2.7999999523162842f)));
        if(isDark_0())
        {
            c_5 = vec3<f32>(0.97000002861022949f, 1.0099999904632568f, 1.0299999713897705f);
        }
        else
        {
            c_5 = vec3<f32>(0.97000002861022949f, 0.99000000953674316f, 0.99500000476837158f);
        }
        c_5 = c_8 * c_5;
    }
    else
    {
        c_5 = c_7;
    }
    return c_5;
}

fn coloured_1( p_1 : Seen_0,  photo_1 : vec4<f32>) -> vec3<f32>
{
    return coloured_0(p_1.at_2, p_1.normal_1, p_1.uv_1, (fwidth((p_1.uv_1))), p_1.shade_0, p_1.tone_1, photo_1);
}

fn dithered_0( position_2 : vec4<f32>,  shown_0 : f32) -> bool
{
    var p_2 : vec2<u32> = (vec2<u32>(position_2.xy) & (vec2<u32>(u32(3))));
    var _S24 : u32 = p_2.y;
    var x_2 : u32 = ((p_2.x) ^ (_S24));
    return (((f32((((((((((x_2 & (u32(1)))) << (u32(3)))) | (((((_S24 & (u32(1)))) << (u32(2))))))) | (((x_2 & (u32(2))))))) | (((((_S24 & (u32(2)))) >> (u32(1))))))) + 0.5f) / 16.0f) >= shown_0);
}

fn maskOf_0( pixel_0 : vec2<f32>) -> i32
{
    var _S25 : i32;
    if(((place_0.cut_0.z) <= 0.0f))
    {
        _S25 = i32(0);
    }
    else
    {
        var _S26 : f32;
        if(dithered_0(vec4<f32>(pixel_0, 0.0f, 1.0f), 1.0f - light_0.open_0.x))
        {
            _S26 = light_0.open_0.z;
        }
        else
        {
            _S26 = light_0.open_0.y;
        }
        _S25 = i32(_S26);
    }
    return _S25;
}

fn holds_0( p_3 : vec2<f32>,  mask_0 : i32) -> bool
{
    var q_1 : vec2<f32> = (p_3 - place_0.cut_0.xy) * place_0.cut_0.zw;
    var _S27 : bool;
    if((all(((q_1 > vec2<f32>(0.0f))))))
    {
        _S27 = (all(((q_1 < vec2<f32>(1.0f)))));
    }
    else
    {
        _S27 = false;
    }
    if(_S27)
    {
        var _S28 : vec3<f32> = vec3<f32>(q_1, f32(mask_0));
        _S27 = ((textureSampleLevel((masks_0), (soft_0), ((_S28)).xy, i32(((_S28)).z), (0.0f)).x) > 0.50196081399917603f);
    }
    else
    {
        _S27 = false;
    }
    return _S27;
}

fn leaves_0( mask_1 : i32,  at_6 : vec3<f32>) -> bool
{
    if(mask_1 == i32(0))
    {
        return false;
    }
    if(holds_0(at_6.xy, mask_1))
    {
        return true;
    }
    var _S29 : f32;
    if(mask_1 == i32(light_0.open_0.z))
    {
        _S29 = light_0.tops_0.y;
    }
    else
    {
        _S29 = light_0.tops_0.x;
    }
    var top_0 : f32 = _S29 - place_0.eye_0.z;
    var p_4 : vec3<f32> = at_6 - place_0.eye_0;
    var _S30 : bool;
    if((top_0 < -0.5f))
    {
        _S30 = ((p_4.z) > (top_0 + 0.10000000149011612f));
    }
    else
    {
        _S30 = false;
    }
    if(_S30)
    {
        _S30 = ((p_4.z) < -0.10000000149011612f);
    }
    else
    {
        _S30 = false;
    }
    if(_S30)
    {
        _S30 = holds_0(place_0.eye_0.xy + p_4.xy * vec2<f32>((top_0 / p_4.z)), mask_1);
    }
    else
    {
        _S30 = false;
    }
    return _S30;
}

fn isOver_0( position_3 : vec4<f32>,  at_7 : vec3<f32>) -> bool
{
    if(!ASKS_0)
    {
        return false;
    }
    var mask_2 : i32 = maskOf_0(position_3.xy);
    var q_2 : vec2<f32> = (at_7.xy - place_0.cut_0.xy) * place_0.cut_0.zw;
    var _S31 : bool;
    if((mask_2 > i32(0)))
    {
        _S31 = (all(((q_2 > vec2<f32>(0.0f)))));
    }
    else
    {
        _S31 = false;
    }
    if(_S31)
    {
        _S31 = (all(((q_2 < vec2<f32>(1.0f)))));
    }
    else
    {
        _S31 = false;
    }
    if(_S31)
    {
        _S31 = true;
    }
    else
    {
        _S31 = leaves_0(mask_2, at_7);
    }
    return _S31;
}

fn isOut_0( position_4 : vec4<f32>,  at_8 : vec3<f32>) -> bool
{
    var _S32 : bool;
    if(ASKS_0)
    {
        _S32 = leaves_0(maskOf_0(position_4.xy), at_8);
    }
    else
    {
        _S32 = false;
    }
    return _S32;
}

fn isAway_0( position_5 : vec4<f32>,  at_9 : vec3<f32>,  tone_5 : i32) -> bool
{
    var hangs_0 : bool;
    if((tone_5 >= i32(5)))
    {
        hangs_0 = (tone_5 <= i32(7));
    }
    else
    {
        hangs_0 = false;
    }
    if(hangs_0)
    {
        hangs_0 = true;
    }
    else
    {
        if((tone_5 >= i32(10)))
        {
            hangs_0 = (tone_5 <= i32(12));
        }
        else
        {
            hangs_0 = false;
        }
    }
    if(hangs_0)
    {
        hangs_0 = isOver_0(position_5, at_9);
    }
    else
    {
        hangs_0 = isOut_0(position_5, at_9);
    }
    if(hangs_0)
    {
        hangs_0 = true;
    }
    else
    {
        if(((place_0.own_0.x) >= 0.0f))
        {
            hangs_0 = dithered_0(position_5, place_0.own_0.x);
        }
        else
        {
            hangs_0 = !dithered_0(position_5, 1.0f + place_0.own_0.x);
        }
    }
    return hangs_0;
}

fn hazed_0( at_10 : vec3<f32>,  colour_0 : vec3<f32>) -> vec4<f32>
{
    return vec4<f32>(mix(mix(colour_0, light_0.ground_0.xyz, vec3<f32>((light_0.ground_0.w * smoothstep(0.5f, 1.0f, length(at_10.xy - place_0.middle_1) / place_0.reach_0)))), light_0.ground_0.xyz, vec3<f32>(light_0.open_0.w)), 1.0f) * vec4<f32>(light_0.roof_0.w);
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_11 : vec3<f32>,
    @location(1) normal_4 : vec3<f32>,
    @location(2) uv_4 : vec2<f32>,
    @location(3) shade_2 : f32,
    @location(4) share_1 : f32,
    @interpolate(flat) @location(5) tone_6 : i32,
};

@fragment
fn stationFragment( _S33 : pixelInput_0, @builtin(position) position_6 : vec4<f32>) -> pixelOutput_0
{
    var _S34 : Seen_0 = Seen_0( position_6, _S33.at_11, _S33.normal_4, _S33.uv_4, _S33.shade_2, _S33.share_1, _S33.tone_6 );
    var c_9 : vec3<f32> = coloured_1(_S34, vec4<f32>(vec4<i32>(i32(0))));
    if(isAway_0(position_6, _S33.at_11, _S33.tone_6))
    {
        discard;
    }
    var _S35 : pixelOutput_0 = pixelOutput_0( hazed_0(_S33.at_11, c_9) );
    return _S35;
}

fn groundAt_0( at_12 : vec2<f32>) -> vec4<f32>
{
    return (textureSample((laid_0), (slanted_0), ((at_12 - place_0.cell_0.xy) * place_0.cell_0.zw)));
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_13 : vec3<f32>,
    @location(1) normal_5 : vec3<f32>,
    @location(2) uv_5 : vec2<f32>,
    @location(3) shade_3 : f32,
    @location(4) share_2 : f32,
    @interpolate(flat) @location(5) tone_7 : i32,
};

@fragment
fn photoStationFragment( _S36 : pixelInput_1, @builtin(position) position_7 : vec4<f32>) -> pixelOutput_1
{
    var _S37 : Seen_0 = Seen_0( position_7, _S36.at_13, _S36.normal_5, _S36.uv_5, _S36.shade_3, _S36.share_2, _S36.tone_7 );
    var _S38 : vec2<f32> = _S36.at_13.xy;
    var c_10 : vec3<f32> = coloured_1(_S37, vec4<f32>(groundAt_0(_S38).xyz, 1.0f));
    var cell_1 : vec2<f32> = (_S38 - place_0.cell_0.xy) * place_0.cell_0.zw;
    var _S39 : bool;
    if((any(((cell_1 < vec2<f32>(0.0f))))))
    {
        _S39 = true;
    }
    else
    {
        _S39 = (any(((cell_1 >= vec2<f32>(1.0f)))));
    }
    if(_S39)
    {
        _S39 = true;
    }
    else
    {
        _S39 = isAway_0(position_7, _S36.at_13, _S36.tone_7);
    }
    if(_S39)
    {
        discard;
    }
    var _S40 : pixelOutput_1 = pixelOutput_1( hazed_0(_S36.at_13, c_10) );
    return _S40;
}

struct pixelOutput_2
{
    @location(0) output_2 : vec4<f32>,
};

struct pixelInput_2
{
    @location(0) at_14 : vec3<f32>,
    @location(1) normal_6 : vec3<f32>,
    @location(2) uv_6 : vec2<f32>,
    @location(3) shade_4 : f32,
    @location(4) share_3 : f32,
    @interpolate(flat) @location(5) tone_8 : i32,
};

@fragment
fn paneFragment( _S41 : pixelInput_2, @builtin(position) position_8 : vec4<f32>) -> pixelOutput_2
{
    if(isAway_0(position_8, _S41.at_14, i32(6)))
    {
        discard;
    }
    var n_2 : vec3<f32> = normalize(_S41.normal_6);
    var c_11 : vec3<f32>;
    if(isPhoto_0())
    {
        c_11 = vec3<f32>(0.60000002384185791f, 0.60000002384185791f, 0.5899999737739563f);
    }
    else
    {
        if(isDark_0())
        {
            c_11 = vec3<f32>(0.23499999940395355f, 0.23999999463558197f, 0.24500000476837158f);
        }
        else
        {
            c_11 = vec3<f32>(0.875f, 0.88499999046325684f, 0.88999998569488525f);
        }
    }
    var n_3 : vec3<f32>;
    if(((dot(n_2, _S41.at_14 - place_0.eye_0)) > 0.0f))
    {
        n_3 = (vec3<f32>(0) - n_2);
    }
    else
    {
        n_3 = n_2;
    }
    var _S42 : vec4<f32> = hazed_0(_S41.at_14, c_11 * vec3<f32>((1.0f - light_0.sun_0.w * (1.0f - (0.5f + 0.5f * dot(n_3, light_0.sun_0.xyz))))));
    var _S43 : f32;
    if(((n_3.z) > 0.25f))
    {
        _S43 = 0.75f;
    }
    else
    {
        _S43 = 1.0f;
    }
    var _S44 : pixelOutput_2 = pixelOutput_2( _S42 * vec4<f32>(_S43) );
    return _S44;
}

struct pixelOutput_3
{
    @location(0) output_3 : vec4<f32>,
};

struct pixelInput_3
{
    @location(0) at_15 : vec3<f32>,
    @location(1) normal_7 : vec3<f32>,
    @location(2) uv_7 : vec2<f32>,
    @location(3) shade_5 : f32,
    @location(4) share_4 : f32,
    @interpolate(flat) @location(5) tone_9 : i32,
};

@fragment
fn tailFragment( _S45 : pixelInput_3, @builtin(position) position_9 : vec4<f32>) -> pixelOutput_3
{
    var _S46 : Seen_0 = Seen_0( position_9, _S45.at_15, _S45.normal_7, _S45.uv_7, _S45.shade_5, _S45.share_4, _S45.tone_9 );
    var c_12 : vec3<f32> = coloured_1(_S46, vec4<f32>(vec4<i32>(i32(0))));
    if(isOut_0(position_9, _S45.at_15))
    {
        discard;
    }
    var _S47 : pixelOutput_3 = pixelOutput_3( hazed_0(_S45.at_15, c_12) * vec4<f32>(smoothstep(0.0f, 1.0f, _S45.share_4)) * vec4<f32>(abs(place_0.own_0.x)) );
    return _S47;
}

struct pixelOutput_4
{
    @location(0) output_4 : vec4<f32>,
};

struct pixelInput_4
{
    @location(0) at_16 : vec3<f32>,
    @location(1) normal_8 : vec3<f32>,
    @location(2) uv_8 : vec2<f32>,
    @location(3) shade_6 : f32,
    @location(4) share_5 : f32,
    @interpolate(flat) @location(5) tone_10 : i32,
};

@fragment
fn glassFragment( _S48 : pixelInput_4, @builtin(position) position_10 : vec4<f32>) -> pixelOutput_4
{
    if(isOver_0(position_10, _S48.at_16))
    {
        discard;
    }
    var _S49 : pixelOutput_4 = pixelOutput_4( hazed_0(_S48.at_16, toned_0(i32(15))) * vec4<f32>(mix(0.20000000298023224f, 0.55000001192092896f, pow(1.0f - abs(dot(normalize(_S48.normal_8), normalize(_S48.at_16 - place_0.eye_0))), 3.0f))) * vec4<f32>(abs(place_0.own_0.x)) );
    return _S49;
}

fn mouthOver_0( which_0 : i32) -> f32
{
    return station_0.mouths_0.data_0[which_0].height_0 + 0.029999999329447746f + place_0.own_0.z - place_0.eye_0.z;
}

struct InWell_0
{
    @builtin(position) position_11 : vec4<f32>,
    @location(0) at_17 : vec3<f32>,
    @location(1) normal_9 : vec3<f32>,
    @location(2) shade_7 : f32,
    @interpolate(flat) @location(3) which_1 : vec2<i32>,
};

struct vertexInput_1
{
    @interpolate(flat) @location(0) at_18 : vec4<i32>,
    @location(1) normal_10 : vec4<f32>,
    @interpolate(flat) @location(2) uv_9 : vec2<i32>,
};

@vertex
fn wellVertex( _S50 : vertexInput_1) -> InWell_0
{
    var _S51 : Corner_0 = Corner_0( _S50.at_18, _S50.normal_10, _S50.uv_9 );
    var o_1 : InWell_0;
    var _S52 : vec3<f32> = placeOf_0(_S51);
    o_1.at_17 = _S52;
    o_1.normal_9 = _S50.normal_10.xyz;
    o_1.shade_7 = f32(((((_S50.at_18.w) >> (u32(8)))) & (i32(255)))) / 255.0f;
    var _S53 : i32 = clamp(_S50.uv_9.x, i32(0), i32(255));
    o_1.which_1 = vec2<i32>(_S53, toneOf_0(_S51));
    var p_5 : vec4<f32> = (((vec4<f32>(_S52, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)]))));
    var way_1 : vec3<f32> = _S52 - place_0.eye_0;
    var h_0 : f32 = mouthOver_0(_S53);
    var _S54 : bool;
    if((h_0 < -0.5f))
    {
        _S54 = ((way_1.z) < h_0);
    }
    else
    {
        _S54 = false;
    }
    var t_0 : f32;
    if(_S54)
    {
        t_0 = h_0 / way_1.z;
    }
    else
    {
        t_0 = 1.0f;
    }
    var q_3 : vec3<f32> = place_0.eye_0 + way_1 * vec3<f32>(t_0);
    var own_1 : f32 = p_5.z / max(p_5.w, 0.0099999997764825821f);
    var there_0 : vec4<f32> = forward_0((((vec4<f32>(q_3, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)])))), q_3, place_0.own_0.y + 0.039999999105930328f);
    if(((p_5.w) > 0.5f))
    {
        _S54 = ((there_0.w) > 0.0099999997764825821f);
    }
    else
    {
        _S54 = false;
    }
    if(_S54)
    {
        p_5[i32(2)] = mix(there_0.z / there_0.w, own_1, 0.00019999999494757503f) * p_5.w;
    }
    var _S55 : vec4<f32>;
    if(((light_0.roof_0.w) < 1.0f))
    {
        _S55 = vec4<f32>(2.0f, 2.0f, 2.0f, 1.0f);
    }
    else
    {
        _S55 = p_5;
    }
    o_1.position_11 = _S55;
    return o_1;
}

fn isBeside_0( p_6 : InWell_0) -> bool
{
    var _S56 : i32 = p_6.which_1.x;
    var m_0 : Mouth_std140_0 = station_0.mouths_0.data_0[_S56];
    var h_1 : f32 = mouthOver_0(_S56);
    var way_2 : vec3<f32> = p_6.at_17 - place_0.eye_0;
    var d_3 : vec2<f32> = place_0.eye_0.xy + way_2.xy * vec2<f32>(min(1.0f, h_1 / min(way_2.z, h_1))) - station_0.mouths_0.data_0[_S56].middle_0;
    var a_1 : vec2<f32> = abs(vec2<f32>(dot(d_3, station_0.mouths_0.data_0[_S56].along_0), dot(d_3, vec2<f32>(- station_0.mouths_0.data_0[_S56].along_0.y, station_0.mouths_0.data_0[_S56].along_0.x))));
    var _S57 : bool;
    if(isOut_0(p_6.position_11, p_6.at_17))
    {
        _S57 = true;
    }
    else
    {
        _S57 = (h_1 > -0.5f);
    }
    if(_S57)
    {
        _S57 = true;
    }
    else
    {
        _S57 = ((a_1.x) > (m_0.half_0.x));
    }
    if(_S57)
    {
        _S57 = true;
    }
    else
    {
        _S57 = ((a_1.y) > (m_0.half_0.y));
    }
    if(_S57)
    {
        _S57 = true;
    }
    else
    {
        _S57 = dithered_0(p_6.position_11, abs(place_0.own_0.x));
    }
    return _S57;
}

struct pixelOutput_5
{
    @location(0) output_5 : vec4<f32>,
};

struct pixelInput_5
{
    @location(0) at_19 : vec3<f32>,
    @location(1) normal_11 : vec3<f32>,
    @location(2) shade_8 : f32,
    @interpolate(flat) @location(3) which_2 : vec2<i32>,
};

@fragment
fn wellFragment( _S58 : pixelInput_5, @builtin(position) position_12 : vec4<f32>) -> pixelOutput_5
{
    var _S59 : InWell_0 = InWell_0( position_12, _S58.at_19, _S58.normal_11, _S58.shade_8, _S58.which_2 );
    if(isBeside_0(_S59))
    {
        discard;
    }
    var _S60 : pixelOutput_5 = pixelOutput_5( hazed_0(_S58.at_19, coloured_0(_S58.at_19, _S58.normal_11, vec2<f32>(0.0f, 3200.0f), vec2<f32>(vec2<i32>(i32(1))), _S58.shade_8, _S58.which_2.y, vec4<f32>(vec4<i32>(i32(0)))) * vec3<f32>(mix(0.41999998688697815f, 1.0f, exp(- max(0.0f, mouthOver_0(_S58.which_2.x) - (_S58.at_19.z - place_0.eye_0.z)) / 3.2000000476837158f)))) );
    return _S60;
}

struct Shadow_0
{
    @builtin(position) position_13 : vec4<f32>,
    @location(0) much_0 : f32,
    @location(1) at_20 : vec3<f32>,
};

struct vertexInput_2
{
    @interpolate(flat) @location(0) at_21 : vec4<i32>,
    @location(1) normal_12 : vec4<f32>,
    @interpolate(flat) @location(2) uv_10 : vec2<i32>,
};

@vertex
fn shadowVertex( _S61 : vertexInput_2, @builtin(instance_index) copy_0 : u32) -> Shadow_0
{
    var _S62 : Corner_0 = Corner_0( _S61.at_21, _S61.normal_12, _S61.uv_10 );
    var high_0 : f32 = f32(_S61.uv_10.y) / 32.0f;
    var p_7 : vec3<f32> = placeOf_0(_S62);
    p_7[i32(2)] = p_7[i32(2)] - (high_0 - 0.029999999329447746f);
    var _S63 : vec2<f32> = p_7.xy;
    var _S64 : f32;
    if(((copy_0 & (u32(1)))) != u32(0))
    {
        _S64 = 0.80000001192092896f;
    }
    else
    {
        _S64 = -0.80000001192092896f;
    }
    var _S65 : f32;
    if(((copy_0 & (u32(2)))) != u32(0))
    {
        _S65 = 0.80000001192092896f;
    }
    else
    {
        _S65 = -0.80000001192092896f;
    }
    var _S66 : vec2<f32> = _S63 + (vec2<f32>(_S64, _S65) - light_0.sun_0.xy / vec2<f32>(light_0.sun_0.z) * vec2<f32>(high_0) * vec2<f32>(0.40000000596046448f));
    p_7.x = _S66.x;
    p_7.y = _S66.y;
    var o_2 : Shadow_0;
    o_2.at_20 = p_7;
    var _S67 : bool;
    if(((_S61.normal_12.z) < 0.25f))
    {
        _S67 = true;
    }
    else
    {
        _S67 = (high_0 < 1.0f);
    }
    var _S68 : vec4<f32>;
    if(_S67)
    {
        _S68 = vec4<f32>(2.0f, 2.0f, 2.0f, 1.0f);
    }
    else
    {
        _S68 = forward_0((((vec4<f32>(p_7, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)])))), p_7, place_0.own_0.y + 0.20000000298023224f);
    }
    o_2.position_13 = _S68;
    o_2.much_0 = light_0.wall_0.w * 0.23999999463558197f * (1.0f - smoothstep(600.0f, 1500.0f, length(p_7 - place_0.eye_0))) * abs(place_0.own_0.x);
    return o_2;
}

struct pixelOutput_6
{
    @location(0) output_6 : vec4<f32>,
};

struct pixelInput_6
{
    @location(0) much_1 : f32,
    @location(1) at_22 : vec3<f32>,
};

@fragment
fn shadowFragment( _S69 : pixelInput_6, @builtin(position) position_14 : vec4<f32>) -> pixelOutput_6
{
    if(isOver_0(position_14, _S69.at_22))
    {
        discard;
    }
    var _S70 : pixelOutput_6 = pixelOutput_6( vec4<f32>(0.0f, 0.0f, 0.0f, _S69.much_1) );
    return _S70;
}

struct Wire_0
{
    @builtin(position) position_15 : vec4<f32>,
    @location(0) at_23 : vec3<f32>,
    @location(1) share_6 : f32,
};

struct vertexInput_3
{
    @interpolate(flat) @location(0) at_24 : vec4<i32>,
    @location(1) normal_13 : vec4<f32>,
    @interpolate(flat) @location(2) uv_11 : vec2<i32>,
};

@vertex
fn wireVertex( _S71 : vertexInput_3) -> Wire_0
{
    var _S72 : Corner_0 = Corner_0( _S71.at_24, _S71.normal_13, _S71.uv_11 );
    var p_8 : vec3<f32> = placeOf_0(_S72);
    var way_3 : vec3<f32> = p_8 - place_0.eye_0;
    var _S73 : f32 = length(way_3);
    var _S74 : f32 = max(0.0070000002160668373f, 0.34999999403953552f * (_S73 / place_0.own_0.w));
    var o_3 : Wire_0;
    var _S75 : vec3<f32> = normalize(cross(_S71.normal_13.xyz, way_3)) * vec3<f32>(_S74);
    var _S76 : i32;
    if(((_S71.uv_11.y) < i32(0)))
    {
        _S76 = i32(-1);
    }
    else
    {
        _S76 = i32(1);
    }
    var _S77 : vec3<f32> = p_8 + _S75 * vec3<f32>(f32(_S76));
    o_3.at_23 = _S77;
    o_3.position_15 = forward_0((((vec4<f32>(_S77, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)])))), _S77, place_0.own_0.y);
    o_3.share_6 = clamp(0.0070000002160668373f / _S74, 0.079999998211860657f, 1.0f) * saturate((180.0f - _S73) / 110.0f) * abs(place_0.own_0.x);
    return o_3;
}

struct pixelOutput_7
{
    @location(0) output_7 : vec4<f32>,
};

struct pixelInput_7
{
    @location(0) at_25 : vec3<f32>,
    @location(1) share_7 : f32,
};

@fragment
fn wireFragment( _S78 : pixelInput_7, @builtin(position) position_16 : vec4<f32>) -> pixelOutput_7
{
    if(isOver_0(position_16, _S78.at_25))
    {
        discard;
    }
    var _S79 : pixelOutput_7 = pixelOutput_7( hazed_0(_S78.at_25, toned_0(i32(16)) * vec3<f32>(0.80000001192092896f)) * vec4<f32>(_S78.share_7) );
    return _S79;
}

struct Word_0
{
    @builtin(position) position_17 : vec4<f32>,
    @location(0) at_26 : vec3<f32>,
    @location(1) normal_14 : vec3<f32>,
    @location(2) uv_12 : vec2<f32>,
};

struct vertexInput_4
{
    @location(0) at_27 : vec3<f32>,
    @location(1) normal_15 : vec4<f32>,
    @interpolate(flat) @location(2) uv_13 : vec2<u32>,
};

@vertex
fn wordVertex( _S80 : vertexInput_4) -> Word_0
{
    var o_4 : Word_0;
    var _S81 : vec3<f32> = _S80.at_27 + vec3<f32>(0.0f, 0.0f, place_0.own_0.z);
    o_4.at_26 = _S81;
    o_4.normal_14 = _S80.normal_15.xyz;
    o_4.uv_12 = vec2<f32>(_S80.uv_13) / vec2<f32>(1024.0f);
    o_4.position_17 = forward_0((((vec4<f32>(_S81, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)])))), _S81, place_0.own_0.y + 0.0099999997764825821f);
    return o_4;
}

struct pixelOutput_8
{
    @location(0) output_8 : vec4<f32>,
};

struct pixelInput_8
{
    @location(0) at_28 : vec3<f32>,
    @location(1) normal_16 : vec3<f32>,
    @location(2) uv_14 : vec2<f32>,
};

@fragment
fn wordFragment( _S82 : pixelInput_8, @builtin(position) position_18 : vec4<f32>) -> pixelOutput_8
{
    var far_0 : f32 = (textureSample((laid_0), (slanted_0), (_S82.uv_14))).x;
    var soft_1 : f32 = clamp((fwidth((_S82.uv_14.x))) * 1024.0f / 8.0f * 0.80000001192092896f, 0.0099999997764825821f, 0.40000000596046448f);
    var _S83 : bool;
    if(isOver_0(position_18, _S82.at_28))
    {
        _S83 = true;
    }
    else
    {
        _S83 = ((dot(_S82.normal_16, _S82.at_28 - place_0.eye_0)) > 0.0f);
    }
    if(_S83)
    {
        discard;
    }
    var share_8 : f32 = smoothstep(0.75f - soft_1, 0.75f + soft_1, far_0) * abs(place_0.own_0.x);
    var _S84 : f32;
    if(isDark_0())
    {
        _S84 = 0.93999999761581421f;
    }
    else
    {
        _S84 = 1.0f;
    }
    var _S85 : pixelOutput_8 = pixelOutput_8( hazed_0(_S82.at_28, vec3<f32>(_S84)) * vec4<f32>(share_8) );
    return _S85;
}

