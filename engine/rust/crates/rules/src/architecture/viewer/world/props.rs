//! What the station model has measured in place: sector signs with their letters,
//! clocks, ticket machines and the meeting point. True to size at eye level. From
//! above they keep their proportions, without the letters and hands no one sees.
use super::*;
use kante_ways::identity::platform_key;

#[derive(Deserialize, Default)]
#[serde(default)]
pub(in super::super) struct Prop {
    kind: String,
    xy: Point,
    level: f64,
    #[serde(rename = "ref")]
    platform: Option<String>,
    name: Option<String>,
    mount: Option<String>,
    /// Compass bearing of the face.
    heading: Option<f64>,
}
/// The middle of a platform sector.
pub(in super::super) struct Sector {
    pub platform: String,
    pub name: String,
    pub xy: Point,
}
const STEEL: u32 = 0x5b6068;
const RED: u32 = 0xd6151b;
const WHITE: u32 = 0xf5f5f2;

/// Coordinates on a thing that faces somewhere: to its left, up from its floor and out of its face.
struct Stand<'a> {
    m: &'a mut Mesh,
    at: V,
    face: Point,
    scale: f64,
}
impl Stand<'_> {
    fn p(&self, [side, high, out]: V) -> V {
        let xy = add(add(xy(self.at), left(self.face), -side), self.face, out);
        p(xy, self.at[2] + high * self.scale)
    }
    /// A box by its middle on the floor plan, its sizes and its lower and upper height.
    fn block(&mut self, [side, out]: Point, [w, d]: Point, [low, high]: Point, c: u32) {
        let q = [[-1., -1.], [1., -1.], [1., 1.], [-1., 1.]]
            .map(|[a, b]| self.p([side - a * w / 2., low, out + b * d / 2.]));
        self.m.block(q, (high - low) * self.scale, c)
    }
    fn quad(&mut self, q: [V; 4], c: u32) {
        let [a, b, c1, d] = q.map(|v| self.p(v));
        self.m.quad(a, b, c1, d, c)
    }
}

impl World {
    pub(super) fn props(&self, m: &mut Mesh, l: &Level, s: &Storey) {
        for prop in self.props.iter().filter(|q| self.storey(q.level) == l.id) {
            let at = prop.xy;
            if !self.near(at, 0.) {
                continue;
            }
            let ceiling = if l.id < 0. { s.height } else { f64::INFINITY };
            let face = prop.heading.map(|h| [h.to_radians().sin(), h.to_radians().cos()]);
            let face = face.or_else(|| self.along_track(at)).unwrap_or([0., 1.]);
            for pov in [false, true] {
                if !self.compact && self.pov != pov {
                    continue;
                }
                m.pass = if pov { "pov" } else { "over" };
                m.use_group("body");
                m.level(l.id);
                let (scale, stretch) = match (self.compact, pov) {
                    (true, false) => (1. / STRETCH, 1.),
                    (false, false) => (1., self.stretch.unwrap_or(STRETCH)),
                    _ => (1., 1.),
                };
                let mut stand = Stand { m, at: p(at, l.z * stretch), face, scale };
                match prop.kind.as_str() {
                    "sector-sign" => self.sign(&mut stand, prop, ceiling, pov),
                    "clock" => clock(&mut stand, ceiling, pov),
                    "ticket-machine" => machine(&mut stand, pov),
                    "meeting-point" => meeting(&mut stand, ceiling),
                    _ => {}
                }
            }
        }
    }

    fn along_track(&self, at: Point) -> Option<Point> {
        let lines = self.solid.tracks.iter().flat_map(|t| t.line.windows(2));
        lines
            .map(|v| (distance(at, [v[0], v[1]]), sub(v[1], v[0])))
            .filter(|&(d, v)| d < 25. && len(v) > 1e-6)
            .min_by(|a, b| a.0.total_cmp(&b.0))
            .map(|(_, v)| unit(v))
    }

    /// The text of both faces. A sign between two sectors shows on each face the sector that one walks into.
    fn faces(&self, prop: &Prop, text: &str, face: Point) -> [String; 2] {
        let parts: Vec<_> = text.split('|').filter(|t| !t.is_empty()).collect();
        if let [a, b] = parts[..] {
            let ahead = |name: &str| {
                let same = |o: &&Sector| {
                    prop.platform
                        .as_ref()
                        .filter(|r| !r.is_empty())
                        .is_none_or(|r| platform_key(r) == platform_key(&o.platform))
                        && o.name.eq_ignore_ascii_case(name)
                };
                let o = self.sectors.iter().find(same)?;
                Some(dot(sub(o.xy, prop.xy), face))
            };
            if let (Some(x), Some(y)) = (ahead(a), ahead(b)) {
                if x * y < 0. && (x - y).abs() > 1. {
                    return if x > 0. { [a, b] } else { [b, a] }.map(|t| t.chars().take(3).collect());
                }
            }
        }
        let t: String = text.chars().take(5).collect();
        [t.clone(), t]
    }

    fn sign(&self, s: &mut Stand, prop: &Prop, ceiling: f64, detail: bool) {
        let text = prop.name.as_deref().unwrap_or_default().to_uppercase();
        let text: String = text.chars().filter(|c| c.is_ascii_uppercase() || c.is_ascii_digit() || *c == '|').collect();
        let faces = self.faces(prop, &text, s.face);
        let chars = faces[0].len().max(faces[1].len()).max(1);
        let tall = 0.62f64;
        let wide = tall.max(0.18 + chars as f64 * 0.3);
        let stand = prop.mount.as_deref() == Some("stand");
        let top = if stand { (1.95 + tall).min(ceiling - 0.08) } else { (2.75 + tall).min(ceiling - 0.12) };
        let low = if stand { 1.45 } else { 1.95f64 }.max(top - tall);
        if stand {
            s.block([0., 0.], [0.08, 0.08], [0., low], STEEL)
        } else {
            let rod = if ceiling.is_finite() { ceiling.max(top + 0.06) } else { top + 0.55 };
            for side in [-1., 1.] {
                s.block([side * (wide / 2. - 0.08), 0.], [0.03, 0.03], [top, rod], STEEL)
            }
        }
        s.block([0., 0.], [wide, 0.07], [low, top], 0x1c2b6b);
        if !detail {
            return;
        }
        s.m.mat = 7.;
        for (out, text) in [1., -1.].into_iter().zip(&faces) {
            // Dots of a 5×7 font, joined along each row.
            let dot = 0.36 / 7.;
            let start = -(dot * 6. * text.len() as f64 - dot) / 2.;
            for (i, c) in text.bytes().enumerate() {
                for (row, bits) in glyph(c).into_iter().enumerate() {
                    let on = |col: usize| col < 5 && bits >> (4 - col) & 1 == 1;
                    for a in (0..5).filter(|&a| on(a) && (a == 0 || !on(a - 1))) {
                        let b = (a..5).take_while(|&b| on(b)).count() + a;
                        let x = |col: usize| -out * (start + (i * 6 + col) as f64 * dot);
                        let y = (low + top) / 2. + 0.18 - row as f64 * dot;
                        let q = [[x(a), y - dot], [x(b), y - dot], [x(b), y], [x(a), y]];
                        s.quad(q.map(|[x, y]| [x, y, out * 0.037]), 0xf7f7f4)
                    }
                }
            }
        }
    }
}

/// A Swiss station clock with black hands and the red paddle of the seconds.
fn clock(s: &mut Stand, ceiling: f64, detail: bool) {
    let r = if ceiling < 2.8 {
        0.32
    } else if ceiling.is_finite() {
        0.38
    } else {
        0.4
    };
    let y = (ceiling - r - 0.16).clamp(2.15, 3.);
    let rod = if ceiling.is_finite() { ceiling.max(y + r + 0.06) } else { y + r + 0.6 };
    s.block([0., 0.], [0.05, 0.05], [y + r, rod], STEEL);
    let n = if detail { 16 } else { 8 };
    let rim = |k: usize, r: f64, out: f64| {
        let a = TAU * k as f64 / n as f64;
        [a.cos() * r, y + a.sin() * r, out]
    };
    let dark = 0x2a2d33;
    for k in 0..n {
        s.quad(
            [rim(k, r + 0.04, -0.06), rim(k + 1, r + 0.04, -0.06), rim(k + 1, r + 0.04, 0.06), rim(k, r + 0.04, 0.06)],
            dark,
        );
        for f in [1., -1.] {
            let (a, b) = (0.06 * f, 0.062 * f);
            s.quad([rim(k, r + 0.04, a), rim(k + 1, r + 0.04, a), rim(k + 1, r, b), rim(k, r, b)], dark);
            s.quad([[0., y, b], rim(k, r, b), rim(k + 1, r, b), [0., y, b]], 0xf8f8f6);
        }
    }
    if !detail {
        return;
    }
    for f in [1., -1.] {
        // Degrees from the right of the face, how far back and out the hand reaches, and its width.
        let hands = [
            (150f64, 0.06, 0.62, 0.036, 0.066, 0x16181c),
            (30., 0.06, 0.88, 0.026, 0.066, 0x16181c),
            (-32., 0.22, 0.68, 0.015, 0.069, RED),
        ];
        for (deg, back, reach, wide, out, c) in hands {
            let (sin, cos) = deg.to_radians().sin_cos();
            let q = |along: f64, side: f64| [-f * (cos * along - sin * side), y + sin * along + cos * side, f * out];
            let w = wide / 2.;
            s.quad([q(-back * r, w), q(reach * r, w), q(reach * r, -w), q(-back * r, -w)], c);
            if c == RED {
                let disc = |k: usize| {
                    let a = TAU * k as f64 / 8.;
                    q(0.66 * r + a.cos() * r * 0.095, a.sin() * r * 0.095)
                };
                for k in 0..8 {
                    s.quad([q(0.66 * r, 0.), disc(k), disc(k + 1), q(0.66 * r, 0.)], RED)
                }
            }
        }
    }
}

fn machine(s: &mut Stand, detail: bool) {
    s.block([0., 0.], [0.72, 0.42], [0., 1.75], RED);
    for f in if detail { &[1., -1.][..] } else { &[] } {
        s.block([0., f * 0.215], [0.44, 0.012], [1.05, 1.45], 0x1b2230);
        s.block([0., f * 0.215], [0.3, 0.012], [0.78, 0.9], 0xe8e8e4)
    }
}

/// A white cube with a red band on a post.
fn meeting(s: &mut Stand, ceiling: f64) {
    let top = (ceiling - 0.1).clamp(2.3, 3.1);
    let low = top - 0.8;
    s.block([0., 0.], [0.1, 0.1], [0., low], STEEL);
    for (w, a, b, c) in [(0.8, 0., 0.3, WHITE), (0.81, 0.3, 0.55, RED), (0.8, 0.55, 0.8, WHITE)] {
        s.block([0., 0.], [w, w], [low + a, low + b], c)
    }
}

/// One row of dots a number, the leftmost dot in bit 4.
fn glyph(c: u8) -> [u8; 7] {
    match c {
        b'A' => [0x0e, 0x11, 0x11, 0x1f, 0x11, 0x11, 0x11],
        b'B' => [0x1e, 0x11, 0x11, 0x1e, 0x11, 0x11, 0x1e],
        b'C' => [0x0e, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0e],
        b'D' => [0x1e, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1e],
        b'E' => [0x1f, 0x10, 0x10, 0x1e, 0x10, 0x10, 0x1f],
        b'F' => [0x1f, 0x10, 0x10, 0x1e, 0x10, 0x10, 0x10],
        b'G' => [0x0e, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0f],
        b'H' => [0x11, 0x11, 0x11, 0x1f, 0x11, 0x11, 0x11],
        b'I' => [0x0e, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0e],
        b'J' => [0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0c],
        b'K' => [0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11],
        b'L' => [0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1f],
        b'M' => [0x11, 0x1b, 0x15, 0x15, 0x11, 0x11, 0x11],
        b'N' => [0x11, 0x11, 0x19, 0x15, 0x13, 0x11, 0x11],
        b'O' => [0x0e, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0e],
        b'P' => [0x1e, 0x11, 0x11, 0x1e, 0x10, 0x10, 0x10],
        b'Q' => [0x0e, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0d],
        b'R' => [0x1e, 0x11, 0x11, 0x1e, 0x14, 0x12, 0x11],
        b'S' => [0x0f, 0x10, 0x10, 0x0e, 0x01, 0x01, 0x1e],
        b'T' => [0x1f, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04],
        b'U' => [0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0e],
        b'V' => [0x11, 0x11, 0x11, 0x11, 0x11, 0x0a, 0x04],
        b'W' => [0x11, 0x11, 0x11, 0x15, 0x15, 0x15, 0x0a],
        b'X' => [0x11, 0x11, 0x0a, 0x04, 0x0a, 0x11, 0x11],
        b'Y' => [0x11, 0x11, 0x0a, 0x04, 0x04, 0x04, 0x04],
        b'Z' => [0x1f, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1f],
        b'0' => [0x0e, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0e],
        b'1' => [0x04, 0x0c, 0x04, 0x04, 0x04, 0x04, 0x0e],
        b'2' => [0x0e, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1f],
        b'3' => [0x1f, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0e],
        b'4' => [0x02, 0x06, 0x0a, 0x12, 0x1f, 0x02, 0x02],
        b'5' => [0x1f, 0x10, 0x1e, 0x01, 0x01, 0x11, 0x0e],
        b'6' => [0x06, 0x08, 0x10, 0x1e, 0x11, 0x11, 0x0e],
        b'7' => [0x1f, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
        b'8' => [0x0e, 0x11, 0x11, 0x0e, 0x11, 0x11, 0x0e],
        b'9' => [0x0e, 0x11, 0x11, 0x0f, 0x01, 0x02, 0x0c],
        b'|' => [0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04],
        _ => [0; 7],
    }
}
