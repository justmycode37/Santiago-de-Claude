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
};

@binding(1) @group(0) var<uniform> place_0 : Place_std140_0;
struct Light_std140_0
{
    @align(16) sun_0 : vec4<f32>,
    @align(16) wall_0 : vec4<f32>,
    @align(16) roof_0 : vec4<f32>,
    @align(16) ground_1 : vec4<f32>,
    @align(16) kind_0 : vec4<f32>,
};

@binding(0) @group(0) var<uniform> light_0 : Light_std140_0;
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

fn facing_0( p_2 : Pixel_0) -> vec3<f32>
{
    var n_0 : vec3<f32> = cross(dpdx(p_2.at_0), dpdy(p_2.at_0));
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
    if(((dot(n_1, place_0.eye_0 - p_2.at_0)) < 0.0f))
    {
        n_1 = (vec3<f32>(0) - n_1);
    }
    else
    {
    }
    return n_1;
}

fn clay_0( p_3 : Pixel_0) -> vec3<f32>
{
    var n_2 : vec3<f32> = facing_0(p_3);
    var calm_0 : f32 = 0.60000002384185791f * smoothstep(0.5f, 2.0f, length(place_0.eye_0 - p_3.at_0) / 1300.0f);
    var roof_1 : f32 = mix(smoothstep(0.20000000298023224f, 0.69999998807907104f, n_2.z), 0.60000002384185791f, calm_0);
    return mix(light_0.wall_0.xyz, light_0.roof_0.xyz, vec3<f32>(roof_1)) * vec3<f32>((1.0f - light_0.sun_0.w * (1.0f - mix(0.5f + 0.5f * dot(n_2, light_0.sun_0.xyz), 0.5f + 0.5f * light_0.sun_0.z, calm_0)))) * vec3<f32>((1.0f - light_0.wall_0.w * (1.0f - roof_1) * exp(- max(p_3.height_0, 0.0f) / 5.0f)));
}

fn hazed_0( at_2 : vec3<f32>,  colour_0 : vec3<f32>) -> vec4<f32>
{
    return vec4<f32>(mix(colour_0, light_0.ground_1.xyz, vec3<f32>((light_0.ground_1.w * smoothstep(0.5f, 1.0f, length(at_2.xy - place_0.middle_0) / place_0.reach_0)))), 1.0f) * vec4<f32>(light_0.roof_0.w);
}

fn hazed_1( p_4 : Pixel_0,  colour_1 : vec3<f32>) -> vec4<f32>
{
    return hazed_0(p_4.at_0, colour_1);
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_3 : vec3<f32>,
    @location(1) height_3 : f32,
    @location(2) far_1 : f32,
};

@fragment
fn houseFragment( _S3 : pixelInput_0, @builtin(position) position_1 : vec4<f32>) -> pixelOutput_0
{
    var _S4 : Pixel_0 = Pixel_0( position_1, _S3.at_3, _S3.height_3, _S3.far_1 );
    var _S5 : pixelOutput_0 = pixelOutput_0( hazed_1(_S4, clay_0(_S4)) );
    return _S5;
}

fn distance_0( far_2 : f32) -> vec4<f32>
{
    var n_3 : u32 = u32(saturate(place_0.nearest_0 / far_2) * 1.6777215e+07f);
    return vec4<f32>(vec3<f32>((vec3<u32>((n_3 >> (u32(16))), (n_3 >> (u32(8))), n_3) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f), 1.0f);
}

fn distance_1( p_5 : Pixel_0) -> vec4<f32>
{
    return distance_0(p_5.far_0);
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_4 : vec3<f32>,
    @location(1) height_4 : f32,
    @location(2) far_3 : f32,
};

@fragment
fn houseDistance( _S6 : pixelInput_1, @builtin(position) position_2 : vec4<f32>) -> pixelOutput_1
{
    var _S7 : Pixel_0 = Pixel_0( position_2, _S6.at_4, _S6.height_4, _S6.far_3 );
    var _S8 : pixelOutput_1 = pixelOutput_1( distance_1(_S7) );
    return _S8;
}

