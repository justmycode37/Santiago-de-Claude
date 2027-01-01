//! One cableway as a line in space: over its supports from the lower to the upper station, with the sag between them. What is
//! drawn of its ropes and what hangs on them are the same line, to the centimetre.
use super::{File, Kind, Line, On, Spot, UNIT};
use glam::{DVec2, DVec3};
use kante_works::{Frame, Rect};
use serde::{Deserialize, Serialize};

/// How far a piece may lie off the curve, metres.
pub const FINE: f64 = 0.2;
/// Metres the floor of a plain cabin hangs below its rope: that of a tall one, and of what goes round.
pub const ARM: f64 = 6.4;
const SHORT_ARM: f64 = 4.7;
/// Metres a cabin reaches from its rope to the side, with some air; and metres under its floor that are free of trees.
const SIDE: f64 = 2.2;
const AIR: f64 = 1.5;

/// Where a rope lies on something, or changes its way.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Stay {
    /// Metres round the lower station, and above the sea: the middle between the two directions, the ground there, and the rope.
    pub p: DVec2,
    pub ground: f64,
    pub rope: f64,
    pub on: On,
    /// Metres a mast's foot is further up the line than its head, and the land there above the sea.
    pub lean: f64,
    pub foot: f64,
    /// To the right of the way up, across the angle the line makes here; longer than 1 in a bend, so that the ropes stay as far
    /// apart between the supports.
    pub right: DVec2,
    /// Metres from the lower station, on the map.
    pub along: f64,
    /// In the middle of the span that begins here, and in how many straight pieces that is drawn.
    pub sag: f64,
    pub pieces: u32,
}
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Rope {
    pub frame: Frame,
    /// Two at least.
    pub stays: Vec<Stay>,
    /// From the middle to each direction's rope, metres.
    pub half: f64,
}

fn pieces(sag: f64) -> u32 {
    ((sag / FINE).sqrt().ceil() as u32).clamp(1, 40)
}
fn right_of(way: DVec2) -> DVec2 {
    DVec2::new(way.y, -way.x)
}

impl Rope {
    /// `None`: one that has no length.
    pub fn new(line: &Line, spots: &[Spot]) -> Option<Self> {
        let place = |s: &Spot| DVec2::new(s.at.x as f64, s.at.y as f64) / UNIT;
        let all = spots.get(line.spots.clone())?;
        let frame = Frame::new(place(all.first()?));
        let mut stays: Vec<Stay> = vec![];
        for s in all {
            let [ground, rope, sag, lean, foot] = [s.at.z, s.rope, s.sag, s.lean, s.foot].map(|v| v as f64 / 10.);
            let mut new = Stay {
                p: frame.metres(place(s)),
                ground,
                rope,
                on: s.on,
                lean,
                foot,
                right: DVec2::X,
                along: 0.,
                sag: sag.max(0.),
                pieces: pieces(sag.max(0.)),
            };
            if let Some(last) = stays.last_mut() {
                let long = last.p.distance(new.p);
                // (twice the same place has no direction)
                if long <= 0.5 {
                    (last.sag, last.pieces) = (new.sag, new.pieces);
                    if new.on == On::Station {
                        last.on = On::Station;
                    }
                    continue;
                }
                new.along = last.along + long;
            }
            stays.push(new);
        }
        let last = stays.len().checked_sub(1).filter(|n| *n > 0)?;
        let ways: Vec<_> = stays.windows(2).map(|w| (w[1].p - w[0].p).normalize()).collect();
        for (i, s) in stays.iter_mut().enumerate() {
            let (came, goes) = (ways[i.max(1) - 1], ways[i.min(last - 1)]);
            let d = if (came + goes).length() > 0.2 { (came + goes).normalize() } else { goes };
            s.right = right_of(d) / d.dot(goes).max(0.7);
        }
        Some(Self { frame, stays, half: line.gauge / 2. })
    }

    pub fn length(&self) -> f64 {
        self.stays[self.stays.len() - 1].along
    }
    /// The span a place of the line is in.
    fn span(&self, s: f64) -> usize {
        self.stays.partition_point(|a| a.along <= s).clamp(1, self.stays.len() - 1) - 1
    }
    /// Metres above the sea a share of the way along a span, on the pieces it is drawn in.
    fn height(&self, i: usize, t: f64) -> f64 {
        let (a, b) = (&self.stays[i], &self.stays[i + 1]);
        let n = f64::from(a.pieces);
        let k = (t * n).floor().min(n - 1.);
        let curve = |t: f64| a.rope + (b.rope - a.rope) * t - 4. * a.sag * t * (1. - t);
        let (from, to) = (curve(k / n), curve((k + 1.) / n));
        from + (to - from) * (t * n - k)
    }
    /// The rope so many metres along the line; beyond a station straight on and level.
    /// - `across`: metres to the right of the way up: `half` for the rope of one direction, `-half` for the other's, 0 for the
    ///   middle between them
    pub fn at(&self, s: f64, across: f64) -> DVec3 {
        let on = s.clamp(0., self.length());
        let i = self.span(on);
        let (a, b) = (&self.stays[i], &self.stays[i + 1]);
        let (way, long) = (b.p - a.p, b.along - a.along);
        let t = (on - a.along) / long;
        let p = a.p + way * t + a.right.lerp(b.right, t) * across + way / long * (s - on);
        p.extend(self.height(i, t))
    }
    /// Which way the line goes there, of one metre, up the line. (It turns within some metres at a support, as the cabin on it
    /// does.)
    pub fn toward(&self, s: f64) -> DVec2 {
        const TURN: f64 = 3.;
        let on = s.clamp(0., self.length());
        let ends = [(on - TURN).max(0.), (on + TURN).min(self.length())].map(|s| self.at(s, 0.).truncate());
        (ends[1] - ends[0]).normalize()
    }
    /// How steep the rope is before and after a support: metres up for each along, in the piece at it.
    pub fn slopes(&self, i: usize) -> [f64; 2] {
        let piece = |i: usize| (self.stays[i + 1].along - self.stays[i].along) / f64::from(self.stays[i].pieces);
        let share = |i: usize| 1. / f64::from(self.stays[i].pieces);
        let rope = self.stays[i].rope;
        let before = (i > 0).then(|| (rope - self.height(i - 1, 1. - share(i - 1))) / piece(i - 1));
        let after = (i + 1 < self.stays.len()).then(|| (self.height(i, share(i)) - rope) / piece(i));
        [before.or(after), after.or(before)].map(Option::unwrap_or_default)
    }
    /// How far along the line the nearest place of it is, and how far that is.
    /// - `p`: metres round the lower station
    pub fn project(&self, p: DVec2) -> [f64; 2] {
        let one = |w: &[Stay]| {
            let d = w[1].p - w[0].p;
            let t = ((p - w[0].p).dot(d) / d.length_squared()).clamp(0., 1.);
            [w[0].along + (w[1].along - w[0].along) * t, p.distance(w[0].p + d * t)]
        };
        self.stays.windows(2).map(one).min_by(|a, b| a[1].total_cmp(&b[1])).unwrap_or_default()
    }
}

/// A cableway of the file that can be drawn, and Mercator's square round it.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Cable {
    pub kind: Kind,
    pub id: u32,
    /// That carry, for each direction.
    pub ropes: u8,
    pub rope: Rope,
    pub rect: Rect,
}
/// Where a cabin hangs that goes along at some place: on Mercator's square and metres above the sea, both of its rope; and which
/// way that goes there, one metre east and north.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Hung {
    /// The cableway (`Cable::id`).
    pub line: u32,
    pub place: DVec2,
    pub sea: f64,
    pub toward: DVec2,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Index(pub Vec<Cable>);
impl Index {
    pub fn new(file: &File) -> Self {
        let one = |line: &Line| {
            let rope = Rope::new(line, &file.spots)?;
            let mut rect = Rect::NONE;
            rope.stays.iter().for_each(|s| rect.add(rope.frame.mercator(s.p)));
            let rect = rect.wider((rope.half + 6.) * rope.frame.metre);
            Some(Cable { kind: line.kind, id: line.id, ropes: line.ropes, rope, rect })
        };
        Self(file.lines.iter().filter_map(one).collect())
    }
    /// Those in a part of Mercator's square.
    pub fn within(&self, part: &Rect) -> Self {
        Self(self.0.iter().filter(|c| c.rect.meets(part)).cloned().collect())
    }

    /// The rope a cabin is on that goes along at a place: its way on the map may be a straight line or only roughly the
    /// cableway's, so it may be beside it by so many metres. It is on the right of the way one goes, as on roads: which way
    /// round a rope goes is in no open data.
    /// - `toward`: where it goes, metres east and north; zero: not known, then it is in the middle between both ropes
    pub fn hung(&self, at: DVec2, toward: DVec2, room: f64) -> Option<Hung> {
        let long = toward.length();
        let one = |c: &Cable| {
            let (r, reach) = (&c.rope, c.rope.half + room);
            let near = c.rect.wider(reach * r.frame.metre);
            if c.kind == Kind::Drag || at.cmplt(near.low).any() || at.cmpgt(near.high).any() {
                return None;
            }
            let p = (at - r.frame.at) / r.frame.metre;
            let [along, away] = r.project(DVec2::new(p.x, -p.y));
            let way = r.toward(along);
            if away >= reach || way.dot(toward).abs() < 0.8 * long {
                return None;
            }
            let side = if long > 0. { way.dot(toward).signum() } else { 0. };
            let on = r.at(along, side * r.half);
            let toward = if side < 0. { -way } else { way };
            // (one for goods only where none carries people)
            let far = away + if c.kind == Kind::Goods { 2. * room } else { 0. };
            Some((far, Hung { line: c.id, place: r.frame.mercator(on.truncate()), sea: on.z, toward }))
        };
        self.0.iter().filter_map(one).min_by(|a, b| a.0.total_cmp(&b.0)).map(|(_, h)| h)
    }

    /// The cableway another map's line of a lift is: at least three of five places on the line are beside it.
    /// - `line`: on Mercator's square
    pub fn lift(&self, line: &[DVec2]) -> Option<&Cable> {
        const NEAR: f64 = 25.;
        let long: Vec<f64> = line.windows(2).map(|w| w[0].distance(w[1])).collect();
        let place = |share: f64| {
            let mut left = share * long.iter().sum::<f64>();
            for (w, l) in line.windows(2).zip(&long) {
                if left <= *l {
                    return w[0].lerp(w[1], left / l.max(1e-15));
                }
                left -= l;
            }
            line[line.len() - 1]
        };
        let places = [0.1, 0.3, 0.5, 0.7, 0.9].map(place);
        let one = |c: &'_ Cable| {
            let (f, near) = (&c.rope.frame, c.rect.wider(NEAR * c.rope.frame.metre));
            let away = |p: &DVec2| {
                let is_in = p.cmpge(near.low).all() && p.cmple(near.high).all();
                is_in.then(|| c.rope.project((*p - f.at) / f.metre * DVec2::new(1., -1.))[1]).filter(|a| *a < NEAR)
            };
            let all: Vec<f64> = places.iter().filter_map(away).collect();
            (all.len(), all.iter().sum::<f64>())
        };
        (self.0.iter().filter(|c| c.kind != Kind::Goods).map(|c| (one(c), c)))
            .filter(|((n, _), _)| *n >= 3)
            .min_by(|((n, a), _), ((m, b), _)| m.cmp(n).then(a.total_cmp(b)))
            .map(|(_, c)| c)
    }

    /// Where cabins go over a part of the land.
    pub fn lanes(&self, part: &Rect) -> Lanes<'_> {
        let mut out = vec![];
        for c in self.0.iter().filter(|c| !c.kind.is_slim()) {
            let (r, tall) = (&c.rope, matches!(c.kind, Kind::Tram | Kind::Funitel));
            let part = part.wider(20. * r.frame.metre);
            if !c.rect.meets(&part) {
                continue;
            }
            for w in r.stays.windows(2) {
                let mut span = Rect::NONE;
                w.iter().for_each(|s| span.add(r.frame.mercator(s.p)));
                if span.meets(&part) {
                    out.push(Lane {
                        rope: r,
                        ends: [w[0].p, w[1].p],
                        along: [w[0].along, w[1].along],
                        down: if tall { ARM } else { SHORT_ARM } + AIR,
                    });
                }
            }
        }
        Lanes(out)
    }
}

/// Where cabins go, and how low. In nature a lane is cut for them, and the scan of the trees has it nearly everywhere; some
/// crowns still reach into it, as how wide one is nobody has measured.
pub struct Lanes<'a>(Vec<Lane<'a>>);
struct Lane<'a> {
    rope: &'a Rope,
    ends: [DVec2; 2],
    along: [f64; 2],
    /// Metres below the rope that are free.
    down: f64,
}
impl Lanes<'_> {
    /// Metres above the sea a crown so broad may reach at a place of Mercator's square; `None`: no cabin comes near it.
    pub fn highest(&self, p: DVec2, broad: f64) -> Option<f64> {
        let one = |l: &Lane| {
            let f = &l.rope.frame;
            let q = (p - f.at) / f.metre * DVec2::new(1., -1.);
            let d = l.ends[1] - l.ends[0];
            let t = ((q - l.ends[0]).dot(d) / d.length_squared()).clamp(0., 1.);
            let is_under = q.distance(l.ends[0] + d * t) < l.rope.half + SIDE + broad;
            is_under.then(|| l.rope.at(l.along[0] + (l.along[1] - l.along[0]) * t, 0.).z - l.down)
        };
        self.0.iter().filter_map(one).min_by(f64::total_cmp)
    }
}
