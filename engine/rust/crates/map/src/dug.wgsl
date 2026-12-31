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

struct Dug_0
{
    @builtin(position) position_1 : vec4<f32>,
    @location(0) at_2 : vec3<f32>,
    @location(1) normal_0 : vec3<f32>,
    @location(2) beside_0 : vec2<f32>,
    @location(3) inside_0 : vec2<f32>,
    @location(4) away_0 : vec2<f32>,
    @interpolate(flat) @location(5) tone_0 : u32,
};

struct vertexInput_0
{
    @interpolate(flat) @location(0) at_3 : vec4<i32>,
    @location(1) normal_1 : vec4<f32>,
    @interpolate(flat) @location(2) tone_1 : vec4<u32>,
    @location(3) face_0 : vec4<f32>,
    @interpolate(flat) @location(4) beside_1 : vec2<i32>,
    @interpolate(flat) @location(5) high_0 : vec2<i32>,
};

@vertex
fn dugVertex( _S2 : vertexInput_0) -> Dug_0
{
    var _S3 : vec3<f32> = vec3<f32>(_S2.at_3.xyz) * vec3<f32>(own_0.unit_0.x);
    var at_4 : vec3<f32> = _S3;
    at_4[i32(2)] = mix(f32(_S2.at_3.w) * own_0.unit_0.x, _S3.z, place_0.lift_0) + own_0.unit_0.y;
    var _S4 : u32 = _S2.tone_1.w;
    var tone_2 : u32 = (_S4 & (u32(15)));
    var isInner_0 : bool = (_S4 >= u32(16));
    var high_1 : f32 = f32(_S2.high_0.x) * 0.10000000149011612f;
    var o_0 : Dug_0;
    var _S5 : vec3<f32> = at_4;
    var _S6 : f32;
    if(isInner_0)
    {
        _S6 = 100.0f;
    }
    else
    {
        _S6 = high_1;
    }
    var p_1 : Pixel_0 = stand_0(_S5, _S6);
    o_0.position_1 = p_1.position_0;
    o_0.at_2 = at_4;
    o_0.away_0 = vec2<f32>(p_1.height_0, p_1.far_0);
    o_0.normal_0 = _S2.normal_1.xyz;
    o_0.beside_0 = vec2<f32>(f32(_S2.beside_1.x), f32((u32(_S2.beside_1.y) & (u32(65535))))) * vec2<f32>(0.0099999997764825821f);
    if(isInner_0)
    {
        _S6 = high_1;
    }
    else
    {
        _S6 = -1.0f;
    }
    o_0.inside_0 = vec2<f32>(_S6, 1.0f);
    o_0.tone_0 = tone_2;
    if(tone_2 == u32(10))
    {
        var way_0 : vec3<f32> = at_4 - place_0.eye_0;
        o_0.inside_0[i32(1)] = 0.05000000074505806f * length(way_0) - dot(_S2.face_0.xyz, way_0);
        o_0.tone_0 = u32(8);
    }
    return o_0;
}

@id(0) override ASKS_0 : bool = false;

fn dithered_0( position_2 : vec4<f32>,  shown_0 : f32) -> bool
{
    var p_2 : vec2<u32> = (vec2<u32>(position_2.xy) & (vec2<u32>(u32(3))));
    var _S7 : u32 = p_2.y;
    var x_0 : u32 = ((p_2.x) ^ (_S7));
    return (((f32((((((((((x_0 & (u32(1)))) << (u32(3)))) | (((((_S7 & (u32(1)))) << (u32(2))))))) | (((x_0 & (u32(2))))))) | (((((_S7 & (u32(2)))) >> (u32(1))))))) + 0.5f) / 16.0f) >= shown_0);
}

fn maskOf_0( pixel_0 : vec2<f32>) -> i32
{
    var _S8 : i32;
    if(((place_0.cut_0.z) <= 0.0f))
    {
        _S8 = i32(0);
    }
    else
    {
        var _S9 : f32;
        if(dithered_0(vec4<f32>(pixel_0, 0.0f, 1.0f), 1.0f - light_0.open_0.x))
        {
            _S9 = light_0.open_0.z;
        }
        else
        {
            _S9 = light_0.open_0.y;
        }
        _S8 = i32(_S9);
    }
    return _S8;
}

fn holds_0( p_3 : vec2<f32>,  mask_0 : i32) -> bool
{
    var q_0 : vec2<f32> = (p_3 - place_0.cut_0.xy) * place_0.cut_0.zw;
    var _S10 : bool;
    if((all(((q_0 > vec2<f32>(0.0f))))))
    {
        _S10 = (all(((q_0 < vec2<f32>(1.0f)))));
    }
    else
    {
        _S10 = false;
    }
    if(_S10)
    {
        var _S11 : vec3<f32> = vec3<f32>(q_0, f32(mask_0));
        _S10 = ((textureSampleLevel((masks_0), (soft_0), ((_S11)).xy, i32(((_S11)).z), (0.0f)).x) > 0.50196081399917603f);
    }
    else
    {
        _S10 = false;
    }
    return _S10;
}

fn leaves_0( mask_1 : i32,  at_5 : vec3<f32>) -> bool
{
    if(mask_1 == i32(0))
    {
        return false;
    }
    if(holds_0(at_5.xy, mask_1))
    {
        return true;
    }
    var _S12 : f32;
    if(mask_1 == i32(light_0.open_0.z))
    {
        _S12 = light_0.tops_0.y;
    }
    else
    {
        _S12 = light_0.tops_0.x;
    }
    var top_0 : f32 = _S12 - place_0.eye_0.z;
    var p_4 : vec3<f32> = at_5 - place_0.eye_0;
    var _S13 : bool;
    if((top_0 < -0.5f))
    {
        _S13 = ((p_4.z) > (top_0 + 0.10000000149011612f));
    }
    else
    {
        _S13 = false;
    }
    if(_S13)
    {
        _S13 = ((p_4.z) < -0.10000000149011612f);
    }
    else
    {
        _S13 = false;
    }
    if(_S13)
    {
        _S13 = holds_0(place_0.eye_0.xy + p_4.xy * vec2<f32>((top_0 / p_4.z)), mask_1);
    }
    else
    {
        _S13 = false;
    }
    return _S13;
}

fn isOut_0( position_3 : vec4<f32>,  at_6 : vec3<f32>) -> bool
{
    var _S14 : bool;
    if(ASKS_0)
    {
        _S14 = leaves_0(maskOf_0(position_3.xy), at_6);
    }
    else
    {
        _S14 = false;
    }
    return _S14;
}

fn isHidden_0( d_0 : Dug_0) -> bool
{
    var _S15 : bool;
    if(((d_0.inside_0.y) < 0.0f))
    {
        _S15 = true;
    }
    else
    {
        _S15 = isOut_0(d_0.position_1, d_0.at_2);
    }
    return _S15;
}

fn stone_0() -> vec3<f32>
{
    var _S16 : vec3<f32>;
    if(((light_0.kind_0.y) > 0.5f))
    {
        _S16 = vec3<f32>(0.62000000476837158f, 0.61000001430511475f, 0.5899999737739563f);
    }
    else
    {
        var _S17 : vec3<f32> = light_0.wall_0.xyz;
        var _S18 : f32;
        if(((light_0.kind_0.x) > 0.5f))
        {
            _S18 = 1.4500000476837158f;
        }
        else
        {
            _S18 = 1.0f;
        }
        _S16 = _S17 * vec3<f32>(_S18);
    }
    return _S16;
}

fn lit_0( n_0 : vec3<f32>) -> f32
{
    return 1.0f - light_0.sun_0.w * (0.5f - 0.5f * dot(n_0, light_0.sun_0.xyz));
}

fn concrete_0( n_1 : vec3<f32>,  high_2 : f32) -> vec3<f32>
{
    var _S19 : f32 = n_1.z;
    var isRoof_0 : f32 = smoothstep(0.25f, 0.40000000596046448f, _S19);
    var _S20 : vec3<f32> = stone_0();
    var _S21 : vec3<f32>;
    if(((light_0.kind_0.y) > 0.5f))
    {
        _S21 = _S20;
    }
    else
    {
        _S21 = light_0.roof_0.xyz;
    }
    return mix(_S20, _S21, vec3<f32>(isRoof_0)) * vec3<f32>(lit_0(n_1)) * vec3<f32>((1.0f - 0.30000001192092896f * saturate(- _S19))) * vec3<f32>((1.0f - light_0.wall_0.w * (1.0f - isRoof_0) * exp(- max(0.0f, high_2) / 3.5f)));
}

fn lineOf_0( off_0 : f32,  wide_0 : f32,  pixel_1 : f32,  least_0 : f32) -> f32
{
    var _S22 : f32 = max(wide_0, least_0 * pixel_1);
    return saturate((_S22 / 2.0f - abs(off_0)) / pixel_1 + 0.5f) * min(1.0f, wide_0 / _S22 + 0.34999999403953552f);
}

fn tone_3( day_0 : f32,  night_0 : f32) -> vec3<f32>
{
    var _S23 : f32;
    if(((light_0.kind_0.x) > 0.5f))
    {
        _S23 = night_0;
    }
    else
    {
        _S23 = day_0;
    }
    return vec3<f32>(_S23);
}

fn road_0( way_1 : u32) -> vec3<f32>
{
    var _S24 : vec3<f32>;
    if(way_1 == u32(2))
    {
        _S24 = tone_3(1.0f, 0.2669999897480011f);
    }
    else
    {
        _S24 = tone_3(1.0f, 0.2199999988079071f);
    }
    return _S24;
}

fn painted_0( way_2 : u32,  beside_2 : f32,  wide_1 : f32,  edge_0 : f32,  line_0 : f32) -> vec4<f32>
{
    var x_1 : f32 = abs(beside_2);
    var _S25 : f32 = max(wide_1, 0.0020000000949949026f);
    var gauge_0 : f32;
    if((way_2 <= u32(1)))
    {
        if(way_2 == u32(0))
        {
            gauge_0 = 0.71749997138977051f;
        }
        else
        {
            gauge_0 = 0.5f;
        }
        return vec4<f32>(mix(tone_3(0.77999997138977051f, 0.14499999582767487f), tone_3(0.63999998569488525f, 0.55000001192092896f), vec3<f32>((lineOf_0(x_1 - gauge_0, 0.090000003576278687f, _S25, 1.1000000238418579f) * (1.0f - 0.75f * smoothstep(0.11999999731779099f, 0.69999998807907104f, _S25))))), saturate((edge_0 + 0.25f - x_1) / _S25 + 0.5f));
    }
    if(way_2 == u32(7))
    {
        return vec4<f32>(mix(road_0(way_2), tone_3(0.68000000715255737f, 0.44999998807907104f), vec3<f32>((lineOf_0(x_1 - 0.5f, 0.070000000298023224f, _S25, 1.0f) * (1.0f - 0.60000002384185791f * smoothstep(0.11999999731779099f, 0.69999998807907104f, _S25))))), 1.0f);
    }
    if((way_2 > u32(4)))
    {
        return vec4<f32>(vec4<i32>(i32(0)));
    }
    var _S26 : f32 = lineOf_0(x_1 - edge_0, 0.11999999731779099f, _S25, 1.0f);
    if(way_2 == u32(4))
    {
        gauge_0 = 0.69999998807907104f;
    }
    else
    {
        gauge_0 = 1.0f;
    }
    var side_0 : f32 = _S26 * gauge_0 * line_0;
    var _S27 : vec3<f32> = road_0(way_2);
    var _S28 : vec3<f32>;
    if(way_2 == u32(2))
    {
        _S28 = tone_3(0.7369999885559082f, 0.064999997615814209f);
    }
    else
    {
        _S28 = tone_3(0.80800002813339233f, 0.064999997615814209f);
    }
    return vec4<f32>(mix(_S27, _S28, vec3<f32>(side_0)), saturate((edge_0 + 0.059999998658895493f - x_1) / _S25 + 0.5f));
}

fn onLand_0( n_2 : vec3<f32>) -> f32
{
    return lit_0(n_2) / lit_0(vec3<f32>(0.0f, 0.0f, 1.0f));
}

fn dusk_0() -> vec3<f32>
{
    var _S29 : vec3<f32>;
    if(((light_0.kind_0.y) > 0.5f))
    {
        _S29 = vec3<f32>(0.11999999731779099f);
    }
    else
    {
        if(((light_0.kind_0.x) > 0.5f))
        {
            _S29 = vec3<f32>(0.035000000149011612f);
        }
        else
        {
            _S29 = vec3<f32>(0.33000001311302185f, 0.33500000834465027f, 0.3449999988079071f);
        }
    }
    return _S29;
}

fn hazed_0( at_7 : vec3<f32>,  colour_0 : vec3<f32>) -> vec4<f32>
{
    return vec4<f32>(mix(mix(colour_0, light_0.ground_0.xyz, vec3<f32>((light_0.ground_0.w * smoothstep(0.5f, 1.0f, length(at_7.xy - place_0.middle_0) / place_0.reach_0)))), light_0.ground_0.xyz, vec3<f32>(light_0.open_0.w)), 1.0f) * vec4<f32>(light_0.roof_0.w);
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_8 : vec3<f32>,
    @location(1) normal_2 : vec3<f32>,
    @location(2) beside_3 : vec2<f32>,
    @location(3) inside_1 : vec2<f32>,
    @location(4) away_1 : vec2<f32>,
    @interpolate(flat) @location(5) tone_4 : u32,
};

@fragment
fn dugFragment( _S30 : pixelInput_0, @builtin(position) position_4 : vec4<f32>) -> pixelOutput_0
{
    var _S31 : Dug_0 = Dug_0( position_4, _S30.at_8, _S30.normal_2, _S30.beside_3, _S30.inside_1, _S30.away_1, _S30.tone_4 );
    var _S32 : f32 = _S30.beside_3.x;
    var wide_2 : f32 = (fwidth((_S32)));
    if(isHidden_0(_S31))
    {
        discard;
    }
    var n_3 : vec3<f32> = normalize(_S30.normal_2);
    var _S33 : bool;
    if(((abs(n_3.z)) < 0.25f))
    {
        _S33 = ((dot(n_3, _S30.at_8 - place_0.eye_0)) > 0.0f);
    }
    else
    {
        _S33 = false;
    }
    var n_4 : vec3<f32>;
    if(_S33)
    {
        n_4 = (vec3<f32>(0) - n_3);
    }
    else
    {
        n_4 = n_3;
    }
    var c_0 : vec3<f32> = concrete_0(n_4, _S30.away_1.x);
    if(((_S30.tone_4) < u32(8)))
    {
        _S33 = ((light_0.kind_0.y) < 0.5f);
    }
    else
    {
        _S33 = false;
    }
    var c_1 : vec3<f32>;
    if(_S33)
    {
        var way_3 : vec4<f32> = painted_0(_S30.tone_4, _S32, wide_2, _S30.beside_3.y, 1.0f);
        c_1 = mix(c_0, way_3.xyz * vec3<f32>(onLand_0(n_4)), vec3<f32>(way_3.w));
    }
    else
    {
        c_1 = c_0;
    }
    var _S34 : f32 = _S30.inside_1.x;
    if((_S34 >= 0.0f))
    {
        c_1 = mix(c_1, dusk_0(), vec3<f32>((0.2199999988079071f + 0.77999997138977051f * (1.0f - exp(- _S34 / 9.0f)))));
    }
    var _S35 : pixelOutput_0 = pixelOutput_0( hazed_0(_S30.at_8, c_1) );
    return _S35;
}

fn distance_0( far_1 : f32) -> vec4<f32>
{
    var n_5 : u32 = u32(saturate(place_0.nearest_0 / far_1) * 1.6777215e+07f);
    return vec4<f32>(vec3<f32>((vec3<u32>((n_5 >> (u32(16))), (n_5 >> (u32(8))), n_5) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f), 1.0f);
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_9 : vec3<f32>,
    @location(1) normal_3 : vec3<f32>,
    @location(2) beside_4 : vec2<f32>,
    @location(3) inside_2 : vec2<f32>,
    @location(4) away_2 : vec2<f32>,
    @interpolate(flat) @location(5) tone_5 : u32,
};

@fragment
fn dugDistance( _S36 : pixelInput_1, @builtin(position) position_5 : vec4<f32>) -> pixelOutput_1
{
    var _S37 : Dug_0 = Dug_0( position_5, _S36.at_9, _S36.normal_3, _S36.beside_4, _S36.inside_2, _S36.away_2, _S36.tone_5 );
    if(isHidden_0(_S37))
    {
        discard;
    }
    var _S38 : pixelOutput_1 = pixelOutput_1( distance_0(_S36.away_2.y) );
    return _S38;
}

fn groundAt_0( at_10 : vec2<f32>) -> vec4<f32>
{
    return (textureSample((laid_0), (slanted_0), ((at_10 - place_0.cell_0.xy) * place_0.cell_0.zw)));
}

fn isBeyond_0( at_11 : vec3<f32>) -> bool
{
    var q_1 : vec2<f32> = (at_11.xy - place_0.cell_0.xy) * place_0.cell_0.zw;
    var _S39 : bool;
    if((any(((q_1 < vec2<f32>(0.0f))))))
    {
        _S39 = true;
    }
    else
    {
        _S39 = (any(((q_1 >= vec2<f32>(1.0f)))));
    }
    return _S39;
}

struct pixelOutput_2
{
    @location(0) output_2 : vec4<f32>,
};

struct pixelInput_2
{
    @location(0) at_12 : vec3<f32>,
    @location(1) normal_4 : vec3<f32>,
    @location(2) beside_5 : vec2<f32>,
    @location(3) inside_3 : vec2<f32>,
    @location(4) away_3 : vec2<f32>,
    @interpolate(flat) @location(5) tone_6 : u32,
};

@fragment
fn laidFragment( _S40 : pixelInput_2, @builtin(position) position_6 : vec4<f32>) -> pixelOutput_2
{
    var c_2 : vec3<f32> = groundAt_0(_S40.at_12.xy).xyz;
    var _S41 : bool;
    if(isBeyond_0(_S40.at_12))
    {
        _S41 = true;
    }
    else
    {
        _S41 = isOut_0(position_6, _S40.at_12);
    }
    if(_S41)
    {
        discard;
    }
    if((_S40.tone_6) == u32(12))
    {
        var _S42 : pixelOutput_2 = pixelOutput_2( vec4<f32>(mix(c_2, light_0.ground_0.xyz, vec3<f32>(light_0.open_0.w)), 1.0f) );
        return _S42;
    }
    var n_6 : vec3<f32> = normalize(_S40.normal_4);
    if((_S40.tone_6) == u32(11))
    {
        _S41 = ((light_0.kind_0.y) < 0.5f);
    }
    else
    {
        _S41 = false;
    }
    var _S43 : vec3<f32>;
    if(_S41)
    {
        _S43 = concrete_0(n_6, _S40.away_3.x);
    }
    else
    {
        _S43 = c_2 * vec3<f32>(onLand_0(n_6));
    }
    var _S44 : pixelOutput_2 = pixelOutput_2( hazed_0(_S40.at_12, _S43) );
    return _S44;
}

struct pixelOutput_3
{
    @location(0) output_3 : vec4<f32>,
};

struct pixelInput_3
{
    @location(0) at_13 : vec3<f32>,
    @location(1) normal_5 : vec3<f32>,
    @location(2) beside_6 : vec2<f32>,
    @location(3) inside_4 : vec2<f32>,
    @location(4) away_4 : vec2<f32>,
    @interpolate(flat) @location(5) tone_7 : u32,
};

@fragment
fn laidDistance( _S45 : pixelInput_3, @builtin(position) position_7 : vec4<f32>) -> pixelOutput_3
{
    var _S46 : bool;
    if(isBeyond_0(_S45.at_13))
    {
        _S46 = true;
    }
    else
    {
        _S46 = isOut_0(position_7, _S45.at_13);
    }
    if(_S46)
    {
        discard;
    }
    var _S47 : pixelOutput_3 = pixelOutput_3( distance_0(_S45.away_4.y) );
    return _S47;
}

