import simd

enum VehicleShader {
    /// A part of a vehicle: four rings of six points along it. x: which ring, y: across −1…1, z: up 0…1.
    static let shape: (points: [SIMD4<Float>], triangles: [UInt16]) = {
        let ring: [(Float, Float)] = [(-1, 0.06), (-1, 0.82), (-0.8, 1), (0.8, 1), (1, 0.82), (1, 0.06)], n = UInt16(ring.count)
        let points = (0..<4).flatMap { r in ring.map { SIMD4(Float(r), $0.0, $0.1, 0) } }
        var t: [UInt16] = []
        for r in 0..<UInt16(3) { for k in 0..<n - 1 {
            let a = r * n + k, b = a + 1, c = a + n, d = c + 1
            t += [a, b, c, b, d, c]
        } }
        for k in 1..<n - 1 { t += [0, k + 1, k]; t += [3 * n, 3 * n + k, 3 * n + k + 1] }
        return (points, t)
    }()

    /// `Moving` in the shader.
    struct Moving {
        /// How far between the two moments; how strongly all of them are seen; how much of the world is there, 0…1.
        var share: Float = 0, strength: Float = 1, blend: Float = 0
        /// Points something of one metre is wide, one metre away; points a vehicle is wide at least.
        var focal: Float = 0, least: Float = 5
        /// Points a dot, a badge is drawn at, of its size.
        var scale: Float = 1
        /// The screen, points.
        var size = SIMD2<Float>()
    }

    /// `Words` in the shader: a dot, a badge or a sign over a vehicle.
    struct Words {
        /// Metres round the origin at both moments.
        var at: SIMD4<Float>
        /// Above the origin's height at both moments; the vehicle's height, half its width.
        var up: SIMD4<Float>
        /// In the atlas: corner and size, 0…1.
        var uv: SIMD4<Float>
        /// Points: width, height, how far its middle is over the vehicle; 1: it lies on the place itself.
        var box: SIMD4<Float>
        /// At both moments.
        var alpha: SIMD4<Float>
    }

    static let source = """
    struct Car { float4 rear, front, ups, body, colour, more; };
    struct Moving { float share, strength, blend, focal, least, scale; float2 size; };

    struct Lie { float3 rear, front; float2 dir, side; float len, arm, tall, wide, points; };

    /// Where a part lies now, and how large it is drawn: true to size, but never too thin to see.
    inline Lie lieOf(constant World& w, constant Place& place, constant Moving& m, Car c) {
        Lie o;
        float2 r = mix(c.rear.xy, c.rear.zw, m.share), f = mix(c.front.xy, c.front.zw, m.share), up = mix(c.ups.xy, c.ups.zw, m.share);
        o.rear = place.at(float3(r, up.x + 0.15));
        o.front = place.at(float3(f, up.y + 0.15));
        float2 d = o.front.xy - o.rear.xy;
        o.len = max(length(d), 0.01);
        o.dir = d / o.len;
        o.side = float2(o.dir.y, -o.dir.x);
        o.points = m.focal / max(length((o.rear + o.front) / 2), 1.0);
        o.wide = max(1.0, m.least / (2 * c.body.x * o.points));
        o.arm = c.body.x * o.wide;
        o.tall = c.body.y * min(o.wide, 2.0);
        return o;
    }

    struct Out {
        float4 at [[position]];
        float3 p;
        float3 line [[flat]];
        /// Metres along it, how high 0…1, across −1…1.
        float along, high, across;
        float len [[flat]], alpha [[flat]], wide [[flat]];
        /// How much of the roof has the line's colour: 1, all of it; 0, a stripe.
        float full [[flat]];
        float2 nose [[flat]];
    };

    vertex Out vehicleVertex(uint i [[vertex_id]], uint n [[instance_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                             device const Car* cars [[buffer(3)]], constant Moving& m [[buffer(4)]], device const float4* shape [[buffer(5)]]) {
        Car c = cars[n];
        Lie l = lieOf(w, place, m, c);
        float4 s = shape[i];
        float noses[4] = {0, min(c.body.z, l.len * 0.3), l.len - min(c.body.w, l.len * 0.3), l.len};
        // A cab is narrower and lower at its very end.
        float cab = s.x < 0.5 ? step(1.0, c.body.z) : s.x > 2.5 ? step(1.0, c.body.w) : 0, isEnd = s.x < 0.5 || s.x > 2.5 ? 1 : 0;
        float narrow = 1 - isEnd * mix(0.04, 0.26, cab), low = 1 - isEnd * mix(0.02, 0.2, cab) * smoothstep(0.5, 0.8, s.z);
        Out o;
        o.along = noses[uint(s.x)];
        o.high = s.z;
        o.across = s.y;
        o.p = mix(l.rear, l.front, o.along / l.len) + float3(l.side * s.y * l.arm * narrow, s.z * low * l.tall * place.rise);
        // (as the tracks are, and a hair before them: the world may still be flat)
        o.at = forward(clipOf(w, o.p), o.p, c.more.y);
        o.at.z *= 1.0005;
        o.line = c.colour.rgb;
        o.len = l.len;
        o.wide = l.wide;
        // (up close a stripe says which line it is; where a train is a few points wide, and for the chosen one, it is the whole roof)
        o.full = max(c.more.z, 1 - smoothstep(1.15, 1.75, l.points));
        o.nose = c.body.zw;
        o.alpha = mix(c.colour.a, c.more.x, saturate(m.share)) * m.strength;
        return o;
    }

    inline float3 vehicleColour(Out in, constant World& w) {
        float3 up = float3(1, 1, 1 / max(w.rise, 0.05)), n = normalize(cross(dfdx(in.p) * up, dfdy(in.p) * up));
        n = dot(n, in.p * up) > 0 ? -n : n;
        float light = 0.5 + 0.5 * dot(n, w.sun.xyz), isRoof = smoothstep(0.45, 0.75, n.z), fine = fwidth(in.high);
        // The line's colour lies on the roof and in a band along the side; the rest is the map's neutral.
        float3 neutral = w.dark > 0 ? float3(0.56, 0.57, 0.58) : float3(0.97), pane = w.dark > 0 ? float3(0.10, 0.11, 0.12) : float3(0.27, 0.30, 0.33);
        float band = smoothstep(0.18 - fine, 0.18, in.high) * (1 - smoothstep(0.36, 0.36 + fine, in.high));
        float3 side = mix(neutral, in.line, band);
        float window = smoothstep(0.46 - fine, 0.46, in.high) * (1 - smoothstep(0.78, 0.78 + fine, in.high));
        // (posts between the windows, gone before they are finer than the pixels)
        float at = in.along / 2.4, thin = fwidth(at), post = 1 - smoothstep(0.05, 0.05 + thin, abs(fract(at) - 0.5));
        bool isEnd = in.along < 0.05 || in.along > in.len - 0.05;
        window *= 1 - post * saturate(1.3 - thin * 3) * (isEnd ? 0 : 1);
        side = mix(side, pane, window * 0.92);
        // Far away, where it is drawn wider than it is, only the colour counts.
        side = mix(side, in.line * 0.86, smoothstep(1.3, 2.6, in.wide));
        float beside = fwidth(in.across), stripe = 1 - smoothstep(0.33 - beside / 2, 0.33 + beside / 2, abs(in.across));
        float3 plain = min(w.roof.rgb * (w.dark > 0 ? 1.35 : 1.0), 1.0), top = mix(plain, mix(in.line, float3(1), 0.08), max(stripe, in.full));
        float3 c = mix(side, top, isRoof);
        return hazed(w, min(c * (1 - w.sun.w * (1 - light)) / (1 - w.sun.w * (0.5 - 0.5 * w.sun.z)), 1.0), in.p);
    }
    fragment float4 vehicleFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) { return float4(vehicleColour(in, w), 1); }
    fragment float4 vehicleGlass(Out in [[stage_in]], constant World& w [[buffer(0)]]) { return float4(vehicleColour(in, w), 1) * in.alpha; }

    // On the flat map: seen from above, drawn into the map's own picture.

    struct Flat { float4 at [[position]]; float2 q; float3 line [[flat]]; float2 arm [[flat]]; float2 nose [[flat]]; float alpha [[flat]]; };

    vertex Flat flatVertex(uint i [[vertex_id]], uint n [[instance_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                           device const Car* cars [[buffer(3)]], constant Moving& m [[buffer(4)]]) {
        Car c = cars[n];
        Lie l = lieOf(w, place, m, c);
        // Points along and across from its middle, with room for its shadow.
        float2 arms = float2(l.len, l.arm * 2) * l.points / 2, corner = float2(i & 1 ? 1 : -1, i & 2 ? 1 : -1) * (arms + 3);
        Flat o;
        o.q = corner;
        o.at = clipOf(w, (l.rear + l.front) / 2 + float3((l.dir * corner.x + l.side * corner.y) / l.points, 0));
        // (over the map, and before all that is nearer than nothing)
        o.at.z = 0.5 * o.at.w;
        o.line = c.colour.rgb;
        o.arm = arms;
        o.nose = float2(step(1.0, c.body.z), step(1.0, c.body.w));
        o.alpha = mix(c.colour.a, c.more.x, saturate(m.share)) * m.strength * (1 - m.blend);
        return o;
    }

    inline float boxed(float2 q, float2 arms, float round) {
        float2 d = abs(q) - arms + round;
        return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - round;
    }

    fragment float4 flatFragment(Flat in [[stage_in]]) {
        float W = in.arm.y * 2, pixel = fwidth(in.q.x) + fwidth(in.q.y);
        float cab = in.q.x > 0 ? in.nose.y : in.nose.x, corner = min(W * mix(0.16, 0.38, cab), min(in.arm.x, in.arm.y));
        float d = boxed(in.q, in.arm, corner), body = saturate(0.5 - d / (pixel * 0.7));
        float3 c = in.line;
        // From near: its roof, and the windscreen of a cab.
        float inset = max(1.0, W * 0.2), roof = saturate(0.5 - boxed(in.q, in.arm - float2(inset + cab * W * 0.3, inset), W * 0.1) / (pixel * 0.7));
        c = mix(c, mix(c, float3(1), 0.12), roof * step(6.0, W));
        float x = in.arm.x - abs(in.q.x) - W * 0.2, screen = saturate(0.5 - boxed(float2(x - W * 0.1, in.q.y), float2(W * 0.1, W * 0.36), W * 0.05) / (pixel * 0.7));
        c = mix(c, float3(0.08), 0.45 * screen * cab * step(7.0, W));
        float shadow = 0.3 * exp(-max(boxed(in.q, in.arm, corner), 0.0) * 1.1) * (1 - body);
        return float4(c * body, body + shadow * (1 - body)) * in.alpha;
    }

    // What is written over them, always upright and at full sharpness.

    struct Words { float4 at, up, uv, box, alpha; };
    struct Sign { float4 at [[position]]; float2 uv; float alpha [[flat]]; };

    vertex Sign wordsVertex(uint i [[vertex_id]], uint n [[instance_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                            device const Words* words [[buffer(3)]], constant Moving& m [[buffer(4)]]) {
        Words s = words[n];
        float3 p = place.at(float3(mix(s.at.xy, s.at.zw, m.share), mix(s.up.x, s.up.y, m.share)));
        float points = m.focal / max(length(p), 1.0), wide = max(1.0, m.least / (2 * s.up.w * points)), isOn = s.box.w;
        p.z += s.up.z * min(wide, 2.0) * place.rise * (1 - isOn);
        float4 at = clipOf(w, p);
        // (over the roof where the vehicle stands up, over its edge where it lies flat)
        float over = isOn > 0 ? 0 : mix(s.up.w * wide * points, 2.0, saturate(place.rise * 2)) + s.box.z * m.scale;
        float2 corner = float2(i & 1, i >> 1), size = s.box.xy * m.scale, move = (corner - 0.5) * size * float2(1, -1) + float2(0, over);
        Sign o;
        o.at = float4(at.xy + move * 2 / m.size * at.w, 0.5 * at.w, at.w);
        if (at.w < 1) o.at = float4(0, 0, 0, 1);
        o.uv = s.uv.xy + corner * s.uv.zw;
        o.alpha = mix(s.alpha.x, s.alpha.y, saturate(m.share)) * m.strength;
        return o;
    }
    fragment float4 wordsFragment(Sign in [[stage_in]], texture2d<float> atlas [[texture(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        return atlas.sample(s, in.uv) * in.alpha;
    }
    """
}
