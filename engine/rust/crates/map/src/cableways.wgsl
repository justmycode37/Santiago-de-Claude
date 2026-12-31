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
struct Hangs_std140_0
{
    @align(16) share_0 : vec4<f32>,
};

@binding(0) @group(1) var<uniform> hangs_0 : Hangs_std140_0;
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

const LID_0 : array<vec2<f32>, i32(3)> = array<vec2<f32>, i32(3)>( vec2<f32>(0.0f, 1.0f), vec2<f32>(1.0f, 1.0f), vec2<f32>(-1.0f, 1.0f) );
const QUAD_0 : array<vec2<f32>, i32(6)> = array<vec2<f32>, i32(6)>( vec2<f32>(0.0f, -1.0f), vec2<f32>(1.0f, -1.0f), vec2<f32>(0.0f, 1.0f), vec2<f32>(0.0f, 1.0f), vec2<f32>(1.0f, -1.0f), vec2<f32>(1.0f, 1.0f) );
struct Bar_0
{
     a_0 : vec3<f32>,
     b_0 : vec3<f32>,
     u_0 : vec3<f32>,
     v_0 : vec3<f32>,
     from_0 : vec2<f32>,
     to_0 : vec2<f32>,
     share_1 : f32,
};

struct Beam_0
{
     a_1 : vec3<f32>,
     b_1 : vec3<f32>,
     half4_0 : vec4<u32>,
     look_0 : vec4<u32>,
};

fn barOf_0( b_2 : Beam_0) -> Bar_0
{
    var r_0 : Bar_0;
    r_0.a_0 = b_2.a_1;
    r_0.b_0 = b_2.b_1;
    var turn_0 : f32 = f32(b_2.look_0.x) * 0.012271846644580364f;
    var d_0 : vec3<f32> = normalize(b_2.b_1 - b_2.a_1);
    var wide_0 : vec3<f32> = vec3<f32>(cos(turn_0), sin(turn_0), 0.0f);
    var _S1 : vec3<f32> = normalize(wide_0 - d_0 * vec3<f32>(dot(wide_0, d_0)));
    r_0.u_0 = _S1;
    r_0.v_0 = cross(d_0, _S1);
    var _S2 : u32 = b_2.look_0.y;
    var isThin_0 : bool = ((_S2 & (u32(32)))) != u32(0);
    var away_0 : f32 = distance((b_2.a_1 + b_2.b_1) / vec3<f32>(2.0f), place_0.eye_0);
    var _S3 : f32 = place_0.own_0.y;
    var there_0 : f32;
    if(isThin_0)
    {
        there_0 = 0.36000001430511475f;
    }
    else
    {
        there_0 = 1.0f;
    }
    var _S4 : f32 = min(_S3 * there_0, f32(((b_2.look_0.z) | ((((b_2.look_0.w) << (u32(8))))))));
    if(((_S2 & (u32(128)))) != u32(0))
    {
        var _S5 : f32 = place_0.own_0.x;
        if(((_S2 & (u32(64)))) != u32(0))
        {
            there_0 = 1.7000000476837158f;
        }
        else
        {
            if(isThin_0)
            {
                there_0 = 0.5f;
            }
            else
            {
                there_0 = 1.0f;
            }
        }
        var _S6 : f32 = min(_S5 * there_0, 0.69999998807907104f * _S4);
        there_0 = 1.0f - smoothstep(0.69999998807907104f * _S6, _S6, away_0);
    }
    else
    {
        there_0 = 1.0f;
    }
    var h_0 : vec4<f32> = max(vec4<f32>(b_2.half4_0) * vec4<f32>(0.019999999552965164f), vec4<f32>((0.41999998688697815f * away_0 * place_0.own_0.z))) * vec4<f32>(there_0);
    r_0.from_0 = h_0.xy;
    r_0.to_0 = h_0.zw;
    r_0.share_1 = (1.0f - smoothstep(0.75f, 1.0f, away_0 / _S4)) * place_0.own_0.w;
    if(((_S2 & (u32(16)))) != u32(0))
    {
        if(isThin_0)
        {
            there_0 = hangs_0.share_0.y;
        }
        else
        {
            there_0 = hangs_0.share_0.x;
        }
        r_0.share_1 = r_0.share_1 * there_0;
    }
    return r_0;
}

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
    var _S7 : vec4<f32> = (((vec4<f32>(at_1, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
    p_0.position_0 = _S7;
    p_0.at_0 = at_1;
    p_0.height_0 = height_1;
    p_0.far_0 = _S7.w;
    return p_0;
}

struct Side_0
{
    @builtin(position) position_1 : vec4<f32>,
    @location(0) at_2 : vec3<f32>,
    @location(1) normal_0 : vec3<f32>,
    @location(2) look_1 : vec2<f32>,
    @location(3) far_1 : f32,
};

fn side_0( b_3 : Bar_0,  look_2 : u32,  at_3 : vec3<f32>,  normal_1 : vec3<f32>) -> Side_0
{
    var p_1 : Pixel_0 = stand_0(at_3, 0.0f);
    var s_0 : Side_0;
    s_0.position_1 = p_1.position_0;
    s_0.at_2 = at_3;
    s_0.normal_0 = normal_1;
    s_0.look_1 = vec2<f32>(b_3.share_1, f32((look_2 & (u32(15)))));
    s_0.far_1 = p_1.far_0;
    return s_0;
}

struct vertexInput_0
{
    @interpolate(flat) @location(0) corner_0 : vec2<u32>,
    @location(1) a_2 : vec3<f32>,
    @location(2) b_4 : vec3<f32>,
    @interpolate(flat) @location(3) half4_1 : vec4<u32>,
    @interpolate(flat) @location(4) look_3 : vec4<u32>,
};

@vertex
fn boxVertex( _S8 : vertexInput_0) -> Side_0
{
    var _S9 : Beam_0 = Beam_0( _S8.a_2, _S8.b_4, _S8.half4_1, _S8.look_3 );
    var b_5 : Bar_0 = barOf_0(_S9);
    var _S10 : u32 = _S8.corner_0.x;
    var n_0 : u32 = _S10 / u32(6);
    var _S11 : u32 = _S10 % u32(6);
    var _S12 : f32 = QUAD_0[_S11].x;
    var _S13 : f32 = _S12 * 2.0f - 1.0f;
    var _S14 : f32 = QUAD_0[_S11].y;
    var _S15 : f32;
    if(n_0 == u32(4))
    {
        _S15 = 1.0f;
    }
    else
    {
        _S15 = 0.0f;
    }
    var _S16 : vec3<f32> = vec3<f32>(_S13, _S14, _S15);
    var _S17 : bool = (n_0 < u32(2));
    var c_0 : vec3<f32>;
    if(_S17)
    {
        if(n_0 == u32(0))
        {
            _S15 = 1.0f;
        }
        else
        {
            _S15 = -1.0f;
        }
        c_0 = vec3<f32>(_S15, _S14, _S12);
    }
    else
    {
        if((n_0 < u32(4)))
        {
            if(n_0 == u32(2))
            {
                _S15 = 1.0f;
            }
            else
            {
                _S15 = -1.0f;
            }
            c_0 = vec3<f32>(_S14, _S15, _S12);
        }
        else
        {
            c_0 = _S16;
        }
    }
    var _S18 : f32 = c_0.z;
    var h_1 : vec2<f32> = mix(b_5.from_0, b_5.to_0, vec2<f32>(_S18));
    var normal_2 : vec3<f32>;
    if(_S17)
    {
        normal_2 = b_5.u_0 * vec3<f32>(c_0.x);
    }
    else
    {
        if((n_0 < u32(4)))
        {
            normal_2 = b_5.v_0 * vec3<f32>(c_0.y);
        }
        else
        {
            normal_2 = normalize(b_5.b_0 - b_5.a_0) * vec3<f32>((_S18 * 2.0f - 1.0f));
        }
    }
    return side_0(b_5, _S8.look_3.y, mix(b_5.a_0, b_5.b_0, vec3<f32>(_S18)) + b_5.u_0 * vec3<f32>((c_0.x * h_1.x)) + b_5.v_0 * vec3<f32>((c_0.y * h_1.y)), normal_2);
}

struct vertexInput_1
{
    @interpolate(flat) @location(0) corner_1 : vec2<u32>,
    @location(1) a_3 : vec3<f32>,
    @location(2) b_6 : vec3<f32>,
    @interpolate(flat) @location(3) half4_2 : vec4<u32>,
    @interpolate(flat) @location(4) look_4 : vec4<u32>,
};

@vertex
fn tubeVertex( _S19 : vertexInput_1) -> Side_0
{
    var _S20 : Beam_0 = Beam_0( _S19.a_3, _S19.b_6, _S19.half4_2, _S19.look_4 );
    var b_7 : Bar_0 = barOf_0(_S20);
    var _S21 : u32 = _S19.corner_1.x;
    var isLid_0 : bool = (_S21 >= u32(48));
    var n_1 : u32;
    if(isLid_0)
    {
        n_1 = (_S21 - u32(48)) / u32(3);
    }
    else
    {
        n_1 = _S21 / u32(6);
    }
    var _S22 : u32 = _S21 % u32(6);
    var q_0 : vec2<f32>;
    if(isLid_0)
    {
        q_0 = LID_0[(_S21 - u32(48)) % u32(3)];
    }
    else
    {
        q_0 = vec2<f32>(QUAD_0[_S22].x, QUAD_0[_S22].y * 0.5f + 0.5f);
    }
    var _S23 : f32 = q_0.x;
    var turn_1 : f32 = (f32(n_1) + max(_S23, 0.0f)) * 0.78539818525314331f;
    var way_0 : vec3<f32> = b_7.u_0 * vec3<f32>(cos(turn_1)) + b_7.v_0 * vec3<f32>(sin(turn_1));
    var _S24 : f32 = q_0.y;
    var _S25 : vec3<f32> = mix(b_7.a_0, b_7.b_0, vec3<f32>(_S24));
    var _S26 : f32;
    if((_S23 < 0.0f))
    {
        _S26 = 0.0f;
    }
    else
    {
        _S26 = 1.0f;
    }
    var at_4 : vec3<f32> = _S25 + way_0 * vec3<f32>((_S26 * mix(b_7.from_0.x, b_7.to_0.x, _S24)));
    var _S27 : u32 = _S19.look_4.y;
    var _S28 : vec3<f32>;
    if(isLid_0)
    {
        _S28 = normalize(b_7.b_0 - b_7.a_0);
    }
    else
    {
        _S28 = way_0;
    }
    return side_0(b_7, _S27, at_4, _S28);
}

@id(0) override ASKS_0 : bool = false;

fn dithered_0( position_2 : vec4<f32>,  shown_0 : f32) -> bool
{
    var p_2 : vec2<u32> = (vec2<u32>(position_2.xy) & (vec2<u32>(u32(3))));
    var _S29 : u32 = p_2.y;
    var x_0 : u32 = ((p_2.x) ^ (_S29));
    return (((f32((((((((((x_0 & (u32(1)))) << (u32(3)))) | (((((_S29 & (u32(1)))) << (u32(2))))))) | (((x_0 & (u32(2))))))) | (((((_S29 & (u32(2)))) >> (u32(1))))))) + 0.5f) / 16.0f) >= shown_0);
}

fn maskOf_0( pixel_0 : vec2<f32>) -> i32
{
    var _S30 : i32;
    if(((place_0.cut_0.z) <= 0.0f))
    {
        _S30 = i32(0);
    }
    else
    {
        var _S31 : f32;
        if(dithered_0(vec4<f32>(pixel_0, 0.0f, 1.0f), 1.0f - light_0.open_0.x))
        {
            _S31 = light_0.open_0.z;
        }
        else
        {
            _S31 = light_0.open_0.y;
        }
        _S30 = i32(_S31);
    }
    return _S30;
}

fn holds_0( p_3 : vec2<f32>,  mask_0 : i32) -> bool
{
    var q_1 : vec2<f32> = (p_3 - place_0.cut_0.xy) * place_0.cut_0.zw;
    var _S32 : bool;
    if((all(((q_1 > vec2<f32>(0.0f))))))
    {
        _S32 = (all(((q_1 < vec2<f32>(1.0f)))));
    }
    else
    {
        _S32 = false;
    }
    if(_S32)
    {
        var _S33 : vec3<f32> = vec3<f32>(q_1, f32(mask_0));
        _S32 = ((textureSampleLevel((masks_0), (soft_0), ((_S33)).xy, i32(((_S33)).z), (0.0f)).x) > 0.50196081399917603f);
    }
    else
    {
        _S32 = false;
    }
    return _S32;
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
    var _S34 : f32;
    if(mask_1 == i32(light_0.open_0.z))
    {
        _S34 = light_0.tops_0.y;
    }
    else
    {
        _S34 = light_0.tops_0.x;
    }
    var top_0 : f32 = _S34 - place_0.eye_0.z;
    var p_4 : vec3<f32> = at_5 - place_0.eye_0;
    var _S35 : bool;
    if((top_0 < -0.5f))
    {
        _S35 = ((p_4.z) > (top_0 + 0.10000000149011612f));
    }
    else
    {
        _S35 = false;
    }
    if(_S35)
    {
        _S35 = ((p_4.z) < -0.10000000149011612f);
    }
    else
    {
        _S35 = false;
    }
    if(_S35)
    {
        _S35 = holds_0(place_0.eye_0.xy + p_4.xy * vec2<f32>((top_0 / p_4.z)), mask_1);
    }
    else
    {
        _S35 = false;
    }
    return _S35;
}

fn isOut_0( position_3 : vec4<f32>,  at_6 : vec3<f32>) -> bool
{
    var _S36 : bool;
    if(ASKS_0)
    {
        _S36 = leaves_0(maskOf_0(position_3.xy), at_6);
    }
    else
    {
        _S36 = false;
    }
    return _S36;
}

fn isGone_0( s_1 : Side_0,  fades_0 : bool) -> bool
{
    var _S37 : bool;
    if(isOut_0(s_1.position_1, s_1.at_2))
    {
        _S37 = true;
    }
    else
    {
        if(fades_0)
        {
            _S37 = dithered_0(s_1.position_1, s_1.look_1.x);
        }
        else
        {
            _S37 = false;
        }
    }
    return _S37;
}

fn hazed_0( at_7 : vec3<f32>,  colour_0 : vec3<f32>) -> vec4<f32>
{
    return vec4<f32>(mix(mix(colour_0, light_0.ground_0.xyz, vec3<f32>((light_0.ground_0.w * smoothstep(0.5f, 1.0f, length(at_7.xy - place_0.middle_0) / place_0.reach_0)))), light_0.ground_0.xyz, vec3<f32>(light_0.open_0.w)), 1.0f) * vec4<f32>(light_0.roof_0.w);
}

fn colourOf_0( s_2 : Side_0) -> vec4<f32>
{
    const _S38 : vec3<f32> = vec3<f32>(0.75999999046325684f, 0.76999998092651367f, 0.77999997138977051f);
    var _S39 : vec3<f32> = light_0.wall_0.xyz * vec3<f32>(0.95999997854232788f);
    const _S40 : vec3<f32> = vec3<f32>(0.55000001192092896f, 0.56000000238418579f, 0.56999999284744263f);
    var steel_0 : vec3<f32>;
    var wall_1 : vec3<f32>;
    var dark_0 : vec3<f32>;
    if(((light_0.kind_0.y) > 0.0f))
    {
        const _S41 : vec3<f32> = vec3<f32>(0.62000000476837158f, 0.61000001430511475f, 0.5899999737739563f);
        const _S42 : vec3<f32> = vec3<f32>(0.34999999403953552f, 0.34999999403953552f, 0.34999999403953552f);
        steel_0 = vec3<f32>(0.60000002384185791f, 0.61000001430511475f, 0.62000000476837158f);
        wall_1 = _S41;
        dark_0 = _S42;
    }
    else
    {
        if(((light_0.kind_0.x) > 0.0f))
        {
            var _S43 : vec3<f32> = light_0.wall_0.xyz;
            const _S44 : vec3<f32> = vec3<f32>(0.30000001192092896f, 0.31000000238418579f, 0.31999999284744263f);
            steel_0 = vec3<f32>(0.41999998688697815f, 0.43000000715255737f, 0.43999999761581421f);
            wall_1 = _S43;
            dark_0 = _S44;
        }
        else
        {
            steel_0 = _S38;
            wall_1 = _S39;
            dark_0 = _S40;
        }
    }
    var _S45 : f32 = s_2.look_1.y;
    var colour_1 : vec3<f32>;
    if((_S45 < 0.5f))
    {
        colour_1 = steel_0;
    }
    else
    {
        if((_S45 < 1.5f))
        {
            steel_0 = wall_1;
        }
        else
        {
            steel_0 = dark_0;
        }
        colour_1 = steel_0;
    }
    return hazed_0(s_2.at_2, colour_1 * vec3<f32>((1.0f - light_0.sun_0.w * (1.0f - (0.5f + 0.5f * dot(normalize(s_2.normal_0), light_0.sun_0.xyz))))));
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_8 : vec3<f32>,
    @location(1) normal_3 : vec3<f32>,
    @location(2) look_5 : vec2<f32>,
    @location(3) far_2 : f32,
};

@fragment
fn beamFragment( _S46 : pixelInput_0, @builtin(position) position_4 : vec4<f32>) -> pixelOutput_0
{
    var _S47 : Side_0 = Side_0( position_4, _S46.at_8, _S46.normal_3, _S46.look_5, _S46.far_2 );
    if(isGone_0(_S47, false))
    {
        discard;
    }
    var _S48 : pixelOutput_0 = pixelOutput_0( colourOf_0(_S47) );
    return _S48;
}

fn distance_0( far_3 : f32) -> vec4<f32>
{
    var n_2 : u32 = u32(saturate(place_0.nearest_0 / far_3) * 1.6777215e+07f);
    return vec4<f32>(vec3<f32>((vec3<u32>((n_2 >> (u32(16))), (n_2 >> (u32(8))), n_2) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f), 1.0f);
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_9 : vec3<f32>,
    @location(1) normal_4 : vec3<f32>,
    @location(2) look_6 : vec2<f32>,
    @location(3) far_4 : f32,
};

@fragment
fn beamDistance( _S49 : pixelInput_1, @builtin(position) position_5 : vec4<f32>) -> pixelOutput_1
{
    var _S50 : Side_0 = Side_0( position_5, _S49.at_9, _S49.normal_4, _S49.look_6, _S49.far_4 );
    if(isGone_0(_S50, false))
    {
        discard;
    }
    var _S51 : pixelOutput_1 = pixelOutput_1( distance_0(_S49.far_4) );
    return _S51;
}

struct pixelOutput_2
{
    @location(0) output_2 : vec4<f32>,
};

struct pixelInput_2
{
    @location(0) at_10 : vec3<f32>,
    @location(1) normal_5 : vec3<f32>,
    @location(2) look_7 : vec2<f32>,
    @location(3) far_5 : f32,
};

@fragment
fn fadingFragment( _S52 : pixelInput_2, @builtin(position) position_6 : vec4<f32>) -> pixelOutput_2
{
    var _S53 : Side_0 = Side_0( position_6, _S52.at_10, _S52.normal_5, _S52.look_7, _S52.far_5 );
    if(isGone_0(_S53, true))
    {
        discard;
    }
    var _S54 : pixelOutput_2 = pixelOutput_2( colourOf_0(_S53) );
    return _S54;
}

struct pixelOutput_3
{
    @location(0) output_3 : vec4<f32>,
};

struct pixelInput_3
{
    @location(0) at_11 : vec3<f32>,
    @location(1) normal_6 : vec3<f32>,
    @location(2) look_8 : vec2<f32>,
    @location(3) far_6 : f32,
};

@fragment
fn fadingDistance( _S55 : pixelInput_3, @builtin(position) position_7 : vec4<f32>) -> pixelOutput_3
{
    var _S56 : Side_0 = Side_0( position_7, _S55.at_11, _S55.normal_6, _S55.look_8, _S55.far_6 );
    if(isGone_0(_S56, true))
    {
        discard;
    }
    var _S57 : pixelOutput_3 = pixelOutput_3( distance_0(_S55.far_6) );
    return _S57;
}

struct Rope_0
{
    @builtin(position) position_8 : vec4<f32>,
    @location(0) at_12 : vec3<f32>,
    @location(1) across_0 : vec3<f32>,
    @location(2) share_2 : f32,
};

struct vertexInput_2
{
    @interpolate(flat) @location(0) corner_2 : vec2<u32>,
    @location(1) a_4 : vec3<f32>,
    @location(2) b_8 : vec3<f32>,
    @interpolate(flat) @location(3) look_9 : u32,
};

@vertex
fn ropeVertex( _S58 : vertexInput_2) -> Rope_0
{
    var _S59 : u32 = _S58.corner_2.x;
    var p_5 : vec3<f32>;
    if(((QUAD_0[_S59].x) > 0.0f))
    {
        p_5 = _S58.b_8;
    }
    else
    {
        p_5 = _S58.a_4;
    }
    var side_1 : vec3<f32> = cross(_S58.b_8 - _S58.a_4, _S58.a_4 - place_0.eye_0);
    var side_2 : vec3<f32>;
    if(((length(side_1)) > 9.9999997473787516e-05f))
    {
        side_2 = normalize(side_1);
    }
    else
    {
        side_2 = vec3<f32>(0.0f, 0.0f, 1.0f);
    }
    var away_1 : f32 = distance(p_5, place_0.eye_0);
    var thick_0 : f32 = f32(((_S58.look_9) & (u32(65535)))) * 9.9999997473787516e-05f;
    var pixel_1 : f32 = max((((vec4<f32>(p_5, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)])))).w, place_0.nearest_0 * 0.10000000149011612f) * place_0.own_0.z;
    var isMark_0 : bool = (((_S58.look_9) & (u32(536870912)))) != u32(0);
    var size_0 : f32;
    if((((_S58.look_9) & (u32(1073741824)))) != u32(0))
    {
        size_0 = 0.36000001430511475f;
    }
    else
    {
        size_0 = 1.0f;
    }
    var wide_1 : f32;
    if(isMark_0)
    {
        wide_1 = pixel_1;
    }
    else
    {
        wide_1 = max(thick_0, 0.5f * pixel_1);
    }
    var o_0 : Rope_0;
    var _S60 : f32 = QUAD_0[_S59].y;
    var _S61 : vec3<f32> = p_5 + side_2 * vec3<f32>((_S60 * (wide_1 + 0.75f * pixel_1)));
    o_0.at_12 = _S61;
    var _S62 : Pixel_0 = stand_0(_S61, 0.0f);
    o_0.position_8 = _S62.position_0;
    o_0.across_0 = vec3<f32>(_S60 * (wide_1 / pixel_1 + 0.75f), wide_1 / pixel_1, 1.0f) * vec3<f32>(_S62.position_0.w);
    var isWhite_0 : bool = ((light_0.kind_0.x + light_0.kind_0.y) < 0.5f);
    var _S63 : f32 = place_0.own_0.w;
    if(isMark_0)
    {
        if(isWhite_0)
        {
            wide_1 = 0.75f;
        }
        else
        {
            wide_1 = 0.60000002384185791f;
        }
        wide_1 = wide_1 * smoothstep(1500.0f, 4500.0f, away_1) * (1.0f - smoothstep(0.87999999523162842f, 1.0f, away_1 / place_0.own_0.x));
    }
    else
    {
        var _S64 : f32 = thick_0 / wide_1;
        if(isWhite_0)
        {
            wide_1 = 0.44999998807907104f;
        }
        else
        {
            wide_1 = 0.60000002384185791f;
        }
        wide_1 = pow(_S64, wide_1) * (1.0f - smoothstep(0.5f, 1.0f, away_1 / (place_0.own_0.y * size_0)));
    }
    o_0.share_2 = _S63 * wide_1;
    if((((_S58.look_9) & (u32(2147483648)))) != u32(0))
    {
        if((size_0 < 1.0f))
        {
            size_0 = hangs_0.share_0.y;
        }
        else
        {
            size_0 = hangs_0.share_0.x;
        }
        o_0.share_2 = o_0.share_2 * size_0;
    }
    if((((_S58.look_9) & (u32(268435456)))) != u32(0))
    {
        o_0.share_2 = o_0.share_2 * 0.30000001192092896f;
    }
    return o_0;
}

struct pixelOutput_4
{
    @location(0) output_4 : vec4<f32>,
};

struct pixelInput_4
{
    @location(0) at_13 : vec3<f32>,
    @location(1) across_1 : vec3<f32>,
    @location(2) share_3 : f32,
};

@fragment
fn ropeFragment( _S65 : pixelInput_4, @builtin(position) position_9 : vec4<f32>) -> pixelOutput_4
{
    if(isOut_0(position_9, _S65.at_13))
    {
        discard;
    }
    var colour_2 : vec3<f32>;
    if(((light_0.kind_0.y) > 0.0f))
    {
        colour_2 = vec3<f32>(0.23999999463558197f, 0.25f, 0.25999999046325684f);
    }
    else
    {
        if(((light_0.kind_0.x) > 0.0f))
        {
            colour_2 = vec3<f32>(0.62000000476837158f, 0.62999999523162842f, 0.63999998569488525f);
        }
        else
        {
            colour_2 = vec3<f32>(0.30000001192092896f, 0.31000000238418579f, 0.33000001311302185f);
        }
    }
    var across_2 : vec2<f32> = _S65.across_1.xy / vec2<f32>(_S65.across_1.z);
    var _S66 : pixelOutput_4 = pixelOutput_4( hazed_0(_S65.at_13, colour_2) * vec4<f32>((saturate(across_2.y + 0.5f - abs(across_2.x)) * _S65.share_3)) );
    return _S66;
}

