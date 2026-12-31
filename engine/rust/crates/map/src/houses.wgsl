struct Ground_std140_0
{
    @align(16) heights_0 : array<vec4<f32>, i32(240)>,
};

@binding(0) @group(1) var<uniform> ground_0 : Ground_std140_0;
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
    @align(16) ground_1 : vec4<f32>,
    @align(16) kind_0 : vec4<f32>,
    @align(16) open_0 : vec4<f32>,
    @align(16) tops_0 : vec4<f32>,
};

@binding(0) @group(0) var<uniform> light_0 : Light_std140_0;
@binding(2) @group(0) var masks_0 : texture_2d_array<f32>;

@binding(3) @group(0) var soft_0 : sampler;

struct Pixel_0
{
    @builtin(position) position_0 : vec4<f32>,
    @location(0) at_0 : vec3<f32>,
    @location(1) height_0 : f32,
    @location(2) far_0 : f32,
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

struct vertexInput_0
{
    @interpolate(flat) @location(0) v_0 : vec4<i32>,
};

@vertex
fn houseVertex( _S2 : vertexInput_0) -> Pixel_0
{
    var number_0 : u32 = u32(_S2.v_0.w);
    var house_0 : u32 = (number_0 & (u32(1023)));
    var base_0 : f32 = ground_0.heights_0[(house_0 >> (u32(2)))][(house_0 & (u32(3)))];
    var height_2 : f32;
    if((number_0 >= u32(1024)))
    {
        height_2 = -15.0f;
    }
    else
    {
        height_2 = f32(_S2.v_0.z) * 0.10000000149011612f * place_0.lift_0;
    }
    var p_1 : Pixel_0 = stand_0(vec3<f32>(vec2<f32>(_S2.v_0.xy) * vec2<f32>(0.10000000149011612f), base_0 + height_2), height_2);
    if((base_0 >= 1.0e+05f))
    {
        p_1.position_0 = vec4<f32>(2.0f, 2.0f, 2.0f, 1.0f);
    }
    return p_1;
}

@id(0) override ASKS_0 : bool = false;

fn dithered_0( position_1 : vec4<f32>,  shown_0 : f32) -> bool
{
    var p_2 : vec2<u32> = (vec2<u32>(position_1.xy) & (vec2<u32>(u32(3))));
    var _S3 : u32 = p_2.y;
    var x_0 : u32 = ((p_2.x) ^ (_S3));
    return (((f32((((((((((x_0 & (u32(1)))) << (u32(3)))) | (((((_S3 & (u32(1)))) << (u32(2))))))) | (((x_0 & (u32(2))))))) | (((((_S3 & (u32(2)))) >> (u32(1))))))) + 0.5f) / 16.0f) >= shown_0);
}

fn maskOf_0( pixel_0 : vec2<f32>) -> i32
{
    var _S4 : i32;
    if(((place_0.cut_0.z) <= 0.0f))
    {
        _S4 = i32(0);
    }
    else
    {
        var _S5 : f32;
        if(dithered_0(vec4<f32>(pixel_0, 0.0f, 1.0f), 1.0f - light_0.open_0.x))
        {
            _S5 = light_0.open_0.z;
        }
        else
        {
            _S5 = light_0.open_0.y;
        }
        _S4 = i32(_S5);
    }
    return _S4;
}

fn holds_0( p_3 : vec2<f32>,  mask_0 : i32) -> bool
{
    var q_0 : vec2<f32> = (p_3 - place_0.cut_0.xy) * place_0.cut_0.zw;
    var _S6 : bool;
    if((all(((q_0 > vec2<f32>(0.0f))))))
    {
        _S6 = (all(((q_0 < vec2<f32>(1.0f)))));
    }
    else
    {
        _S6 = false;
    }
    if(_S6)
    {
        var _S7 : vec3<f32> = vec3<f32>(q_0, f32(mask_0));
        _S6 = ((textureSampleLevel((masks_0), (soft_0), ((_S7)).xy, i32(((_S7)).z), (0.0f)).x) > 0.50196081399917603f);
    }
    else
    {
        _S6 = false;
    }
    return _S6;
}

fn leaves_0( mask_1 : i32,  at_2 : vec3<f32>) -> bool
{
    if(mask_1 == i32(0))
    {
        return false;
    }
    if(holds_0(at_2.xy, mask_1))
    {
        return true;
    }
    var _S8 : f32;
    if(mask_1 == i32(light_0.open_0.z))
    {
        _S8 = light_0.tops_0.y;
    }
    else
    {
        _S8 = light_0.tops_0.x;
    }
    var top_0 : f32 = _S8 - place_0.eye_0.z;
    var p_4 : vec3<f32> = at_2 - place_0.eye_0;
    var _S9 : bool;
    if((top_0 < -0.5f))
    {
        _S9 = ((p_4.z) > (top_0 + 0.10000000149011612f));
    }
    else
    {
        _S9 = false;
    }
    if(_S9)
    {
        _S9 = ((p_4.z) < -0.10000000149011612f);
    }
    else
    {
        _S9 = false;
    }
    if(_S9)
    {
        _S9 = holds_0(place_0.eye_0.xy + p_4.xy * vec2<f32>((top_0 / p_4.z)), mask_1);
    }
    else
    {
        _S9 = false;
    }
    return _S9;
}

fn isOut_0( position_2 : vec4<f32>,  at_3 : vec3<f32>) -> bool
{
    var _S10 : bool;
    if(ASKS_0)
    {
        _S10 = leaves_0(maskOf_0(position_2.xy), at_3);
    }
    else
    {
        _S10 = false;
    }
    return _S10;
}

fn isOut_1( p_5 : Pixel_0) -> bool
{
    return isOut_0(p_5.position_0, p_5.at_0);
}

fn facing_0( p_6 : Pixel_0) -> vec3<f32>
{
    var n_0 : vec3<f32> = cross(dpdx(p_6.at_0), dpdy(p_6.at_0));
    var size_0 : f32 = length(n_0);
    var n_1 : vec3<f32>;
    if((size_0 > 1.00000001335143196e-10f))
    {
        n_1 = n_0 / vec3<f32>(size_0);
    }
    else
    {
        n_1 = vec3<f32>(0.0f, 0.0f, 1.0f);
    }
    if(((dot(n_1, place_0.eye_0 - p_6.at_0)) < 0.0f))
    {
        n_1 = (vec3<f32>(0) - n_1);
    }
    else
    {
    }
    return n_1;
}

fn clay_0( p_7 : Pixel_0) -> vec3<f32>
{
    var n_2 : vec3<f32> = facing_0(p_7);
    var calm_0 : f32 = 0.60000002384185791f * smoothstep(0.5f, 2.0f, length(place_0.eye_0 - p_7.at_0) / 1300.0f);
    var roof_1 : f32 = mix(smoothstep(0.20000000298023224f, 0.69999998807907104f, n_2.z), 0.60000002384185791f, calm_0);
    return mix(light_0.wall_0.xyz, light_0.roof_0.xyz, vec3<f32>(roof_1)) * vec3<f32>((1.0f - light_0.sun_0.w * (1.0f - mix(0.5f + 0.5f * dot(n_2, light_0.sun_0.xyz), 0.5f + 0.5f * light_0.sun_0.z, calm_0)))) * vec3<f32>((1.0f - light_0.wall_0.w * (1.0f - roof_1) * exp(- max(p_7.height_0, 0.0f) / 5.0f)));
}

fn hazed_0( at_4 : vec3<f32>,  colour_0 : vec3<f32>) -> vec4<f32>
{
    return vec4<f32>(mix(mix(colour_0, light_0.ground_1.xyz, vec3<f32>((light_0.ground_1.w * smoothstep(0.5f, 1.0f, length(at_4.xy - place_0.middle_0) / place_0.reach_0)))), light_0.ground_1.xyz, vec3<f32>(light_0.open_0.w)), 1.0f) * vec4<f32>(light_0.roof_0.w);
}

fn hazed_1( p_8 : Pixel_0,  colour_1 : vec3<f32>) -> vec4<f32>
{
    return hazed_0(p_8.at_0, colour_1);
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_5 : vec3<f32>,
    @location(1) height_3 : f32,
    @location(2) far_1 : f32,
};

@fragment
fn houseFragment( _S11 : pixelInput_0, @builtin(position) position_3 : vec4<f32>) -> pixelOutput_0
{
    var _S12 : Pixel_0 = Pixel_0( position_3, _S11.at_5, _S11.height_3, _S11.far_1 );
    if(isOut_1(_S12))
    {
        discard;
    }
    var _S13 : pixelOutput_0 = pixelOutput_0( hazed_1(_S12, clay_0(_S12)) );
    return _S13;
}

fn distance_0( far_2 : f32) -> vec4<f32>
{
    var n_3 : u32 = u32(saturate(place_0.nearest_0 / far_2) * 1.6777215e+07f);
    return vec4<f32>(vec3<f32>((vec3<u32>((n_3 >> (u32(16))), (n_3 >> (u32(8))), n_3) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f), 1.0f);
}

fn distance_1( p_9 : Pixel_0) -> vec4<f32>
{
    return distance_0(p_9.far_0);
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_6 : vec3<f32>,
    @location(1) height_4 : f32,
    @location(2) far_3 : f32,
};

@fragment
fn houseDistance( _S14 : pixelInput_1, @builtin(position) position_4 : vec4<f32>) -> pixelOutput_1
{
    var _S15 : Pixel_0 = Pixel_0( position_4, _S14.at_6, _S14.height_4, _S14.far_3 );
    if(isOut_1(_S15))
    {
        discard;
    }
    var _S16 : pixelOutput_1 = pixelOutput_1( distance_1(_S15) );
    return _S16;
}

