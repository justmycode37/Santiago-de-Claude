import simd

enum VehicleShader {
    /// A part of a vehicle, twice: near by with round shoulders and round ends, and simple for where it is a few points wide.
    /// Rings of points along it. x: which ring, 0…4 from the rear, 5…9 to the front; y: across −1…1; z: up 0…1; w: where the skin looks there, radians from the side up.
    static let shape: (points: [SIMD4<Float>], triangles: [UInt16], simple: Range<Int>) = {
        var points: [SIMD4<Float>] = [], t: [UInt16] = []
        func body(_ half: [(across: Float, up: Float, looks: Float)], _ rings: [Float]) {
            // (once up one side, over the roof and down the other)
            let ring = half + half.reversed().filter { $0.across > 0 }.map { (-$0.across, $0.up, .pi - $0.looks) }, n = UInt16(ring.count), first = UInt16(points.count)
            for r in rings { points += ring.map { SIMD4(r, $0.across, $0.up, $0.looks) } }
            for r in 0..<UInt16(rings.count - 1) { for k in 0..<n - 1 {
                let a = first + r * n + k, b = a + 1, c = a + n, d = c + 1
                t += [a, b, c, b, d, c]
            } }
            let last = first + UInt16(rings.count - 1) * n
            for k in 1..<n - 1 { t += [first, first + k + 1, first + k]; t += [last, last + k, last + k + 1] }
        }
        body([(1, 0.06, 0), (1, 0.79, 0.06), (0.965, 0.885, 0.5), (0.86, 0.955, 1), (0.64, 0.99, 1.4), (0, 1, .pi / 2)], (0..<10).map(Float.init))
        let near = t.count
        body([(1, 0.06, 0), (1, 0.82, 0.2), (0.8, 1, 1.3)], [0, 4, 5, 9])
        return (points, t, near..<t.count)
    }()
    static var near: Range<Int> { 0..<shape.simple.lowerBound }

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
        float3 p, n;
        float3 line [[flat]];
        /// Metres along it, how high 0…1, across −1…1.
        float along, high, across;
        float len [[flat]], alpha [[flat]], wide [[flat]];
        /// How much of the roof has the line's colour: 1, all of it; 0, a stripe.
        float full [[flat]];
        /// Of a bellows between two parts, 0…1; metres from the nearer end, of a cab's length: 0 at its tip, 1 and more behind it.
        float bellows, cab;
    };

    vertex Out vehicleVertex(uint i [[vertex_id]], uint n [[instance_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]],
                             device const Car* cars [[buffer(3)]], constant Moving& m [[buffer(4)]], device const float4* shape [[buffer(5)]]) {
        Car c = cars[n];
        Lie l = lieOf(w, place, m, c);
        float4 s = shape[i];
        // From an end on: how far along (of a cab's length, or metres), how wide and high of the whole, how much the skin looks ahead.
        const float4 cabs[5] = {float4(0, 0.72, 0.80, 0.92), float4(0.06, 0.83, 0.87, 0.75), float4(0.25, 0.93, 0.94, 0.42), float4(0.6, 0.985, 0.985, 0.17), float4(1, 1, 1, 0)};
        const float4 joints[5] = {float4(-0.2, 0.84, 0.91, 0), float4(0.06, 0.84, 0.91, 0), float4(0.06, 0.93, 0.955, 0.85), float4(0.18, 0.985, 0.99, 0.45), float4(0.45, 1, 1, 0)};
        uint ring = uint(s.x);
        bool isFront = ring > 4, isCab = (isFront ? c.body.w : c.body.z) > 1;
        uint k = isFront ? 9 - ring : ring;
        float4 e = isCab ? cabs[k] : joints[k];
        float nose = isCab ? min(0.55 * c.body.y, l.len * 0.3) : min(1.0, l.len * 0.3), in = e.x * nose;
        // (a cab's screen leans back)
        if (isCab) in += 0.3 * nose * (1 - e.x) * smoothstep(0.4, 1.0, s.z);
        Out o;
        o.along = isFront ? l.len - in : in;
        o.cab = isCab ? in / nose : 2;
        o.bellows = !isCab && k < 2 ? 1 : 0;
        o.high = s.z;
        o.across = s.y;
        o.p = mix(l.rear, l.front, o.along / l.len) + float3(l.side * s.y * l.arm * e.y, s.z * e.z * l.tall * place.rise);
        float3 ahead = float3(l.dir, 0);
        o.n = float3(l.side * cos(s.w), sin(s.w)) * sqrt(1 - e.w * e.w) + ahead * (isFront ? e.w : -e.w);
        // (as the tracks are, and a hair before them: the world may still be flat)
        o.at = forward(clipOf(w, o.p), o.p, c.more.y + c.more.w);
        o.at.z *= 1.0005;
        o.line = c.colour.rgb;
        o.len = l.len;
        o.wide = l.wide;
        // (up close a stripe says which line it is; where a train is a few points wide, and for the chosen one, it is the whole roof)
        o.full = max(c.more.z, 1 - smoothstep(1.15, 1.75, l.points));
        o.alpha = mix(c.colour.a, c.more.x, saturate(m.share)) * m.strength;
        return o;
    }

    inline float3 vehicleColour(Out in, constant World& w) {
        float3 n = normalize(in.n);
        float light = 0.5 + 0.5 * dot(n, w.sun.xyz), isRoof = smoothstep(0.45, 0.75, n.z), fine = fwidth(in.high);
        // The line's colour lies on the roof and in a band along the side; the rest is the map's neutral.
        float3 neutral = w.dark > 0 ? float3(0.56, 0.57, 0.58) : float3(0.97), pane = w.dark > 0 ? float3(0.10, 0.11, 0.12) : float3(0.27, 0.30, 0.33);
        float band = smoothstep(0.18 - fine, 0.18, in.high) * (1 - smoothstep(0.36, 0.36 + fine, in.high));
        float3 side = mix(neutral, in.line, band);
        float window = smoothstep(0.46 - fine, 0.46, in.high) * (1 - smoothstep(0.78, 0.78 + fine, in.high));
        // (posts between the windows, gone before they are finer than the pixels)
        float at = in.along / 2.4, thin = fwidth(at), post = 1 - smoothstep(0.05, 0.05 + thin, abs(fract(at) - 0.5));
        // (a cab: the screen round its tip, then a post and a door)
        float isCab = 1 - smoothstep(0.98, 1.02, in.cab), round = max(fwidth(in.cab), 0.02);
        window *= 1 - max(post * saturate(1.3 - thin * 3) * (1 - isCab), isCab * smoothstep(0.42 - round, 0.42, in.cab));
        side = mix(side, pane, window * 0.92);
        // Far away, where it is drawn wider than it is, only the colour counts.
        side = mix(side, in.line * 0.86, smoothstep(1.3, 2.6, in.wide));
        float beside = fwidth(in.across), stripe = 1 - smoothstep(0.33 - beside / 2, 0.33 + beside / 2, abs(in.across));
        float3 plain = min(w.roof.rgb * (w.dark > 0 ? 1.35 : 1.0), 1.0), top = mix(plain, mix(in.line, float3(1), 0.08), max(stripe, in.full));
        // (the stripe ends where the nose begins to fall)
        top = mix(top, plain, isCab * (1 - in.full) * (1 - smoothstep(0.5, 0.75, in.cab)));
        float3 c = mix(mix(side, top, isRoof), w.dark > 0 ? float3(0.30) : float3(0.56), smoothstep(0.4, 0.6, in.bellows));
        return hazed(w, min(c * (1 - w.sun.w * (1 - light)) / (1 - w.sun.w * (0.5 - 0.5 * w.sun.z)), 1.0), in.p);
    }
    fragment float4 vehicleFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) { return float4(vehicleColour(in, w), 1); }
    fragment float4 vehicleGlass(Out in [[stage_in]], constant World& w [[buffer(0)]]) { return float4(vehicleColour(in, w), 1) * in.alpha; }

    // Through a house: only the sides that look here, or the far ones would show as well.
    fragment float4 vehicleHidden(Out in [[stage_in]], constant World& w [[buffer(0)]]) {
        return float4(vehicleColour(in, w), 1) * (in.alpha * 0.45 * step(dot(in.n, in.p), 0.0));
    }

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
