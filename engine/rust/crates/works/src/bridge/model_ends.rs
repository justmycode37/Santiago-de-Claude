//! Where the deck of a landmark's model ends: how its street, path or track goes over into the ground's own picture of it.
use super::file::{place, Way};
use super::mesh::{Corner, Layer, Maker, LAID};
use super::painted;
use crate::line::{way, Line};
use crate::{cross, right, upto, UP};
use glam::{DVec2, Vec3Swizzles as _};
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ModelEnd {
    /// To the edges of the deck, and to those of the street or the track on it (0: a path is as wide as its deck).
    deck: DVec2,
    way: DVec2,
    /// How much higher than the end of the survey's line it is at its left edge, at the way's, in the middle, at the way's right edge,
    /// and at its own.
    #[serde(default)]
    rise: Option<[f64; 5]>,
    /// That in the middle 8 m before the end, if it is another there.
    #[serde(default)]
    back: Option<f64>,
    /// Metres the deck goes on beyond the line; how much the way behind it turns to the left in a metre (none: as the line does).
    #[serde(default)]
    on: Option<f64>,
    #[serde(default)]
    bend: Option<f64>,
}
/// By the first eight digits of the piece's id, and whether it is the beginning of its line (0) or its end.
pub type ModelEnds = FxHashMap<(u32, usize), ModelEnd>;

impl ModelEnd {
    /// Of all landmarks (`landmarks.json`).
    pub fn read(file: &[u8]) -> ModelEnds {
        #[derive(Deserialize)]
        struct End {
            piece: String,
            end: usize,
            #[serde(flatten)]
            it: ModelEnd,
        }
        #[derive(Deserialize)]
        struct Landmark {
            #[serde(default)]
            ends: Vec<End>,
        }
        #[derive(Deserialize)]
        struct File {
            landmarks: Vec<Landmark>,
        }
        let Ok(file) = serde_json::from_slice::<File>(file) else { return ModelEnds::default() };
        let mut out = ModelEnds::default();
        for e in file.landmarks.into_iter().flat_map(|l| l.ends) {
            if let Ok(id) = u32::from_str_radix(&e.piece, 16) {
                out.entry((id, e.end)).or_insert(e.it);
            }
        }
        out
    }
    /// Metres within which a deck becomes as wide as what goes on behind it, `rim` from its middle.
    fn narrowing(&self, rim: DVec2) -> f64 {
        (2. * (self.deck - rim).max_element()).clamp(8., 16.)
    }
}

impl Maker<'_> {
    /// `apron` behind the deck of a landmark's model. That is as wide as the real one, with its pavements, and the ground's picture has
    /// a street as wide as a map does: from the one it goes over into the other straight, half a metre narrower on its wider side with
    /// every metre, within 8 to 16. Its kerbs run together there and come down to it, the pavements fade into the land beside them, and
    /// at the end the way itself. A track does the same with its bed.
    /// Where the land beside it falls away its rim stays on what is flat: from the paint down to a rim on the slope it would go through
    /// the land's edge.
    /// Where the land is higher than the deck before its end already it begins there, on the land. Where that is a slope beside the way
    /// it goes into it; up a bank before it the way goes on, and at a wall or a tunnel's mouth it ends (`hills`).
    /// - `line`: the survey's, on which the model was made
    /// - `under`: metres a road goes over into its street there with these rails in it (`road_under`)
    pub fn model_apron(&mut self, line: &Line, e: usize, model: &ModelEnd, kind: Way, painted: f64, under: f64) {
        let whole = line.length();
        let (at, back, sign) = (line.from(e, 0.), whole.min(8.), if e == 0 { -1. } else { 1. });
        let (out, was) = (at.d * sign, line.from(e, back).d * sign);
        let turn =
            model.bend.unwrap_or_else(|| (cross(was, out).atan2(was.dot(out)) / back.max(4.)).clamp(-0.02, 0.02));
        let (on, rise) = (model.on.unwrap_or(0.), model.rise.unwrap_or_default());
        let z = at.p.z + rise[2];
        // (half as wide as the ground has it: a road between its two lines, a track without the stones beside its sleepers; one of two
        // tramways beside each other as far as to the middle between them)
        let own = match kind {
            _ if painted > 0. => painted / 2.,
            Way::Rail => 1.5,
            Way::Narrow => 1.,
            Way::Tram => 1.2,
            _ => 0.,
        };
        let least = DVec2::splat(own);
        let half = if kind == Way::Tram { least.max(model.deck.min(DVec2::splat(2.2))) } else { least };
        let stones = if matches!(kind, Way::Rail | Way::Narrow) { 0.25 } else { 0. };
        let rim = if own > 0. { half + (stones + 0.1) } else { DVec2::splat(0.75) };
        let paint = if model.way.x > 0. { model.way - stones } else { half };
        let long = under.max(model.narrowing(rim));
        let one = (long / 12.).max(1.25);
        // (what is wider than that gets one more corner in its middle, for land that is not flat across)
        let more = if own > 0. { model.deck - paint - stones } else { model.deck };
        let is_wide = [more.x > 1.5, more.y > 1.5];
        // The way's middle so many metres behind the deck's end, or before it, to the right from there, and the deck's height.
        let along = |s: f64| {
            if s < 0. && on + s < 0. {
                let a = line.from(e, -on - s);
                let z = a.p.z + rise[2] + (model.back.unwrap_or(rise[2]) - rise[2]) * (-s / 8.).min(1.);
                return (a.p.xy(), right(a.d) * sign, z);
            }
            let a = turn * s.max(0.);
            let r = a / 2.;
            let go = DVec2::from_angle(r).rotate(out) * if r.abs() > 1e-6 { s * r.sin() / r } else { s };
            (at.p.xy() + out * on + go, right(DVec2::from_angle(a).rotate(out)), z)
        };
        // (up to half a metre: more is no road)
        let is_under = |s: f64| {
            let (p, side, z) = along(s);
            let d = model.deck;
            let across = [-d.x + 0.3, -d.x / 2., 0., d.y / 2., d.y - 0.3];
            across.iter().zip(rise).any(|(x, up)| {
                self.base.ground(p + side * *x).is_some_and(|l| (-0.02..=0.5).contains(&(l - z - up + rise[2])))
            })
        };
        // (before a tunnel tracks may lie in the land for longer: Hardturmviadukt, 25 m; rails in a road begin with the first metre that
        // road can, on the deck's own: it is wider, so the land comes over it sooner, and its strip would lie on theirs up to where they
        // went on)
        let mouth = self.tunnel_mouth(Some(kind), z, long + 2.5, &|s| along(s).0);
        let is_mouth = mouth.unwrap_or(3.) < 3. || self.base.ground(along(3.).0).unwrap_or(z) > z + 1.5;
        let middle = (whole / 2.).floor();
        let from = if kind == Way::Tram {
            middle.min(8.)
        } else {
            let far = if is_mouth { 30. } else { 8. };
            upto(middle.min(far), 0., -1.).find(|s| is_under(-s)).unwrap_or(0.)
        };
        self.layer = Layer::Laid;
        let mut places: Vec<f64> = upto(-from, 0., 1.).chain(upto(0., long - one / 2., one)).collect();
        places.extend([long, long + 2.5]);
        // (a tunnel's mouth ends it on any land; else that does, where it is over the deck and no bank)
        if let Some(mouth) = mouth.filter(|m| *m < long + 2.5) {
            places.retain(|s| *s < mouth - 0.3);
            if !places.is_empty() {
                places.push(mouth);
            }
        }
        let (mut before, mut held): (Option<usize>, _) = (None, DVec2::INFINITY);
        for s in places {
            if s >= 0. && self.is_stopped(s, s - one, z, &|s| along(s).0) {
                break;
            }
            let ((p, side, z), t) = (along(s), (s / long).clamp(0., 1.));
            let (wide, low, middle) = (1. - t, (1. - s / 3.).max(0.), self.base.ground(p));
            let edge = half + (paint - half) * wide;
            let there = if s > long { 0. } else { ((1.03 - t) * 5.).min(1.) };
            let beside = there * (1. - t * t);
            // The last place to one side up to which the land has not fallen by more than 20 cm since the paint's edge.
            let flat = |from: f64, to: f64, sign: f64| {
                let Some(high) = self.base.ground(p + side * from * sign) else { return to };
                let mut x = from;
                while x < to {
                    let next = to.min(x + 0.5);
                    if self.base.ground(p + side * next * sign).is_some_and(|l| l < high - 0.2) {
                        return x.max(from + 0.1);
                    }
                    x = next;
                }
                to
            };
            let mut rims = (rim + (model.deck - rim) * wide).max(edge + stones);
            if s > 0. {
                let from = if own > 0. { edge + stones } else { DVec2::ZERO };
                let flat = DVec2::new(flat(from.x, rims.x, -1.), flat(from.y, rims.y, 1.));
                rims = flat.min(held).max(edge + stones);
                held = rims;
            }
            let first = self.corners.len();
            // A place across, how high the deck is there, how much of it there is, and how wide what is painted.
            let mut row: Vec<(f64, f64, f64, f64)> = vec![];
            if own > 0. {
                let (l, r) = (edge.x + stones, edge.y + stones);
                row.push((-rims.x, rise[0], beside, edge.x));
                row.extend(is_wide[0].then_some((-(rims.x + l) / 2., rise[0], (beside + there) / 2., edge.x)));
                row.extend([
                    (-l, rise[0], there, edge.x),
                    (-l, rise[1], there, edge.x),
                    (-l / 2., (rise[1] + rise[2]) / 2., there, edge.x),
                    (0., rise[2], there, (edge.x + edge.y) / 2.),
                    (r / 2., (rise[2] + rise[3]) / 2., there, edge.y),
                    (r, rise[3], there, edge.y),
                    (r, rise[4], there, edge.y),
                ]);
                row.extend(is_wide[1].then_some(((rims.y + r) / 2., rise[4], (beside + there) / 2., edge.y)));
                row.push((rims.y, rise[4], beside, edge.y));
            } else {
                row.push((-rims.x, rise[0], 1. - t, 0.));
                row.extend(is_wide[0].then_some((-rims.x / 2., (rise[0] + rise[2]) / 2., 1. - t, 0.)));
                row.push((0., rise[2], 1. - t, 0.));
                row.extend(is_wide[1].then_some((rims.y / 2., (rise[2] + rise[4]) / 2., 1. - t, 0.)));
                row.push((rims.y, rise[4], 1. - t, 0.));
            }
            let n = row.len();
            for (x, up, share, paint) in row {
                let (q, deck) = (p + side * x, z + (up - rise[2]) * (1. - s / 2.).clamp(0., 1.));
                let land = self.base.ground(q).unwrap_or(deck - 0.05);
                // (before the end what is not under the land is under the deck, but for rails)
                let on = land + 0.05;
                let high = if s > 0. {
                    on.max(on + (deck - on) * low)
                } else if land > deck - 0.02 {
                    on
                } else if s < 0. && kind != Way::Tram {
                    deck - 0.1
                } else {
                    deck
                };
                let top = if s > 0. { deck.max(middle.unwrap_or(deck) + 0.05) } else { deck };
                let at = q.extend(high.min(top + 0.55 + s.max(0.) * 0.15));
                self.put(Corner::new(at, UP, kind as u8 | LAID, share).of(x, paint));
            }
            if let Some(before) = before {
                (0..n - 1).for_each(|c| self.quad([before + c, before + c + 1, first + c, first + c + 1]));
            }
            before = Some(first);
        }
        self.layer = Layer::Solid;
    }

    /// Metres from the end of a landmark's rails to that of the strip of a road they lie in: it covers the rails the ground's picture
    /// has there, and only where it fades are they seen. So these go on as far, and fade with it.
    pub fn road_under(&self, i: usize, e: usize, model: &ModelEnd, ends: &ModelEnds) -> f64 {
        let (base, file) = (self.base, &self.base.index.file);
        if file.pieces[i].way != Way::Tram {
            return 0.;
        }
        let tip = base.frame.metres(place(file.tip(i, e)));
        // (an end's place, and which way it runs out)
        let leaves = |i: usize, e: usize| {
            let at = base.line_of(&file.pieces[i], DVec2::ZERO).from(e, 0.);
            (at.p.xy(), way(if e == 0 { -at.d } else { at.d }))
        };
        let (along, mut most) = (leaves(i, e).1, 0.);
        for i in base.index.pieces(base.frame.degrees(tip - 12.), base.frame.degrees(tip + 12.)) {
            let r = &file.pieces[i];
            let painted = painted(r);
            for g in (0..2).filter(|_| painted > 0.) {
                let Some(end) = ends.get(&(r.id, g)) else { continue };
                let (at, out) = leaves(i, g);
                let (far, x) = ((tip - at).dot(out), (tip - at).dot(right(out)));
                if far.abs() < 6. && x > -end.deck.x && x < end.deck.y && out.dot(along) > 0.9 {
                    let strip = end.narrowing(DVec2::splat(painted / 2. + 0.1)) + end.on.unwrap_or(0.);
                    most = f64::max(most, strip - far - model.on.unwrap_or(0.));
                }
            }
        }
        most
    }
}
