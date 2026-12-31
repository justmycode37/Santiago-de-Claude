//! What a rope lies on: one support, made of straight bars.
use super::mesh::{Beam, FAR, SLIM};
use super::rope::{Cable, Stay};
use super::{Kind, On};
use glam::{dvec2, dvec3, DVec2, DVec3};

/// Metres every foot goes into the ground as it was measured: the drawn land is off by less than that wherever one can see it,
/// and on a steep slope the land at a mast's lower side is up to 6 m lower than in its middle. The same of a tower's leg, whose
/// own land is known (`Feet`).
const DEEP: f64 = 8.;
pub(super) const FOOTING: f64 = 4.;
/// How much further than others a lattice tower is seen in full, and how much less far a thin mast.
const TALL: f64 = 1.7;
const THIN: f64 = 0.5;

pub(super) const STEEL: u8 = 0;
pub(super) const CONCRETE: u8 = 1;
const DARK: u8 = 2;

/// Which way a bar is wide.
#[derive(Clone, Copy)]
enum Wide {
    Across,
    Along,
}
use Wide::{Across, Along};
/// From where a bar is seen: from near only, getting thinner on the way; `Full`: as large as it is until the one that is `Far`
/// takes its place; from everywhere.
#[derive(Clone, Copy, PartialEq)]
enum Seen {
    Near,
    Full,
    Always,
    Far,
}
use Seen::{Always, Far, Full, Near};

/// - `half`: of its width and thickness at both ends. `wide`: which way it is wide, of one metre
pub(super) fn beam([a, b]: [DVec3; 2], half: [DVec2; 2], wide: DVec2, look: u8) -> Beam {
    let small = |v: f64| (v / Beam::FINE).round().clamp(1., 255.) as u8;
    let turn = (wide.y.atan2(wide.x) / std::f64::consts::PI * 256.).round() as i64;
    Beam {
        a: a.as_vec3().into(),
        b: b.as_vec3().into(),
        half: [half[0].x, half[0].y, half[1].x, half[1].y].map(small),
        turn: turn as u8,
        look,
        reach: 0,
    }
}

/// The beams of one support in its own measure: metres to the right of the line's middle, along the line, and above the sea.
pub(super) struct Maker {
    middle: DVec2,
    right: DVec2,
    base: f64,
    /// Metres towards the upper station for each it goes down from the rope at `head`: all of a mast leans, and its crossbars
    /// stay level.
    tilt: f64,
    head: f64,
    is_slim: bool,
    /// What is seen from near only is seen from further, as part of a large one.
    is_tall: bool,
    pub boxes: Vec<Beam>,
    pub rounds: Vec<Beam>,
    pub plain: Vec<Beam>,
}
impl Maker {
    pub fn new(middle: DVec2, s: &Stay, base: f64, is_slim: bool) -> Self {
        let (right, tilt) = (s.right.normalize(), s.lean / (s.rope - s.foot).max(1.));
        let (boxes, rounds, plain) = (vec![], vec![], vec![]);
        Self { middle, right, base, tilt, head: s.rope, is_slim, is_tall: false, boxes, rounds, plain }
    }
    fn beam(&self, ends: [DVec3; 2], half: [DVec2; 2], wide: Wide, look: u8) -> Beam {
        let ahead = dvec2(-self.right.y, self.right.x);
        let place = |p: DVec3| {
            let y = p.y + self.tilt * (self.head - p.z);
            (self.middle + self.right * p.x + ahead * y).extend(p.z - self.base)
        };
        beam(ends.map(place), half, if matches!(wide, Across) { self.right } else { ahead }, look)
    }
    /// A square bar, as wide and thick at its other end.
    fn bar(&mut self, a: DVec3, b: DVec3, half: DVec2, wide: Wide, tone: u8, seen: Seen) {
        self.wedge([a, b], [half; 2], wide, tone, seen);
    }
    fn wedge(&mut self, ends: [DVec3; 2], half: [DVec2; 2], wide: Wide, tone: u8, seen: Seen) {
        let near = if seen == Near { Beam::NEAR } else { 0 } | if self.is_tall { Beam::TALL } else { 0 };
        let new = self.beam(ends, half, wide, tone | near);
        if seen != Far {
            self.boxes.push(new);
        }
        if seen == Always || seen == Far {
            self.plain.push(new);
        }
    }
    /// A round bar; from afar it is a square one.
    fn tube(&mut self, a: DVec3, b: DVec3, [from, to]: [f64; 2]) {
        let of = |share: f64| [DVec2::splat(from * share), DVec2::splat(to * share)];
        self.rounds.push(self.beam([a, b], of(1.), Across, STEEL));
        self.plain.push(self.beam([a, b], of(0.9), Across, STEEL));
    }

    /// - `feet`: metres of the land under each leg of a tower above that in the middle
    /// - Returns: how far it is seen, and how much further than others in full; `None`: nothing stands there
    pub fn stand(mut self, c: &Cable, n: usize, feet: [f64; 4]) -> Option<(Self, f64, f64)> {
        let (r, s, is_slim) = (&c.rope, &c.rope.stays[n], self.is_slim);
        let (steep, half) = (r.slopes(n), r.half.max(0.3));
        let high = (s.rope - s.foot).max(1.).hypot(s.lean);
        // (what carries large cabins on several ropes stands on four legs, never on one)
        let is_large = s.on == On::Lattice || s.on == On::Tube && c.kind == Kind::Gondola && c.ropes > 1 && high > 14.;
        let z = |z: f64| dvec3(0., 0., z);
        match s.on {
            On::Bend => return None,
            _ if is_large => self.lattice(s, high, half, steep, feet),
            On::Station => {
                // Only where the rope is seen to go round: a plain wheel on its column. The rest is the station's house.
                if !c.kind.goes_round() || r.half <= 0.1 || n > 0 && n + 1 < r.stays.len() {
                    return None;
                }
                let wheel = [DVec2::splat(half - 0.03); 2];
                self.rounds.push(self.beam([z(s.rope - 0.16), z(s.rope + 0.1)], wheel, Across, DARK));
                let thick = if is_slim { [0.16, 0.14] } else { [0.34, 0.3] };
                self.tube(z(s.foot - DEEP), z(s.rope + 0.35), thick);
            }
            On::Tube | On::Lattice => self.mast(s, high, half, steep),
            On::Portal => {
                let (out, up, thin) = if is_slim { (0.9, 0.55, 0.09) } else { (2.1, 1.5, 0.2) };
                let (out, head, thick) = (half + out, s.rope + up, (thin + 0.008 * high).min(0.6));
                for side in [-1., 1.] {
                    let at = |z: f64| dvec3(out * side, 0., z);
                    let block = DVec2::splat(thick + 0.35);
                    self.bar(at(s.foot - DEEP), at(s.foot + 0.35), block, Across, CONCRETE, Near);
                    self.tube(at(s.foot - 0.5), at(head), [thick, thick * 0.75]);
                    let x = half * side * 0.86;
                    self.bar(dvec3(x, 0., head), dvec3(x, 0., s.rope - 0.3), dvec2(0.07, 0.09), Across, STEEL, Near);
                }
                let beam = [-1., 1.].map(|side| dvec3((out + 0.3) * side, 0., head));
                self.bar(beam[0], beam[1], dvec2(thick * 0.7, thick * 0.9), Along, STEEL, Always);
                self.trains(s, half, steep, if is_slim { 0.7 } else { 1.5 });
            }
            On::Rock => {
                let wide = half + 0.8;
                let ends = [z(s.foot - DEEP), z((s.foot + 0.4).max(s.rope - 0.5))];
                self.wedge(ends, [dvec2(wide, 1.1), dvec2(wide * 0.94, 0.7)], Across, CONCRETE, Always);
                self.saddles(s, half, steep, 1.6);
            }
        }
        let reach = if is_slim {
            (700. + high * 120.).min(FAR * SLIM)
        } else {
            (900. + high * if is_large { 300. } else { 180. }).min(FAR)
        };
        Some((
            self,
            reach,
            if is_large {
                TALL
            } else if is_slim {
                THIN
            } else {
                1.
            },
        ))
    }

    /// One round mast, stouter the higher it is, with a crossarm at its head and a train of sheaves under each rope.
    fn mast(&mut self, s: &Stay, high: f64, half: f64, steep: [f64; 2]) {
        let foot = if self.is_slim { (0.13 + 0.011 * high).min(0.45) } else { (0.3 + 0.0115 * high).min(1.3) };
        let (z, arm) = (|z: f64| dvec3(0., 0., z), s.rope - 0.46);
        self.bar(z(s.foot - DEEP), z(s.foot + 0.35), DVec2::splat(foot + 0.45), Across, CONCRETE, Near);
        self.tube(z(s.foot - 0.5), z(arm + 0.3), [foot, foot * 0.62]);
        let (tall, thin) = if self.is_slim { (0.12, 0.07) } else { ((0.22 + 0.005 * high).min(0.42), 0.15) };
        for side in [-1., 1.] {
            let ends = [z(arm), dvec3((half + 0.1) * side, 0., arm + 0.04)];
            self.wedge(ends, [dvec2(tall * 0.8, tall), DVec2::splat(thin)], Along, STEEL, Full);
        }
        let ends = [-1., 1.].map(|side| dvec3((half + 0.1) * side, 0., arm));
        self.bar(ends[0], ends[1], dvec2(tall * 0.8 + thin, tall + thin) / 2., Along, STEEL, Far);
        self.trains(s, half, steep, if self.is_slim { 0.7 } else { (1.3 + 0.03 * high).min(2.6) });
        if !self.is_slim {
            self.frames(s.rope, half, 1.35, arm);
        }
    }
    /// The frames over each rope that lift it off its sheaves: the horns of every mast.
    fn frames(&mut self, rope: f64, half: f64, up: f64, arm: f64) {
        for side in [-1., 1.] {
            let (x, top) = ((half - 0.6).max(0.3) * side, rope + up);
            self.bar(dvec3(x, 0., arm), dvec3(x, 0., top), dvec2(0.07, 0.09), Across, STEEL, Near);
            let ends = [x - 0.1 * side, (half + 0.35) * side].map(|x| dvec3(x, 0., top));
            self.bar(ends[0], ends[1], dvec2(0.08, 0.07), Along, STEEL, Near);
        }
    }
    /// Sheaves in a row under a rope that runs, as steep as the rope is over them.
    fn trains(&mut self, s: &Stay, half: f64, [before, after]: [f64; 2], long: f64) {
        // (they lie as the rope does, however the mast leans)
        let tilt = std::mem::take(&mut self.tilt);
        for side in [-1., 1.] {
            let (x, z) = (half * side, s.rope - 0.2);
            let ends = [dvec3(x, -long, z - before * long), dvec3(x, long, z + after * long)];
            if self.is_slim {
                self.bar(ends[0], ends[1], dvec2(0.05, 0.12), Across, DARK, Near);
            } else {
                for end in ends {
                    self.bar(dvec3(x, 0., z), end, dvec2(0.06, 0.16), Across, DARK, Near);
                }
            }
        }
        self.tilt = tilt;
    }
    /// The long bent shoes a carrying rope lies in.
    fn saddles(&mut self, s: &Stay, half: f64, [before, after]: [f64; 2], long: f64) {
        let (middle, third) = ((before + after) / 2., long * 0.4);
        let tilt = std::mem::take(&mut self.tilt);
        let is_tall = std::mem::replace(&mut self.is_tall, true);
        for side in [-1., 1.] {
            let (x, z) = (half * side, s.rope - 0.3);
            let [a, b] = [-third, third].map(|y| dvec3(x, y, z + middle * y));
            self.bar(a, b, dvec2(0.5, 0.2), Across, STEEL, Near);
            for (from, steep, way) in [(a, before, -1.), (b, after, 1.)] {
                let to = from + dvec3(0., way, way * steep) * (long - third);
                self.wedge([from, to], [dvec2(0.5, 0.2), dvec2(0.45, 0.1)], Across, STEEL, Near);
            }
        }
        (self.tilt, self.is_tall) = (tilt, is_tall);
    }

    /// Four legs that come closer to each other towards the head, each down to its own footing, crossed bars between them, and
    /// an arm over both ropes.
    fn lattice(&mut self, s: &Stay, high: f64, half: f64, steep: [f64; 2], feet: [f64; 4]) {
        self.is_tall = true;
        let head = s.rope - 0.6;
        let tall = (head - s.foot).max(1.);
        let top = (0.8 + 0.008 * high).min(1.5);
        let foot = top + 0.062 * tall;
        let leg = (0.1 + 0.0028 * high).min(0.32);
        let bar = DVec2::splat(leg * 0.5);
        let wide = |z: f64| foot + (top - foot) * (z - s.foot) / tall;
        let legs = [dvec2(-1., -1.), dvec2(1., -1.), dvec2(1., 1.), dvec2(-1., 1.)];
        for (way, up) in legs.into_iter().zip(feet) {
            let land = (s.foot + up).min(head - 1.);
            let at = |z: f64| (way * wide(z)).extend(z);
            let (under, block) = (land - FOOTING, land + 0.5);
            let stout = leg * (0.75 + 0.25 * (head - land) / tall);
            // (the concrete leans as its leg does: this stays inside)
            self.bar(at(under), at(block), DVec2::splat(leg + 0.5), Across, CONCRETE, Near);
            let ends = [at(under), (way * top).extend(head)];
            self.wedge(ends, [stout, leg * 0.75].map(DVec2::splat), Across, STEEL, Always);
        }
        // (the bars begin at the lowest leg; on its other side the land hides them. Each field is as high as it is wide, about:
        // they get lower towards the head)
        let low = (s.foot + feet.into_iter().fold(f64::INFINITY, f64::min)).min(head - 1.);
        let broad = wide(low);
        let fields = (((broad / top).ln() / 1.28_f64.ln()).round() as i32).clamp(2, 9);
        let less = (top / broad).powf(1. / f64::from(fields));
        let field = |k: i32| {
            let share = if broad - top < 0.05 {
                f64::from(k) / f64::from(fields)
            } else {
                broad * (1. - less.powi(k)) / (broad - top)
            };
            low + (head - low) * share
        };
        for k in 0..fields {
            let (z, up) = (field(k), field(k + 1));
            let (a, b) = (wide(z), wide(up));
            let seen = if k % 2 == 0 { [Always, Near] } else { [Near, Always] };
            for (n, [l, r]) in [[0, 1], [1, 2], [2, 3], [3, 0]].into_iter().enumerate() {
                // (a face of the tower: from one leg to the next)
                let ([l, r], way) = ([legs[l], legs[r]], if n % 2 == 0 { Along } else { Across });
                self.bar((l * a).extend(z), (r * b).extend(up), bar, way, STEEL, seen[0]);
                self.bar((r * a).extend(z), (l * b).extend(up), bar, way, STEEL, seen[1]);
                self.bar((l * b).extend(up), (r * b).extend(up), bar, way, STEEL, Near);
            }
        }
        // The arm: two bars above, two that rise to them from the tower, and struts.
        let (reach, deep, side) = (half + 0.7, (0.8 + 0.22 * half).min(2.4), top * 0.8);
        if reach > top + 0.5 {
            for y in [-side, side] {
                let at = |x: f64, z: f64| dvec3(x, y, z);
                self.bar(at(-reach, head), at(reach, head), DVec2::splat(leg * 0.8), Along, STEEL, Always);
                for x in [-1., 1.] {
                    let ends = [at(x * top, head - deep), at(x * reach, head - 0.2)];
                    self.bar(ends[0], ends[1], DVec2::splat(leg * 0.7), Along, STEEL, Always);
                    let n = ((reach - top) / 1.6).round().max(1.);
                    for k in 0..n as i32 {
                        let [t, u] = [k, k + 1].map(|k| f64::from(k) / n);
                        let from = at(x * (top + (reach - top) * t), head - deep + (deep - 0.2) * t);
                        self.bar(from, at(x * (top + (reach - top) * u), head), bar, Along, STEEL, Near);
                    }
                }
            }
        } else {
            self.bar(dvec3(-reach, 0., head), dvec3(reach, 0., head), dvec2(top, 0.25), Along, STEEL, Always);
        }
        self.saddles(s, half, steep, (2. + 0.05 * high).min(6.));
        self.frames(s.rope, half, 2.2, head);
    }
}
