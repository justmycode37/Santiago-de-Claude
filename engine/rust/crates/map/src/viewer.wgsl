struct Values_std140_0
{
    @align(16) frame_0 : vec4<f32>,
    @align(16) sight_0 : vec4<f32>,
    @align(16) heights_0 : vec4<f32>,
    @align(16) fog_0 : vec4<f32>,
    @align(16) own_0 : vec4<f32>,
    @align(16) at_0 : vec4<f32>,
    @align(16) size_0 : vec4<f32>,
};

@binding(0) @group(1) var<uniform> values_0 : Values_std140_0;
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
@binding(0) @group(2) var laid_0 : texture_2d<f32>;

@binding(1) @group(2) var slanted_0 : sampler;

fn turned_0( v_0 : vec3<f32>) -> vec3<f32>
{
    var s_0 : f32 = sin(values_0.at_0.w);
    var c_0 : f32 = cos(values_0.at_0.w);
    var _S1 : f32 = v_0.x;
    var _S2 : f32 = v_0.z;
    return vec3<f32>(c_0 * _S1 + s_0 * _S2, v_0.y, c_0 * _S2 - s_0 * _S1);
}

fn linear_0( c_1 : vec3<f32>) -> vec3<f32>
{
    return mix(c_1 / vec3<f32>(12.920000076293945f), pow((c_1 + vec3<f32>(0.054999999701976776f)) / vec3<f32>(1.0549999475479126f), vec3<f32>(2.4000000953674316f)), step(vec3<f32>(0.040449999272823334f), c_1));
}

fn eye_1() -> vec3<f32>
{
    return vec3<f32>(place_0.eye_0.x, place_0.eye_0.z, - place_0.eye_0.y);
}

fn onScreen_0( p_0 : vec3<f32>) -> vec4<f32>
{
    return (((vec4<f32>(p_0.x, - p_0.z, p_0.y, 1.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
}

struct Seen_0
{
    @builtin(position) position_0 : vec4<f32>,
    @location(0) at_1 : vec3<f32>,
    @location(1) normal_0 : vec4<f32>,
    @location(2) colour_0 : vec4<f32>,
    @location(3) uv_0 : vec2<f32>,
    @location(4) height_0 : f32,
};

struct Corner_0
{
     at_2 : vec3<f32>,
     normal_1 : vec4<f32>,
     colour_1 : vec4<f32>,
     uv_1 : vec2<f32>,
     height_1 : f32,
};

fn seen_0( c_2 : Corner_0,  nearer_0 : f32) -> Seen_0
{
    var o_0 : Seen_0;
    var _S3 : vec3<f32> = turned_0(c_2.at_2 * values_0.size_0.xyz) + values_0.at_0.xyz;
    o_0.at_1 = _S3;
    o_0.normal_0 = vec4<f32>(turned_0(c_2.normal_1.xyz), c_2.normal_1.w);
    o_0.colour_0 = vec4<f32>(linear_0(c_2.colour_1.xyz), c_2.colour_1.w);
    o_0.uv_0 = c_2.uv_1;
    o_0.height_0 = c_2.height_1;
    o_0.position_0 = onScreen_0(_S3 + (eye_1() - _S3) * vec3<f32>(nearer_0));
    if(((values_0.own_0.w) > 0.5f))
    {
        o_0.position_0[i32(2)] = 0.0f;
    }
    return o_0;
}

struct vertexInput_0
{
    @location(0) at_3 : vec3<f32>,
    @location(1) normal_2 : vec4<f32>,
    @location(2) colour_2 : vec4<f32>,
    @location(3) uv_2 : vec2<f32>,
    @location(4) height_2 : f32,
};

@vertex
fn viewerVertex( _S4 : vertexInput_0) -> Seen_0
{
    var _S5 : Corner_0 = Corner_0( _S4.at_3, _S4.normal_2, _S4.colour_2, _S4.uv_2, _S4.height_2 );
    return seen_0(_S5, 0.0f);
}

fn kind_0() -> i32
{
    return i32(values_0.own_0.x + 0.5f);
}

fn dice_0( p_1 : vec2<f32>) -> f32
{
    return fract(sin(dot(p_1, vec2<f32>(12.989800453186035f, 78.233001708984375f))) * 43758.546875f);
}

fn over_0( c_3 : vec3<f32>,  with_0 : vec3<f32>,  alpha_0 : f32) -> vec3<f32>
{
    return mix(c_3, with_0, vec3<f32>(alpha_0));
}

fn hex_0( c_4 : u32) -> vec3<f32>
{
    return vec3<f32>((vec3<u32>((c_4 >> (u32(16))), (c_4 >> (u32(8))), c_4) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f);
}

fn band_0( x_0 : f32,  from_0 : f32,  to_0 : f32) -> f32
{
    var _S6 : f32 = max((fwidth((x_0))), 9.9999997473787516e-06f);
    var y_0 : f32 = fract(x_0);
    return mix(max(saturate((y_0 - from_0) / _S6 + 0.5f) - saturate((y_0 - to_0) / _S6 + 0.5f), 0.0f), to_0 - from_0, saturate(_S6 * 2.0f - 0.60000002384185791f));
}

fn floorOf_0( st_0 : vec2<f32>) -> vec3<f32>
{
    var q_0 : vec2<f32> = st_0 * vec2<f32>(4.0f);
    var fine_0 : f32 = 1.0f - saturate(length((fwidth((st_0)))) * 170.0f - 0.40000000596046448f);
    var c_5 : vec3<f32> = vec3<f32>(((240.0f + 9.0f * dice_0(((((floor(q_0))) % ((vec2<f32>(vec2<i32>(i32(4))))))) + vec2<f32>(64.0f))) / 255.0f));
    var speck_0 : f32 = dice_0(floor(st_0 * vec2<f32>(170.0f)));
    var _S7 : f32;
    if((speck_0 > 0.99000000953674316f))
    {
        _S7 = 1.0f;
    }
    else
    {
        _S7 = 0.34999999403953552f;
    }
    return over_0(over_0(c_5, vec3<f32>(_S7), step(0.97500002384185791f, speck_0) * 0.090000003576278687f * fine_0), hex_0(u32(7631990)), 0.2800000011920929f * max(band_0(q_0.x, 0.0f, 0.015625f), band_0(q_0.y, 0.0f, 0.015625f)));
}

fn span_0( x_1 : f32,  from_1 : f32,  to_1 : f32) -> f32
{
    var _S8 : f32 = max((fwidth((x_1))), 9.9999997473787516e-06f);
    return max(saturate((x_1 - from_1) / _S8 + 0.5f) - saturate((x_1 - to_1) / _S8 + 0.5f), 0.0f);
}

fn wallOf_0( st_1 : vec2<f32>) -> vec3<f32>
{
    var _S9 : vec3<f32> = hex_0(u32(2302756));
    var _S10 : f32 = st_1.y;
    return over_0(over_0(over_0(over_0(hex_0(u32(15921907)), _S9, 0.30000001192092896f * saturate(1.0f - _S10 / 0.25799998641014099f)), _S9, 0.2199999988079071f * saturate((_S10 - 0.86299997568130493f) / 0.13699999451637268f)), hex_0(u32(5592408)), 0.34999999403953552f * band_0(st_1.x, 0.0f, 0.015625f)), hex_0(u32(7763578)), span_0(_S10, -1.0f, 0.035000000149011612f));
}

fn bedOf_0( st_2 : vec2<f32>) -> vec3<f32>
{
    var q_1 : vec2<f32> = st_2 * vec2<f32>(40.0f);
    return over_0(hex_0(u32(13092809)), hex_0(u32(3750203)), mix(0.15999999642372131f, 0.05000000074505806f + 0.25999999046325684f * (dice_0(floor(q_1)) * 0.5f + dice_0(floor(q_1 * vec2<f32>(2.2999999523162842f) + vec2<f32>(0.5f))) * 0.5f), 1.0f - saturate(length((fwidth((st_2)))) * 60.0f - 0.30000001192092896f)));
}

fn lampAt_0( st_3 : vec2<f32>) -> f32
{
    return band_0(st_3.x, 0.125f, 0.875f) * band_0(st_3.y, 0.4699999988079071f, 0.52999997138977051f);
}

fn ceilingOf_0( st_4 : vec2<f32>) -> vec3<f32>
{
    return over_0(over_0(hex_0(u32(16053493)), hex_0(u32(9211023)), 0.44999998807907104f * max(band_0(st_4.x * 4.0f, 0.0f, 0.015625f), band_0(st_4.y * 4.0f, 0.0f, 0.015625f))), vec3<f32>(vec3<i32>(i32(1))), lampAt_0(st_4));
}

fn lampOf_0( st_5 : vec2<f32>) -> vec3<f32>
{
    var _S11 : vec2<f32> = max(abs(fract(st_5) - vec2<f32>(0.5f)) - vec2<f32>(0.375f, 0.029999999329447746f), vec2<f32>(vec2<i32>(i32(0))));
    var _S12 : f32 = - dot(_S11, _S11);
    return mix(linear_0(hex_0(u32(16775920))) * vec3<f32>((0.60000002384185791f * exp(_S12 * 900.0f) + 0.25f * exp(_S12 * 220.0f))), linear_0(hex_0(u32(16776696))), vec3<f32>(lampAt_0(st_5)));
}

fn frontOf_0( st_6 : vec2<f32>,  isRoom_0 : bool) -> vec3<f32>
{
    var _S13 : f32 = st_6.y;
    var c_6 : vec3<f32> = over_0(hex_0(u32(15658736)), hex_0(u32(5526615)), span_0(_S13, -1.0f, 0.05000000074505806f));
    var glass_0 : f32 = span_0(_S13, 0.05000000074505806f, 0.72000002861022949f);
    var c_7 : vec3<f32>;
    if(!isRoom_0)
    {
        var k_0 : f32 = saturate((_S13 - 0.05000000074505806f) / 0.67000001668930054f);
        var _S14 : f32 = st_6.x;
        c_7 = over_0(over_0(over_0(c_6, mix(hex_0(u32(11712188)), hex_0(u32(14803943)), vec3<f32>(k_0)), glass_0), vec3<f32>(vec3<i32>(i32(1))), 0.2800000011920929f * glass_0 * span_0(fract(_S14) - mix(0.15600000321865082f, 0.50800001621246338f, k_0), 0.0f, 0.27300000190734863f)), hex_0(u32(3487805)), max(glass_0 * band_0(_S14, 0.0f, 0.030999999493360519f), span_0(_S13, 0.72000002861022949f, 0.75f)));
    }
    else
    {
        var _S15 : f32 = span_0(_S13, 0.05000000074505806f, 0.75f);
        var _S16 : f32 = st_6.x;
        c_7 = over_0(over_0(c_6, hex_0(u32(14408670)), _S15 * band_0(_S16, 0.023000000044703484f, 0.97699999809265137f)), hex_0(u32(5592408)), 0.34999999403953552f * _S15 * band_0(_S16, 0.0f, 0.0078125f));
    }
    return over_0(over_0(over_0(c_7, hex_0(u32(8158336)), span_0(_S13, 0.75f, 0.87999999523162842f)), vec3<f32>(vec3<i32>(i32(1))), 0.75f * span_0(_S13, 0.81000000238418579f, 0.81800001859664917f)), hex_0(u32(2302756)), 0.2800000011920929f * saturate(1.0f - _S13 / 0.15999999642372131f));
}

fn windowOf_0( st_7 : vec2<f32>,  isRoom_1 : bool) -> vec3<f32>
{
    var _S17 : f32 = st_7.y;
    var c_8 : vec3<f32> = mix(linear_0(hex_0(u32(6447718))), linear_0(hex_0(u32(3487032))), vec3<f32>(saturate((_S17 - 0.05000000074505806f) / 0.67000001668930054f)));
    var _S18 : f32;
    if(isRoom_1)
    {
        _S18 = 0.0f;
    }
    else
    {
        _S18 = span_0(_S17, 0.05000000074505806f, 0.72000002861022949f) * band_0(st_7.x, 0.030999999493360519f, 1.0f);
    }
    return mix(c_8 * vec3<f32>(_S18), linear_0(hex_0(u32(2763306))), vec3<f32>(span_0(_S17, 0.75f, 0.87999999523162842f)));
}

fn isInside_0() -> bool
{
    return ((values_0.heights_0.w) > 0.5f);
}

fn isCut_0() -> bool
{
    var _S19 : bool;
    if(!isInside_0())
    {
        var _S20 : i32 = kind_0();
        if((_S20 <= i32(6)))
        {
            _S19 = true;
        }
        else
        {
            _S19 = _S20 == i32(10);
        }
    }
    else
    {
        _S19 = false;
    }
    return _S19;
}

fn isAway_0( p_2 : Seen_0) -> bool
{
    if(!isCut_0())
    {
        return false;
    }
    if(((p_2.height_0) > (values_0.heights_0.x)))
    {
        return true;
    }
    var q_2 : vec2<f32> = (p_2.at_1.xz - values_0.frame_0.xy) * values_0.frame_0.zw;
    var _S21 : bool;
    if((all(((q_2 > vec2<f32>(0.0f))))))
    {
        _S21 = (all(((q_2 < vec2<f32>(1.0f)))));
    }
    else
    {
        _S21 = false;
    }
    if(_S21)
    {
        var c_9 : vec2<f32> = (textureSampleLevel((laid_0), (slanted_0), (q_2), (0.0f))).xy;
        if(((c_9.y) < 0.0f))
        {
            _S21 = ((p_2.height_0) > (c_9.x));
        }
        else
        {
            _S21 = false;
        }
        if(_S21)
        {
            return true;
        }
    }
    if(((values_0.sight_0.w) > 0.0f))
    {
        _S21 = ((p_2.height_0) > (values_0.heights_0.y));
    }
    else
    {
        _S21 = false;
    }
    if(_S21)
    {
        var r_0 : vec3<f32> = eye_1() - values_0.sight_0.xyz;
        var way_0 : vec3<f32> = p_2.at_1 - values_0.sight_0.xyz;
        var l_0 : f32 = length(r_0);
        var d_0 : vec3<f32> = r_0 / vec3<f32>(max(l_0, 0.0010000000474974513f));
        var s_1 : f32 = dot(way_0, d_0);
        if((s_1 > 0.0f))
        {
            _S21 = (s_1 < l_0);
        }
        else
        {
            _S21 = false;
        }
        if(_S21)
        {
            _S21 = ((length(way_0 - d_0 * vec3<f32>(s_1))) < (values_0.sight_0.w));
        }
        else
        {
            _S21 = false;
        }
        if(_S21)
        {
            return true;
        }
    }
    return false;
}

fn hazeAt_0( at_4 : vec3<f32>) -> f32
{
    var _S22 : f32;
    if(isInside_0())
    {
        _S22 = smoothstep(16.0f, 110.0f, length(eye_1() - at_4));
    }
    else
    {
        _S22 = 0.0f;
    }
    return _S22;
}

fn shown_0( c_10 : vec3<f32>) -> vec3<f32>
{
    return mix(c_10 * vec3<f32>(12.920000076293945f), vec3<f32>(1.0549999475479126f) * pow(max(c_10, vec3<f32>(9.9999997473787516e-05f)), vec3<f32>(0.4166666567325592f)) - vec3<f32>(0.054999999701976776f), step(vec3<f32>(0.0031308000907301903f), c_10));
}

fn finished_0( at_5 : vec3<f32>,  colour_3 : vec3<f32>,  alpha_1 : f32) -> vec4<f32>
{
    return vec4<f32>(shown_0(mix(colour_3, values_0.fog_0.xyz, vec3<f32>(hazeAt_0(at_5)))) * vec3<f32>(alpha_1), alpha_1);
}

fn isDark_0() -> bool
{
    return ((values_0.fog_0.w) > 0.5f);
}

fn lit_0( n_0 : vec3<f32>) -> vec3<f32>
{
    var _S23 : bool = isInside_0();
    var _S24 : i32;
    if(_S23)
    {
        if(isDark_0())
        {
            _S24 = i32(7631988);
        }
        else
        {
            _S24 = i32(14606046);
        }
    }
    else
    {
        _S24 = i32(9408399);
    }
    var ground_0 : vec3<f32> = linear_0(hex_0(u32(_S24)));
    var k_1 : f32;
    if(_S23)
    {
        k_1 = 0.73000001907348633f;
    }
    else
    {
        k_1 = 0.69999998807907104f;
    }
    var sun_0 : f32;
    if(_S23)
    {
        sun_0 = 0.17499999701976776f;
    }
    else
    {
        sun_0 = 0.44499999284744263f;
    }
    return mix(ground_0 * vec3<f32>(k_1), vec3<f32>(k_1), vec3<f32>((n_0.y * 0.5f + 0.5f))) + vec3<f32>((sun_0 * max(0.0f, dot(n_0, vec3<f32>(-0.38400000333786011f, 0.76800000667572021f, 0.51200002431869507f)))));
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_6 : vec3<f32>,
    @location(1) normal_3 : vec4<f32>,
    @location(2) colour_4 : vec4<f32>,
    @location(3) uv_3 : vec2<f32>,
    @location(4) height_3 : f32,
};

@fragment
fn viewerFragment( _S25 : pixelInput_0, @builtin(position) position_1 : vec4<f32>) -> pixelOutput_0
{
    var _S26 : Seen_0 = Seen_0( position_1, _S25.at_6, _S25.normal_3, _S25.colour_4, _S25.uv_3, _S25.height_3 );
    var k_2 : i32 = kind_0();
    var _S27 : vec3<f32> = vec3<f32>(vec3<i32>(i32(1)));
    var _S28 : vec3<f32> = vec3<f32>(vec3<i32>(i32(0)));
    var _S29 : bool;
    var made_0 : vec3<f32>;
    var glow_0 : vec3<f32>;
    if(k_2 == i32(1))
    {
        made_0 = floorOf_0(_S25.uv_3);
        glow_0 = _S28;
    }
    else
    {
        if(k_2 == i32(2))
        {
            made_0 = wallOf_0(_S25.uv_3);
            glow_0 = _S28;
        }
        else
        {
            if(k_2 == i32(3))
            {
                made_0 = bedOf_0(_S25.uv_3);
                glow_0 = _S28;
            }
            else
            {
                if(k_2 == i32(4))
                {
                    var _S30 : vec3<f32> = lampOf_0(_S25.uv_3) * vec3<f32>(1.1000000238418579f);
                    made_0 = ceilingOf_0(_S25.uv_3);
                    glow_0 = _S30;
                }
                else
                {
                    if(k_2 == i32(5))
                    {
                        _S29 = true;
                    }
                    else
                    {
                        _S29 = k_2 == i32(6);
                    }
                    if(_S29)
                    {
                        var _S31 : bool = k_2 == i32(6);
                        var _S32 : vec3<f32> = windowOf_0(_S25.uv_3, _S31) * vec3<f32>(0.89999997615814209f);
                        made_0 = frontOf_0(_S25.uv_3, _S31);
                        glow_0 = _S32;
                    }
                    else
                    {
                        made_0 = _S27;
                        glow_0 = _S28;
                    }
                }
            }
        }
    }
    if(isAway_0(_S26))
    {
        discard;
    }
    var n_1 : vec3<f32> = normalize(_S25.normal_3.xyz);
    var isBack_0 : bool = ((dot(n_1, eye_1() - _S25.at_6)) < 0.0f);
    if(k_2 == i32(4))
    {
        _S29 = isBack_0;
    }
    else
    {
        _S29 = false;
    }
    if(_S29)
    {
        _S29 = true;
    }
    else
    {
        if(k_2 == i32(8))
        {
            _S29 = !isBack_0;
        }
        else
        {
            _S29 = false;
        }
    }
    if(_S29)
    {
        discard;
    }
    if(k_2 == i32(7))
    {
        _S29 = true;
    }
    else
    {
        _S29 = k_2 == i32(8);
    }
    if(_S29)
    {
        _S29 = true;
    }
    else
    {
        if(k_2 == i32(9))
        {
            _S29 = isInside_0();
        }
        else
        {
            _S29 = false;
        }
    }
    if(_S29)
    {
        var _S33 : pixelOutput_0 = pixelOutput_0( finished_0(_S25.at_6, _S25.colour_4.xyz, 1.0f) );
        return _S33;
    }
    var light_0 : vec3<f32>;
    if(isBack_0)
    {
        light_0 = (vec3<f32>(0) - n_1);
    }
    else
    {
        light_0 = n_1;
    }
    var light_1 : vec3<f32> = lit_0(light_0);
    if(((values_0.own_0.y) > 0.0f))
    {
        light_0 = min(light_1 + vec3<f32>(values_0.own_0.y), _S27);
    }
    else
    {
        light_0 = light_1;
    }
    var c_11 : vec3<f32> = _S25.colour_4.xyz * light_0;
    if((k_2 > i32(0)))
    {
        _S29 = (k_2 <= i32(6));
    }
    else
    {
        _S29 = false;
    }
    var c_12 : vec3<f32>;
    if(_S29)
    {
        c_12 = c_11 * linear_0(made_0) + glow_0;
    }
    else
    {
        c_12 = c_11;
    }
    if(isBack_0)
    {
        _S29 = ((_S25.normal_3.w) > 0.5f);
    }
    else
    {
        _S29 = false;
    }
    if(_S29)
    {
        _S29 = !isInside_0();
    }
    else
    {
        _S29 = false;
    }
    if(_S29)
    {
        var _S34 : i32;
        if(isDark_0())
        {
            _S34 = i32(526344);
        }
        else
        {
            _S34 = i32(5592405);
        }
        c_12 = linear_0(hex_0(u32(_S34)));
    }
    else
    {
    }
    var _S35 : pixelOutput_0 = pixelOutput_0( finished_0(_S25.at_6, c_12, 1.0f) );
    return _S35;
}

fn distance_0( far_0 : f32) -> vec4<f32>
{
    var n_2 : u32 = u32(saturate(place_0.nearest_0 / far_0) * 1.6777215e+07f);
    return vec4<f32>(vec3<f32>((vec3<u32>((n_2 >> (u32(16))), (n_2 >> (u32(8))), n_2) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f), 1.0f);
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_7 : vec3<f32>,
    @location(1) normal_4 : vec4<f32>,
    @location(2) colour_5 : vec4<f32>,
    @location(3) uv_4 : vec2<f32>,
    @location(4) height_4 : f32,
};

@fragment
fn viewerDistance( _S36 : pixelInput_1, @builtin(position) position_2 : vec4<f32>) -> pixelOutput_1
{
    var _S37 : Seen_0 = Seen_0( position_2, _S36.at_7, _S36.normal_4, _S36.colour_5, _S36.uv_4, _S36.height_4 );
    if(isAway_0(_S37))
    {
        discard;
    }
    var _S38 : pixelOutput_1 = pixelOutput_1( distance_0(position_2.w) );
    return _S38;
}

struct pixelOutput_2
{
    @location(0) output_2 : vec4<f32>,
};

struct pixelInput_2
{
    @location(0) at_8 : vec3<f32>,
    @location(1) normal_5 : vec4<f32>,
    @location(2) colour_6 : vec4<f32>,
    @location(3) uv_5 : vec2<f32>,
    @location(4) height_5 : f32,
};

@fragment
fn paneFragment( _S39 : pixelInput_2, @builtin(position) position_3 : vec4<f32>) -> pixelOutput_2
{
    var _S40 : Seen_0 = Seen_0( position_3, _S39.at_8, _S39.normal_5, _S39.colour_6, _S39.uv_5, _S39.height_5 );
    if(isAway_0(_S40))
    {
        discard;
    }
    var alpha_2 : f32 = _S39.colour_6.w * values_0.own_0.z;
    if((kind_0()) == i32(12))
    {
        var _S41 : pixelOutput_2 = pixelOutput_2( finished_0(_S39.at_8, _S39.colour_6.xyz, alpha_2) );
        return _S41;
    }
    var n_3 : vec3<f32> = normalize(_S39.normal_5.xyz);
    var isBack_1 : bool = ((dot(n_3, eye_1() - _S39.at_8)) < 0.0f);
    var _S42 : bool;
    if(isBack_1)
    {
        _S42 = isInside_0();
    }
    else
    {
        _S42 = false;
    }
    if(_S42)
    {
        discard;
    }
    var _S43 : vec3<f32> = _S39.colour_6.xyz;
    var _S44 : vec3<f32>;
    if(isBack_1)
    {
        _S44 = (vec3<f32>(0) - n_3);
    }
    else
    {
        _S44 = n_3;
    }
    var _S45 : pixelOutput_2 = pixelOutput_2( finished_0(_S39.at_8, _S43 * lit_0(_S44), alpha_2) );
    return _S45;
}

struct pixelOutput_3
{
    @location(0) output_3 : vec4<f32>,
};

struct pixelInput_3
{
    @location(0) at_9 : vec3<f32>,
    @location(1) normal_6 : vec4<f32>,
    @location(2) colour_7 : vec4<f32>,
    @location(3) uv_6 : vec2<f32>,
    @location(4) height_6 : f32,
};

@fragment
fn trainFragment( _S46 : pixelInput_3, @builtin(position) position_4 : vec4<f32>) -> pixelOutput_3
{
    var _S47 : bool = isInside_0();
    var _S48 : bool;
    if(!_S47)
    {
        _S48 = ((_S46.height_6) > (values_0.heights_0.x));
    }
    else
    {
        _S48 = false;
    }
    if(_S48)
    {
        discard;
    }
    var toEye_0 : vec3<f32> = eye_1() - _S46.at_9;
    var facing_0 : f32 = dot(normalize(_S46.normal_6.xyz), normalize(toEye_0));
    var _S49 : f32 = 1.0f - abs(facing_0);
    var rim_0 : f32 = _S49 * _S49;
    var h_0 : f32 = _S46.at_9.y - _S46.height_6 + 1.0f;
    var clock_0 : f32 = values_0.heights_0.z;
    var strength_0 : f32 = values_0.own_0.z;
    var scan_0 : f32 = 0.60000002384185791f + 0.40000000596046448f * sin(h_0 * 10.0f - clock_0 * 2.5999999046325684f);
    var sweep_0 : f32 = smoothstep(0.92000001668930054f, 1.0f, fract(h_0 * 0.2199999988079071f - clock_0 * 0.34999999403953552f));
    var alpha_3 : f32;
    var c_13 : vec3<f32>;
    if(((_S46.normal_6.w) > 0.5f))
    {
        var _S50 : f32 = 0.85000002384185791f * _S46.colour_7.w;
        if((facing_0 > 0.0f))
        {
            alpha_3 = 1.0f;
        }
        else
        {
            alpha_3 = 0.2800000011920929f;
        }
        var _S51 : f32 = saturate(_S50 * alpha_3 * strength_0);
        c_13 = _S46.colour_7.xyz;
        alpha_3 = _S51;
    }
    else
    {
        var _S52 : f32 = strength_0 * _S46.colour_7.w;
        if(isDark_0())
        {
            alpha_3 = 0.079999998211860657f;
        }
        else
        {
            alpha_3 = 0.25999999046325684f;
        }
        var _S53 : f32 = 0.69999998807907104f * rim_0;
        var _S54 : f32 = saturate(_S52 * ((alpha_3 + _S53) * scan_0 + 0.34999999403953552f * sweep_0));
        c_13 = _S46.colour_7.xyz * vec3<f32>((0.75f + _S53)) + vec3<f32>((sweep_0 * 0.34999999403953552f));
        alpha_3 = _S54;
    }
    if(_S47)
    {
        alpha_3 = alpha_3 * (1.0f - smoothstep(16.0f, 110.0f, length(toEye_0)));
    }
    else
    {
    }
    var _S55 : vec3<f32> = shown_0(saturate(c_13)) * vec3<f32>(alpha_3);
    if(isDark_0())
    {
        alpha_3 = 0.0f;
    }
    else
    {
    }
    var _S56 : pixelOutput_3 = pixelOutput_3( vec4<f32>(_S55, alpha_3) );
    return _S56;
}

struct vertexInput_1
{
    @location(0) at_10 : vec3<f32>,
    @location(1) normal_7 : vec4<f32>,
    @location(2) colour_8 : vec4<f32>,
    @location(3) uv_7 : vec2<f32>,
    @location(4) height_7 : f32,
};

@vertex
fn lineVertex( _S57 : vertexInput_1) -> Seen_0
{
    var _S58 : Corner_0 = Corner_0( _S57.at_10, _S57.normal_7, _S57.colour_8, _S57.uv_7, _S57.height_7 );
    return seen_0(_S58, 0.0012000000569969416f);
}

struct pixelOutput_4
{
    @location(0) output_4 : vec4<f32>,
};

struct pixelInput_4
{
    @location(0) at_11 : vec3<f32>,
    @location(1) normal_8 : vec4<f32>,
    @location(2) colour_9 : vec4<f32>,
    @location(3) uv_8 : vec2<f32>,
    @location(4) height_8 : f32,
};

@fragment
fn lineFragment( _S59 : pixelInput_4, @builtin(position) position_5 : vec4<f32>) -> pixelOutput_4
{
    var _S60 : Seen_0 = Seen_0( position_5, _S59.at_11, _S59.normal_8, _S59.colour_9, _S59.uv_8, _S59.height_8 );
    if(isAway_0(_S60))
    {
        discard;
    }
    var _S61 : pixelOutput_4 = pixelOutput_4( finished_0(_S59.at_11, _S59.colour_9.xyz, _S59.colour_9.w * values_0.own_0.z) );
    return _S61;
}

