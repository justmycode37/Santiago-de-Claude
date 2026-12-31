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
};

@binding(1) @group(0) var<uniform> place_0 : Place_std140_0;
struct Light_std140_0
{
    @align(16) sun_0 : vec4<f32>,
    @align(16) wall_0 : vec4<f32>,
    @align(16) roof_0 : vec4<f32>,
    @align(16) ground_0 : vec4<f32>,
    @align(16) kind_0 : vec4<f32>,
};

@binding(0) @group(0) var<uniform> light_0 : Light_std140_0;
@binding(0) @group(2) var letters_0 : texture_2d<f32>;

@binding(1) @group(2) var smooth_0 : sampler;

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
    @location(6) far_0 : f32,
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
    o_0.far_0 = p_0.w;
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
    return ((light_0.kind_0.x) > 0.5f);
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
    var _S12 : f32 = max(d_1.y, 0.0040000001899898052f);
    var c_4 : vec3<f32>;
    if(tone_3 == i32(17))
    {
        var x_1 : f32 = fract(at_4.x / 0.60000002384185791f) * 0.60000002384185791f;
        var _S13 : f32 = max(d_1.x, 0.0040000001899898052f);
        var s_0 : f32;
        if((_S13 > 0.60000002384185791f))
        {
            s_0 = 0.43333330750465393f;
        }
        else
        {
            s_0 = stripe_0(x_1, 0.17000000178813934f, 0.43000000715255737f, _S13) + stripe_0(x_1 + 0.60000002384185791f, 0.17000000178813934f, 0.43000000715255737f, _S13) + stripe_0(x_1 - 0.60000002384185791f, 0.17000000178813934f, 0.43000000715255737f, _S13);
        }
        c_4 = mix(c_3, sleeper_0, vec3<f32>((s_0 * (stripe_0(across_0, -1.0f, 1.6799999475479126f, _S12) * (1.0f - smoothstep(0.11999999731779099f, 0.5f, _S13))))));
    }
    else
    {
        c_4 = c_3;
    }
    return mix(c_4, toned_0(i32(4)), vec3<f32>((stripe_0(across_0, 0.95200002193450928f, 1.0479999780654907f, _S12) * mix(1.0f, 0.5f, smoothstep(0.15000000596046448f, 1.2000000476837158f, _S12)))));
}

fn isPhoto_0() -> bool
{
    return ((light_0.kind_0.y) > 0.5f);
}

fn coloured_0( at_5 : vec3<f32>,  normal_3 : vec3<f32>,  uv_3 : vec2<f32>,  d_2 : vec2<f32>,  shade_1 : f32,  tone_4 : i32) -> vec3<f32>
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
    var _S14 : bool;
    if(tone_4 == i32(17))
    {
        _S14 = true;
    }
    else
    {
        _S14 = tone_4 == i32(18);
    }
    if(_S14)
    {
        const _S15 : vec2<f32> = vec2<f32>(32.0f, 512.0f);
        c_5 = track_0(uv_3 / _S15, d_2 / _S15, tone_4);
    }
    else
    {
    }
    if(tone_4 == i32(19))
    {
        var v_0 : f32 = uv_3.y / 512.0f;
        var _S16 : f32 = max(d_2.y / 512.0f, 0.0020000000949949026f);
        var from_0 : f32 = mix(1.0f, 0.34999999403953552f, smoothstep(0.05000000074505806f, 0.40000000596046448f, _S16));
        var _S17 : bool = isDark_0();
        var _S18 : vec3<f32>;
        if(_S17)
        {
            _S18 = vec3<f32>(0.80000001192092896f);
        }
        else
        {
            _S18 = vec3<f32>(1.1200000047683716f);
        }
        var _S19 : f32 = stripe_0(v_0, 0.77999997138977051f, 0.93000000715255737f, _S16) * from_0;
        var _S20 : f32;
        if(_S17)
        {
            _S20 = 0.80000001192092896f;
        }
        else
        {
            _S20 = 1.0f;
        }
        var c_6 : vec3<f32> = mix(c_5, _S18, vec3<f32>((_S19 * _S20)));
        if(!_S17)
        {
            c_5 = c_6 * vec3<f32>((1.0f - 0.10000000149011612f * from_0 * (stripe_0(v_0, 0.72000002861022949f, 0.77999997138977051f, _S16) + stripe_0(v_0, 0.93000000715255737f, 0.99000000953674316f, _S16))));
        }
        else
        {
            c_5 = c_6;
        }
    }
    else
    {
    }
    var _S21 : f32 = n_1.z;
    var roof_1 : f32 = smoothstep(0.25f, 0.40000000596046448f, _S21);
    var lit_0 : f32 = 0.5f + 0.5f * dot(n_1, light_0.sun_0.xyz);
    if(isPhoto_0())
    {
        _S14 = tone_4 != i32(6);
    }
    else
    {
        _S14 = false;
    }
    if(_S14)
    {
        _S14 = tone_4 != i32(7);
    }
    else
    {
        _S14 = false;
    }
    if(_S14)
    {
        if((tone_4 >= i32(10)))
        {
            _S14 = (tone_4 <= i32(12));
        }
        else
        {
            _S14 = false;
        }
        _S14 = !_S14;
    }
    else
    {
        _S14 = false;
    }
    if(_S14)
    {
        c_5 = min(c_5, vec3<f32>(vec3<i32>(i32(1)))) * vec3<f32>(0.72000002861022949f);
    }
    else
    {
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

fn coloured_1( p_1 : Seen_0) -> vec3<f32>
{
    return coloured_0(p_1.at_2, p_1.normal_1, p_1.uv_1, (fwidth((p_1.uv_1))), p_1.shade_0, p_1.tone_1);
}

fn dithered_0( position_2 : vec4<f32>,  shown_0 : f32) -> bool
{
    var p_2 : vec2<u32> = (vec2<u32>(position_2.xy) & (vec2<u32>(u32(3))));
    var _S22 : u32 = p_2.y;
    var x_2 : u32 = ((p_2.x) ^ (_S22));
    return (((f32((((((((((x_2 & (u32(1)))) << (u32(3)))) | (((((_S22 & (u32(1)))) << (u32(2))))))) | (((x_2 & (u32(2))))))) | (((((_S22 & (u32(2)))) >> (u32(1))))))) + 0.5f) / 16.0f) >= shown_0);
}

fn isAway_0( position_3 : vec4<f32>) -> bool
{
    var _S23 : bool;
    if(((place_0.own_0.x) >= 0.0f))
    {
        _S23 = dithered_0(position_3, place_0.own_0.x);
    }
    else
    {
        _S23 = !dithered_0(position_3, 1.0f + place_0.own_0.x);
    }
    return _S23;
}

fn hazed_0( at_6 : vec3<f32>,  colour_0 : vec3<f32>) -> vec4<f32>
{
    return vec4<f32>(mix(colour_0, light_0.ground_0.xyz, vec3<f32>((light_0.ground_0.w * smoothstep(0.5f, 1.0f, length(at_6.xy - place_0.middle_1) / place_0.reach_0)))), 1.0f) * vec4<f32>(light_0.roof_0.w);
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_7 : vec3<f32>,
    @location(1) normal_4 : vec3<f32>,
    @location(2) uv_4 : vec2<f32>,
    @location(3) shade_2 : f32,
    @location(4) share_1 : f32,
    @interpolate(flat) @location(5) tone_5 : i32,
    @location(6) far_1 : f32,
};

@fragment
fn stationFragment( _S24 : pixelInput_0, @builtin(position) position_4 : vec4<f32>) -> pixelOutput_0
{
    var _S25 : Seen_0 = Seen_0( position_4, _S24.at_7, _S24.normal_4, _S24.uv_4, _S24.shade_2, _S24.share_1, _S24.tone_5, _S24.far_1 );
    var c_9 : vec3<f32> = coloured_1(_S25);
    if(isAway_0(position_4))
    {
        discard;
    }
    var _S26 : pixelOutput_0 = pixelOutput_0( hazed_0(_S24.at_7, c_9) );
    return _S26;
}

fn distance_0( far_2 : f32) -> vec4<f32>
{
    var n_2 : u32 = u32(saturate(place_0.nearest_0 / far_2) * 1.6777215e+07f);
    return vec4<f32>(vec3<f32>((vec3<u32>((n_2 >> (u32(16))), (n_2 >> (u32(8))), n_2) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f), 1.0f);
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_8 : vec3<f32>,
    @location(1) normal_5 : vec3<f32>,
    @location(2) uv_5 : vec2<f32>,
    @location(3) shade_3 : f32,
    @location(4) share_2 : f32,
    @interpolate(flat) @location(5) tone_6 : i32,
    @location(6) far_3 : f32,
};

@fragment
fn stationDistance( _S27 : pixelInput_1, @builtin(position) position_5 : vec4<f32>) -> pixelOutput_1
{
    if(isAway_0(position_5))
    {
        discard;
    }
    var _S28 : pixelOutput_1 = pixelOutput_1( distance_0(_S27.far_3) );
    return _S28;
}

struct pixelOutput_2
{
    @location(0) output_2 : vec4<f32>,
};

struct pixelInput_2
{
    @location(0) at_9 : vec3<f32>,
    @location(1) normal_6 : vec3<f32>,
    @location(2) uv_6 : vec2<f32>,
    @location(3) shade_4 : f32,
    @location(4) share_3 : f32,
    @interpolate(flat) @location(5) tone_7 : i32,
    @location(6) far_4 : f32,
};

@fragment
fn paneFragment( _S29 : pixelInput_2, @builtin(position) position_6 : vec4<f32>) -> pixelOutput_2
{
    if(isAway_0(position_6))
    {
        discard;
    }
    var n_3 : vec3<f32> = normalize(_S29.normal_6);
    var c_10 : vec3<f32>;
    if(isPhoto_0())
    {
        c_10 = vec3<f32>(0.60000002384185791f, 0.60000002384185791f, 0.5899999737739563f);
    }
    else
    {
        if(isDark_0())
        {
            c_10 = vec3<f32>(0.23499999940395355f, 0.23999999463558197f, 0.24500000476837158f);
        }
        else
        {
            c_10 = vec3<f32>(0.875f, 0.88499999046325684f, 0.88999998569488525f);
        }
    }
    var n_4 : vec3<f32>;
    if(((dot(n_3, _S29.at_9 - place_0.eye_0)) > 0.0f))
    {
        n_4 = (vec3<f32>(0) - n_3);
    }
    else
    {
        n_4 = n_3;
    }
    var _S30 : vec4<f32> = hazed_0(_S29.at_9, c_10 * vec3<f32>((1.0f - light_0.sun_0.w * (1.0f - (0.5f + 0.5f * dot(n_4, light_0.sun_0.xyz))))));
    var _S31 : f32;
    if(((n_4.z) > 0.25f))
    {
        _S31 = 0.75f;
    }
    else
    {
        _S31 = 1.0f;
    }
    var _S32 : pixelOutput_2 = pixelOutput_2( _S30 * vec4<f32>(_S31) );
    return _S32;
}

struct pixelOutput_3
{
    @location(0) output_3 : vec4<f32>,
};

struct pixelInput_3
{
    @location(0) at_10 : vec3<f32>,
    @location(1) normal_7 : vec3<f32>,
    @location(2) uv_7 : vec2<f32>,
    @location(3) shade_5 : f32,
    @location(4) share_4 : f32,
    @interpolate(flat) @location(5) tone_8 : i32,
    @location(6) far_5 : f32,
};

@fragment
fn tailFragment( _S33 : pixelInput_3, @builtin(position) position_7 : vec4<f32>) -> pixelOutput_3
{
    var _S34 : Seen_0 = Seen_0( position_7, _S33.at_10, _S33.normal_7, _S33.uv_7, _S33.shade_5, _S33.share_4, _S33.tone_8, _S33.far_5 );
    var _S35 : pixelOutput_3 = pixelOutput_3( hazed_0(_S33.at_10, coloured_1(_S34)) * vec4<f32>(smoothstep(0.0f, 1.0f, _S33.share_4)) * vec4<f32>(abs(place_0.own_0.x)) );
    return _S35;
}

struct pixelOutput_4
{
    @location(0) output_4 : vec4<f32>,
};

struct pixelInput_4
{
    @location(0) at_11 : vec3<f32>,
    @location(1) normal_8 : vec3<f32>,
    @location(2) uv_8 : vec2<f32>,
    @location(3) shade_6 : f32,
    @location(4) share_5 : f32,
    @interpolate(flat) @location(5) tone_9 : i32,
    @location(6) far_6 : f32,
};

@fragment
fn glassFragment( _S36 : pixelInput_4, @builtin(position) position_8 : vec4<f32>) -> pixelOutput_4
{
    var _S37 : pixelOutput_4 = pixelOutput_4( hazed_0(_S36.at_11, toned_0(i32(15))) * vec4<f32>(mix(0.20000000298023224f, 0.55000001192092896f, pow(1.0f - abs(dot(normalize(_S36.normal_8), normalize(_S36.at_11 - place_0.eye_0))), 3.0f))) * vec4<f32>(abs(place_0.own_0.x)) );
    return _S37;
}

fn mouthOver_0( which_0 : i32) -> f32
{
    return station_0.mouths_0.data_0[which_0].height_0 + 0.029999999329447746f + place_0.own_0.z - place_0.eye_0.z;
}

struct InWell_0
{
    @builtin(position) position_9 : vec4<f32>,
    @location(0) at_12 : vec3<f32>,
    @location(1) normal_9 : vec3<f32>,
    @location(2) shade_7 : f32,
    @interpolate(flat) @location(3) which_1 : vec2<i32>,
    @location(4) far_7 : f32,
};

struct vertexInput_1
{
    @interpolate(flat) @location(0) at_13 : vec4<i32>,
    @location(1) normal_10 : vec4<f32>,
    @interpolate(flat) @location(2) uv_9 : vec2<i32>,
};

@vertex
fn wellVertex( _S38 : vertexInput_1) -> InWell_0
{
    var _S39 : Corner_0 = Corner_0( _S38.at_13, _S38.normal_10, _S38.uv_9 );
    var o_1 : InWell_0;
    var _S40 : vec3<f32> = placeOf_0(_S39);
    o_1.at_12 = _S40;
    o_1.normal_9 = _S38.normal_10.xyz;
    o_1.shade_7 = f32(((((_S38.at_13.w) >> (u32(8)))) & (i32(255)))) / 255.0f;
    var _S41 : i32 = clamp(_S38.uv_9.x, i32(0), i32(255));
    o_1.which_1 = vec2<i32>(_S41, toneOf_0(_S39));
    var _S42 : vec4<f32> = (((vec4<f32>(_S40, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)]))));
    var p_3 : vec4<f32> = _S42;
    o_1.far_7 = _S42.w;
    var way_1 : vec3<f32> = _S40 - place_0.eye_0;
    var h_0 : f32 = mouthOver_0(_S41);
    var _S43 : bool;
    if((h_0 < -0.5f))
    {
        _S43 = ((way_1.z) < h_0);
    }
    else
    {
        _S43 = false;
    }
    var t_0 : f32;
    if(_S43)
    {
        t_0 = h_0 / way_1.z;
    }
    else
    {
        t_0 = 1.0f;
    }
    var q_1 : vec3<f32> = place_0.eye_0 + way_1 * vec3<f32>(t_0);
    var own_1 : f32 = p_3.z / max(p_3.w, 0.0099999997764825821f);
    var there_0 : vec4<f32> = forward_0((((vec4<f32>(q_1, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)])))), q_1, place_0.own_0.y + 0.039999999105930328f);
    if(((p_3.w) > 0.5f))
    {
        _S43 = ((there_0.w) > 0.0099999997764825821f);
    }
    else
    {
        _S43 = false;
    }
    if(_S43)
    {
        p_3[i32(2)] = mix(there_0.z / there_0.w, own_1, 0.00019999999494757503f) * p_3.w;
    }
    var _S44 : vec4<f32>;
    if(((light_0.roof_0.w) < 1.0f))
    {
        _S44 = vec4<f32>(2.0f, 2.0f, 2.0f, 1.0f);
    }
    else
    {
        _S44 = p_3;
    }
    o_1.position_9 = _S44;
    return o_1;
}

fn isBeside_0( p_4 : InWell_0) -> bool
{
    var _S45 : i32 = p_4.which_1.x;
    var m_0 : Mouth_std140_0 = station_0.mouths_0.data_0[_S45];
    var h_1 : f32 = mouthOver_0(_S45);
    var way_2 : vec3<f32> = p_4.at_12 - place_0.eye_0;
    var d_3 : vec2<f32> = place_0.eye_0.xy + way_2.xy * vec2<f32>(min(1.0f, h_1 / min(way_2.z, h_1))) - station_0.mouths_0.data_0[_S45].middle_0;
    var a_1 : vec2<f32> = abs(vec2<f32>(dot(d_3, station_0.mouths_0.data_0[_S45].along_0), dot(d_3, vec2<f32>(- station_0.mouths_0.data_0[_S45].along_0.y, station_0.mouths_0.data_0[_S45].along_0.x))));
    var _S46 : bool;
    if((h_1 > -0.5f))
    {
        _S46 = true;
    }
    else
    {
        _S46 = ((a_1.x) > (m_0.half_0.x));
    }
    if(_S46)
    {
        _S46 = true;
    }
    else
    {
        _S46 = ((a_1.y) > (m_0.half_0.y));
    }
    if(_S46)
    {
        _S46 = true;
    }
    else
    {
        _S46 = dithered_0(p_4.position_9, abs(place_0.own_0.x));
    }
    return _S46;
}

struct pixelOutput_5
{
    @location(0) output_5 : vec4<f32>,
};

struct pixelInput_5
{
    @location(0) at_14 : vec3<f32>,
    @location(1) normal_11 : vec3<f32>,
    @location(2) shade_8 : f32,
    @interpolate(flat) @location(3) which_2 : vec2<i32>,
    @location(4) far_8 : f32,
};

@fragment
fn wellFragment( _S47 : pixelInput_5, @builtin(position) position_10 : vec4<f32>) -> pixelOutput_5
{
    var _S48 : InWell_0 = InWell_0( position_10, _S47.at_14, _S47.normal_11, _S47.shade_8, _S47.which_2, _S47.far_8 );
    if(isBeside_0(_S48))
    {
        discard;
    }
    var _S49 : pixelOutput_5 = pixelOutput_5( hazed_0(_S47.at_14, coloured_0(_S47.at_14, _S47.normal_11, vec2<f32>(0.0f, 3200.0f), vec2<f32>(vec2<i32>(i32(1))), _S47.shade_8, _S47.which_2.y) * vec3<f32>(mix(0.41999998688697815f, 1.0f, exp(- max(0.0f, mouthOver_0(_S47.which_2.x) - (_S47.at_14.z - place_0.eye_0.z)) / 3.2000000476837158f)))) );
    return _S49;
}

struct pixelOutput_6
{
    @location(0) output_6 : vec4<f32>,
};

struct pixelInput_6
{
    @location(0) at_15 : vec3<f32>,
    @location(1) normal_12 : vec3<f32>,
    @location(2) shade_9 : f32,
    @interpolate(flat) @location(3) which_3 : vec2<i32>,
    @location(4) far_9 : f32,
};

@fragment
fn wellDistance( _S50 : pixelInput_6, @builtin(position) position_11 : vec4<f32>) -> pixelOutput_6
{
    var _S51 : InWell_0 = InWell_0( position_11, _S50.at_15, _S50.normal_12, _S50.shade_9, _S50.which_3, _S50.far_9 );
    if(isBeside_0(_S51))
    {
        discard;
    }
    var _S52 : pixelOutput_6 = pixelOutput_6( distance_0(_S50.far_9) );
    return _S52;
}

struct Shadow_0
{
    @builtin(position) position_12 : vec4<f32>,
    @location(0) much_0 : f32,
};

struct vertexInput_2
{
    @interpolate(flat) @location(0) at_16 : vec4<i32>,
    @location(1) normal_13 : vec4<f32>,
    @interpolate(flat) @location(2) uv_10 : vec2<i32>,
};

@vertex
fn shadowVertex( _S53 : vertexInput_2, @builtin(instance_index) copy_0 : u32) -> Shadow_0
{
    var _S54 : Corner_0 = Corner_0( _S53.at_16, _S53.normal_13, _S53.uv_10 );
    var high_0 : f32 = f32(_S53.uv_10.y) / 32.0f;
    var p_5 : vec3<f32> = placeOf_0(_S54);
    p_5[i32(2)] = p_5[i32(2)] - (high_0 - 0.029999999329447746f);
    var _S55 : vec2<f32> = p_5.xy;
    var _S56 : f32;
    if(((copy_0 & (u32(1)))) != u32(0))
    {
        _S56 = 0.80000001192092896f;
    }
    else
    {
        _S56 = -0.80000001192092896f;
    }
    var _S57 : f32;
    if(((copy_0 & (u32(2)))) != u32(0))
    {
        _S57 = 0.80000001192092896f;
    }
    else
    {
        _S57 = -0.80000001192092896f;
    }
    var _S58 : vec2<f32> = _S55 + (vec2<f32>(_S56, _S57) - light_0.sun_0.xy / vec2<f32>(light_0.sun_0.z) * vec2<f32>(high_0) * vec2<f32>(0.40000000596046448f));
    p_5.x = _S58.x;
    p_5.y = _S58.y;
    var o_2 : Shadow_0;
    var _S59 : bool;
    if(((_S53.normal_13.z) < 0.25f))
    {
        _S59 = true;
    }
    else
    {
        _S59 = (high_0 < 1.0f);
    }
    var _S60 : vec4<f32>;
    if(_S59)
    {
        _S60 = vec4<f32>(2.0f, 2.0f, 2.0f, 1.0f);
    }
    else
    {
        _S60 = forward_0((((vec4<f32>(p_5, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)])))), p_5, place_0.own_0.y + 0.20000000298023224f);
    }
    o_2.position_12 = _S60;
    o_2.much_0 = light_0.wall_0.w * 0.23999999463558197f * (1.0f - smoothstep(600.0f, 1500.0f, length(p_5 - place_0.eye_0))) * abs(place_0.own_0.x);
    return o_2;
}

struct pixelOutput_7
{
    @location(0) output_7 : vec4<f32>,
};

struct pixelInput_7
{
    @location(0) much_1 : f32,
};

@fragment
fn shadowFragment( _S61 : pixelInput_7, @builtin(position) position_13 : vec4<f32>) -> pixelOutput_7
{
    var _S62 : pixelOutput_7 = pixelOutput_7( vec4<f32>(0.0f, 0.0f, 0.0f, _S61.much_1) );
    return _S62;
}

struct Wire_0
{
    @builtin(position) position_14 : vec4<f32>,
    @location(0) at_17 : vec3<f32>,
    @location(1) share_6 : f32,
};

struct vertexInput_3
{
    @interpolate(flat) @location(0) at_18 : vec4<i32>,
    @location(1) normal_14 : vec4<f32>,
    @interpolate(flat) @location(2) uv_11 : vec2<i32>,
};

@vertex
fn wireVertex( _S63 : vertexInput_3) -> Wire_0
{
    var _S64 : Corner_0 = Corner_0( _S63.at_18, _S63.normal_14, _S63.uv_11 );
    var p_6 : vec3<f32> = placeOf_0(_S64);
    var way_3 : vec3<f32> = p_6 - place_0.eye_0;
    var _S65 : f32 = length(way_3);
    var _S66 : f32 = max(0.0070000002160668373f, 0.34999999403953552f * (_S65 / place_0.own_0.w));
    var o_3 : Wire_0;
    var _S67 : vec3<f32> = normalize(cross(_S63.normal_14.xyz, way_3)) * vec3<f32>(_S66);
    var _S68 : i32;
    if(((_S63.uv_11.y) < i32(0)))
    {
        _S68 = i32(-1);
    }
    else
    {
        _S68 = i32(1);
    }
    var _S69 : vec3<f32> = p_6 + _S67 * vec3<f32>(f32(_S68));
    o_3.at_17 = _S69;
    o_3.position_14 = forward_0((((vec4<f32>(_S69, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)])))), _S69, place_0.own_0.y);
    o_3.share_6 = clamp(0.0070000002160668373f / _S66, 0.079999998211860657f, 1.0f) * saturate((180.0f - _S65) / 110.0f) * abs(place_0.own_0.x);
    return o_3;
}

struct pixelOutput_8
{
    @location(0) output_8 : vec4<f32>,
};

struct pixelInput_8
{
    @location(0) at_19 : vec3<f32>,
    @location(1) share_7 : f32,
};

@fragment
fn wireFragment( _S70 : pixelInput_8, @builtin(position) position_15 : vec4<f32>) -> pixelOutput_8
{
    var _S71 : pixelOutput_8 = pixelOutput_8( hazed_0(_S70.at_19, toned_0(i32(16)) * vec3<f32>(0.80000001192092896f)) * vec4<f32>(_S70.share_7) );
    return _S71;
}

struct Word_0
{
    @builtin(position) position_16 : vec4<f32>,
    @location(0) at_20 : vec3<f32>,
    @location(1) normal_15 : vec3<f32>,
    @location(2) uv_12 : vec2<f32>,
};

struct vertexInput_4
{
    @location(0) at_21 : vec3<f32>,
    @location(1) normal_16 : vec4<f32>,
    @interpolate(flat) @location(2) uv_13 : vec2<u32>,
};

@vertex
fn wordVertex( _S72 : vertexInput_4) -> Word_0
{
    var o_4 : Word_0;
    var _S73 : vec3<f32> = _S72.at_21 + vec3<f32>(0.0f, 0.0f, place_0.own_0.z);
    o_4.at_20 = _S73;
    o_4.normal_15 = _S72.normal_16.xyz;
    o_4.uv_12 = vec2<f32>(_S72.uv_13) / vec2<f32>(1024.0f);
    o_4.position_16 = forward_0((((vec4<f32>(_S73, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)])))), _S73, place_0.own_0.y + 0.0099999997764825821f);
    return o_4;
}

struct pixelOutput_9
{
    @location(0) output_9 : vec4<f32>,
};

struct pixelInput_9
{
    @location(0) at_22 : vec3<f32>,
    @location(1) normal_17 : vec3<f32>,
    @location(2) uv_14 : vec2<f32>,
};

@fragment
fn wordFragment( _S74 : pixelInput_9, @builtin(position) position_17 : vec4<f32>) -> pixelOutput_9
{
    var far_10 : f32 = (textureSample((letters_0), (smooth_0), (_S74.uv_14))).x;
    var soft_0 : f32 = clamp((fwidth((_S74.uv_14.x))) * 1024.0f / 8.0f * 0.80000001192092896f, 0.0099999997764825821f, 0.40000000596046448f);
    if(((dot(_S74.normal_17, _S74.at_22 - place_0.eye_0)) > 0.0f))
    {
        discard;
    }
    var share_8 : f32 = smoothstep(0.75f - soft_0, 0.75f + soft_0, far_10) * abs(place_0.own_0.x);
    var _S75 : f32;
    if(isDark_0())
    {
        _S75 = 0.93999999761581421f;
    }
    else
    {
        _S75 = 1.0f;
    }
    var _S76 : pixelOutput_9 = pixelOutput_9( hazed_0(_S74.at_22, vec3<f32>(_S75)) * vec4<f32>(share_8) );
    return _S76;
}

