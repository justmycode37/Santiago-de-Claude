struct Car_std140_0
{
    @align(16) side_0 : vec4<f32>,
    @align(16) left_0 : vec4<f32>,
    @align(16) front_0 : vec4<f32>,
    @align(16) rear_0 : vec4<f32>,
    @align(16) roof_0 : vec4<f32>,
    @align(16) size_0 : vec4<f32>,
    @align(16) turns_0 : vec4<f32>,
    @align(16) more_0 : vec4<f32>,
};

@binding(0) @group(1) var<uniform> car_0 : Car_std140_0;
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
@binding(1) @group(1) var page_0 : texture_2d<f32>;

@binding(2) @group(1) var paints_0 : sampler;

struct Light_std140_0
{
    @align(16) sun_0 : vec4<f32>,
    @align(16) wall_0 : vec4<f32>,
    @align(16) roof_1 : vec4<f32>,
    @align(16) ground_0 : vec4<f32>,
    @align(16) kind_0 : vec4<f32>,
    @align(16) open_0 : vec4<f32>,
    @align(16) tops_0 : vec4<f32>,
};

@binding(0) @group(0) var<uniform> light_0 : Light_std140_0;
const m_0 : array<f32, i32(16)> = array<f32, i32(16)>( 0.0f, 8.0f, 2.0f, 10.0f, 12.0f, 4.0f, 14.0f, 6.0f, 3.0f, 11.0f, 1.0f, 9.0f, 15.0f, 7.0f, 13.0f, 5.0f );
struct Way_0
{
     along_0 : vec3<f32>,
     left_1 : vec3<f32>,
     up_0 : vec3<f32>,
     length_0 : f32,
};

struct Part_0
{
     rear_1 : vec4<f32>,
     front_1 : vec4<f32>,
     colour_0 : vec4<f32>,
     flags_0 : u32,
     more_1 : vec2<f32>,
     doors_0 : vec4<f32>,
};

fn wayOf_0( c_0 : Part_0) -> Way_0
{
    var to_0 : vec3<f32> = c_0.front_1.xyz - c_0.rear_1.xyz;
    var w_0 : Way_0;
    var _S1 : f32 = max(length(to_0), 0.0099999997764825821f);
    w_0.length_0 = _S1;
    var _S2 : vec3<f32> = to_0 / vec3<f32>(_S1);
    w_0.along_0 = _S2;
    var _S3 : vec3<f32> = normalize(vec3<f32>(- _S2.y, _S2.x, 0.0f) + vec3<f32>(9.99999997475242708e-07f, 0.0f, 0.0f));
    w_0.left_1 = _S3;
    w_0.up_0 = cross(_S2, _S3);
    return w_0;
}

fn forward_0( position_0 : vec4<f32>,  at_0 : vec3<f32>,  by_0 : f32) -> vec4<f32>
{
    var _S4 : vec4<f32> = position_0;
    var way_0 : vec3<f32> = at_0 - place_0.eye_0;
    var _S5 : f32 = max(length(way_0), 0.0099999997764825821f);
    var q_0 : vec4<f32> = (((vec4<f32>(place_0.eye_0 + way_0 * vec3<f32>(max(1.0f - min(by_0 * _S5 / max(- way_0.z, 0.019999999552965164f * _S5), 4.0f * by_0) / _S5, 0.5f)), 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
    var _S6 : bool;
    if(((position_0.w) > 0.0099999997764825821f))
    {
        _S6 = ((q_0.w) > 0.0099999997764825821f);
    }
    else
    {
        _S6 = false;
    }
    if(_S6)
    {
        _S4[i32(2)] = max(q_0.z / q_0.w, 0.0f) * _S4.w;
    }
    return _S4;
}

fn clipOf_0( at_1 : vec3<f32>,  flags_1 : u32) -> vec4<f32>
{
    var p_0 : vec4<f32> = (((vec4<f32>(at_1, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
    var _S7 : vec4<f32>;
    if(((flags_1 & (u32(512)))) != u32(0))
    {
        _S7 = p_0;
    }
    else
    {
        _S7 = forward_0(p_0, at_1, 1.2000000476837158f);
    }
    return _S7;
}

struct Shaped_0
{
    @builtin(position) position_1 : vec4<f32>,
    @location(0) at_2 : vec3<f32>,
    @location(1) normal_0 : vec3<f32>,
    @location(2) uv_0 : vec2<f32>,
    @location(3) open_1 : f32,
    @interpolate(flat) @location(4) plain_0 : vec4<f32>,
    @interpolate(flat) @location(5) share_0 : vec2<f32>,
    @interpolate(flat) @location(6) flags_2 : u32,
};

struct vertexInput_0
{
    @location(0) rear_2 : vec4<f32>,
    @location(1) front_2 : vec4<f32>,
    @location(2) colour_1 : vec4<f32>,
    @interpolate(flat) @location(3) flags_3 : u32,
    @location(4) more_2 : vec2<f32>,
    @location(5) doors_1 : vec4<f32>,
    @interpolate(flat) @location(6) at_3 : vec4<i32>,
    @interpolate(flat) @location(7) normal_1 : vec4<i32>,
    @interpolate(flat) @location(8) paint_0 : vec2<u32>,
};

@vertex
fn modelVertex( _S8 : vertexInput_0) -> Shaped_0
{
    var _S9 : Part_0 = Part_0( _S8.rear_2, _S8.front_2, _S8.colour_1, _S8.flags_3, _S8.more_2, _S8.doors_1 );
    var w_1 : Way_0 = wayOf_0(_S9);
    var _S10 : i32;
    if((((_S8.flags_3) & (u32(32)))) != u32(0))
    {
        _S10 = i32(-1);
    }
    else
    {
        _S10 = i32(1);
    }
    var turn_0 : f32 = f32(_S10);
    var _S11 : f32 = turn_0 * w_1.length_0 / car_0.size_0.x;
    var _S12 : f32 = _S8.front_2.w / car_0.size_0.z;
    var at_4 : vec3<f32> = vec3<f32>(_S8.at_3.xyz) / vec3<f32>(1000.0f) * vec3<f32>(_S11, turn_0 * _S8.rear_2.w / car_0.size_0.y, _S12);
    var n_0 : vec3<f32> = vec3<f32>(_S8.normal_1.xyz) / vec3<f32>(127.0f) * vec3<f32>(turn_0, turn_0, 1.0f);
    var from_0 : vec3<f32> = (_S8.rear_2.xyz + _S8.front_2.xyz) / vec3<f32>(2.0f);
    var _S13 : i32 = _S8.normal_1.w;
    var from_1 : vec3<f32>;
    var at_5 : vec3<f32>;
    if((_S13 > i32(0)))
    {
        var _S14 : f32 = car_0.turns_0[((_S13 - i32(1)) & (i32(3)))] * _S11;
        var _S15 : f32 = car_0.more_0.y * _S12;
        var from_2 : vec3<f32> = from_0 + (w_1.along_0 * vec3<f32>(_S14) + w_1.up_0 * vec3<f32>(_S15));
        var at_6 : vec3<f32> = at_4 - vec3<f32>(_S14, 0.0f, _S15);
        const _S16 : vec3<f32> = vec3<f32>(0.0f, 0.0f, 1.0f);
        w_1.up_0 = _S16;
        w_1.along_0 = cross(w_1.left_1, _S16);
        from_1 = from_2;
        at_5 = at_6;
    }
    else
    {
        from_1 = from_0;
        at_5 = at_4;
    }
    var o_0 : Shaped_0;
    o_0.at_2 = from_1 + w_1.along_0 * vec3<f32>(at_5.x) + w_1.left_1 * vec3<f32>(at_5.y) + w_1.up_0 * vec3<f32>(at_5.z);
    o_0.normal_0 = w_1.along_0 * vec3<f32>(n_0.x) + w_1.left_1 * vec3<f32>(n_0.y) + w_1.up_0 * vec3<f32>(n_0.z);
    o_0.uv_0 = vec2<f32>(_S8.paint_0) / vec2<f32>(65535.0f);
    var _S17 : u32 = u32(_S8.at_3.w);
    var what_0 : u32 = (_S17 & (u32(255)));
    o_0.open_1 = f32((((_S17 >> (u32(8)))) & (u32(255)))) / 255.0f;
    var _S18 : u32 = _S8.paint_0.x;
    o_0.plain_0 = vec4<f32>(vec3<f32>(f32((_S18 & (u32(255)))), f32((_S18 >> (u32(8)))), f32(((_S8.paint_0.y) & (u32(255))))) / vec3<f32>(255.0f), f32(min(what_0, u32(2))));
    if((what_0 >= u32(2)))
    {
        var isAhead_0 : bool = (what_0 == u32(2)) == (turn_0 > 0.0f);
        var _S19 : u32;
        if(isAhead_0)
        {
            _S19 = u32(1);
        }
        else
        {
            _S19 = u32(128);
        }
        if(!((((_S8.flags_3) & (_S19))) != u32(0)))
        {
            from_1 = vec3<f32>(0.31999999284744263f, 0.33000001311302185f, 0.34000000357627869f);
        }
        else
        {
            if(isAhead_0)
            {
                from_1 = vec3<f32>(1.0f, 0.98000001907348633f, 0.89999997615814209f);
            }
            else
            {
                from_1 = vec3<f32>(0.86000001430511475f, 0.090000003576278687f, 0.070000000298023224f);
            }
        }
        var _S20 : vec3<f32> = from_1;
        o_0.plain_0.x = _S20.x;
        o_0.plain_0.y = _S20.y;
        o_0.plain_0.z = _S20.z;
    }
    o_0.share_0 = vec2<f32>(_S8.more_2.y, _S8.colour_1.w);
    o_0.flags_2 = _S8.flags_3;
    o_0.position_1 = clipOf_0(o_0.at_2, _S8.flags_3);
    return o_0;
}

fn pattern_0( at_7 : vec2<f32>) -> f32
{
    var p_1 : vec2<u32> = (vec2<u32>(at_7) & (vec2<u32>(u32(3))));
    return (m_0[p_1.x + p_1.y * u32(4)] + 0.5f) / 16.0f;
}

fn isOther_0( share_1 : f32,  at_8 : vec2<f32>) -> bool
{
    var _S21 : bool;
    if((share_1 >= 0.0f))
    {
        _S21 = ((pattern_0(at_8)) > share_1);
    }
    else
    {
        _S21 = ((pattern_0(at_8)) <= (- share_1));
    }
    return _S21;
}

fn glassOf_0( alpha_0 : f32) -> f32
{
    return saturate(2.0f - 2.0f * alpha_0);
}

fn painted_0( c_1 : vec3<f32>,  glass_0 : f32,  n_1 : vec3<f32>,  at_9 : vec3<f32>,  open_2 : f32,  dark_0 : bool) -> vec3<f32>
{
    var _S22 : vec3<f32> = mix(vec3<f32>(dot(c_1, vec3<f32>(0.30000001192092896f, 0.5899999737739563f, 0.10999999940395355f))), c_1, vec3<f32>(0.87999999523162842f));
    var pane_0 : vec3<f32>;
    if(dark_0)
    {
        pane_0 = _S22 * vec3<f32>(0.86000001430511475f) + vec3<f32>(0.019999999552965164f);
    }
    else
    {
        pane_0 = _S22 * vec3<f32>(0.95999997854232788f) + vec3<f32>(0.029999999329447746f);
    }
    var edge_0 : f32 = 1.0f - saturate(dot(n_1, normalize(place_0.eye_0 - at_9)));
    var _S23 : vec3<f32> = pane_0 * vec3<f32>((1.0f - light_0.sun_0.w * (1.0f - (0.5f + 0.5f * dot(n_1, light_0.sun_0.xyz))))) * vec3<f32>((0.44999998807907104f + 0.55000001192092896f * open_2));
    var _S24 : f32;
    if(dark_0)
    {
        _S24 = 0.05000000074505806f;
    }
    else
    {
        _S24 = 0.039999999105930328f;
    }
    var paint_1 : vec3<f32> = _S23 + vec3<f32>((_S24 * saturate(n_1.z)));
    if(dark_0)
    {
        pane_0 = mix(pane_0, vec3<f32>(0.62000000476837158f, 0.52999997138977051f, 0.37999999523162842f), vec3<f32>(0.41999998688697815f));
    }
    else
    {
        pane_0 = mix(pane_0, vec3<f32>(0.91399997472763062f, 0.93699997663497925f, 0.95300000905990601f), vec3<f32>((0.10000000149011612f + 0.5f * edge_0 * edge_0 * edge_0)));
    }
    return mix(paint_1, pane_0, vec3<f32>(glass_0));
}

fn hazed_0( at_10 : vec3<f32>,  colour_2 : vec3<f32>) -> vec4<f32>
{
    return vec4<f32>(mix(mix(colour_2, light_0.ground_0.xyz, vec3<f32>((light_0.ground_0.w * smoothstep(0.5f, 1.0f, length(at_10.xy - place_0.middle_0) / place_0.reach_0)))), light_0.ground_0.xyz, vec3<f32>(light_0.open_0.w)), 1.0f) * vec4<f32>(light_0.roof_1.w);
}

struct Pixel_0
{
    @location(0) position_2 : vec4<f32>,
     at_11 : vec3<f32>,
     height_0 : f32,
};

fn hazed_1( p_2 : Pixel_0,  colour_3 : vec3<f32>) -> vec4<f32>
{
    return hazed_0(p_2.at_11, colour_3);
}

fn samplesOf_0( there_0 : f32,  at_12 : vec2<f32>) -> f32
{
    return min(floor(there_0 * 4.0f + pattern_0(at_12)), 4.0f) / 4.0f;
}

fn shown_0( colour_4 : vec3<f32>,  at_13 : vec3<f32>,  there_1 : f32,  pixel_0 : vec2<f32>) -> vec4<f32>
{
    var p_3 : Pixel_0;
    p_3.position_2 = vec4<f32>(vec4<i32>(i32(0)));
    p_3.at_11 = at_13;
    p_3.height_0 = 0.0f;
    return vec4<f32>(hazed_1(p_3, colour_4).xyz, samplesOf_0(there_1, pixel_0));
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_14 : vec3<f32>,
    @location(1) normal_2 : vec3<f32>,
    @location(2) uv_1 : vec2<f32>,
    @location(3) open_3 : f32,
    @interpolate(flat) @location(4) plain_1 : vec4<f32>,
    @interpolate(flat) @location(5) share_2 : vec2<f32>,
    @interpolate(flat) @location(6) flags_4 : u32,
};

@fragment
fn modelFragment( _S25 : pixelInput_0, @builtin(position) position_3 : vec4<f32>) -> pixelOutput_0
{
    var t_0 : vec4<f32> = (textureSample((page_0), (paints_0), (_S25.uv_1)));
    var _S26 : vec2<f32> = position_3.xy;
    if(isOther_0(_S25.share_2.x, _S26))
    {
        discard;
    }
    var _S27 : f32 = _S25.plain_1.w;
    var isPage_0 : bool = (_S27 < 0.5f);
    var c_2 : vec3<f32> = _S25.plain_1.xyz;
    var c_3 : vec3<f32>;
    if((_S27 < 1.5f))
    {
        if(isPage_0)
        {
            c_3 = t_0.xyz;
        }
        else
        {
            c_3 = c_2;
        }
        var _S28 : f32;
        if(isPage_0)
        {
            _S28 = glassOf_0(t_0.w);
        }
        else
        {
            _S28 = 0.0f;
        }
        c_3 = painted_0(c_3, _S28, normalize(_S25.normal_2), _S25.at_14, _S25.open_3, (((_S25.flags_4) & (u32(256)))) != u32(0));
    }
    else
    {
        c_3 = c_2;
    }
    var _S29 : pixelOutput_0 = pixelOutput_0( shown_0(c_3, _S25.at_14, _S25.share_2.y, _S26) );
    return _S29;
}

struct Boxed_0
{
    @builtin(position) position_4 : vec4<f32>,
    @location(0) at_15 : vec3<f32>,
    @location(1) normal_3 : vec3<f32>,
    @location(2) place_1 : vec4<f32>,
    @interpolate(flat) @location(3) size_1 : vec2<f32>,
    @interpolate(flat) @location(4) colour_5 : vec4<f32>,
    @interpolate(flat) @location(5) doors_2 : vec4<f32>,
    @interpolate(flat) @location(6) flags_5 : u32,
    @interpolate(flat) @location(7) share_3 : f32,
};

struct vertexInput_1
{
    @location(0) rear_3 : vec4<f32>,
    @location(1) front_3 : vec4<f32>,
    @location(2) colour_6 : vec4<f32>,
    @interpolate(flat) @location(3) flags_6 : u32,
    @location(4) more_3 : vec2<f32>,
    @location(5) doors_3 : vec4<f32>,
};

@vertex
fn boxVertex( _S30 : vertexInput_1, @builtin(vertex_index) v_0 : u32) -> Boxed_0
{
    var _S31 : Part_0 = Part_0( _S30.rear_3, _S30.front_3, _S30.colour_6, _S30.flags_6, _S30.more_3, _S30.doors_3 );
    var w_2 : Way_0 = wayOf_0(_S31);
    var isModel_0 : bool = ((car_0.size_0.x) > 0.0f);
    var width_0 : f32 = _S30.rear_3.w;
    var height_1 : f32 = _S30.front_3.w;
    var link_0 : f32 = _S30.more_3.x;
    var edge_1 : f32;
    if((link_0 > 0.0f))
    {
        edge_1 = link_0 + 0.30000001192092896f;
    }
    else
    {
        edge_1 = 0.0f;
    }
    var whole_0 : f32 = w_2.length_0 + edge_1;
    var across_0 : f32 = width_0 / 2.0f;
    var _S32 : f32 = min(0.17000000178813934f * width_0, 0.30000001192092896f * height_1);
    var tri_0 : u32 = v_0 / u32(3);
    var k_0 : u32 = v_0 % u32(3);
    var point_0 : u32;
    var ring_0 : u32;
    var _S33 : bool;
    var _S34 : i32;
    if((tri_0 < u32(48)))
    {
        var band_0 : u32 = tri_0 / u32(24);
        var q_1 : u32 = tri_0 % u32(24);
        var side_1 : u32 = q_1 / u32(2);
        if(((q_1 & (u32(1)))) == u32(1))
        {
            if(k_0 == u32(0))
            {
                point_0 = u32(0);
            }
            else
            {
                point_0 = k_0 + u32(1);
            }
        }
        else
        {
            point_0 = k_0;
        }
        if(point_0 == u32(1))
        {
            _S33 = true;
        }
        else
        {
            _S33 = point_0 == u32(2);
        }
        if(_S33)
        {
            _S34 = i32(1);
        }
        else
        {
            _S34 = i32(0);
        }
        var _S35 : u32 = (side_1 + u32(_S34)) % u32(12);
        var _S36 : u32 = band_0 * u32(2);
        if((point_0 >= u32(2)))
        {
            _S34 = i32(1);
        }
        else
        {
            _S34 = i32(0);
        }
        var _S37 : u32 = _S36 + u32(_S34);
        point_0 = _S35;
        ring_0 = _S37;
    }
    else
    {
        if(k_0 == u32(0))
        {
            point_0 = u32(0);
        }
        else
        {
            point_0 = tri_0 - u32(48) + k_0;
        }
        ring_0 = u32(4);
    }
    var corner_0 : u32 = point_0 / u32(3);
    var isFront_0 : bool = (corner_0 < u32(2));
    var _S38 : u32;
    if(isFront_0)
    {
        _S38 = u32(1);
    }
    else
    {
        _S38 = u32(2);
    }
    var isCab_0 : bool = (((_S30.flags_6) & (_S38))) != u32(0);
    if((((_S30.flags_6) & (u32(4)))) != u32(0))
    {
        edge_1 = across_0;
    }
    else
    {
        if(isCab_0)
        {
            edge_1 = 0.40000000596046448f * width_0;
        }
        else
        {
            edge_1 = 0.070000000298023224f * width_0;
        }
        edge_1 = min(edge_1, min(across_0, whole_0 / 2.0f));
    }
    var turn_1 : f32 = (f32(corner_0) + f32(point_0 % u32(3)) / 2.0f) * 1.5707962512969971f;
    var _S39 : f32 = cos(turn_1);
    var _S40 : f32 = sin(turn_1);
    var o_1 : vec2<f32> = vec2<f32>(_S39, _S40);
    if(corner_0 == u32(0))
    {
        _S33 = true;
    }
    else
    {
        _S33 = corner_0 == u32(3);
    }
    if(_S33)
    {
        _S34 = i32(1);
    }
    else
    {
        _S34 = i32(-1);
    }
    var _S41 : f32 = f32(_S34);
    if(isFront_0)
    {
        _S34 = i32(1);
    }
    else
    {
        _S34 = i32(-1);
    }
    var _S42 : f32 = f32(_S34);
    var sign_0 : vec2<f32> = vec2<f32>(_S41, _S42);
    var isRoof_0 : bool = (ring_0 >= u32(3));
    var inward_0 : f32;
    if(isRoof_0)
    {
        inward_0 = _S32;
    }
    else
    {
        inward_0 = 0.0f;
    }
    var at_16 : vec2<f32>;
    var _S43 : f32 = _S41 * (across_0 - edge_1);
    var lean_0 : f32;
    if(isFront_0)
    {
        lean_0 = whole_0 - edge_1;
    }
    else
    {
        lean_0 = edge_1;
    }
    at_16 = vec2<f32>(_S43, lean_0) + o_1 * vec2<f32>((edge_1 - min(inward_0, edge_1))) - sign_0 * vec2<f32>(max(inward_0 - edge_1, 0.0f));
    if(isModel_0)
    {
        lean_0 = min(car_0.more_0.x, 0.30000001192092896f * w_2.length_0);
    }
    else
    {
        lean_0 = 0.14000000059604645f * height_1;
    }
    if(isCab_0)
    {
        _S33 = (ring_0 > u32(0));
    }
    else
    {
        _S33 = false;
    }
    if(_S33)
    {
        at_16[i32(1)] = at_16[i32(1)] - _S42 * lean_0 * smoothstep(0.0f, 1.0f, abs(_S40));
    }
    var high_0 : f32;
    if(ring_0 == u32(0))
    {
        high_0 = 0.0f;
    }
    else
    {
        if(isRoof_0)
        {
            edge_1 = height_1;
        }
        else
        {
            edge_1 = height_1 - _S32;
        }
        high_0 = edge_1;
    }
    var b_0 : Boxed_0;
    b_0.at_15 = _S30.rear_3.xyz + w_2.along_0 * vec3<f32>(at_16.y) - w_2.left_1 * vec3<f32>(at_16.x) + w_2.up_0 * vec3<f32>(high_0);
    var _S44 : vec3<f32>;
    if(isRoof_0)
    {
        _S44 = w_2.up_0;
    }
    else
    {
        _S44 = w_2.along_0 * vec3<f32>(_S40) - w_2.left_1 * vec3<f32>(_S39);
    }
    b_0.normal_3 = _S44;
    var _S45 : f32 = at_16.y;
    var _S46 : f32 = at_16.x;
    var _S47 : f32 = high_0 / height_1;
    if(isRoof_0)
    {
        edge_1 = 0.0f;
    }
    else
    {
        edge_1 = _S40;
    }
    b_0.place_1 = vec4<f32>(_S45, _S46, _S47, edge_1);
    b_0.size_1 = vec2<f32>(w_2.length_0, width_0);
    b_0.colour_5 = _S30.colour_6;
    b_0.doors_2 = _S30.doors_3;
    b_0.flags_5 = _S30.flags_6;
    b_0.share_3 = _S30.more_3.y;
    b_0.position_4 = clipOf_0(b_0.at_15, _S30.flags_6);
    return b_0;
}

fn rubber_0( n_2 : vec3<f32>,  dark_1 : bool) -> vec3<f32>
{
    var _S48 : vec3<f32>;
    if(dark_1)
    {
        _S48 = vec3<f32>(0.15000000596046448f, 0.1550000011920929f, 0.15999999642372131f);
    }
    else
    {
        _S48 = vec3<f32>(0.30000001192092896f, 0.31000000238418579f, 0.31999999284744263f);
    }
    return _S48 * vec3<f32>((1.0f - light_0.sun_0.w * (0.5f - 0.5f * dot(n_2, light_0.sun_0.xyz))));
}

fn pictured_0( p_4 : Boxed_0,  n_3 : vec3<f32>,  dots_0 : f32) -> vec3<f32>
{
    var dark_2 : bool = (((p_4.flags_5) & (u32(256)))) != u32(0);
    var _S49 : f32 = p_4.place_1.x;
    var _S50 : f32 = p_4.size_1.x;
    if((_S49 > _S50))
    {
        return rubber_0(n_3, dark_2);
    }
    var _S51 : i32;
    if((((p_4.flags_5) & (u32(32)))) != u32(0))
    {
        _S51 = i32(-1);
    }
    else
    {
        _S51 = i32(1);
    }
    var turn_2 : f32 = f32(_S51);
    var ahead_0 : f32 = p_4.place_1.w * turn_2;
    var _S52 : f32 = turn_2 * (_S49 / _S50 - 0.5f) + 0.5f;
    var _S53 : f32 = p_4.place_1.y;
    var _S54 : f32 = 0.5f - turn_2 * _S53 / p_4.size_1.y;
    var _S55 : f32 = (1.0f - p_4.place_1.z) * car_0.size_0.z / (car_0.size_0.z - car_0.size_0.w);
    var _S56 : bool = (ahead_0 > 0.0f);
    var r_0 : vec4<f32>;
    if(_S56)
    {
        r_0 = car_0.front_0;
    }
    else
    {
        r_0 = car_0.rear_0;
    }
    var q_2 : vec2<f32>;
    if(((n_3.z) > 0.72000002861022949f))
    {
        var _S57 : vec2<f32> = vec2<f32>(_S52, 1.0f - _S54);
        r_0 = car_0.roof_0;
        q_2 = _S57;
    }
    else
    {
        var _S58 : bool;
        if(((abs(ahead_0)) > 0.69999998807907104f))
        {
            _S58 = ((r_0.z) > 0.0f);
        }
        else
        {
            _S58 = false;
        }
        if(_S58)
        {
            var _S59 : f32;
            if(_S56)
            {
                _S59 = _S54;
            }
            else
            {
                _S59 = 1.0f - _S54;
            }
            q_2 = vec2<f32>(_S59, _S55);
        }
        else
        {
            if(((_S53 * turn_2) > 0.0f))
            {
                r_0 = car_0.side_0;
            }
            else
            {
                r_0 = car_0.left_0;
            }
            q_2 = vec2<f32>(_S52, _S55);
        }
    }
    var _S60 : vec2<f32> = r_0.zw;
    var _S61 : vec2<f32> = r_0.xy;
    var _S62 : vec2<f32> = min(vec2<f32>(0.0009765625f), (_S60 - _S61) / vec2<f32>(2.0f));
    var size_2 : vec2<f32>;
    var _S63 : f32 = size_2[i32(0)];
    var _S64 : f32 = size_2[i32(1)];
    {var dim = textureDimensions((page_0));((_S63)) = f32(dim.x);((_S64)) = f32(dim.y);};
    size_2[i32(0)] = _S63;
    size_2[i32(1)] = _S64;
    var t_1 : vec4<f32> = (textureSampleLevel((page_0), (paints_0), (clamp(mix(_S61, _S60, q_2), _S61 + _S62, _S60 - _S62)), (log2(max(dots_0 * (car_0.side_0.z - car_0.side_0.x) * size_2.x / car_0.size_0.x, 0.0010000000474974513f)))));
    return painted_0(t_1.xyz, glassOf_0(t_1.w), n_3, p_4.at_15, 1.0f, dark_2);
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_17 : vec3<f32>,
    @location(1) normal_4 : vec3<f32>,
    @location(2) place_2 : vec4<f32>,
    @interpolate(flat) @location(3) size_3 : vec2<f32>,
    @interpolate(flat) @location(4) colour_7 : vec4<f32>,
    @interpolate(flat) @location(5) doors_4 : vec4<f32>,
    @interpolate(flat) @location(6) flags_7 : u32,
    @interpolate(flat) @location(7) share_4 : f32,
};

@fragment
fn boxFragment( _S65 : pixelInput_1, @builtin(position) position_5 : vec4<f32>) -> pixelOutput_1
{
    var _S66 : Boxed_0 = Boxed_0( position_5, _S65.at_17, _S65.normal_4, _S65.place_2, _S65.size_3, _S65.colour_7, _S65.doors_4, _S65.flags_7, _S65.share_4 );
    var dots_1 : f32 = sqrt(length(dpdx(_S65.at_17)) * length(dpdy(_S65.at_17)));
    var _S67 : f32 = _S65.place_2.z;
    var up_1 : f32 = (fwidth((_S67))) + 9.9999997473787516e-05f;
    var _S68 : f32 = _S65.place_2.x;
    var on_0 : f32 = (fwidth((_S68))) + 0.0010000000474974513f;
    var _S69 : vec2<f32> = position_5.xy;
    if(isOther_0(_S65.share_4, _S69))
    {
        discard;
    }
    var n_4 : vec3<f32> = normalize(_S65.normal_4);
    var c_4 : vec3<f32> = _S65.colour_7.xyz;
    var c_5 : vec3<f32>;
    if((((_S65.flags_7) & (u32(64)))) != u32(0))
    {
        c_5 = rubber_0(n_4, (((_S65.flags_7) & (u32(256)))) != u32(0));
    }
    else
    {
        if(((car_0.size_0.x) > 0.0f))
        {
            c_5 = pictured_0(_S66, n_4, dots_1);
        }
        else
        {
            var roof_2 : f32 = smoothstep(0.5f, 0.89999997615814209f, n_4.z);
            var c_6 : vec3<f32> = mix(c_4, vec3<f32>(vec3<i32>(i32(1))), vec3<f32>((0.11999999731779099f * roof_2))) * vec3<f32>((1.0f - light_0.sun_0.w * (0.5f - 0.5f * dot(n_4, light_0.sun_0.xyz))));
            if((((_S65.flags_7) & (u32(4)))) == u32(0))
            {
                var _S70 : f32 = 1.0f - roof_2;
                var band_1 : f32 = smoothstep(0.43999999761581421f - up_1, 0.43999999761581421f + up_1, _S67) * (1.0f - smoothstep(0.75999999046325684f - up_1, 0.75999999046325684f + up_1, _S67)) * _S70;
                var band_2 : f32;
                if((((_S65.flags_7) & (u32(2)))) == u32(0))
                {
                    band_2 = band_1 * smoothstep(0.69999998807907104f - on_0, 0.69999998807907104f + on_0, _S68);
                }
                else
                {
                    band_2 = band_1;
                }
                var _S71 : bool = (((_S65.flags_7) & (u32(1)))) == u32(0);
                if(_S71)
                {
                    var _S72 : f32 = _S65.size_3.x - 0.69999998807907104f;
                    band_2 = band_2 * (1.0f - smoothstep(_S72 - on_0, _S72 + on_0, _S68));
                }
                var _S73 : vec3<f32> = mix(c_6, vec3<f32>(0.079999998211860657f), vec3<f32>((0.5f * band_2)));
                var k_1 : i32 = i32(0);
                c_5 = _S73;
                loop
                {
                    if((k_1 < i32(4)))
                    {
                    }
                    else
                    {
                        break;
                    }
                    var _S74 : bool;
                    if(((_S65.doors_4[k_1]) >= 0.0f))
                    {
                        _S74 = ((_S65.place_2.y) > 0.0f);
                    }
                    else
                    {
                        _S74 = false;
                    }
                    if(_S74)
                    {
                        c_5 = mix(c_5, vec3<f32>(0.97000002861022949f), vec3<f32>((0.85000002384185791f * ((1.0f - smoothstep(0.64999997615814209f - on_0, 0.64999997615814209f + on_0, abs(_S68 - _S65.doors_4[k_1]))) * smoothstep(0.079999998211860657f - up_1, 0.079999998211860657f + up_1, _S67) * (1.0f - smoothstep(0.80000001192092896f - up_1, 0.80000001192092896f + up_1, _S67))) * _S70)));
                    }
                    k_1 = k_1 + i32(1);
                }
                if(_S71)
                {
                    var _S75 : f32 = _S65.size_3.x;
                    c_5 = c_5 * vec3<f32>(mix(1.0f, 0.55000001192092896f, smoothstep(_S75 - on_0, _S75 + on_0, _S68)));
                }
            }
            else
            {
                c_5 = c_6;
            }
        }
    }
    var _S76 : pixelOutput_1 = pixelOutput_1( shown_0(c_5, _S65.at_17, _S65.colour_7.w, _S69) );
    return _S76;
}

struct Shade_0
{
    @builtin(position) position_6 : vec4<f32>,
    @location(0) at_18 : vec2<f32>,
    @interpolate(flat) @location(1) size_4 : vec4<f32>,
};

struct vertexInput_2
{
    @location(0) rear_4 : vec4<f32>,
    @location(1) front_4 : vec4<f32>,
    @location(2) colour_8 : vec4<f32>,
    @interpolate(flat) @location(3) flags_8 : u32,
    @location(4) more_4 : vec2<f32>,
    @location(5) doors_5 : vec4<f32>,
};

@vertex
fn shadeVertex( _S77 : vertexInput_2, @builtin(vertex_index) v_1 : u32) -> Shade_0
{
    var _S78 : Part_0 = Part_0( _S77.rear_4, _S77.front_4, _S77.colour_8, _S77.flags_8, _S77.more_4, _S77.doors_5 );
    var w_3 : Way_0 = wayOf_0(_S78);
    var _S79 : f32 = max(_S77.more_4.x, 0.0f);
    var _S80 : i32;
    if(((v_1 & (u32(1)))) == u32(1))
    {
        _S80 = i32(1);
    }
    else
    {
        _S80 = i32(-1);
    }
    var _S81 : f32 = f32(_S80);
    if(((v_1 & (u32(2)))) == u32(2))
    {
        _S80 = i32(1);
    }
    else
    {
        _S80 = i32(-1);
    }
    var _S82 : f32 = _S77.rear_4.w;
    var h_0 : vec2<f32> = vec2<f32>((w_3.length_0 + _S79) / 2.0f, _S82 / 2.0f);
    var o_2 : Shade_0;
    o_2.at_18 = vec2<f32>(_S81, f32(_S80)) * (h_0 + vec2<f32>(0.69999998807907104f));
    var _S83 : f32;
    if((((_S77.flags_8) & (u32(256)))) != u32(0))
    {
        _S83 = 0.5f;
    }
    else
    {
        _S83 = 0.30000001192092896f;
    }
    var dark_3 : f32 = _S83 * _S77.colour_8.w;
    if((_S82 > 4.5f))
    {
        _S80 = i32(1);
    }
    else
    {
        _S80 = i32(0);
    }
    var _S84 : f32 = f32(_S80);
    if((((_S77.flags_8) & (u32(516)))) != u32(0))
    {
        _S83 = 0.0f;
    }
    else
    {
        _S83 = dark_3;
    }
    o_2.size_4 = vec4<f32>(h_0, _S84, _S83);
    o_2.position_6 = clipOf_0((_S77.rear_4.xyz + _S77.front_4.xyz) / vec3<f32>(2.0f) + w_3.along_0 * vec3<f32>((o_2.at_18.x + _S79 / 2.0f)) + w_3.left_1 * vec3<f32>(o_2.at_18.y) + vec3<f32>(0.0f, 0.0f, 0.059999998658895493f), _S77.flags_8);
    return o_2;
}

struct pixelOutput_2
{
    @location(0) output_2 : vec4<f32>,
};

struct pixelInput_2
{
    @location(0) at_19 : vec2<f32>,
    @interpolate(flat) @location(1) size_5 : vec4<f32>,
};

@fragment
fn shadeFragment( _S85 : pixelInput_2, @builtin(position) position_7 : vec4<f32>) -> pixelOutput_2
{
    var at_20 : vec2<f32> = abs(_S85.at_19);
    var h_1 : vec2<f32> = _S85.size_5.xy;
    if(((_S85.size_5.z) > 0.0f))
    {
        h_1[i32(1)] = h_1[i32(1)] * (1.0f - 0.85000002384185791f * pow(saturate(at_20.x / h_1.x * 1.6000000238418579f - 0.60000002384185791f), 2.0f));
    }
    var _S86 : pixelOutput_2 = pixelOutput_2( vec4<f32>(0.0f, 0.0f, 0.0f, (1.0f - smoothstep(0.0f, 0.94999998807907104f, length(max(at_20 - h_1 + vec2<f32>(0.25f), vec2<f32>(vec2<i32>(i32(0))))))) * _S85.size_5.w) );
    return _S86;
}

struct Mark_0
{
    @builtin(position) position_8 : vec4<f32>,
    @interpolate(flat) @location(0) share_5 : f32,
};

struct vertexInput_3
{
    @location(0) rear_5 : vec4<f32>,
    @location(1) front_5 : vec4<f32>,
    @location(2) colour_9 : vec4<f32>,
    @interpolate(flat) @location(3) flags_9 : u32,
    @location(4) more_5 : vec2<f32>,
    @location(5) doors_6 : vec4<f32>,
};

@vertex
fn markVertex( _S87 : vertexInput_3, @builtin(vertex_index) v_2 : u32) -> Mark_0
{
    var _S88 : Part_0 = Part_0( _S87.rear_5, _S87.front_5, _S87.colour_9, _S87.flags_9, _S87.more_5, _S87.doors_6 );
    var w_4 : Way_0 = wayOf_0(_S88);
    var isRight_0 : bool = ((((i32(12771) >> (v_2))) & (i32(1)))) != i32(0);
    var isTop_0 : bool = ((((i32(687) >> (v_2))) & (i32(1)))) != i32(0);
    var along_1 : f32;
    if(((((i32(10362) >> (v_2))) & (i32(1)))) != i32(0))
    {
        along_1 = w_4.length_0 + max(_S87.more_5.x, 0.0f) + 1.0f;
    }
    else
    {
        along_1 = -1.0f;
    }
    var _S89 : f32 = _S87.rear_5.w;
    var aside_0 : f32 = _S89 / 2.0f + 0.30000001192092896f;
    var high_1 : f32;
    if(isTop_0)
    {
        var _S90 : f32 = _S87.front_5.w;
        var _S91 : i32;
        if((_S89 > 4.5f))
        {
            _S91 = i32(7);
        }
        else
        {
            _S91 = i32(3);
        }
        high_1 = _S90 + f32(_S91);
    }
    else
    {
        high_1 = -0.10000000149011612f;
    }
    var o_3 : Mark_0;
    o_3.share_5 = _S87.more_5.y;
    var _S92 : vec3<f32> = _S87.rear_5.xyz + w_4.along_0 * vec3<f32>(along_1);
    if(isRight_0)
    {
        along_1 = aside_0;
    }
    else
    {
        along_1 = - aside_0;
    }
    o_3.position_8 = clipOf_0(_S92 - w_4.left_1 * vec3<f32>(along_1) + w_4.up_0 * vec3<f32>(high_1), _S87.flags_9);
    return o_3;
}

struct pixelOutput_3
{
    @location(0) output_3 : vec4<f32>,
};

struct pixelInput_3
{
    @interpolate(flat) @location(0) share_6 : f32,
};

@fragment
fn markFragment( _S93 : pixelInput_3, @builtin(position) position_9 : vec4<f32>) -> pixelOutput_3
{
    var _S94 : pixelOutput_3 = pixelOutput_3( vec4<f32>(0.0f, 0.0f, 0.0f, _S93.share_6) );
    return _S94;
}

