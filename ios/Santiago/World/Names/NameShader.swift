import simd

enum NameShader {
    /// A name on its way to the graphics chip: `Name` in the shader. Nothing of it changes as the map moves.
    nonisolated struct Name: BitwiseCopyable, Sendable {
        /// Points from its place to the picture's corner, and the picture's size.
        var corner: SIMD2<Float>, size: SIMD2<Float>
        /// Where it is in the picture of all, 0…1.
        var from: SIMD2<Float>, part: SIMD2<Float>
        /// Metres round the names' own middle; metres above the sea.
        var x: Float, y: Float, z: Float
        /// Seconds since the first name: when it came, and when it went; less than 0: with these names here.
        var came: Float, left: Float
        /// Which way it lies on the ground, radians from the east to the north; `upright`: it does not.
        var along: Float = upright
        /// Metres it was above that when finer land came, and when these names did: from there it goes softly to its place (`SignGround`).
        var off: Float = 0, moved: Float = 0
        /// Points it stands lower here than the flat map has it, for a stop's dot: `corner` has them in it.
        var aside: Float = 0
        /// Explicit tail padding so `size == stride == sizeof(Name)` in Metal (72 B).
        var pad: Float = 0
        static let stays: Float = 1e9, upright: Float = 9
    }

    /// `Now` in the shader.
    struct Now {
        /// The map's picture, pixels, and pixels a point.
        var pixels: SIMD2<Float>, scale: Float
        /// Points a thing a metre wide has a metre away.
        var focal: Float
        /// How far the world is there, 0…1.
        var blend: Float
        /// Seconds since the first name: this frame, and the one these names came in.
        var time: Float, began: Float
        /// Seconds a name takes to come or go.
        var fade: Float = Float(NameShader.fade)
        /// Seconds a name takes to another height.
        var takes: Float = Float(SignGround.takes)
        /// How much is seen of those that stay, of those that go, and of those that were going already when these came (`NameFade`).
        var stay: Float = 1, leave: Float = 1, gone: Float = 1
    }
    nonisolated static let fade = 0.2

    static let source = """
    struct Name { float2 corner, size, from, part; packed_float3 at; float came, left, along, off, moved, aside; };
    struct Now { float2 pixels; float scale, focal, blend, time, began, fade, takes, stay, leave, gone; };
    static_assert(sizeof(Name) == \(MemoryLayout<Name>.size) && sizeof(Name) == \(MemoryLayout<Name>.stride), "Name layout");
    static_assert(sizeof(Now) == \(MemoryLayout<Now>.size) && sizeof(Now) == \(MemoryLayout<Now>.stride), "Now layout");
    struct Out { float4 at [[position]]; float2 uv; float4 place [[flat]]; float alpha [[flat]]; };

    /// Upright, or on the ground along its street and never upside down; as large as on the flat map, wherever its place is seen.
    vertex Out nameVertex(uint v [[vertex_id]], uint i [[instance_id]], constant World& w [[buffer(0)]], constant Place& t [[buffer(2)]],
                          const device Name* names [[buffer(3)]], constant Now& now [[buffer(4)]]) {
        Name n = names[i];
        float3 at3 = n.at;
        at3.z += n.off * (1 - smoothstep(0, now.takes, now.time - (n.moved < 0 ? now.began : n.moved)));
        float4 c = clipOf(w, t.at(at3));
        float came = n.came < 0 ? now.began : n.came, left = n.left < 0 ? now.began : n.left;
        float a = saturate((now.time - came) / now.fade) * saturate(1 - (now.time - left) / now.fade) * now.blend * (n.left >= 1e8 ? now.stay : n.left < 0 ? now.leave : now.gone);
        if (a <= 0 || c.w < 1) return { float4(2, 2, 2, 1), float2(0), float4(0), 0 };
        float2 q = float2(v & 1, v >> 1), points = n.corner + q * n.size;
        // (as the land sinks it goes to where the flat map writes it, and is there before that one's names come, at 6° of tilt, where 0.23 of the heights are left: or it would be read twice)
        points.y -= n.aside * (1 - saturate((w.rise - 0.25) / 0.35));
        float2 at = c.xy / c.w;
        if (n.along < 8) {
            float3 p = t.at(at3);
            float metre = c.w / now.focal;
            float2 d = float2(cos(n.along), sin(n.along));
            float4 on = clipOf(w, p + float3(d * metre, 0));
            if (on.x / on.w < at.x) d = -d;
            float4 q = clipOf(w, p + float3((d * points.x - float2(-d.y, d.x) * points.y) * metre, 0));
            if (q.w < 1) return { float4(2, 2, 2, 1), float2(0), float4(0), 0 };
            at = q.xy / q.w;
        } else {
            at += points * now.scale * float2(2, -2) / now.pixels;
        }
        return { float4(at, 0, 1), n.from + q * n.part, float4(n.from, n.from + n.part), a };
    }
    constexpr sampler smooth_(filter::linear, address::clamp_to_edge);
    /// (never beyond the middle of the name's own last pixels: what is next to them is another's, or was never written)
    fragment float4 nameFragment(Out in [[stage_in]], texture2d<float> all [[texture(0)]]) {
        float2 half_ = 0.5 / float2(all.get_width(), all.get_height());
        return all.sample(smooth_, clamp(in.uv, in.place.xy + half_, in.place.zw - half_)) * in.alpha;
    }
    """
}
