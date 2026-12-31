struct Tone_std140_0
{
    @align(16) colour_0 : vec4<f32>,
    @align(16) other_0 : vec4<f32>,
};

struct _Array_std140_Tone128_0
{
    @align(16) data_0 : array<Tone_std140_0, i32(128)>,
};

struct Model_std140_0
{
    @align(16) middle_0 : vec4<f32>,
    @align(16) scale_0 : vec4<f32>,
    @align(16) tones_0 : _Array_std140_Tone128_0,
};

@binding(0) @group(1) var<uniform> model_0 : Model_std140_0;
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

const WAYS_0 : array<vec2<f32>, i32(7)> = array<vec2<f32>, i32(7)>( vec2<f32>(0.77999997138977051f, 0.14499999582767487f), vec2<f32>(0.63999998569488525f, 0.55000001192092896f), vec2<f32>(1.0f, 0.2199999988079071f), vec2<f32>(0.80800002813339233f, 0.064999997615814209f), vec2<f32>(1.0f, 0.2669999897480011f), vec2<f32>(0.7369999885559082f, 0.064999997615814209f), vec2<f32>(0.68000000715255737f, 0.44999998807907104f) );
struct Pixel_0
{
    @location(0) position_0 : vec4<f32>,
     at_0 : vec3<f32>,
     height_0 : f32,
};

fn stand_0( at_1 : vec3<f32>,  height_1 : f32) -> Pixel_0
{
    var p_0 : Pixel_0;
    p_0.position_0 = (((vec4<f32>(at_1, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)]))));
    p_0.at_0 = at_1;
    p_0.height_0 = height_1;
    return p_0;
}

fn forward_0( position_1 : vec4<f32>,  at_2 : vec3<f32>,  by_0 : f32) -> vec4<f32>
{
    var _S1 : vec4<f32> = position_1;
    var way_0 : vec3<f32> = at_2 - place_0.eye_0;
    var _S2 : f32 = max(length(way_0), 0.0099999997764825821f);
    var q_0 : vec4<f32> = (((vec4<f32>(place_0.eye_0 + way_0 * vec3<f32>(max(1.0f - min(by_0 * _S2 / max(- way_0.z, 0.019999999552965164f * _S2), 4.0f * by_0) / _S2, 0.5f)), 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_1[i32(0)][i32(0)], place_0.clip_0.data_1[i32(1)][i32(0)], place_0.clip_0.data_1[i32(2)][i32(0)], place_0.clip_0.data_1[i32(3)][i32(0)], place_0.clip_0.data_1[i32(0)][i32(1)], place_0.clip_0.data_1[i32(1)][i32(1)], place_0.clip_0.data_1[i32(2)][i32(1)], place_0.clip_0.data_1[i32(3)][i32(1)], place_0.clip_0.data_1[i32(0)][i32(2)], place_0.clip_0.data_1[i32(1)][i32(2)], place_0.clip_0.data_1[i32(2)][i32(2)], place_0.clip_0.data_1[i32(3)][i32(2)], place_0.clip_0.data_1[i32(0)][i32(3)], place_0.clip_0.data_1[i32(1)][i32(3)], place_0.clip_0.data_1[i32(2)][i32(3)], place_0.clip_0.data_1[i32(3)][i32(3)]))));
    var _S3 : bool;
    if(((position_1.w) > 0.0099999997764825821f))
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

struct Face_0
{
    @builtin(position) position_2 : vec4<f32>,
    @location(0) at_3 : vec3<f32>,
    @location(1) normal_0 : vec4<f32>,
    @location(2) colour_1 : vec4<f32>,
    @interpolate(flat) @location(4) other_1 : vec4<f32>,
};

struct vertexInput_0
{
    @interpolate(flat) @location(0) at_4 : vec4<i32>,
    @interpolate(flat) @location(1) normal_1 : vec4<i32>,
};

@vertex
fn landmarkVertex( _S4 : vertexInput_0) -> Face_0
{
    var _S5 : i32 = _S4.at_4.w;
    var tone_0 : Tone_std140_0 = model_0.tones_0.data_0[(u32(_S5) & (u32(127)))];
    var at_5 : vec3<f32> = model_0.middle_0.xyz + vec3<f32>(_S4.at_4.xyz) * vec3<f32>(model_0.middle_0.w);
    var height_2 : f32 = at_5.z;
    var _S6 : vec2<f32> = at_5.xy * model_0.scale_0.xy;
    var _S7 : f32 = model_0.scale_0.z;
    var _S8 : f32;
    if((height_2 > 0.0f))
    {
        _S8 = height_2 * place_0.lift_0;
    }
    else
    {
        _S8 = height_2;
    }
    var at_6 : vec3<f32> = vec3<f32>(_S6, _S7 + _S8);
    var p_1 : Pixel_0 = stand_0(at_6, height_2);
    var f_0 : Face_0;
    var _S9 : vec4<f32>;
    if(((model_0.scale_0.w) > 0.0f))
    {
        _S9 = forward_0(p_1.position_0, at_6, 0.69999998807907104f);
    }
    else
    {
        _S9 = p_1.position_0;
    }
    f_0.position_2 = _S9;
    f_0.at_3 = at_6;
    f_0.normal_0 = vec4<f32>(vec3<f32>(_S4.normal_1.xyz) / vec3<f32>(127.0f), height_2);
    f_0.colour_1 = vec4<f32>(tone_0.colour_0.xyz * vec3<f32>((1.0f + (f32(((_S4.normal_1.w) & (i32(255)))) - 128.0f) / 250.0f)), f32((((_S5 >> (u32(8)))) & (i32(255)))) / 255.0f);
    f_0.other_1 = vec4<f32>(tone_0.colour_0.w, tone_0.other_0.xyz);
    return f_0;
}

@id(0) override ASKS_0 : bool = false;

fn dithered_0( position_3 : vec4<f32>,  shown_0 : f32) -> bool
{
    var p_2 : vec2<u32> = (vec2<u32>(position_3.xy) & (vec2<u32>(u32(3))));
    var _S10 : u32 = p_2.y;
    var x_0 : u32 = ((p_2.x) ^ (_S10));
    return (((f32((((((((((x_0 & (u32(1)))) << (u32(3)))) | (((((_S10 & (u32(1)))) << (u32(2))))))) | (((x_0 & (u32(2))))))) | (((((_S10 & (u32(2)))) >> (u32(1))))))) + 0.5f) / 16.0f) >= shown_0);
}

fn maskOf_0( pixel_0 : vec2<f32>) -> i32
{
    var _S11 : i32;
    if(((place_0.cut_0.z) <= 0.0f))
    {
        _S11 = i32(0);
    }
    else
    {
        var _S12 : f32;
        if(dithered_0(vec4<f32>(pixel_0, 0.0f, 1.0f), 1.0f - light_0.open_0.x))
        {
            _S12 = light_0.open_0.z;
        }
        else
        {
            _S12 = light_0.open_0.y;
        }
        _S11 = i32(_S12);
    }
    return _S11;
}

fn holds_0( p_3 : vec2<f32>,  mask_0 : i32) -> bool
{
    var q_1 : vec2<f32> = (p_3 - place_0.cut_0.xy) * place_0.cut_0.zw;
    var _S13 : bool;
    if((all(((q_1 > vec2<f32>(0.0f))))))
    {
        _S13 = (all(((q_1 < vec2<f32>(1.0f)))));
    }
    else
    {
        _S13 = false;
    }
    if(_S13)
    {
        var _S14 : vec3<f32> = vec3<f32>(q_1, f32(mask_0));
        _S13 = ((textureSampleLevel((masks_0), (soft_0), ((_S14)).xy, i32(((_S14)).z), (0.0f)).x) > 0.50196081399917603f);
    }
    else
    {
        _S13 = false;
    }
    return _S13;
}

fn leaves_0( mask_1 : i32,  at_7 : vec3<f32>) -> bool
{
    if(mask_1 == i32(0))
    {
        return false;
    }
    if(holds_0(at_7.xy, mask_1))
    {
        return true;
    }
    var _S15 : f32;
    if(mask_1 == i32(light_0.open_0.z))
    {
        _S15 = light_0.tops_0.y;
    }
    else
    {
        _S15 = light_0.tops_0.x;
    }
    var top_0 : f32 = _S15 - place_0.eye_0.z;
    var p_4 : vec3<f32> = at_7 - place_0.eye_0;
    var _S16 : bool;
    if((top_0 < -0.5f))
    {
        _S16 = ((p_4.z) > (top_0 + 0.10000000149011612f));
    }
    else
    {
        _S16 = false;
    }
    if(_S16)
    {
        _S16 = ((p_4.z) < -0.10000000149011612f);
    }
    else
    {
        _S16 = false;
    }
    if(_S16)
    {
        _S16 = holds_0(place_0.eye_0.xy + p_4.xy * vec2<f32>((top_0 / p_4.z)), mask_1);
    }
    else
    {
        _S16 = false;
    }
    return _S16;
}

fn isOut_0( position_4 : vec4<f32>,  at_8 : vec3<f32>) -> bool
{
    var _S17 : bool;
    if(ASKS_0)
    {
        _S17 = leaves_0(maskOf_0(position_4.xy), at_8);
    }
    else
    {
        _S17 = false;
    }
    return _S17;
}

fn isGone_0( f_1 : Face_0) -> bool
{
    var shown_1 : f32 = place_0.own_0.x;
    var _S18 : bool;
    if(isOut_0(f_1.position_2, f_1.at_3))
    {
        _S18 = true;
    }
    else
    {
        if((shown_1 >= 0.0f))
        {
            _S18 = dithered_0(f_1.position_2, shown_1);
        }
        else
        {
            _S18 = !dithered_0(f_1.position_2, 1.0f + shown_1);
        }
    }
    return _S18;
}

fn hazed_0( at_9 : vec3<f32>,  colour_2 : vec3<f32>) -> vec4<f32>
{
    return vec4<f32>(mix(mix(colour_2, light_0.ground_0.xyz, vec3<f32>((light_0.ground_0.w * smoothstep(0.5f, 1.0f, length(at_9.xy - place_0.middle_1) / place_0.reach_0)))), light_0.ground_0.xyz, vec3<f32>(light_0.open_0.w)), 1.0f) * vec4<f32>(light_0.roof_0.w);
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_10 : vec3<f32>,
    @location(1) normal_2 : vec4<f32>,
    @location(2) colour_3 : vec4<f32>,
    @interpolate(flat) @location(4) other_2 : vec4<f32>,
};

@fragment
fn landmarkFragment( _S19 : pixelInput_0, @builtin(position) position_5 : vec4<f32>) -> pixelOutput_0
{
    var _S20 : Face_0 = Face_0( position_5, _S19.at_10, _S19.normal_2, _S19.colour_3, _S19.other_2 );
    var gloss_0 : f32 = _S19.other_2.x;
    var course_0 : f32 = _S19.other_2.y;
    var plain_0 : f32 = _S19.other_2.z;
    var _S21 : f32 = _S19.normal_2.w;
    var rows_0 : f32 = _S21 / max(course_0, 0.0099999997764825821f);
    var wide_0 : f32 = (fwidth((rows_0)));
    if(isGone_0(_S20))
    {
        discard;
    }
    var n_0 : vec3<f32> = normalize(_S19.normal_2.xyz);
    var view_0 : vec3<f32> = normalize(place_0.eye_0 - _S19.at_10);
    var shade_0 : f32 = light_0.sun_0.w;
    var lit_0 : f32 = 1.0f - shade_0 * (0.5f - 0.5f * dot(n_0, light_0.sun_0.xyz));
    var _S22 : f32 = n_0.z;
    var roof_1 : f32 = smoothstep(0.25f, 0.40000000596046448f, _S22);
    var isDark_0 : bool;
    if(((light_0.kind_0.x) > 0.0f))
    {
        isDark_0 = ((light_0.kind_0.y) <= 0.0f);
    }
    else
    {
        isDark_0 = false;
    }
    var way_1 : i32 = i32(_S19.other_2.w);
    var _S23 : bool;
    if((way_1 > i32(0)))
    {
        _S23 = (roof_1 > 0.0f);
    }
    else
    {
        _S23 = false;
    }
    var _S24 : f32;
    if(_S23)
    {
        var flat_0 : f32 = 1.0f - shade_0 * (0.5f - 0.5f * light_0.sun_0.z);
        if(isDark_0)
        {
            _S24 = WAYS_0[way_1 - i32(1)].y;
        }
        else
        {
            _S24 = WAYS_0[way_1 - i32(1)].x;
        }
        var _S25 : vec3<f32> = vec3<f32>(_S24) * vec3<f32>((lit_0 / flat_0));
        if(isDark_0)
        {
            _S24 = 1.0f;
        }
        else
        {
            _S24 = 0.9779999852180481f;
        }
        var _S26 : pixelOutput_0 = pixelOutput_0( hazed_0(_S19.at_10, _S25 * vec3<f32>(_S24)) );
        return _S26;
    }
    var _S27 : vec3<f32> = light_0.wall_0.xyz;
    if(((model_0.scale_0.w) > 0.0f))
    {
    }
    else
    {
        isDark_0 = false;
    }
    if(isDark_0)
    {
        _S24 = 1.4500000476837158f;
    }
    else
    {
        _S24 = 1.0f;
    }
    var wall_1 : vec3<f32> = _S27 * vec3<f32>(_S24);
    var _S28 : vec3<f32> = vec3<f32>(roof_1);
    var _S29 : vec3<f32> = vec3<f32>(1.0f);
    var c_0 : vec3<f32> = min(_S19.colour_3.xyz * mix(mix(wall_1 / light_0.wall_0.xyz, vec3<f32>(vec3<i32>(i32(1))), _S28), mix(wall_1, light_0.roof_0.xyz, _S28), vec3<f32>(plain_0)) * vec3<f32>(lit_0), _S29) * vec3<f32>((1.0f - (1.0f - _S19.colour_3.w) * mix(0.5f, 0.30000001192092896f, plain_0))) * vec3<f32>((1.0f - plain_0 * light_0.wall_0.w * (1.0f - roof_1) * exp(- max(_S21, 0.0f) / 2.7999999523162842f)));
    var c_1 : vec3<f32>;
    if(((light_0.kind_0.y) > 0.0f))
    {
        if((course_0 > 0.0f))
        {
            isDark_0 = ((abs(_S22)) < 0.5f);
        }
        else
        {
            isDark_0 = false;
        }
        if(isDark_0)
        {
            c_1 = c_0 * vec3<f32>((1.0f - 0.12999999523162842f * (1.0f - smoothstep(0.0f, max(0.070000000298023224f, wide_0), abs(fract(rows_0 + 0.5f) - 0.5f))) * saturate(1.2999999523162842f - wide_0 * 2.5999999046325684f)));
        }
        else
        {
            c_1 = c_0;
        }
        var edge_0 : f32 = 1.0f - saturate(dot(n_0, view_0));
        c_1 = mix(c_1, vec3<f32>(0.91399997472763062f, 0.93699997663497925f, 0.95300000905990601f), vec3<f32>((gloss_0 * (0.34999999403953552f + 0.64999997615814209f * edge_0 * edge_0 * edge_0 * edge_0))));
    }
    else
    {
        c_1 = c_0;
    }
    var _S30 : pixelOutput_0 = pixelOutput_0( hazed_0(_S19.at_10, min(c_1, _S29)) );
    return _S30;
}

