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
struct Shapes_std140_0
{
    @align(16) points_0 : array<vec4<u32>, i32(1024)>,
};

@binding(0) @group(1) var<uniform> shapes_0 : Shapes_std140_0;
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

struct Standing_0
{
     foot_0 : vec3<f32>,
     height_0 : f32,
     broad_0 : f32,
     away_0 : f32,
     grown_0 : f32,
};

struct Tree_0
{
     at_0 : vec2<i32>,
     up_0 : vec2<u32>,
     shape_0 : vec4<u32>,
     colour_0 : vec4<f32>,
     lean_0 : vec4<f32>,
};

fn standing_0( t_0 : Tree_0) -> Standing_0
{
    var s_0 : Standing_0;
    var _S1 : vec3<f32> = vec3<f32>(vec2<f32>(t_0.at_0) / vec2<f32>(100.0f), f32(t_0.up_0.x) / 14.0f);
    s_0.foot_0 = _S1;
    var _S2 : f32 = distance(_S1, place_0.eye_0);
    s_0.away_0 = _S2;
    var far_0 : f32 = _S2 / place_0.own_0.w;
    var g_0 : f32 = saturate((0.30000001192092896f + 0.69999998807907104f * f32(t_0.shape_0.w) / 255.0f - far_0) * 10.0f);
    var _S3 : f32 = g_0 * g_0 * (3.0f - 2.0f * g_0) * place_0.own_0.y;
    s_0.grown_0 = _S3;
    var own_1 : vec2<f32> = fract(vec2<f32>(t_0.shape_0.wz) * vec2<f32>(0.13699999451637268f, 0.21899999678134918f));
    s_0.height_0 = f32(t_0.up_0.y) / 100.0f * _S3 * (0.95999997854232788f + 0.079999998211860657f * own_1.x) * place_0.lift_0;
    var wider_0 : f32;
    if(((t_0.colour_0.w) > 0.0f))
    {
        wider_0 = 1.0f;
    }
    else
    {
        wider_0 = min(1.5f, inverseSqrt(max(0.30000001192092896f, 1.0f - max(0.0f, far_0 - 0.30000001192092896f) / 0.69999998807907104f)));
    }
    s_0.broad_0 = f32(t_0.shape_0.x) / 16.0f * s_0.grown_0 * (0.8399999737739563f + 0.15999999642372131f * own_1.y) * wider_0;
    s_0.foot_0[i32(2)] = s_0.foot_0[i32(2)] - min(3.0f, s_0.away_0 * 0.0024999999441206455f);
    return s_0;
}

fn tone_0( t_1 : Tree_0,  z_0 : f32) -> vec3<f32>
{
    var third_0 : f32 = fract(f32(t_1.shape_0.z) * 0.37000000476837158f);
    var plain_0 : vec3<f32>;
    if(((light_0.kind_0.x) > 0.0f))
    {
        plain_0 = vec3<f32>(0.21500000357627869f, 0.23499999940395355f, 0.21500000357627869f);
    }
    else
    {
        plain_0 = vec3<f32>(0.8619999885559082f, 0.8880000114440918f, 0.84799998998641968f);
    }
    var colour_1 : vec3<f32>;
    if(((light_0.kind_0.y) > 0.0f))
    {
        colour_1 = t_1.colour_0.xyz * vec3<f32>((0.95999997854232788f + 0.11999999731779099f * third_0)) + vec3<f32>(0.029999999329447746f);
    }
    else
    {
        colour_1 = plain_0 * vec3<f32>((0.98000001907348633f + 0.039999999105930328f * third_0));
    }
    return colour_1 * vec3<f32>(mix(0.93999999761581421f, 1.0f, smoothstep(0.0f, 0.60000002384185791f, z_0)));
}

struct Pixel_0
{
    @location(0) position_0 : vec4<f32>,
     at_1 : vec3<f32>,
     height_1 : f32,
};

fn stand_0( at_2 : vec3<f32>,  height_2 : f32) -> Pixel_0
{
    var p_0 : Pixel_0;
    p_0.position_0 = (((vec4<f32>(at_2, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
    p_0.at_1 = at_2;
    p_0.height_1 = height_2;
    return p_0;
}

struct Leaf_0
{
    @builtin(position) position_1 : vec4<f32>,
    @location(0) at_3 : vec3<f32>,
    @location(1) up_1 : vec3<f32>,
    @location(2) colour_2 : vec3<f32>,
};

fn leaf_0( at_4 : vec3<f32>,  up_2 : vec3<f32>,  colour_3 : vec3<f32>,  isThere_0 : bool) -> Leaf_0
{
    var p_1 : Pixel_0 = stand_0(at_4, 0.0f);
    var l_0 : Leaf_0;
    var _S4 : vec4<f32>;
    if(isThere_0)
    {
        _S4 = p_1.position_0;
    }
    else
    {
        _S4 = vec4<f32>(2.0f, 2.0f, 2.0f, 1.0f);
    }
    l_0.position_1 = _S4;
    l_0.at_3 = at_4;
    l_0.up_1 = up_2;
    l_0.colour_2 = colour_3;
    return l_0;
}

struct vertexInput_0
{
    @interpolate(flat) @location(0) corner_0 : vec2<u32>,
    @interpolate(flat) @location(1) at_5 : vec2<i32>,
    @interpolate(flat) @location(2) up_3 : vec2<u32>,
    @interpolate(flat) @location(3) shape_1 : vec4<u32>,
    @location(4) colour_4 : vec4<f32>,
    @location(5) lean_1 : vec4<f32>,
};

@vertex
fn treeVertex( _S5 : vertexInput_0) -> Leaf_0
{
    var _S6 : Tree_0 = Tree_0( _S5.at_5, _S5.up_3, _S5.shape_1, _S5.colour_4, _S5.lean_1 );
    var s_1 : Standing_0 = standing_0(_S6);
    var _S7 : vec2<f32> = vec2<f32>(2.0f);
    var up_4 : vec2<f32> = unpack2x16snorm(shapes_0.points_0[_S5.shape_1.y * u32(place_0.own_0.x) + _S5.corner_0.x].y) * _S7;
    var a_0 : f32 = f32(_S5.shape_1.z) / 256.0f * 6.2831802368164062f;
    var c_0 : f32 = cos(a_0);
    var d_0 : f32 = sin(a_0);
    var turn_0 : mat2x2<f32> = mat2x2<f32>(c_0, - d_0, d_0, c_0);
    var _S8 : f32 = up_4.x;
    var at_6 : vec3<f32> = s_1.foot_0 + vec3<f32>((((unpack2x16snorm(shapes_0.points_0[_S5.shape_1.y * u32(place_0.own_0.x) + _S5.corner_0.x].x) * _S7) * (turn_0))) * vec2<f32>(s_1.broad_0), _S8 * s_1.height_0);
    var _S9 : vec3<f32> = normalize(vec3<f32>((((unpack2x16snorm(shapes_0.points_0[_S5.shape_1.y * u32(place_0.own_0.x) + _S5.corner_0.x].z)) * (turn_0))) / vec2<f32>(max(0.0099999997764825821f, s_1.broad_0)), unpack2x16snorm(shapes_0.points_0[_S5.shape_1.y * u32(place_0.own_0.x) + _S5.corner_0.x].w).x / max(0.0099999997764825821f, s_1.height_0)));
    var _S10 : vec3<f32> = tone_0(_S6, _S8);
    var _S11 : f32;
    if(((up_4.y) > 0.0f))
    {
        _S11 = 0.93000000715255737f;
    }
    else
    {
        _S11 = 1.0f;
    }
    return leaf_0(at_6, _S9, _S10 * vec3<f32>(_S11), ((s_1.grown_0) > 0.0f));
}

struct vertexInput_1
{
    @interpolate(flat) @location(0) corner_1 : vec2<u32>,
    @interpolate(flat) @location(1) at_7 : vec2<i32>,
    @interpolate(flat) @location(2) up_5 : vec2<u32>,
    @interpolate(flat) @location(3) shape_2 : vec4<u32>,
    @location(4) colour_5 : vec4<f32>,
    @location(5) lean_2 : vec4<f32>,
};

@vertex
fn treeFarVertex( _S12 : vertexInput_1) -> Leaf_0
{
    var _S13 : Tree_0 = Tree_0( _S12.at_7, _S12.up_5, _S12.shape_2, _S12.colour_5, _S12.lean_2 );
    var s_2 : Standing_0 = standing_0(_S13);
    var _S14 : u32 = _S12.shape_2.y;
    var isBush_0 : bool = (_S14 >= u32(6));
    var isFir_0 : bool;
    if((_S14 >= u32(4)))
    {
        isFir_0 = !isBush_0;
    }
    else
    {
        isFir_0 = false;
    }
    var from_0 : f32;
    if(isBush_0)
    {
        from_0 = 1.0f;
    }
    else
    {
        from_0 = 0.5f;
    }
    var mid_0 : f32 = s_2.height_0 * from_0;
    var _S15 : bool;
    if(isBush_0)
    {
        _S15 = true;
    }
    else
    {
        _S15 = isFir_0;
    }
    if(_S15)
    {
        from_0 = 0.0f;
    }
    else
    {
        from_0 = 0.079999998211860657f;
    }
    var size_0 : vec3<f32> = max(vec3<f32>(0.0099999997764825821f), vec3<f32>(s_2.broad_0, s_2.broad_0, mid_0 * (1.0f - from_0)));
    if(isBush_0)
    {
        from_0 = 0.0f;
    }
    else
    {
        from_0 = mid_0 * (1.0f + from_0);
    }
    var middle_1 : vec3<f32> = s_2.foot_0 + vec3<f32>(0.0f, 0.0f, from_0);
    if(isFir_0)
    {
        size_0[i32(2)] = max(0.0099999997764825821f, 2.0f * mid_0 / 4.1999998092651367f);
    }
    var look_0 : vec3<f32> = normalize((place_0.eye_0 - middle_1) / size_0);
    var q_0 : vec3<f32>;
    if(((abs(look_0.z)) < 0.89999997615814209f))
    {
        q_0 = vec3<f32>(0.0f, 0.0f, 1.0f);
    }
    else
    {
        q_0 = vec3<f32>(1.0f, 0.0f, 0.0f);
    }
    var side_0 : vec3<f32> = normalize(cross(look_0, q_0));
    var top_0 : vec3<f32> = cross(side_0, look_0);
    var _S16 : u32 = _S12.corner_1.x;
    var a_1 : f32 = f32(_S16) / 12.0f * 6.2831802368164062f;
    if(_S16 == u32(0))
    {
        q_0 = look_0;
    }
    else
    {
        q_0 = side_0 * vec3<f32>(cos(a_1)) + top_0 * vec3<f32>(sin(a_1));
    }
    var up_6 : vec3<f32> = normalize(q_0 / size_0);
    var _S17 : f32 = q_0.z;
    var _S18 : f32 = _S17 * 0.5f + 0.5f;
    var z_1 : f32;
    if(isFir_0)
    {
        var isTip_0 : bool = (_S17 > 0.20797723531723022f);
        var ball_0 : f32;
        if(isTip_0)
        {
            ball_0 = 0.34999999403953552f;
        }
        else
        {
            ball_0 = 1.0f;
        }
        if(isTip_0)
        {
            z_1 = 1.0f - (1.0f - _S17) * ball_0 / 4.1999998092651367f;
        }
        else
        {
            var _S19 : f32 = _S17 * ball_0;
            if((_S17 < 0.0f))
            {
                from_0 = 0.5f;
            }
            else
            {
                from_0 = 1.0f;
            }
            z_1 = (0.41999998688697815f + _S19 * from_0) / 4.1999998092651367f;
        }
        q_0 = vec3<f32>(q_0.xy * vec2<f32>(ball_0), (z_1 * 2.0f - 1.0f) * 4.1999998092651367f / 2.0f);
    }
    else
    {
        z_1 = _S18;
    }
    return leaf_0(middle_1 + q_0 * size_0, up_6, tone_0(_S13, z_1), ((s_2.grown_0) > 0.0f));
}

fn pixel_0( l_1 : Leaf_0) -> Pixel_0
{
    var p_2 : Pixel_0;
    p_2.position_0 = l_1.position_1;
    p_2.at_1 = l_1.at_3;
    p_2.height_1 = 0.0f;
    return p_2;
}

@id(0) override ASKS_0 : bool = false;

fn dithered_0( position_2 : vec4<f32>,  shown_0 : f32) -> bool
{
    var p_3 : vec2<u32> = (vec2<u32>(position_2.xy) & (vec2<u32>(u32(3))));
    var _S20 : u32 = p_3.y;
    var x_0 : u32 = ((p_3.x) ^ (_S20));
    return (((f32((((((((((x_0 & (u32(1)))) << (u32(3)))) | (((((_S20 & (u32(1)))) << (u32(2))))))) | (((x_0 & (u32(2))))))) | (((((_S20 & (u32(2)))) >> (u32(1))))))) + 0.5f) / 16.0f) >= shown_0);
}

fn maskOf_0( pixel_1 : vec2<f32>) -> i32
{
    var _S21 : i32;
    if(((place_0.cut_0.z) <= 0.0f))
    {
        _S21 = i32(0);
    }
    else
    {
        var _S22 : f32;
        if(dithered_0(vec4<f32>(pixel_1, 0.0f, 1.0f), 1.0f - light_0.open_0.x))
        {
            _S22 = light_0.open_0.z;
        }
        else
        {
            _S22 = light_0.open_0.y;
        }
        _S21 = i32(_S22);
    }
    return _S21;
}

fn holds_0( p_4 : vec2<f32>,  mask_0 : i32) -> bool
{
    var q_1 : vec2<f32> = (p_4 - place_0.cut_0.xy) * place_0.cut_0.zw;
    var _S23 : bool;
    if((all(((q_1 > vec2<f32>(0.0f))))))
    {
        _S23 = (all(((q_1 < vec2<f32>(1.0f)))));
    }
    else
    {
        _S23 = false;
    }
    if(_S23)
    {
        var _S24 : vec3<f32> = vec3<f32>(q_1, f32(mask_0));
        _S23 = ((textureSampleLevel((masks_0), (soft_0), ((_S24)).xy, i32(((_S24)).z), (0.0f)).x) > 0.50196081399917603f);
    }
    else
    {
        _S23 = false;
    }
    return _S23;
}

fn leaves_0( mask_1 : i32,  at_8 : vec3<f32>) -> bool
{
    if(mask_1 == i32(0))
    {
        return false;
    }
    if(holds_0(at_8.xy, mask_1))
    {
        return true;
    }
    var _S25 : f32;
    if(mask_1 == i32(light_0.open_0.z))
    {
        _S25 = light_0.tops_0.y;
    }
    else
    {
        _S25 = light_0.tops_0.x;
    }
    var top_1 : f32 = _S25 - place_0.eye_0.z;
    var p_5 : vec3<f32> = at_8 - place_0.eye_0;
    var _S26 : bool;
    if((top_1 < -0.5f))
    {
        _S26 = ((p_5.z) > (top_1 + 0.10000000149011612f));
    }
    else
    {
        _S26 = false;
    }
    if(_S26)
    {
        _S26 = ((p_5.z) < -0.10000000149011612f);
    }
    else
    {
        _S26 = false;
    }
    if(_S26)
    {
        _S26 = holds_0(place_0.eye_0.xy + p_5.xy * vec2<f32>((top_1 / p_5.z)), mask_1);
    }
    else
    {
        _S26 = false;
    }
    return _S26;
}

fn isOut_0( position_3 : vec4<f32>,  at_9 : vec3<f32>) -> bool
{
    var _S27 : bool;
    if(ASKS_0)
    {
        _S27 = leaves_0(maskOf_0(position_3.xy), at_9);
    }
    else
    {
        _S27 = false;
    }
    return _S27;
}

fn isOut_1( p_6 : Pixel_0) -> bool
{
    return isOut_0(p_6.position_0, p_6.at_1);
}

fn hazed_0( at_10 : vec3<f32>,  colour_6 : vec3<f32>) -> vec4<f32>
{
    return vec4<f32>(mix(mix(colour_6, light_0.ground_0.xyz, vec3<f32>((light_0.ground_0.w * smoothstep(0.5f, 1.0f, length(at_10.xy - place_0.middle_0) / place_0.reach_0)))), light_0.ground_0.xyz, vec3<f32>(light_0.open_0.w)), 1.0f) * vec4<f32>(light_0.roof_0.w);
}

fn hazed_1( p_7 : Pixel_0,  colour_7 : vec3<f32>) -> vec4<f32>
{
    return hazed_0(p_7.at_1, colour_7);
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_11 : vec3<f32>,
    @location(1) up_7 : vec3<f32>,
    @location(2) colour_8 : vec3<f32>,
};

@fragment
fn treeFragment( _S28 : pixelInput_0, @builtin(position) position_4 : vec4<f32>) -> pixelOutput_0
{
    var _S29 : Leaf_0 = Leaf_0( position_4, _S28.at_11, _S28.up_7, _S28.colour_8 );
    var p_8 : Pixel_0 = pixel_0(_S29);
    if(isOut_1(p_8))
    {
        discard;
    }
    var up_8 : vec3<f32> = normalize(_S28.up_7);
    var sun_1 : f32 = dot(up_8, light_0.sun_0.xyz) * 0.5f + 0.5f;
    var isDark_0 : f32 = light_0.kind_0.x * (1.0f - light_0.kind_0.y);
    var _S30 : pixelOutput_0 = pixelOutput_0( hazed_1(p_8, _S28.colour_8 * vec3<f32>((mix(0.79000002145767212f, 0.72000002861022949f, isDark_0) + mix(0.17000000178813934f, 0.23999999463558197f, isDark_0) * (up_8.z * 0.5f + 0.5f) + 0.079999998211860657f * sun_1 * sun_1))) );
    return _S30;
}

struct Shade_0
{
    @builtin(position) position_5 : vec4<f32>,
    @location(0) at_12 : vec2<f32>,
    @location(1) much_0 : f32,
    @location(2) ground_1 : vec3<f32>,
};

struct vertexInput_2
{
    @interpolate(flat) @location(0) corner_2 : vec2<u32>,
    @interpolate(flat) @location(1) at_13 : vec2<i32>,
    @interpolate(flat) @location(2) up_9 : vec2<u32>,
    @interpolate(flat) @location(3) shape_3 : vec4<u32>,
    @location(4) colour_9 : vec4<f32>,
    @location(5) lean_3 : vec4<f32>,
};

@vertex
fn treeShadeVertex( _S31 : vertexInput_2) -> Shade_0
{
    var _S32 : Tree_0 = Tree_0( _S31.at_13, _S31.up_9, _S31.shape_3, _S31.colour_9, _S31.lean_3 );
    var s_3 : Standing_0 = standing_0(_S32);
    var _S33 : u32 = _S31.corner_2.x;
    var a_2 : f32 = f32(_S33) / 8.0f * 6.2831802368164062f;
    var o_0 : Shade_0;
    var _S34 : bool = _S33 == u32(0);
    var _S35 : vec2<f32>;
    if(_S34)
    {
        _S35 = vec2<f32>(0.0f, 0.0f);
    }
    else
    {
        _S35 = vec2<f32>(cos(a_2), sin(a_2)) * vec2<f32>(1.0800000429153442f);
    }
    o_0.at_12 = _S35;
    var most_0 : f32;
    if(((light_0.kind_0.y) > 0.0f))
    {
        most_0 = 0.15999999642372131f;
    }
    else
    {
        if(((light_0.kind_0.x) > 0.0f))
        {
            most_0 = 0.41999998688697815f;
        }
        else
        {
            most_0 = 0.23999999463558197f;
        }
    }
    o_0.much_0 = s_3.grown_0 * most_0 * place_0.lift_0 * (1.0f - smoothstep(0.60000002384185791f, 1.0f, s_3.away_0 * place_0.own_0.z));
    var lean_4 : vec2<f32> = _S31.lean_3.xy;
    var q_2 : vec2<f32> = o_0.at_12 * vec2<f32>(s_3.broad_0) * vec2<f32>(1.2999999523162842f);
    var _S36 : f32 = min(3.0f, s_3.away_0 * 0.0024999999441206455f);
    var at_14 : vec3<f32> = s_3.foot_0 + vec3<f32>(q_2, _S31.lean_3.z * 127.0f / 8.0f + _S36 - dot(lean_4, q_2) * inverseSqrt(max(0.15000000596046448f, 1.0f - dot(lean_4, lean_4))));
    var _S37 : f32 = 0.20000000298023224f + 1.5f * _S36;
    if(_S34)
    {
        most_0 = 0.0f;
    }
    else
    {
        most_0 = 0.5f * s_3.away_0 / max(1.0f, max(place_0.eye_0.z - s_3.foot_0.z, s_3.away_0 / 4.0f));
    }
    var at_15 : vec3<f32> = mix(at_14, place_0.eye_0, vec3<f32>(min(0.079999998211860657f, (_S37 + most_0) / max(1.0f, s_3.away_0))));
    o_0.ground_1 = at_15;
    var _S38 : vec4<f32>;
    if(((o_0.much_0) > 0.0f))
    {
        _S38 = stand_0(at_15, 0.0f).position_0;
    }
    else
    {
        _S38 = vec4<f32>(2.0f, 2.0f, 2.0f, 1.0f);
    }
    o_0.position_5 = _S38;
    return o_0;
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_16 : vec2<f32>,
    @location(1) much_1 : f32,
    @location(2) ground_2 : vec3<f32>,
};

@fragment
fn treeShadeFragment( _S39 : pixelInput_1, @builtin(position) position_6 : vec4<f32>) -> pixelOutput_1
{
    var p_9 : Pixel_0;
    p_9.position_0 = position_6;
    p_9.at_1 = _S39.ground_2;
    p_9.height_1 = 0.0f;
    if(isOut_1(p_9))
    {
        discard;
    }
    var r_0 : f32 = saturate(1.0f - dot(_S39.at_16, _S39.at_16));
    var _S40 : pixelOutput_1 = pixelOutput_1( vec4<f32>(0.0f, 0.0f, 0.0f, _S39.much_1 * r_0 * r_0) );
    return _S40;
}

