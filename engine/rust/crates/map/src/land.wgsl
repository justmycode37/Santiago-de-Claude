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
    @align(16) cut_0 : vec4<f32>,
    @align(16) cell_0 : vec4<f32>,
};

@binding(1) @group(0) var<uniform> place_0 : Place_std140_0;
@binding(0) @group(2) var laid_0 : texture_2d<f32>;

@binding(1) @group(2) var slanted_0 : sampler;

struct Light_std140_0
{
    @align(16) sun_0 : vec4<f32>,
    @align(16) wall_0 : vec4<f32>,
    @align(16) roof_0 : vec4<f32>,
    @align(16) ground_0 : vec4<f32>,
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
    @location(0) v_0 : vec3<f32>,
};

@vertex
fn landVertex( _S2 : vertexInput_0) -> Pixel_0
{
    return stand_0(vec3<f32>(place_0.cell_0.xy + _S2.v_0.xy / place_0.cell_0.zw, _S2.v_0.z), 0.0f);
}

fn groundAt_0( at_2 : vec2<f32>) -> vec4<f32>
{
    return (textureSample((laid_0), (slanted_0), ((at_2 - place_0.cell_0.xy) * place_0.cell_0.zw)));
}

@id(0) override ASKS_0 : bool = false;

fn isBetween_0( pixel_0 : vec2<f32>,  much_0 : f32) -> bool
{
    var y_0 : u32 = u32(pixel_0.y);
    var q_0 : u32 = (u32(pixel_0.x) ^ (y_0));
    return (((f32((((((((((q_0 & (u32(1)))) << (u32(3)))) | (((((y_0 & (u32(1)))) << (u32(2))))))) | (((q_0 & (u32(2))))))) | (((((y_0 & (u32(2)))) >> (u32(1))))))) + 0.5f) / 16.0f) >= much_0);
}

fn maskOf_0( pixel_1 : vec2<f32>) -> i32
{
    var _S3 : i32;
    if(((place_0.cut_0.z) <= 0.0f))
    {
        _S3 = i32(0);
    }
    else
    {
        var _S4 : f32;
        if(isBetween_0(pixel_1, 1.0f - light_0.open_0.x))
        {
            _S4 = light_0.open_0.z;
        }
        else
        {
            _S4 = light_0.open_0.y;
        }
        _S3 = i32(_S4);
    }
    return _S3;
}

fn holds_0( p_1 : vec2<f32>,  mask_0 : i32) -> bool
{
    var q_1 : vec2<f32> = (p_1 - place_0.cut_0.xy) * place_0.cut_0.zw;
    var _S5 : bool;
    if((all(((q_1 > vec2<f32>(0.0f))))))
    {
        _S5 = (all(((q_1 < vec2<f32>(1.0f)))));
    }
    else
    {
        _S5 = false;
    }
    if(_S5)
    {
        var _S6 : vec3<f32> = vec3<f32>(q_1, f32(mask_0));
        _S5 = ((textureSampleLevel((masks_0), (soft_0), ((_S6)).xy, i32(((_S6)).z), (0.0f)).x) > 0.50196081399917603f);
    }
    else
    {
        _S5 = false;
    }
    return _S5;
}

fn leaves_0( mask_1 : i32,  at_3 : vec3<f32>) -> bool
{
    if(mask_1 == i32(0))
    {
        return false;
    }
    if(holds_0(at_3.xy, mask_1))
    {
        return true;
    }
    var _S7 : f32;
    if(mask_1 == i32(light_0.open_0.z))
    {
        _S7 = light_0.tops_0.y;
    }
    else
    {
        _S7 = light_0.tops_0.x;
    }
    var top_0 : f32 = _S7 - place_0.eye_0.z;
    var p_2 : vec3<f32> = at_3 - place_0.eye_0;
    var _S8 : bool;
    if((top_0 < -0.5f))
    {
        _S8 = ((p_2.z) > (top_0 + 0.10000000149011612f));
    }
    else
    {
        _S8 = false;
    }
    if(_S8)
    {
        _S8 = ((p_2.z) < -0.10000000149011612f);
    }
    else
    {
        _S8 = false;
    }
    if(_S8)
    {
        _S8 = holds_0(place_0.eye_0.xy + p_2.xy * vec2<f32>((top_0 / p_2.z)), mask_1);
    }
    else
    {
        _S8 = false;
    }
    return _S8;
}

fn isOut_0( p_3 : Pixel_0) -> bool
{
    var _S9 : bool;
    if(ASKS_0)
    {
        _S9 = leaves_0(maskOf_0(p_3.position_0.xy), p_3.at_0);
    }
    else
    {
        _S9 = false;
    }
    return _S9;
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_4 : vec3<f32>,
    @location(1) height_2 : f32,
    @location(2) far_1 : f32,
};

@fragment
fn landFragment( _S10 : pixelInput_0, @builtin(position) position_1 : vec4<f32>) -> pixelOutput_0
{
    var _S11 : Pixel_0 = Pixel_0( position_1, _S10.at_4, _S10.height_2, _S10.far_1 );
    var colour_0 : vec4<f32> = groundAt_0(_S10.at_4.xy);
    var _S12 : bool;
    if(ASKS_0)
    {
        if(((colour_0.w) < 0.5f))
        {
            _S12 = true;
        }
        else
        {
            _S12 = isOut_0(_S11);
        }
    }
    else
    {
        _S12 = false;
    }
    if(_S12)
    {
        discard;
    }
    var _S13 : pixelOutput_0 = pixelOutput_0( vec4<f32>(mix(colour_0.xyz, light_0.ground_0.xyz, vec3<f32>(light_0.open_0.w)), 1.0f) );
    return _S13;
}

fn distance_0( p_4 : Pixel_0) -> vec4<f32>
{
    var n_0 : u32 = u32(saturate(place_0.nearest_0 / p_4.far_0) * 1.6777215e+07f);
    return vec4<f32>(vec3<f32>((vec3<u32>((n_0 >> (u32(16))), (n_0 >> (u32(8))), n_0) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f), 1.0f);
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_5 : vec3<f32>,
    @location(1) height_3 : f32,
    @location(2) far_2 : f32,
};

@fragment
fn landDistance( _S14 : pixelInput_1, @builtin(position) position_2 : vec4<f32>) -> pixelOutput_1
{
    var _S15 : Pixel_0 = Pixel_0( position_2, _S14.at_5, _S14.height_3, _S14.far_2 );
    var _S16 : pixelOutput_1 = pixelOutput_1( distance_0(_S15) );
    return _S16;
}

