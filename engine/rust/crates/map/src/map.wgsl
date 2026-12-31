@binding(1) @group(0) var looks_0 : texture_2d<f32>;

struct _MatrixStorage_float4x4_ColMajorstd140_0
{
    @align(16) data_0 : array<vec4<f32>, i32(4)>,
};

struct Tile_std140_0
{
    @align(16) clip_0 : _MatrixStorage_float4x4_ColMajorstd140_0,
    @align(16) part_0 : vec4<f32>,
    @align(16) points_0 : f32,
    @align(4) ratio_0 : f32,
    @align(8) middle_0 : f32,
};

@binding(0) @group(1) var<uniform> tile_0 : Tile_std140_0;
struct Frame_std140_0
{
    @align(16) size_0 : vec2<f32>,
    @align(8) relief_0 : f32,
    @align(4) pad_0 : f32,
    @align(16) sprite_0 : vec2<f32>,
    @align(8) letters_0 : vec2<f32>,
    @align(16) shadow_0 : vec4<f32>,
    @align(16) light_0 : vec4<f32>,
    @align(16) steep_0 : vec4<f32>,
};

@binding(0) @group(0) var<uniform> frame_0 : Frame_std140_0;
@binding(2) @group(0) var sprite_1 : texture_2d<f32>;

@binding(4) @group(0) var smooth_0 : sampler;

@binding(1) @group(1) var photo_0 : texture_2d<f32>;

@binding(0) @group(2) var laid_0 : texture_2d<f32>;

@binding(1) @group(2) var slanted_0 : sampler;

@binding(5) @group(0) var art_0 : texture_2d<f32>;

@binding(3) @group(0) var letters_1 : texture_2d<f32>;

struct Look_0
{
     colour_0 : vec4<f32>,
     width_0 : f32,
     blur_0 : f32,
     offset_0 : f32,
     patterned_0 : f32,
     dash_0 : vec4<f32>,
     pattern_0 : vec4<f32>,
};

fn readLook_0( rows_0 : texture_2d<f32>,  index_0 : u32) -> Look_0
{
    var at_0 : u32 = index_0 * u32(4);
    var p_0 : vec3<i32> = vec3<i32>(i32(at_0 % u32(1024)), i32(at_0 / u32(1024)), i32(0));
    var _S1 : vec3<i32> = p_0 + vec3<i32>(i32(1), i32(0), i32(0));
    var shape_0 : vec4<f32> = (textureLoad((rows_0), ((_S1)).xy, ((_S1)).z));
    var look_0 : Look_0;
    look_0.colour_0 = (textureLoad((rows_0), ((p_0)).xy, ((p_0)).z));
    look_0.width_0 = shape_0.x;
    look_0.blur_0 = shape_0.y;
    look_0.offset_0 = shape_0.z;
    look_0.patterned_0 = shape_0.w;
    var _S2 : vec3<i32> = p_0 + vec3<i32>(i32(2), i32(0), i32(0));
    look_0.dash_0 = (textureLoad((rows_0), ((_S2)).xy, ((_S2)).z));
    var _S3 : vec3<i32> = p_0 + vec3<i32>(i32(3), i32(0), i32(0));
    look_0.pattern_0 = (textureLoad((rows_0), ((_S3)).xy, ((_S3)).z));
    return look_0;
}

struct GroundPixel_0
{
    @builtin(position) position_0 : vec4<f32>,
    @location(0) place_0 : vec2<f32>,
    @location(1) across_0 : vec2<f32>,
    @location(2) along_0 : f32,
    @interpolate(flat) @location(3) colour_1 : vec4<f32>,
    @interpolate(flat) @location(4) shape_1 : vec4<f32>,
    @interpolate(flat) @location(5) dash_1 : vec4<f32>,
    @interpolate(flat) @location(6) pattern_1 : vec4<f32>,
};

struct vertexInput_0
{
    @interpolate(flat) @location(0) place_1 : vec2<i32>,
    @location(1) out_0 : vec2<f32>,
    @location(2) across_1 : vec2<f32>,
    @interpolate(flat) @location(3) look_1 : vec2<u32>,
};

@vertex
fn groundVertex( _S4 : vertexInput_0) -> GroundPixel_0
{
    var look_2 : Look_0 = readLook_0(looks_0, _S4.look_1.x);
    var place_2 : vec2<f32> = vec2<f32>(_S4.place_1);
    var _S5 : vec2<f32> = vec2<f32>(4.0f);
    var out_1 : vec2<f32> = _S4.out_0 * _S5;
    var across_2 : vec2<f32> = _S4.across_1 * _S5;
    var _S6 : u32 = _S4.look_1.y;
    var isLine_0 : bool = _S6 != u32(65535);
    var half_0 : f32 = look_2.width_0 * 0.5f;
    var o_0 : GroundPixel_0;
    var _S7 : f32;
    if(isLine_0)
    {
        _S7 = half_0;
    }
    else
    {
        _S7 = -1.0f;
    }
    o_0.shape_1 = vec4<f32>(_S7, look_2.blur_0, look_2.patterned_0, 0.0f);
    var place_3 : vec2<f32>;
    var across_3 : vec2<f32>;
    if(isLine_0)
    {
        var wide_0 : f32 = half_0 + 0.5f / tile_0.ratio_0 * max(1.0f, (((vec4<f32>(place_2, 0.0f, 1.0f)) * (mat4x4<f32>(tile_0.clip_0.data_0[i32(0)][i32(0)], tile_0.clip_0.data_0[i32(1)][i32(0)], tile_0.clip_0.data_0[i32(2)][i32(0)], tile_0.clip_0.data_0[i32(3)][i32(0)], tile_0.clip_0.data_0[i32(0)][i32(1)], tile_0.clip_0.data_0[i32(1)][i32(1)], tile_0.clip_0.data_0[i32(2)][i32(1)], tile_0.clip_0.data_0[i32(3)][i32(1)], tile_0.clip_0.data_0[i32(0)][i32(2)], tile_0.clip_0.data_0[i32(1)][i32(2)], tile_0.clip_0.data_0[i32(2)][i32(2)], tile_0.clip_0.data_0[i32(3)][i32(2)], tile_0.clip_0.data_0[i32(0)][i32(3)], tile_0.clip_0.data_0[i32(1)][i32(3)], tile_0.clip_0.data_0[i32(2)][i32(3)], tile_0.clip_0.data_0[i32(3)][i32(3)])))).w / tile_0.middle_0);
        var _S8 : i32;
        if(((across_2.y) < 0.0f))
        {
            _S8 = i32(-1);
        }
        else
        {
            _S8 = i32(1);
        }
        var _S9 : vec2<f32> = vec2<f32>(wide_0);
        var across_4 : vec2<f32> = across_2 * _S9;
        place_3 = place_2 + (out_1 * _S9 + out_1 * vec2<f32>(f32(_S8)) * vec2<f32>(look_2.offset_0)) / vec2<f32>(tile_0.points_0);
        across_3 = across_4;
    }
    else
    {
        place_3 = place_2;
        across_3 = across_2;
    }
    o_0.place_0 = place_3;
    o_0.across_0 = across_3;
    o_0.along_0 = f32(_S6) * tile_0.points_0;
    o_0.colour_1 = look_2.colour_0;
    o_0.dash_1 = look_2.dash_0;
    o_0.pattern_1 = look_2.pattern_0;
    o_0.position_0 = (((vec4<f32>(place_3, 0.0f, 1.0f)) * (mat4x4<f32>(tile_0.clip_0.data_0[i32(0)][i32(0)], tile_0.clip_0.data_0[i32(1)][i32(0)], tile_0.clip_0.data_0[i32(2)][i32(0)], tile_0.clip_0.data_0[i32(3)][i32(0)], tile_0.clip_0.data_0[i32(0)][i32(1)], tile_0.clip_0.data_0[i32(1)][i32(1)], tile_0.clip_0.data_0[i32(2)][i32(1)], tile_0.clip_0.data_0[i32(3)][i32(1)], tile_0.clip_0.data_0[i32(0)][i32(2)], tile_0.clip_0.data_0[i32(1)][i32(2)], tile_0.clip_0.data_0[i32(2)][i32(2)], tile_0.clip_0.data_0[i32(3)][i32(2)], tile_0.clip_0.data_0[i32(0)][i32(3)], tile_0.clip_0.data_0[i32(1)][i32(3)], tile_0.clip_0.data_0[i32(2)][i32(3)], tile_0.clip_0.data_0[i32(3)][i32(3)]))));
    var _S10 : bool;
    if(((look_2.colour_0.w) <= 0.0f))
    {
        _S10 = true;
    }
    else
    {
        if(isLine_0)
        {
            _S10 = ((look_2.width_0) <= 0.0f);
        }
        else
        {
            _S10 = false;
        }
    }
    if(_S10)
    {
        o_0.position_0 = vec4<f32>(2.0f, 2.0f, 2.0f, 1.0f);
    }
    return o_0;
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) place_4 : vec2<f32>,
    @location(1) across_5 : vec2<f32>,
    @location(2) along_1 : f32,
    @interpolate(flat) @location(3) colour_2 : vec4<f32>,
    @interpolate(flat) @location(4) shape_2 : vec4<f32>,
    @interpolate(flat) @location(5) dash_2 : vec4<f32>,
    @interpolate(flat) @location(6) pattern_2 : vec4<f32>,
};

@fragment
fn groundFragment( _S11 : pixelInput_0, @builtin(position) position_1 : vec4<f32>) -> pixelOutput_0
{
    var far_0 : f32 = length(_S11.across_5);
    var _S12 : f32 = max((fwidth((far_0))), 9.9999997473787516e-06f);
    var _S13 : f32 = max((fwidth((_S11.along_1))), 9.9999997473787516e-06f);
    var _S14 : bool;
    if((any((((_S11.place_4) < (tile_0.part_0.xy))))))
    {
        _S14 = true;
    }
    else
    {
        _S14 = (any((((_S11.place_4) >= (tile_0.part_0.zw)))));
    }
    if(_S14)
    {
        discard;
    }
    var _S15 : f32 = _S11.shape_2.x;
    var colour_3 : vec4<f32>;
    if((_S15 >= 0.0f))
    {
        var share_0 : f32 = saturate((_S15 + _S12 * 0.5f - far_0) / (_S11.shape_2.y + _S12));
        var _S16 : f32 = _S11.dash_2.x;
        var _S17 : f32 = _S16 + _S11.dash_2.y;
        var _S18 : f32 = _S17 + _S11.dash_2.z;
        var whole_0 : f32 = _S18 + _S11.dash_2.w;
        var share_1 : f32;
        if((whole_0 > 0.0f))
        {
            var at_1 : f32 = _S11.along_1 - floor(_S11.along_1 / whole_0) * whole_0;
            share_1 = share_0 * saturate(max(min(at_1, _S16 - at_1), max(min(at_1 - _S17, _S18 - at_1), at_1 - whole_0)) / _S13 + 0.5f);
        }
        else
        {
            share_1 = share_0;
        }
        colour_3 = _S11.colour_2 * vec4<f32>(share_1);
    }
    else
    {
        var _S19 : f32 = _S11.shape_2.z;
        if((_S19 > 0.0f))
        {
            var _S20 : vec2<f32> = _S11.pattern_2.zw;
            var at_2 : vec2<f32> = _S11.place_4 * vec2<f32>(tile_0.points_0) * vec2<f32>(_S19) / _S20;
            colour_3 = (textureSampleLevel((sprite_1), (smooth_0), ((_S11.pattern_2.xy + clamp((at_2 - floor(at_2)) * _S20, vec2<f32>(0.5f), _S20 - vec2<f32>(0.5f))) / frame_0.sprite_0), (0.0f))) * vec4<f32>(_S11.colour_2.w);
        }
        else
        {
            colour_3 = _S11.colour_2;
        }
    }
    var _S21 : pixelOutput_0 = pixelOutput_0( colour_3 );
    return _S21;
}

struct PhotoPixel_0
{
    @builtin(position) position_2 : vec4<f32>,
    @location(0) uv_0 : vec2<f32>,
};

struct vertexInput_1
{
    @location(0) place_5 : vec4<f32>,
    @location(1) uv_1 : vec2<f32>,
};

@vertex
fn photoVertex( _S22 : vertexInput_1) -> PhotoPixel_0
{
    var p_1 : PhotoPixel_0;
    p_1.position_2 = _S22.place_5;
    p_1.uv_0 = _S22.uv_1;
    return p_1;
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) uv_2 : vec2<f32>,
};

@fragment
fn photoFragment( _S23 : pixelInput_1, @builtin(position) position_3 : vec4<f32>) -> pixelOutput_1
{
    var _S24 : pixelOutput_1 = pixelOutput_1( (textureSampleLevel((photo_0), (smooth_0), (_S23.uv_2), (0.0f))) );
    return _S24;
}

struct LandPixel_0
{
    @builtin(position) position_4 : vec4<f32>,
    @location(0) uv_3 : vec2<f32>,
};

struct vertexInput_2
{
    @location(0) place_6 : vec3<f32>,
};

@vertex
fn landVertex( _S25 : vertexInput_2) -> LandPixel_0
{
    var p_2 : LandPixel_0;
    p_2.position_4 = (((vec4<f32>(_S25.place_6, 1.0f)) * (mat4x4<f32>(tile_0.clip_0.data_0[i32(0)][i32(0)], tile_0.clip_0.data_0[i32(1)][i32(0)], tile_0.clip_0.data_0[i32(2)][i32(0)], tile_0.clip_0.data_0[i32(3)][i32(0)], tile_0.clip_0.data_0[i32(0)][i32(1)], tile_0.clip_0.data_0[i32(1)][i32(1)], tile_0.clip_0.data_0[i32(2)][i32(1)], tile_0.clip_0.data_0[i32(3)][i32(1)], tile_0.clip_0.data_0[i32(0)][i32(2)], tile_0.clip_0.data_0[i32(1)][i32(2)], tile_0.clip_0.data_0[i32(2)][i32(2)], tile_0.clip_0.data_0[i32(3)][i32(2)], tile_0.clip_0.data_0[i32(0)][i32(3)], tile_0.clip_0.data_0[i32(1)][i32(3)], tile_0.clip_0.data_0[i32(2)][i32(3)], tile_0.clip_0.data_0[i32(3)][i32(3)]))));
    p_2.uv_3 = _S25.place_6.xy;
    return p_2;
}

struct pixelOutput_2
{
    @location(0) output_2 : vec4<f32>,
};

struct pixelInput_2
{
    @location(0) uv_4 : vec2<f32>,
};

@fragment
fn landFragment( _S26 : pixelInput_2, @builtin(position) position_5 : vec4<f32>) -> pixelOutput_2
{
    var _S27 : pixelOutput_2 = pixelOutput_2( (textureSample((laid_0), (slanted_0), (_S26.uv_4))) );
    return _S27;
}

@vertex
fn shadeVertex(@builtin(vertex_index) corner_0 : u32) -> LandPixel_0
{
    var _S28 : f32 = f32((corner_0 & (u32(1))));
    var _S29 : f32 = f32((corner_0 >> (u32(1))));
    var c_0 : vec2<f32> = vec2<f32>(_S28, _S29);
    var p_3 : LandPixel_0;
    p_3.position_4 = vec4<f32>(_S28 * 2.0f - 1.0f, 1.0f - _S29 * 2.0f, 0.0f, 1.0f);
    p_3.uv_3 = mix(tile_0.part_0.xy, tile_0.part_0.zw, c_0);
    return p_3;
}

struct pixelOutput_3
{
    @location(0) output_3 : vec4<f32>,
};

struct pixelInput_3
{
    @location(0) uv_5 : vec2<f32>,
};

@fragment
fn shadeFragment( _S30 : pixelInput_3, @builtin(position) position_6 : vec4<f32>) -> pixelOutput_3
{
    var rises_0 : vec2<f32> = ((textureSampleLevel((laid_0), (slanted_0), (_S30.uv_5), (0.0f))).xy - vec2<f32>(0.5f)) * vec2<f32>(8.0f);
    var slope_0 : f32 = atan(1.25f * length(rises_0));
    var _S31 : f32 = rises_0.x;
    var aspect_0 : f32;
    if(_S31 != 0.0f)
    {
        aspect_0 = atan2(rises_0.y, - _S31);
    }
    else
    {
        var _S32 : i32;
        if(((rises_0.y) > 0.0f))
        {
            _S32 = i32(1);
        }
        else
        {
            _S32 = i32(-1);
        }
        aspect_0 = 1.5707963705062866f * f32(_S32);
    }
    var all_0 : f32 = saturate(frame_0.relief_0 * 2.0f);
    var base_0 : f32 = 1.875f - frame_0.relief_0 * 1.75f;
    var leans_0 : f32;
    if(((abs(frame_0.relief_0 - 0.5f)) < 0.0010000000474974513f))
    {
        leans_0 = slope_0;
    }
    else
    {
        leans_0 = (pow(base_0, slope_0) - 1.0f) / (pow(base_0, 1.5707963705062866f) - 1.0f) * 3.1415927410125732f / 2.0f;
    }
    var _S33 : vec4<f32> = vec4<f32>(all_0);
    var turned_0 : f32 = (aspect_0 + 5.8468532562255859f + 3.1415927410125732f) / 3.1415927410125732f + 0.5f;
    var shade_0 : vec4<f32> = mix(frame_0.shadow_0, frame_0.light_0, vec4<f32>(abs(turned_0 - floor(turned_0 / 2.0f) * 2.0f - 1.0f))) * vec4<f32>(sin(leans_0)) * _S33;
    var _S34 : pixelOutput_3 = pixelOutput_3( vec4<f32>((1.0f - cos(leans_0))) * frame_0.steep_0 * _S33 * vec4<f32>((1.0f - shade_0.w)) + shade_0 );
    return _S34;
}

struct SignPixel_0
{
    @builtin(position) position_7 : vec4<f32>,
    @location(0) uv_6 : vec2<f32>,
    @interpolate(flat) @location(1) colour_4 : vec4<f32>,
    @interpolate(flat) @location(2) edge_0 : vec2<f32>,
};

struct vertexInput_3
{
    @location(0) middle_1 : vec2<f32>,
    @location(1) half_1 : vec2<f32>,
    @location(2) turn_0 : vec2<f32>,
    @interpolate(flat) @location(3) picture_0 : vec4<u32>,
    @location(4) colour_5 : vec4<f32>,
    @location(5) edge_1 : vec2<f32>,
};

@vertex
fn signVertex( _S35 : vertexInput_3, @builtin(vertex_index) corner_1 : u32) -> SignPixel_0
{
    var c_1 : vec2<f32> = vec2<f32>(f32((corner_1 & (u32(1)))), f32((corner_1 >> (u32(1)))));
    var at_3 : vec2<f32> = (c_1 * vec2<f32>(2.0f) - vec2<f32>(1.0f)) * _S35.half_1;
    var _S36 : f32 = at_3.x;
    var _S37 : f32 = _S35.turn_0.x;
    var _S38 : f32 = at_3.y;
    var _S39 : f32 = _S35.turn_0.y;
    var _S40 : vec2<f32> = _S35.middle_1 + vec2<f32>(_S36 * _S37 - _S38 * _S39, _S36 * _S39 + _S38 * _S37);
    var _S41 : f32 = _S35.edge_1.x;
    var at_4 : vec2<f32>;
    if((_S41 <= -2.0f))
    {
        if(corner_1 == u32(0))
        {
            at_4 = _S35.middle_1;
        }
        else
        {
            if(corner_1 == u32(1))
            {
                at_4 = _S35.half_1;
            }
            else
            {
                at_4 = _S35.turn_0;
            }
        }
    }
    else
    {
        at_4 = _S40;
    }
    var _S42 : bool = _S41 == -3.0f;
    var _S43 : bool;
    if(_S42)
    {
        _S43 = corner_1 == u32(3);
    }
    else
    {
        _S43 = false;
    }
    if(_S43)
    {
        at_4 = _S35.half_1 + _S35.turn_0 - _S35.middle_1;
    }
    var o_1 : SignPixel_0;
    o_1.position_7 = vec4<f32>(at_4.x / frame_0.size_0.x * 2.0f - 1.0f, 1.0f - at_4.y / frame_0.size_0.y * 2.0f, 0.0f, 1.0f);
    var sheet_0 : vec2<f32>;
    if(_S42)
    {
        sheet_0 = vec2<f32>(2048.0f);
    }
    else
    {
        if((_S41 < 0.0f))
        {
            at_4 = frame_0.sprite_0;
        }
        else
        {
            at_4 = frame_0.letters_0;
        }
        sheet_0 = at_4;
    }
    o_1.uv_6 = (vec2<f32>(_S35.picture_0.xy) + c_1 * vec2<f32>(_S35.picture_0.zw)) / sheet_0;
    o_1.colour_4 = _S35.colour_5;
    o_1.edge_0 = _S35.edge_1;
    return o_1;
}

struct pixelOutput_4
{
    @location(0) output_4 : vec4<f32>,
};

struct pixelInput_4
{
    @location(0) uv_7 : vec2<f32>,
    @interpolate(flat) @location(1) colour_6 : vec4<f32>,
    @interpolate(flat) @location(2) edge_2 : vec2<f32>,
};

@fragment
fn signFragment( _S44 : pixelInput_4, @builtin(position) position_8 : vec4<f32>) -> pixelOutput_4
{
    var _S45 : f32 = _S44.edge_2.x;
    if(_S45 == -2.0f)
    {
        var _S46 : f32 = _S44.colour_6.w;
        var _S47 : pixelOutput_4 = pixelOutput_4( vec4<f32>(_S44.colour_6.xyz * vec3<f32>(_S46), _S46) );
        return _S47;
    }
    if(_S45 == -3.0f)
    {
        var _S48 : pixelOutput_4 = pixelOutput_4( (textureSampleLevel((art_0), (smooth_0), (_S44.uv_7), (0.0f))) * vec4<f32>(_S44.colour_6.w) );
        return _S48;
    }
    var picture_1 : vec4<f32> = (textureSampleLevel((sprite_1), (smooth_0), (_S44.uv_7), (0.0f)));
    var far_1 : f32 = (textureSampleLevel((letters_1), (smooth_0), (_S44.uv_7), (0.0f))).x;
    if((_S45 < 0.0f))
    {
        var _S49 : pixelOutput_4 = pixelOutput_4( picture_1 * vec4<f32>(_S44.colour_6.w) );
        return _S49;
    }
    var _S50 : f32 = _S44.edge_2.y;
    var share_2 : f32 = smoothstep(_S45 - _S50, _S45 + _S50, far_1) * _S44.colour_6.w;
    var _S51 : pixelOutput_4 = pixelOutput_4( vec4<f32>(_S44.colour_6.xyz * vec3<f32>(share_2), share_2) );
    return _S51;
}

