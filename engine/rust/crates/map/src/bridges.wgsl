struct Own_std140_0
{
    @align(16) unit_0 : vec4<f32>,
};

@binding(0) @group(1) var<uniform> own_0 : Own_std140_0;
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
    @align(16) own_1 : vec4<f32>,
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

struct Pixel_0
{
    @location(0) position_0 : vec4<f32>,
     at_0 : vec3<f32>,
     height_0 : f32,
     far_0 : f32,
};

fn stand_0( at_1 : vec3<f32>,  height_1 : f32) -> Pixel_0
{
    var p_0 : Pixel_0;
    var _S1 : vec4<f32> = (((vec4<f32>(at_1, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
    p_0.position_0 = _S1;
    p_0.at_0 = at_1;
    p_0.height_0 = height_1;
    p_0.far_0 = _S1.w;
    return p_0;
}

fn forward_0( position_1 : vec4<f32>,  at_2 : vec3<f32>,  by_0 : f32) -> vec4<f32>
{
    var _S2 : vec4<f32> = position_1;
    var way_0 : vec3<f32> = at_2 - place_0.eye_0;
    var _S3 : f32 = max(length(way_0), 0.0099999997764825821f);
    var q_0 : vec4<f32> = (((vec4<f32>(place_0.eye_0 + way_0 * vec3<f32>(max(1.0f - min(by_0 * _S3 / max(- way_0.z, 0.019999999552965164f * _S3), 4.0f * by_0) / _S3, 0.5f)), 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
    var _S4 : bool;
    if(((position_1.w) > 0.0099999997764825821f))
    {
        _S4 = ((q_0.w) > 0.0099999997764825821f);
    }
    else
    {
        _S4 = false;
    }
    if(_S4)
    {
        _S2[i32(2)] = max(q_0.z / q_0.w, 0.0f) * _S2.w;
    }
    return _S2;
}

struct Bridge_0
{
    @builtin(position) position_2 : vec4<f32>,
    @location(0) at_3 : vec3<f32>,
    @location(1) normal_0 : vec3<f32>,
    @location(2) beside_0 : vec3<f32>,
    @location(3) share_0 : vec3<f32>,
    @interpolate(flat) @location(4) tone_0 : u32,
};

struct vertexInput_0
{
    @interpolate(flat) @location(0) at_4 : vec4<i32>,
    @location(1) normal_1 : vec4<f32>,
    @interpolate(flat) @location(2) tone_1 : vec4<u32>,
    @interpolate(flat) @location(3) more_0 : vec2<i32>,
};

@vertex
fn bridgeVertex( _S5 : vertexInput_0) -> Bridge_0
{
    var _S6 : u32 = _S5.tone_1.w;
    var tone_2 : u32 = (_S6 & (u32(15)));
    var edge_0 : u32 = (u32(_S5.more_0.x) & (u32(65535)));
    var at_5 : vec3<f32> = vec3<f32>(_S5.at_4.xyz) * vec3<f32>(own_0.unit_0.x);
    var n_0 : vec3<f32> = _S5.normal_1.xyz;
    at_5[i32(2)] = at_5[i32(2)] + own_0.unit_0.y;
    var beside_1 : f32 = f32(_S5.at_4.w) * 0.0099999997764825821f;
    var _S7 : f32 = f32(_S5.more_0.y);
    var high_0 : f32 = _S7 * 0.10000000149011612f;
    var side_0 : f32 = f32(edge_0) * 0.0099999997764825821f;
    var _S8 : f32 = max(length(at_5 - place_0.eye_0), 0.0099999997764825821f);
    var isLaid_0 : bool = (_S6 >= u32(16));
    if(!isLaid_0)
    {
        at_5[i32(2)] = at_5[i32(2)] - (1.0f - place_0.lift_0) * max(high_0, 0.0f);
    }
    var _S9 : bool = tone_2 == u32(9);
    var _S10 : bool;
    if(_S9)
    {
        _S10 = true;
    }
    else
    {
        _S10 = tone_2 == u32(13);
    }
    if(_S10)
    {
        _S10 = true;
    }
    else
    {
        if(tone_2 == u32(10))
        {
            _S10 = (side_0 > 0.0f);
        }
        else
        {
            _S10 = false;
        }
    }
    var there_0 : f32;
    if(_S10)
    {
        if(_S9)
        {
            there_0 = 1800.0f;
        }
        else
        {
            there_0 = 1100.0f;
        }
        var there_1 : f32 = 1.0f - smoothstep(there_0 * 0.69999998807907104f, there_0, _S8);
        at_5[i32(2)] = at_5[i32(2)] - side_0 * (1.0f - there_1) * place_0.lift_0;
        there_0 = there_1;
    }
    else
    {
        there_0 = 1.0f;
    }
    var n_1 : vec3<f32>;
    if(tone_2 == u32(10))
    {
        var _S11 : f32 = abs(beside_1);
        var across_0 : vec3<f32> = normalize(cross(n_0, (at_5 - place_0.eye_0) / vec3<f32>(_S8)) + vec3<f32>(0.0f, 0.0f, 9.9999997473787516e-05f));
        at_5 = at_5 + across_0 * vec3<f32>((max(_S11, min(0.64999997615814209f * _S8 / place_0.own_1.x, _S11 * 5.0f)) * there_0)) * vec3<f32>(f32((i32(sign((beside_1))))));
        var n_2 : vec3<f32> = normalize(cross(across_0, n_0));
        if(((n_2.z) < 0.0f))
        {
            n_1 = (vec3<f32>(0) - n_2);
        }
        else
        {
            n_1 = n_2;
        }
    }
    else
    {
        n_1 = n_0;
    }
    var high_1 : f32;
    var before_0 : f32;
    var line_0 : f32;
    if(isLaid_0)
    {
        var _S12 : f32 = _S7 * 0.0099999997764825821f * (1.0f - smoothstep(1260.0f, 1800.0f, _S8));
        var _S13 : f32 = 1.0f - n_1.x;
        const _S14 : vec3<f32> = vec3<f32>(0.0f, 0.0f, 1.0f);
        high_1 = 0.0f;
        before_0 = 1.0f;
        n_1 = _S14;
        there_0 = _S12;
        line_0 = _S13;
    }
    else
    {
        high_1 = high_0;
        before_0 = 0.69999998807907104f;
        line_0 = 1.0f;
    }
    var _S15 : bool = tone_2 == u32(14);
    var side_1 : f32;
    if(_S15)
    {
        var _S16 : f32 = f32((edge_0 & (u32(1023)))) * 0.019999999552965164f;
        var _S17 : f32 = f32((edge_0 >> (u32(10)))) * 0.20000000298023224f;
        before_0 = 0.34999999403953552f;
        side_1 = _S16;
        line_0 = _S17;
    }
    else
    {
        side_1 = side_0;
    }
    var p_1 : Pixel_0 = stand_0(at_5, high_1);
    var o_0 : Bridge_0;
    o_0.position_2 = forward_0(p_1.position_0, at_5, before_0);
    if(_S15)
    {
        _S10 = ((dot(n_1.xy, at_5.xy - place_0.eye_0.xy)) > 0.0f);
    }
    else
    {
        _S10 = false;
    }
    if(_S10)
    {
        o_0.position_2 = vec4<f32>(2.0f, 2.0f, 2.0f, 1.0f);
    }
    o_0.at_3 = at_5;
    o_0.normal_0 = n_1;
    o_0.beside_0 = vec3<f32>(beside_1, high_1, side_1);
    o_0.share_0 = vec3<f32>(there_0, line_0, p_1.far_0);
    o_0.tone_0 = tone_2;
    return o_0;
}

@id(0) override ASKS_0 : bool = false;

fn dithered_0( position_3 : vec4<f32>,  shown_0 : f32) -> bool
{
    var p_2 : vec2<u32> = (vec2<u32>(position_3.xy) & (vec2<u32>(u32(3))));
    var _S18 : u32 = p_2.y;
    var x_0 : u32 = ((p_2.x) ^ (_S18));
    return (((f32((((((((((x_0 & (u32(1)))) << (u32(3)))) | (((((_S18 & (u32(1)))) << (u32(2))))))) | (((x_0 & (u32(2))))))) | (((((_S18 & (u32(2)))) >> (u32(1))))))) + 0.5f) / 16.0f) >= shown_0);
}

fn maskOf_0( pixel_0 : vec2<f32>) -> i32
{
    var _S19 : i32;
    if(((place_0.cut_0.z) <= 0.0f))
    {
        _S19 = i32(0);
    }
    else
    {
        var _S20 : f32;
        if(dithered_0(vec4<f32>(pixel_0, 0.0f, 1.0f), 1.0f - light_0.open_0.x))
        {
            _S20 = light_0.open_0.z;
        }
        else
        {
            _S20 = light_0.open_0.y;
        }
        _S19 = i32(_S20);
    }
    return _S19;
}

fn holds_0( p_3 : vec2<f32>,  mask_0 : i32) -> bool
{
    var q_1 : vec2<f32> = (p_3 - place_0.cut_0.xy) * place_0.cut_0.zw;
    var _S21 : bool;
    if((all(((q_1 > vec2<f32>(0.0f))))))
    {
        _S21 = (all(((q_1 < vec2<f32>(1.0f)))));
    }
    else
    {
        _S21 = false;
    }
    if(_S21)
    {
        var _S22 : vec3<f32> = vec3<f32>(q_1, f32(mask_0));
        _S21 = ((textureSampleLevel((masks_0), (soft_0), ((_S22)).xy, i32(((_S22)).z), (0.0f)).x) > 0.50196081399917603f);
    }
    else
    {
        _S21 = false;
    }
    return _S21;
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
    var _S23 : f32;
    if(mask_1 == i32(light_0.open_0.z))
    {
        _S23 = light_0.tops_0.y;
    }
    else
    {
        _S23 = light_0.tops_0.x;
    }
    var top_0 : f32 = _S23 - place_0.eye_0.z;
    var p_4 : vec3<f32> = at_6 - place_0.eye_0;
    var _S24 : bool;
    if((top_0 < -0.5f))
    {
        _S24 = ((p_4.z) > (top_0 + 0.10000000149011612f));
    }
    else
    {
        _S24 = false;
    }
    if(_S24)
    {
        _S24 = ((p_4.z) < -0.10000000149011612f);
    }
    else
    {
        _S24 = false;
    }
    if(_S24)
    {
        _S24 = holds_0(place_0.eye_0.xy + p_4.xy * vec2<f32>((top_0 / p_4.z)), mask_1);
    }
    else
    {
        _S24 = false;
    }
    return _S24;
}

fn isOut_0( position_4 : vec4<f32>,  at_7 : vec3<f32>) -> bool
{
    var _S25 : bool;
    if(ASKS_0)
    {
        _S25 = leaves_0(maskOf_0(position_4.xy), at_7);
    }
    else
    {
        _S25 = false;
    }
    return _S25;
}

fn tone_3( day_0 : f32,  night_0 : f32) -> vec3<f32>
{
    var _S26 : f32;
    if(((light_0.kind_0.x) > 0.5f))
    {
        _S26 = night_0;
    }
    else
    {
        _S26 = day_0;
    }
    return vec3<f32>(_S26);
}

fn road_0( way_1 : u32) -> vec3<f32>
{
    var _S27 : vec3<f32>;
    if(way_1 == u32(2))
    {
        _S27 = tone_3(1.0f, 0.2669999897480011f);
    }
    else
    {
        _S27 = tone_3(1.0f, 0.2199999988079071f);
    }
    return _S27;
}

fn stone_0() -> vec3<f32>
{
    var _S28 : vec3<f32>;
    if(((light_0.kind_0.y) > 0.5f))
    {
        _S28 = vec3<f32>(0.62000000476837158f, 0.61000001430511475f, 0.5899999737739563f);
    }
    else
    {
        var _S29 : vec3<f32> = light_0.wall_0.xyz;
        var _S30 : f32;
        if(((light_0.kind_0.x) > 0.5f))
        {
            _S30 = 1.4500000476837158f;
        }
        else
        {
            _S30 = 1.0f;
        }
        _S28 = _S29 * vec3<f32>(_S30);
    }
    return _S28;
}

fn dusk_0() -> vec3<f32>
{
    var _S31 : vec3<f32>;
    if(((light_0.kind_0.y) > 0.5f))
    {
        _S31 = vec3<f32>(0.11999999731779099f);
    }
    else
    {
        if(((light_0.kind_0.x) > 0.5f))
        {
            _S31 = vec3<f32>(0.035000000149011612f);
        }
        else
        {
            _S31 = vec3<f32>(0.33000001311302185f, 0.33500000834465027f, 0.3449999988079071f);
        }
    }
    return _S31;
}

fn lit_0( n_3 : vec3<f32>) -> f32
{
    return 1.0f - light_0.sun_0.w * (0.5f - 0.5f * dot(n_3, light_0.sun_0.xyz));
}

fn mouth_0( b_0 : Bridge_0) -> vec3<f32>
{
    var n_4 : vec2<f32> = normalize(b_0.normal_0.xy);
    var d_0 : vec3<f32> = b_0.at_3 - place_0.eye_0;
    var _S32 : f32 = max(length(d_0), 0.0099999997764825821f);
    var pixel_1 : f32 = _S32 / place_0.own_1.x;
    var d_1 : vec3<f32> = d_0 / vec3<f32>(_S32);
    var _S33 : vec2<f32> = d_1.xy;
    var aside_0 : f32 = dot(_S33, vec2<f32>(- n_4.y, n_4.x));
    var high_2 : f32 = b_0.beside_0.y;
    var _S34 : f32 = d_1.z;
    var toFloor_0 : f32;
    if((_S34 < -9.9999997473787516e-05f))
    {
        toFloor_0 = max(high_2, 0.0f) / - _S34;
    }
    else
    {
        toFloor_0 = 1.0e+09f;
    }
    var toRoof_0 : f32;
    if((_S34 > 9.9999997473787516e-05f))
    {
        toRoof_0 = max(b_0.share_0.y - high_2, 0.0f) / _S34;
    }
    else
    {
        toRoof_0 = 1.0e+09f;
    }
    var toSide_0 : f32 = max(b_0.beside_0.z - b_0.beside_0.x * f32((i32(sign((aside_0))))), 0.0f) / max(abs(aside_0), 9.9999997473787516e-05f);
    var deep_0 : f32 = min(min(toFloor_0, toRoof_0), toSide_0) * max(- dot(_S33, n_4), 0.019999999552965164f);
    var through_0 : f32 = b_0.normal_0.z * 254.0f;
    var way_2 : vec3<f32>;
    if(((light_0.kind_0.y) > 0.5f))
    {
        way_2 = vec3<f32>(0.55000001192092896f, 0.54000002145767212f, 0.52999997138977051f);
    }
    else
    {
        way_2 = road_0(u32(4));
    }
    var _S35 : f32 = max(pixel_1, 0.05000000074505806f);
    var blur_0 : f32 = smoothstep(0.15000000596046448f, 0.5f, pixel_1);
    var isFloor_0 : f32 = mix(saturate((toSide_0 - toFloor_0) / _S35 + 0.5f), 0.5f, blur_0);
    var _S36 : vec3<f32> = stone_0();
    var _S37 : vec3<f32> = dusk_0();
    var c_0 : vec3<f32> = mix(mix(_S36 * vec3<f32>(0.89999997615814209f) * vec3<f32>((1.0f - 0.30000001192092896f * mix(saturate((toSide_0 - toRoof_0) / _S35 + 0.5f), 0.0f, blur_0))), way_2, vec3<f32>(isFloor_0)), _S37, vec3<f32>((1.0f - mix(0.77999997138977051f, 1.0f, isFloor_0) * exp(- deep_0 / 9.0f))));
    var c_1 : vec3<f32>;
    if((through_0 > 0.0f))
    {
        c_1 = mix(c_0, mix(_S37, light_0.ground_0.xyz, vec3<f32>(0.60000002384185791f)), vec3<f32>(smoothstep(through_0 - 0.5f, through_0 + 0.5f, deep_0)));
    }
    else
    {
        c_1 = c_0;
    }
    var wall_1 : vec3<f32>;
    if(((light_0.kind_0.y) > 0.5f))
    {
        wall_1 = _S36;
    }
    else
    {
        wall_1 = light_0.wall_0.xyz;
    }
    return mix(c_1, wall_1 * vec3<f32>(lit_0(vec3<f32>(n_4, 0.0f))), vec3<f32>(smoothstep(1260.0f, 1800.0f, _S32)));
}

fn onLand_0( n_5 : vec3<f32>) -> f32
{
    return lit_0(n_5) / lit_0(vec3<f32>(0.0f, 0.0f, 1.0f));
}

fn concrete_0( n_6 : vec3<f32>,  high_3 : f32) -> vec3<f32>
{
    var _S38 : f32 = n_6.z;
    var isRoof_0 : f32 = smoothstep(0.25f, 0.40000000596046448f, _S38);
    var _S39 : vec3<f32> = stone_0();
    var _S40 : vec3<f32>;
    if(((light_0.kind_0.y) > 0.5f))
    {
        _S40 = _S39;
    }
    else
    {
        _S40 = light_0.roof_0.xyz;
    }
    return mix(_S39, _S40, vec3<f32>(isRoof_0)) * vec3<f32>(lit_0(n_6)) * vec3<f32>((1.0f - 0.30000001192092896f * saturate(- _S38))) * vec3<f32>((1.0f - light_0.wall_0.w * (1.0f - isRoof_0) * exp(- max(0.0f, high_3) / 3.5f)));
}

fn lineOf_0( off_0 : f32,  wide_0 : f32,  pixel_2 : f32,  least_0 : f32) -> f32
{
    var _S41 : f32 = max(wide_0, least_0 * pixel_2);
    return saturate((_S41 / 2.0f - abs(off_0)) / pixel_2 + 0.5f) * min(1.0f, wide_0 / _S41 + 0.34999999403953552f);
}

fn painted_0( way_3 : u32,  beside_2 : f32,  wide_1 : f32,  edge_1 : f32,  line_1 : f32) -> vec4<f32>
{
    var x_1 : f32 = abs(beside_2);
    var _S42 : f32 = max(wide_1, 0.0020000000949949026f);
    var gauge_0 : f32;
    if((way_3 <= u32(1)))
    {
        if(way_3 == u32(0))
        {
            gauge_0 = 0.71749997138977051f;
        }
        else
        {
            gauge_0 = 0.5f;
        }
        return vec4<f32>(mix(tone_3(0.77999997138977051f, 0.14499999582767487f), tone_3(0.63999998569488525f, 0.55000001192092896f), vec3<f32>((lineOf_0(x_1 - gauge_0, 0.090000003576278687f, _S42, 1.1000000238418579f) * (1.0f - 0.75f * smoothstep(0.11999999731779099f, 0.69999998807907104f, _S42))))), saturate((edge_1 + 0.25f - x_1) / _S42 + 0.5f));
    }
    if(way_3 == u32(7))
    {
        return vec4<f32>(mix(road_0(way_3), tone_3(0.68000000715255737f, 0.44999998807907104f), vec3<f32>((lineOf_0(x_1 - 0.5f, 0.070000000298023224f, _S42, 1.0f) * (1.0f - 0.60000002384185791f * smoothstep(0.11999999731779099f, 0.69999998807907104f, _S42))))), 1.0f);
    }
    if((way_3 > u32(4)))
    {
        return vec4<f32>(vec4<i32>(i32(0)));
    }
    var _S43 : f32 = lineOf_0(x_1 - edge_1, 0.11999999731779099f, _S42, 1.0f);
    if(way_3 == u32(4))
    {
        gauge_0 = 0.69999998807907104f;
    }
    else
    {
        gauge_0 = 1.0f;
    }
    var side_2 : f32 = _S43 * gauge_0 * line_1;
    var _S44 : vec3<f32> = road_0(way_3);
    var _S45 : vec3<f32>;
    if(way_3 == u32(2))
    {
        _S45 = tone_3(0.7369999885559082f, 0.064999997615814209f);
    }
    else
    {
        _S45 = tone_3(0.80800002813339233f, 0.064999997615814209f);
    }
    return vec4<f32>(mix(_S44, _S45, vec3<f32>(side_2)), saturate((edge_1 + 0.059999998658895493f - x_1) / _S42 + 0.5f));
}

fn colourOf_0( b_1 : Bridge_0,  wide_2 : f32,  land_0 : vec3<f32>) -> vec3<f32>
{
    if((b_1.tone_0) == u32(14))
    {
        return mouth_0(b_1);
    }
    var n_7 : vec3<f32> = normalize(b_1.normal_0);
    var _S46 : f32 = n_7.z;
    var isTop_0 : bool = (_S46 > 0.25f);
    var isPhoto_0 : bool = ((light_0.kind_0.y) > 0.5f);
    var _S47 : bool;
    if(((abs(_S46)) < 0.25f))
    {
        _S47 = ((dot(n_7, b_1.at_3 - place_0.eye_0)) > 0.0f);
    }
    else
    {
        _S47 = false;
    }
    var n_8 : vec3<f32>;
    if(_S47)
    {
        n_8 = (vec3<f32>(0) - n_7);
    }
    else
    {
        n_8 = n_7;
    }
    if((b_1.tone_0) == u32(11))
    {
        if(isPhoto_0)
        {
            n_8 = land_0;
        }
        else
        {
            n_8 = land_0 * vec3<f32>(onLand_0(n_8));
        }
        return n_8;
    }
    var c_2 : vec3<f32> = concrete_0(n_8, b_1.beside_0.y);
    if(!isTop_0)
    {
        _S47 = true;
    }
    else
    {
        _S47 = ((b_1.tone_0) >= u32(8));
    }
    if(_S47)
    {
        return c_2;
    }
    if(isPhoto_0)
    {
        return land_0 * vec3<f32>(onLand_0(n_8));
    }
    var way_4 : vec4<f32> = painted_0(b_1.tone_0, b_1.beside_0.x, wide_2, b_1.beside_0.z, b_1.share_0.y);
    return mix(c_2, way_4.xyz * vec3<f32>(onLand_0(n_8)), vec3<f32>(way_4.w));
}

fn hazed_0( at_8 : vec3<f32>,  colour_0 : vec3<f32>) -> vec4<f32>
{
    return vec4<f32>(mix(mix(colour_0, light_0.ground_0.xyz, vec3<f32>((light_0.ground_0.w * smoothstep(0.5f, 1.0f, length(at_8.xy - place_0.middle_0) / place_0.reach_0)))), light_0.ground_0.xyz, vec3<f32>(light_0.open_0.w)), 1.0f) * vec4<f32>(light_0.roof_0.w);
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_9 : vec3<f32>,
    @location(1) normal_2 : vec3<f32>,
    @location(2) beside_3 : vec3<f32>,
    @location(3) share_1 : vec3<f32>,
    @interpolate(flat) @location(4) tone_4 : u32,
};

@fragment
fn bridgeFragment( _S48 : pixelInput_0, @builtin(position) position_5 : vec4<f32>) -> pixelOutput_0
{
    var _S49 : Bridge_0 = Bridge_0( position_5, _S48.at_9, _S48.normal_2, _S48.beside_3, _S48.share_1, _S48.tone_4 );
    var wide_3 : f32 = (fwidth((_S48.beside_3.x)));
    if(isOut_0(position_5, _S48.at_9))
    {
        discard;
    }
    var _S50 : pixelOutput_0 = pixelOutput_0( hazed_0(_S48.at_9, colourOf_0(_S49, wide_3, light_0.ground_0.xyz)) );
    return _S50;
}

fn distance_0( far_1 : f32) -> vec4<f32>
{
    var n_9 : u32 = u32(saturate(place_0.nearest_0 / far_1) * 1.6777215e+07f);
    return vec4<f32>(vec3<f32>((vec3<u32>((n_9 >> (u32(16))), (n_9 >> (u32(8))), n_9) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f), 1.0f);
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_10 : vec3<f32>,
    @location(1) normal_3 : vec3<f32>,
    @location(2) beside_4 : vec3<f32>,
    @location(3) share_2 : vec3<f32>,
    @interpolate(flat) @location(4) tone_5 : u32,
};

@fragment
fn bridgeDistance( _S51 : pixelInput_1, @builtin(position) position_6 : vec4<f32>) -> pixelOutput_1
{
    if(isOut_0(position_6, _S51.at_10))
    {
        discard;
    }
    var _S52 : pixelOutput_1 = pixelOutput_1( distance_0(_S51.share_2.z) );
    return _S52;
}

fn groundAt_0( at_11 : vec2<f32>) -> vec4<f32>
{
    return (textureSample((laid_0), (slanted_0), ((at_11 - place_0.cell_0.xy) * place_0.cell_0.zw)));
}

fn isBeyond_0( at_12 : vec3<f32>) -> bool
{
    var q_2 : vec2<f32> = (at_12.xy - place_0.cell_0.xy) * place_0.cell_0.zw;
    var _S53 : bool;
    if((any(((q_2 < vec2<f32>(0.0f))))))
    {
        _S53 = true;
    }
    else
    {
        _S53 = (any(((q_2 >= vec2<f32>(1.0f)))));
    }
    return _S53;
}

struct pixelOutput_2
{
    @location(0) output_2 : vec4<f32>,
};

struct pixelInput_2
{
    @location(0) at_13 : vec3<f32>,
    @location(1) normal_4 : vec3<f32>,
    @location(2) beside_5 : vec3<f32>,
    @location(3) share_3 : vec3<f32>,
    @interpolate(flat) @location(4) tone_6 : u32,
};

@fragment
fn photoFragment( _S54 : pixelInput_2, @builtin(position) position_7 : vec4<f32>) -> pixelOutput_2
{
    var _S55 : Bridge_0 = Bridge_0( position_7, _S54.at_13, _S54.normal_4, _S54.beside_5, _S54.share_3, _S54.tone_6 );
    var land_1 : vec3<f32> = groundAt_0(_S54.at_13.xy).xyz;
    var wide_4 : f32 = (fwidth((_S54.beside_5.x)));
    var _S56 : bool;
    if(isBeyond_0(_S54.at_13))
    {
        _S56 = true;
    }
    else
    {
        _S56 = isOut_0(position_7, _S54.at_13);
    }
    if(_S56)
    {
        discard;
    }
    var _S57 : pixelOutput_2 = pixelOutput_2( hazed_0(_S54.at_13, colourOf_0(_S55, wide_4, land_1)) );
    return _S57;
}

struct pixelOutput_3
{
    @location(0) output_3 : vec4<f32>,
};

struct pixelInput_3
{
    @location(0) at_14 : vec3<f32>,
    @location(1) normal_5 : vec3<f32>,
    @location(2) beside_6 : vec3<f32>,
    @location(3) share_4 : vec3<f32>,
    @interpolate(flat) @location(4) tone_7 : u32,
};

@fragment
fn photoDistance( _S58 : pixelInput_3, @builtin(position) position_8 : vec4<f32>) -> pixelOutput_3
{
    var _S59 : bool;
    if(isBeyond_0(_S58.at_14))
    {
        _S59 = true;
    }
    else
    {
        _S59 = isOut_0(position_8, _S58.at_14);
    }
    if(_S59)
    {
        discard;
    }
    var _S60 : pixelOutput_3 = pixelOutput_3( distance_0(_S58.share_4.z) );
    return _S60;
}

struct pixelOutput_4
{
    @location(0) output_4 : vec4<f32>,
};

struct pixelInput_4
{
    @location(0) at_15 : vec3<f32>,
    @location(1) normal_6 : vec3<f32>,
    @location(2) beside_7 : vec3<f32>,
    @location(3) share_5 : vec3<f32>,
    @interpolate(flat) @location(4) tone_8 : u32,
};

@fragment
fn laidFragment( _S61 : pixelInput_4, @builtin(position) position_9 : vec4<f32>) -> pixelOutput_4
{
    var _S62 : Bridge_0 = Bridge_0( position_9, _S61.at_15, _S61.normal_6, _S61.beside_7, _S61.share_5, _S61.tone_8 );
    var _S63 : f32 = _S61.beside_7.x;
    var wide_5 : f32 = (fwidth((_S63)));
    if(isOut_0(position_9, _S61.at_15))
    {
        discard;
    }
    var share_6 : f32 = saturate(_S61.share_5.x);
    if((_S61.tone_8) == u32(12))
    {
        var _S64 : pixelOutput_4 = pixelOutput_4( vec4<f32>(0.0f, 0.0f, 0.0f, share_6 * saturate(light_0.wall_0.w * 2.0f) * place_0.lift_0) );
        return _S64;
    }
    if(((light_0.kind_0.y) > 0.5f))
    {
        discard;
    }
    var _S65 : bool;
    if(((_S61.tone_8) >= u32(2)))
    {
        _S65 = ((_S61.tone_8) <= u32(4));
    }
    else
    {
        _S65 = false;
    }
    var share_7 : f32;
    if(_S65)
    {
        share_7 = share_6 * mix(_S61.share_5.y, 1.0f, saturate((_S61.beside_7.z - 0.15000000596046448f - abs(_S63)) / max(wide_5, 0.0020000000949949026f) + 0.5f));
    }
    else
    {
        share_7 = share_6;
    }
    var _S66 : pixelOutput_4 = pixelOutput_4( hazed_0(_S61.at_15, colourOf_0(_S62, wide_5, light_0.ground_0.xyz)) * vec4<f32>(share_7) );
    return _S66;
}

struct pixelOutput_5
{
    @location(0) output_5 : vec4<f32>,
};

struct pixelInput_5
{
    @location(0) at_16 : vec3<f32>,
    @location(1) normal_7 : vec3<f32>,
    @location(2) beside_8 : vec3<f32>,
    @location(3) share_8 : vec3<f32>,
    @interpolate(flat) @location(4) tone_9 : u32,
};

@fragment
fn veilFragment( _S67 : pixelInput_5, @builtin(position) position_10 : vec4<f32>) -> pixelOutput_5
{
    if(isOut_0(position_10, _S67.at_16))
    {
        discard;
    }
    var n_10 : vec3<f32> = normalize(_S67.normal_7);
    var n_11 : vec3<f32>;
    if(((dot(n_10, _S67.at_16 - place_0.eye_0)) > 0.0f))
    {
        n_11 = (vec3<f32>(0) - n_10);
    }
    else
    {
        n_11 = n_10;
    }
    var _S68 : pixelOutput_5 = pixelOutput_5( hazed_0(_S67.at_16, stone_0() * vec3<f32>(lit_0(n_11))) * vec4<f32>((0.41999998688697815f * saturate(_S67.share_8.x))) );
    return _S68;
}

