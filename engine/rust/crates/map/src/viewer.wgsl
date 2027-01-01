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

struct vertexInput_0
{
    @location(0) at_2 : vec3<f32>,
    @location(1) normal_1 : vec4<f32>,
    @location(2) colour_1 : vec4<f32>,
    @location(3) uv_1 : vec2<f32>,
    @location(4) height_1 : f32,
};

@vertex
fn viewerVertex( _S3 : vertexInput_0) -> Seen_0
{
    var o_0 : Seen_0;
    var _S4 : vec3<f32> = turned_0(_S3.at_2 * values_0.size_0.xyz) + values_0.at_0.xyz;
    o_0.at_1 = _S4;
    o_0.normal_0 = vec4<f32>(turned_0(_S3.normal_1.xyz), _S3.normal_1.w);
    o_0.colour_0 = vec4<f32>(linear_0(_S3.colour_1.xyz), _S3.colour_1.w);
    o_0.uv_0 = _S3.uv_1;
    o_0.height_0 = _S3.height_1;
    o_0.position_0 = onScreen_0(_S4);
    if(((values_0.own_0.w) > 0.5f))
    {
        o_0.position_0[i32(2)] = 0.0f;
    }
    return o_0;
}

fn kind_1() -> i32
{
    return i32(values_0.own_0.x + 0.5f);
}

fn dice_0( p_1 : vec2<f32>) -> f32
{
    return fract(sin(dot(p_1, vec2<f32>(12.989800453186035f, 78.233001708984375f))) * 43758.546875f);
}

fn over_0( c_2 : vec3<f32>,  with_0 : vec3<f32>,  alpha_0 : f32) -> vec3<f32>
{
    return mix(c_2, with_0, vec3<f32>(alpha_0));
}

fn hex_0( c_3 : u32) -> vec3<f32>
{
    return vec3<f32>((vec3<u32>((c_3 >> (u32(16))), (c_3 >> (u32(8))), c_3) & (vec3<u32>(u32(255))))) / vec3<f32>(255.0f);
}

fn band_0( x_0 : f32,  from_0 : f32,  to_0 : f32) -> f32
{
    var _S5 : f32 = max((fwidth((x_0))), 9.9999997473787516e-06f);
    var y_0 : f32 = fract(x_0);
    return mix(max(saturate((y_0 - from_0) / _S5 + 0.5f) - saturate((y_0 - to_0) / _S5 + 0.5f), 0.0f), to_0 - from_0, saturate(_S5 * 2.0f - 0.60000002384185791f));
}

fn floorOf_0( st_0 : vec2<f32>) -> vec3<f32>
{
    var q_0 : vec2<f32> = st_0 * vec2<f32>(4.0f);
    var fine_0 : f32 = 1.0f - saturate(length((fwidth((st_0)))) * 170.0f - 0.40000000596046448f);
    var c_4 : vec3<f32> = vec3<f32>(((240.0f + 9.0f * dice_0(((((floor(q_0))) % ((vec2<f32>(vec2<i32>(i32(4))))))) + vec2<f32>(64.0f))) / 255.0f));
    var speck_0 : f32 = dice_0(floor(st_0 * vec2<f32>(170.0f)));
    var _S6 : f32;
    if((speck_0 > 0.99000000953674316f))
    {
        _S6 = 1.0f;
    }
    else
    {
        _S6 = 0.34999999403953552f;
    }
    return over_0(over_0(c_4, vec3<f32>(_S6), step(0.97500002384185791f, speck_0) * 0.090000003576278687f * fine_0), hex_0(u32(7631990)), 0.2800000011920929f * max(band_0(q_0.x, 0.0f, 0.015625f), band_0(q_0.y, 0.0f, 0.015625f)));
}

fn span_0( x_1 : f32,  from_1 : f32,  to_1 : f32) -> f32
{
    var _S7 : f32 = max((fwidth((x_1))), 9.9999997473787516e-06f);
    return max(saturate((x_1 - from_1) / _S7 + 0.5f) - saturate((x_1 - to_1) / _S7 + 0.5f), 0.0f);
}

fn wallOf_0( st_1 : vec2<f32>) -> vec3<f32>
{
    var _S8 : vec3<f32> = hex_0(u32(2302756));
    var _S9 : f32 = st_1.y;
    return over_0(over_0(over_0(over_0(hex_0(u32(15921907)), _S8, 0.30000001192092896f * saturate(1.0f - _S9 / 0.25799998641014099f)), _S8, 0.2199999988079071f * saturate((_S9 - 0.86299997568130493f) / 0.13699999451637268f)), hex_0(u32(5592408)), 0.34999999403953552f * band_0(st_1.x, 0.0f, 0.015625f)), hex_0(u32(7763578)), span_0(_S9, -1.0f, 0.035000000149011612f));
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
    var _S10 : vec2<f32> = max(abs(fract(st_5) - vec2<f32>(0.5f)) - vec2<f32>(0.375f, 0.029999999329447746f), vec2<f32>(vec2<i32>(i32(0))));
    var _S11 : f32 = - dot(_S10, _S10);
    return mix(linear_0(hex_0(u32(16775920))) * vec3<f32>((0.60000002384185791f * exp(_S11 * 900.0f) + 0.25f * exp(_S11 * 220.0f))), linear_0(hex_0(u32(16776696))), vec3<f32>(lampAt_0(st_5)));
}

fn frontOf_0( st_6 : vec2<f32>,  isRoom_0 : bool) -> vec3<f32>
{
    var _S12 : f32 = st_6.y;
    var c_5 : vec3<f32> = over_0(hex_0(u32(15658736)), hex_0(u32(5526615)), span_0(_S12, -1.0f, 0.05000000074505806f));
    var glass_0 : f32 = span_0(_S12, 0.05000000074505806f, 0.72000002861022949f);
    var c_6 : vec3<f32>;
    if(!isRoom_0)
    {
        var k_0 : f32 = saturate((_S12 - 0.05000000074505806f) / 0.67000001668930054f);
        var _S13 : f32 = st_6.x;
        c_6 = over_0(over_0(over_0(c_5, mix(hex_0(u32(11712188)), hex_0(u32(14803943)), vec3<f32>(k_0)), glass_0), vec3<f32>(vec3<i32>(i32(1))), 0.2800000011920929f * glass_0 * span_0(fract(_S13) - mix(0.15600000321865082f, 0.50800001621246338f, k_0), 0.0f, 0.27300000190734863f)), hex_0(u32(3487805)), max(glass_0 * band_0(_S13, 0.0f, 0.030999999493360519f), span_0(_S12, 0.72000002861022949f, 0.75f)));
    }
    else
    {
        var _S14 : f32 = span_0(_S12, 0.05000000074505806f, 0.75f);
        var _S15 : f32 = st_6.x;
        c_6 = over_0(over_0(c_5, hex_0(u32(14408670)), _S14 * band_0(_S15, 0.023000000044703484f, 0.97699999809265137f)), hex_0(u32(5592408)), 0.34999999403953552f * _S14 * band_0(_S15, 0.0f, 0.0078125f));
    }
    return over_0(over_0(over_0(c_6, hex_0(u32(8158336)), span_0(_S12, 0.75f, 0.87999999523162842f)), vec3<f32>(vec3<i32>(i32(1))), 0.75f * span_0(_S12, 0.81000000238418579f, 0.81800001859664917f)), hex_0(u32(2302756)), 0.2800000011920929f * saturate(1.0f - _S12 / 0.15999999642372131f));
}

fn windowOf_0( st_7 : vec2<f32>,  isRoom_1 : bool) -> vec3<f32>
{
    var _S16 : f32 = st_7.y;
    var c_7 : vec3<f32> = mix(linear_0(hex_0(u32(6447718))), linear_0(hex_0(u32(3487032))), vec3<f32>(saturate((_S16 - 0.05000000074505806f) / 0.67000001668930054f)));
    var _S17 : f32;
    if(isRoom_1)
    {
        _S17 = 0.0f;
    }
    else
    {
        _S17 = span_0(_S16, 0.05000000074505806f, 0.72000002861022949f) * band_0(st_7.x, 0.030999999493360519f, 1.0f);
    }
    return mix(c_7 * vec3<f32>(_S17), linear_0(hex_0(u32(2763306))), vec3<f32>(span_0(_S16, 0.75f, 0.87999999523162842f)));
}

fn least_0() -> f32
{
    return max(0.60000002384185791f, 1.25f / light_0.tops_0.z);
}

fn isInside_0() -> bool
{
    return ((values_0.heights_0.w) > 0.5f);
}

fn isCut_0() -> bool
{
    var _S18 : bool;
    if(!isInside_0())
    {
        var _S19 : i32 = kind_1();
        if((_S19 <= i32(6)))
        {
            _S18 = true;
        }
        else
        {
            _S18 = _S19 == i32(10);
        }
    }
    else
    {
        _S18 = false;
    }
    return _S18;
}

fn eye_1() -> vec3<f32>
{
    return vec3<f32>(place_0.eye_0.x, place_0.eye_0.z, - place_0.eye_0.y);
}

fn isAway_0( at_3 : vec3<f32>,  height_2 : f32) -> bool
{
    if(!isCut_0())
    {
        return false;
    }
    if((height_2 > (values_0.heights_0.x)))
    {
        return true;
    }
    var q_2 : vec2<f32> = (at_3.xz - values_0.frame_0.xy) * values_0.frame_0.zw;
    var _S20 : bool;
    if((all(((q_2 > vec2<f32>(0.0f))))))
    {
        _S20 = (all(((q_2 < vec2<f32>(1.0f)))));
    }
    else
    {
        _S20 = false;
    }
    if(_S20)
    {
        var c_8 : vec2<f32> = (textureSampleLevel((laid_0), (slanted_0), (q_2), (0.0f))).xy;
        if(((c_8.y) < 0.0f))
        {
            _S20 = (height_2 > (c_8.x));
        }
        else
        {
            _S20 = false;
        }
        if(_S20)
        {
            return true;
        }
    }
    if(((values_0.sight_0.w) > 0.0f))
    {
        _S20 = (height_2 > (values_0.heights_0.y));
    }
    else
    {
        _S20 = false;
    }
    if(_S20)
    {
        var r_0 : vec3<f32> = eye_1() - values_0.sight_0.xyz;
        var way_0 : vec3<f32> = at_3 - values_0.sight_0.xyz;
        var l_0 : f32 = length(r_0);
        var d_0 : vec3<f32> = r_0 / vec3<f32>(max(l_0, 0.0010000000474974513f));
        var s_1 : f32 = dot(way_0, d_0);
        if((s_1 > 0.0f))
        {
            _S20 = (s_1 < l_0);
        }
        else
        {
            _S20 = false;
        }
        if(_S20)
        {
            _S20 = ((length(way_0 - d_0 * vec3<f32>(s_1))) < (values_0.sight_0.w));
        }
        else
        {
            _S20 = false;
        }
        if(_S20)
        {
            return true;
        }
    }
    return false;
}

fn hazeAt_0( at_4 : vec3<f32>) -> f32
{
    var _S21 : f32;
    if(isInside_0())
    {
        _S21 = smoothstep(16.0f, 110.0f, length(eye_1() - at_4));
    }
    else
    {
        _S21 = 0.0f;
    }
    return _S21;
}

fn shown_0( c_9 : vec3<f32>) -> vec3<f32>
{
    return mix(c_9 * vec3<f32>(12.920000076293945f), vec3<f32>(1.0549999475479126f) * pow(max(c_9, vec3<f32>(9.9999997473787516e-05f)), vec3<f32>(0.4166666567325592f)) - vec3<f32>(0.054999999701976776f), step(vec3<f32>(0.0031308000907301903f), c_9));
}

fn finished_0( at_5 : vec3<f32>,  colour_2 : vec3<f32>,  alpha_1 : f32) -> vec4<f32>
{
    return vec4<f32>(shown_0(mix(colour_2, values_0.fog_0.xyz, vec3<f32>(hazeAt_0(at_5)))) * vec3<f32>(alpha_1), alpha_1);
}

fn isDark_0() -> bool
{
    return ((values_0.fog_0.w) > 0.5f);
}

fn lit_0( n_0 : vec3<f32>) -> vec3<f32>
{
    var _S22 : bool = isInside_0();
    var _S23 : i32;
    if(_S22)
    {
        if(isDark_0())
        {
            _S23 = i32(7631988);
        }
        else
        {
            _S23 = i32(14606046);
        }
    }
    else
    {
        _S23 = i32(9408399);
    }
    var ground_1 : vec3<f32> = linear_0(hex_0(u32(_S23)));
    var k_1 : f32;
    if(_S22)
    {
        k_1 = 0.73000001907348633f;
    }
    else
    {
        k_1 = 0.69999998807907104f;
    }
    var sun_1 : f32;
    if(_S22)
    {
        sun_1 = 0.17499999701976776f;
    }
    else
    {
        sun_1 = 0.44499999284744263f;
    }
    return mix(ground_1 * vec3<f32>(k_1), vec3<f32>(k_1), vec3<f32>((n_0.y * 0.5f + 0.5f))) + vec3<f32>((sun_1 * max(0.0f, dot(n_0, vec3<f32>(-0.38400000333786011f, 0.76800000667572021f, 0.51200002431869507f)))));
}

struct pixelOutput_0
{
    @location(0) output_0 : vec4<f32>,
};

struct pixelInput_0
{
    @location(0) at_6 : vec3<f32>,
    @location(1) normal_2 : vec4<f32>,
    @location(2) colour_3 : vec4<f32>,
    @location(3) uv_2 : vec2<f32>,
    @location(4) height_3 : f32,
};

@fragment
fn viewerFragment( _S24 : pixelInput_0, @builtin(position) position_1 : vec4<f32>) -> pixelOutput_0
{
    var k_2 : i32 = kind_1();
    var _S25 : vec3<f32> = vec3<f32>(vec3<i32>(i32(1)));
    var _S26 : vec3<f32> = vec3<f32>(vec3<i32>(i32(0)));
    var _S27 : bool;
    var made_0 : vec3<f32>;
    var glow_0 : vec3<f32>;
    if(k_2 == i32(1))
    {
        made_0 = floorOf_0(_S24.uv_2);
        glow_0 = _S26;
    }
    else
    {
        if(k_2 == i32(2))
        {
            made_0 = wallOf_0(_S24.uv_2);
            glow_0 = _S26;
        }
        else
        {
            if(k_2 == i32(3))
            {
                made_0 = bedOf_0(_S24.uv_2);
                glow_0 = _S26;
            }
            else
            {
                if(k_2 == i32(4))
                {
                    var _S28 : vec3<f32> = lampOf_0(_S24.uv_2) * vec3<f32>(1.1000000238418579f);
                    made_0 = ceilingOf_0(_S24.uv_2);
                    glow_0 = _S28;
                }
                else
                {
                    if(k_2 == i32(5))
                    {
                        _S27 = true;
                    }
                    else
                    {
                        _S27 = k_2 == i32(6);
                    }
                    if(_S27)
                    {
                        var _S29 : bool = k_2 == i32(6);
                        var _S30 : vec3<f32> = windowOf_0(_S24.uv_2, _S29) * vec3<f32>(0.89999997615814209f);
                        made_0 = frontOf_0(_S24.uv_2, _S29);
                        glow_0 = _S30;
                    }
                    else
                    {
                        made_0 = _S25;
                        glow_0 = _S26;
                    }
                }
            }
        }
    }
    var _S31 : f32 = _S24.uv_2.y;
    var once_0 : f32 = length(vec2<f32>(dpdx(_S31), dpdy(_S31))) * least_0() * light_0.tops_0.z;
    if(isAway_0(_S24.at_6, _S24.height_3))
    {
        _S27 = true;
    }
    else
    {
        if(k_2 == i32(0))
        {
            _S27 = ((_S24.colour_3.w) < 0.5f);
        }
        else
        {
            _S27 = false;
        }
        if(_S27)
        {
            _S27 = (once_0 > 1.0f);
        }
        else
        {
            _S27 = false;
        }
    }
    if(_S27)
    {
        discard;
    }
    var n_1 : vec3<f32> = normalize(_S24.normal_2.xyz);
    var isBack_0 : bool = ((dot(n_1, eye_1() - _S24.at_6)) < 0.0f);
    if(k_2 == i32(4))
    {
        _S27 = isBack_0;
    }
    else
    {
        _S27 = false;
    }
    if(_S27)
    {
        _S27 = true;
    }
    else
    {
        if(k_2 == i32(8))
        {
            _S27 = !isBack_0;
        }
        else
        {
            _S27 = false;
        }
    }
    if(_S27)
    {
        discard;
    }
    if(k_2 == i32(7))
    {
        _S27 = true;
    }
    else
    {
        _S27 = k_2 == i32(8);
    }
    if(_S27)
    {
        _S27 = true;
    }
    else
    {
        if(k_2 == i32(9))
        {
            _S27 = isInside_0();
        }
        else
        {
            _S27 = false;
        }
    }
    if(_S27)
    {
        var _S32 : pixelOutput_0 = pixelOutput_0( finished_0(_S24.at_6, _S24.colour_3.xyz, 1.0f) );
        return _S32;
    }
    var light_1 : vec3<f32>;
    if(isBack_0)
    {
        light_1 = (vec3<f32>(0) - n_1);
    }
    else
    {
        light_1 = n_1;
    }
    var light_2 : vec3<f32> = lit_0(light_1);
    if(((values_0.own_0.y) > 0.0f))
    {
        light_1 = min(light_2 + vec3<f32>(values_0.own_0.y), _S25);
    }
    else
    {
        light_1 = light_2;
    }
    var c_10 : vec3<f32> = _S24.colour_3.xyz * light_1;
    if((k_2 > i32(0)))
    {
        _S27 = (k_2 <= i32(6));
    }
    else
    {
        _S27 = false;
    }
    var c_11 : vec3<f32>;
    if(_S27)
    {
        c_11 = c_10 * linear_0(made_0) + glow_0;
    }
    else
    {
        c_11 = c_10;
    }
    if(isBack_0)
    {
        _S27 = ((_S24.normal_2.w) > 0.5f);
    }
    else
    {
        _S27 = false;
    }
    if(_S27)
    {
        _S27 = !isInside_0();
    }
    else
    {
        _S27 = false;
    }
    if(_S27)
    {
        var _S33 : i32;
        if(isDark_0())
        {
            _S33 = i32(526344);
        }
        else
        {
            _S33 = i32(5592405);
        }
        c_11 = linear_0(hex_0(u32(_S33)));
    }
    var _S34 : pixelOutput_0 = pixelOutput_0( finished_0(_S24.at_6, c_11, 1.0f) );
    return _S34;
}

struct pixelOutput_1
{
    @location(0) output_1 : vec4<f32>,
};

struct pixelInput_1
{
    @location(0) at_7 : vec3<f32>,
    @location(1) normal_3 : vec4<f32>,
    @location(2) colour_4 : vec4<f32>,
    @location(3) uv_3 : vec2<f32>,
    @location(4) height_4 : f32,
};

@fragment
fn paneFragment( _S35 : pixelInput_1, @builtin(position) position_2 : vec4<f32>) -> pixelOutput_1
{
    if(isAway_0(_S35.at_7, _S35.height_4))
    {
        discard;
    }
    var alpha_2 : f32 = _S35.colour_4.w * values_0.own_0.z;
    if((kind_1()) == i32(12))
    {
        var _S36 : pixelOutput_1 = pixelOutput_1( finished_0(_S35.at_7, _S35.colour_4.xyz, alpha_2) );
        return _S36;
    }
    var n_2 : vec3<f32> = normalize(_S35.normal_3.xyz);
    var isBack_1 : bool = ((dot(n_2, eye_1() - _S35.at_7)) < 0.0f);
    var _S37 : bool;
    if(isBack_1)
    {
        _S37 = isInside_0();
    }
    else
    {
        _S37 = false;
    }
    if(_S37)
    {
        discard;
    }
    var _S38 : vec3<f32> = _S35.colour_4.xyz;
    var _S39 : vec3<f32>;
    if(isBack_1)
    {
        _S39 = (vec3<f32>(0) - n_2);
    }
    else
    {
        _S39 = n_2;
    }
    var _S40 : pixelOutput_1 = pixelOutput_1( finished_0(_S35.at_7, _S38 * lit_0(_S39), alpha_2) );
    return _S40;
}

struct pixelOutput_2
{
    @location(0) output_2 : vec4<f32>,
};

struct pixelInput_2
{
    @location(0) at_8 : vec3<f32>,
    @location(1) normal_4 : vec4<f32>,
    @location(2) colour_5 : vec4<f32>,
    @location(3) uv_4 : vec2<f32>,
    @location(4) height_5 : f32,
};

@fragment
fn trainFragment( _S41 : pixelInput_2, @builtin(position) position_3 : vec4<f32>) -> pixelOutput_2
{
    var _S42 : bool = isInside_0();
    var _S43 : bool;
    if(!_S42)
    {
        _S43 = ((_S41.height_5) > (values_0.heights_0.x));
    }
    else
    {
        _S43 = false;
    }
    if(_S43)
    {
        discard;
    }
    var toEye_0 : vec3<f32> = eye_1() - _S41.at_8;
    var facing_0 : f32 = dot(normalize(_S41.normal_4.xyz), normalize(toEye_0));
    var _S44 : f32 = 1.0f - abs(facing_0);
    var rim_0 : f32 = _S44 * _S44;
    var h_0 : f32 = _S41.at_8.y - _S41.height_5 + 1.0f;
    var clock_0 : f32 = values_0.heights_0.z;
    var strength_0 : f32 = values_0.own_0.z;
    var scan_0 : f32 = 0.60000002384185791f + 0.40000000596046448f * sin(h_0 * 10.0f - clock_0 * 2.5999999046325684f);
    var sweep_0 : f32 = smoothstep(0.92000001668930054f, 1.0f, fract(h_0 * 0.2199999988079071f - clock_0 * 0.34999999403953552f));
    var alpha_3 : f32;
    var c_12 : vec3<f32>;
    if(((_S41.normal_4.w) > 0.5f))
    {
        var _S45 : f32 = 0.85000002384185791f * _S41.colour_5.w;
        if((facing_0 > 0.0f))
        {
            alpha_3 = 1.0f;
        }
        else
        {
            alpha_3 = 0.2800000011920929f;
        }
        var _S46 : f32 = saturate(_S45 * alpha_3 * strength_0);
        c_12 = _S41.colour_5.xyz;
        alpha_3 = _S46;
    }
    else
    {
        var _S47 : f32 = strength_0 * _S41.colour_5.w;
        if(isDark_0())
        {
            alpha_3 = 0.079999998211860657f;
        }
        else
        {
            alpha_3 = 0.25999999046325684f;
        }
        var _S48 : f32 = 0.69999998807907104f * rim_0;
        var _S49 : f32 = saturate(_S47 * ((alpha_3 + _S48) * scan_0 + 0.34999999403953552f * sweep_0));
        c_12 = _S41.colour_5.xyz * vec3<f32>((0.75f + _S48)) + vec3<f32>((sweep_0 * 0.34999999403953552f));
        alpha_3 = _S49;
    }
    if(_S42)
    {
        alpha_3 = alpha_3 * (1.0f - smoothstep(16.0f, 110.0f, length(toEye_0)));
    }
    var _S50 : vec3<f32> = shown_0(saturate(c_12)) * vec3<f32>(alpha_3);
    if(isDark_0())
    {
        alpha_3 = 0.0f;
    }
    var _S51 : pixelOutput_2 = pixelOutput_2( vec4<f32>(_S50, alpha_3) );
    return _S51;
}

fn across_0( p_2 : vec4<f32>,  way_1 : vec4<f32>) -> vec2<f32>
{
    var t_0 : vec2<f32> = (way_1.xy * vec2<f32>(p_2.w) - p_2.xy * vec2<f32>(way_1.w)) / light_0.kind_0.zw;
    var l_1 : f32 = length(t_0);
    var _S52 : vec2<f32>;
    if((l_1 > 9.99999971718068537e-10f))
    {
        _S52 = vec2<f32>(- t_0.y, t_0.x) / vec2<f32>(l_1);
    }
    else
    {
        _S52 = vec2<f32>(0.0f, 1.0f);
    }
    return _S52;
}

fn apart_0( p_3 : vec4<f32>,  side_0 : vec4<f32>,  across_1 : vec2<f32>) -> f32
{
    var _S53 : f32 = p_3.w;
    return abs(dot((side_0.xy * vec2<f32>(_S53) - p_3.xy * vec2<f32>(side_0.w)) / light_0.kind_0.zw, across_1)) / max(_S53 * _S53, 9.9999997473787516e-05f);
}

fn goesOver_0( wide_0 : f32) -> f32
{
    return 1.0f - smoothstep(1.0f, 1.5f, wide_0);
}

struct Line_0
{
    @builtin(position) position_4 : vec4<f32>,
    @location(0) at_9 : vec3<f32>,
    @location(1) height_6 : f32,
    @location(2) colour_6 : vec4<f32>,
    @location(3) aside_0 : vec3<f32>,
    @location(4) face_0 : vec4<f32>,
};

struct vertexInput_1
{
    @location(0) corner_0 : vec2<f32>,
    @location(1) a_0 : vec3<f32>,
    @location(2) colour_7 : vec4<f32>,
    @location(3) wide_1 : f32,
    @location(4) heightA_0 : f32,
    @location(5) b_0 : vec3<f32>,
    @location(6) heightB_0 : f32,
    @location(7) high_0 : f32,
    @location(8) face_1 : vec4<f32>,
};

@vertex
fn lineVertex( _S54 : vertexInput_1) -> Line_0
{
    var a_1 : vec3<f32> = turned_0(_S54.a_0 * values_0.size_0.xyz);
    var b_1 : vec3<f32> = turned_0(_S54.b_0 * values_0.size_0.xyz);
    var way_2 : vec3<f32> = b_1 - a_1;
    var o_1 : Line_0;
    var _S55 : bool = ((_S54.corner_0.x) < 0.5f);
    var _S56 : vec3<f32>;
    if(_S55)
    {
        _S56 = a_1;
    }
    else
    {
        _S56 = b_1;
    }
    o_1.at_9 = _S56 + values_0.at_0.xyz;
    var wide_2 : f32;
    if(_S55)
    {
        wide_2 = _S54.heightA_0;
    }
    else
    {
        wide_2 = _S54.heightB_0;
    }
    o_1.height_6 = wide_2;
    var _S57 : f32 = least_0();
    var _S58 : vec3<f32> = eye_1();
    var _S59 : vec4<f32> = onScreen_0(o_1.at_9 + (_S58 - o_1.at_9) * vec3<f32>((0.0012000000569969416f + 2.0f * _S57 * light_0.kind_0.w / length(vec3<f32>(place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(2)])))));
    var p_4 : vec4<f32> = _S59;
    var _S60 : f32 = way_2.x;
    var _S61 : f32 = way_2.z;
    var _S62 : f32 = - _S61;
    var n_3 : vec2<f32> = across_0(_S59, (((vec4<f32>(_S60, _S62, way_2.y, 0.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)])))));
    var alpha_4 : f32;
    if(((_S54.wide_1) > 0.0f))
    {
        var side_1 : vec2<f32> = vec2<f32>(_S61, - _S60) / vec2<f32>(max(length(way_2.xz), 0.0010000000474974513f)) * vec2<f32>(_S54.wide_1);
        var is_0 : f32 = apart_0(p_4, (((vec4<f32>(side_1.x, - side_1.y, 0.0f, 0.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)])))), n_3);
        var alpha_5 : f32 = sqrt(saturate(is_0 / _S57));
        if(isInside_0())
        {
            wide_2 = alpha_5 * (1.0f - smoothstep(1.0f, 2.0f, is_0 / _S57));
        }
        else
        {
            wide_2 = alpha_5;
        }
        var _S63 : f32 = wide_2;
        wide_2 = max(_S57, is_0);
        alpha_4 = _S63;
    }
    else
    {
        wide_2 = _S57;
        alpha_4 = 1.0f;
    }
    o_1.face_0 = vec4<f32>(0.0f, 0.0f, 0.0f, 100.0f * p_4.w);
    if((_S54.high_0) != 0.0f)
    {
        var n3_0 : vec3<f32> = normalize(vec3<f32>(_S62, 0.0f, _S60) + vec3<f32>(0.0f, 9.99999997475242708e-07f, 0.0f));
        var isLeft_0 : bool = ((dot(n3_0, _S58 - o_1.at_9)) < 0.0f);
        var is_1 : f32 = apart_0(p_4, (((vec4<f32>(0.0f, 0.0f, _S54.high_0, 0.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)])))), n_3) / _S57;
        var _S64 : bool;
        if(isLeft_0)
        {
            _S64 = ((_S54.high_0) < 0.0f);
        }
        else
        {
            _S64 = false;
        }
        if(!_S64)
        {
            var _S65 : vec3<f32> = linear_0(_S54.face_1.xyz);
            if(isLeft_0)
            {
                _S56 = (vec3<f32>(0) - n3_0);
            }
            else
            {
                _S56 = n3_0;
            }
            o_1.face_0 = vec4<f32>(_S65 * lit_0(_S56), is_1 * p_4.w);
            p_4 = p_4 + (((vec4<f32>(0.0f, 0.0f, - abs(_S54.high_0) / 2.0f * goesOver_0(is_1), 0.0f)) * (mat4x4<f32>(place_0.clip_0.data_0[i32(0)][i32(0)], place_0.clip_0.data_0[i32(1)][i32(0)], place_0.clip_0.data_0[i32(2)][i32(0)], place_0.clip_0.data_0[i32(3)][i32(0)], place_0.clip_0.data_0[i32(0)][i32(1)], place_0.clip_0.data_0[i32(1)][i32(1)], place_0.clip_0.data_0[i32(2)][i32(1)], place_0.clip_0.data_0[i32(3)][i32(1)], place_0.clip_0.data_0[i32(0)][i32(2)], place_0.clip_0.data_0[i32(1)][i32(2)], place_0.clip_0.data_0[i32(2)][i32(2)], place_0.clip_0.data_0[i32(3)][i32(2)], place_0.clip_0.data_0[i32(0)][i32(3)], place_0.clip_0.data_0[i32(1)][i32(3)], place_0.clip_0.data_0[i32(2)][i32(3)], place_0.clip_0.data_0[i32(3)][i32(3)]))));
        }
    }
    var pixels_0 : f32 = light_0.tops_0.z;
    var half_0 : f32 = wide_2 * pixels_0 / 2.0f;
    var out_0 : f32 = _S54.corner_0.y * (half_0 + 0.5f);
    var _S66 : vec2<f32> = p_4.xy + n_3 * vec2<f32>(out_0) / vec2<f32>(pixels_0) * light_0.kind_0.zw * vec2<f32>(p_4.w);
    p_4.x = _S66.x;
    p_4.y = _S66.y;
    o_1.position_4 = p_4;
    o_1.colour_6 = vec4<f32>(linear_0(_S54.colour_7.xyz), _S54.colour_7.w * alpha_4);
    o_1.aside_0 = vec3<f32>(out_0 * p_4.w, p_4.w, half_0);
    return o_1;
}

struct pixelOutput_3
{
    @location(0) output_3 : vec4<f32>,
};

struct pixelInput_3
{
    @location(0) at_10 : vec3<f32>,
    @location(1) height_7 : f32,
    @location(2) colour_8 : vec4<f32>,
    @location(3) aside_1 : vec3<f32>,
    @location(4) face_2 : vec4<f32>,
};

@fragment
fn lineFragment( _S67 : pixelInput_3, @builtin(position) position_5 : vec4<f32>) -> pixelOutput_3
{
    if(isAway_0(_S67.at_10, _S67.height_7))
    {
        discard;
    }
    var _S68 : f32 = _S67.aside_1.y;
    var edge_0 : f32 = saturate(_S67.aside_1.z + 0.5f - abs(_S67.aside_1.x / _S68));
    var c_13 : vec4<f32> = finished_0(_S67.at_10, _S67.colour_8.xyz, _S67.colour_8.w * values_0.own_0.z * edge_0);
    var wide_3 : f32 = _S67.face_2.w / _S68;
    var _S69 : pixelOutput_3 = pixelOutput_3( c_13 + finished_0(_S67.at_10, _S67.face_2.xyz, goesOver_0(wide_3) * sqrt(saturate(wide_3)) * values_0.own_0.z * edge_0) * vec4<f32>((1.0f - c_13.w)) );
    return _S69;
}

