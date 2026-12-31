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
@binding(0) @group(2) var laid_0 : texture_2d<f32>;

@binding(1) @group(2) var slanted_0 : sampler;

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

fn dithered_0( position_1 : vec4<f32>,  shown_0 : f32) -> bool
{
    var p_1 : vec2<u32> = (vec2<u32>(position_1.xy) & (vec2<u32>(u32(3))));
    var _S3 : u32 = p_1.y;
    var x_0 : u32 = ((p_1.x) ^ (_S3));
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

fn holds_0( p_2 : vec2<f32>,  mask_0 : i32) -> bool
{
    var q_0 : vec2<f32> = (p_2 - place_0.cut_0.xy) * place_0.cut_0.zw;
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
    var p_3 : vec3<f32> = at_3 - place_0.eye_0;
    var _S9 : bool;
    if((top_0 < -0.5f))
    {
        _S9 = ((p_3.z) > (top_0 + 0.10000000149011612f));
    }
    else
    {
        _S9 = false;
    }
    if(_S9)
    {
        _S9 = ((p_3.z) < -0.10000000149011612f);
    }
    else
    {
        _S9 = false;
    }
    if(_S9)
    {
        _S9 = holds_0(place_0.eye_0.xy + p_3.xy * vec2<f32>((top_0 / p_3.z)), mask_1);
    }
    else
    {
        _S9 = false;
    }
    return _S9;
}

fn isOut_0( position_2 : vec4<f32>,  at_4 : vec3<f32>) -> bool
{
    var _S10 : bool;
    if(ASKS_0)
    {
        _S10 = leaves_0(maskOf_0(position_2.xy), at_4);
    }
    else
    {
        _S10 = false;
    }
    return _S10;
}

fn isOut_1( p_4 : Pixel_0) -> bool
{
    return isOut_0(p_4.position_0, p_4.at_0);
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_5 : vec3<f32>,
    @location(1) height_2 : f32,
    @location(2) far_1 : f32,
};

@fragment
fn landFragment( _S11 : pixelInput_0, @builtin(position) position_3 : vec4<f32>) -> pixelOutput_0
{
    var _S12 : Pixel_0 = Pixel_0( position_3, _S11.at_5, _S11.height_2, _S11.far_1 );
    var colour_0 : vec4<f32> = groundAt_0(_S11.at_5.xy);
    var _S13 : bool;
    if(ASKS_0)
    {
        if(((colour_0.w) < 0.5f))
        {
            _S13 = true;
        }
        else
        {
            _S13 = isOut_1(_S12);
        }
    }
    else
    {
        _S13 = false;
    }
    if(_S13)
    {
        discard;
    }
    var _S14 : pixelOutput_0 = pixelOutput_0( vec4<f32>(mix(colour_0.xyz, light_0.ground_0.xyz, vec3<f32>(light_0.open_0.w)), 1.0f) );
    return _S14;
}

fn distance_0( far_2 : f32) -> vec4<f32>
{
    var n_0 : u32 = u32(saturate(place_0.nearest_0 / far_2) * 1.6777215e+07f);
    return vec4<f32>(vec3<f32>((vec3<u32>((n_0 >> (u32(16))), (n_0 >> (u32(8))), n_0) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f), 1.0f);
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
    @location(0) at_6 : vec3<f32>,
    @location(1) height_3 : f32,
    @location(2) far_3 : f32,
};

@fragment
fn landDistance( _S15 : pixelInput_1, @builtin(position) position_4 : vec4<f32>) -> pixelOutput_1
{
    var _S16 : Pixel_0 = Pixel_0( position_4, _S15.at_6, _S15.height_3, _S15.far_3 );
    var _S17 : pixelOutput_1 = pixelOutput_1( distance_1(_S16) );
    return _S17;
}

