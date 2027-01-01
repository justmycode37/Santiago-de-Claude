//! The signs of the map: which of its names and icons have room, and where each letter of them stands in a frame.
//!
//! A few times a second it is worked out which signs are seen (`Names::choose`); between that a frame only moves them
//! (`Names::draw`). They stand upright on the screen, or follow their line, and come and go softly.
use crate::build::{Place, SignKind};
use crate::camera::TileId;
use crate::land::Eye;
use crate::letters::{Block, Letters, Setting, BORDER, EM};
use crate::rule::Value;
use crate::sprite::{Picture, Sprite};
use crate::tile::{Spot, EXTENT};
use glam::DVec2;
use rustc_hash::FxHashMap;
use std::sync::Arc;

/// A quad as the graphics chip gets it (shaders/map.slang, `SignVertex`).
#[repr(C)]
#[derive(Clone, Copy, Debug, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Quad {
    middle: [f32; 2],
    half: [f32; 2],
    turn: [f32; 2],
    picture: [u16; 4],
    colour: [u8; 4],
    edge: [f32; 2],
}

impl Quad {
    /// A solid triangle fits in the same instance buffer as a glyph. The fourth
    /// corner repeats the third so the strip draws exactly one triangle.
    pub(crate) fn triangle([middle, half, turn]: [[f32; 2]; 3], colour: [u8; 4]) -> Self {
        Self { middle, half, turn, colour, picture: [0; 4], edge: [-2., 0.] }
    }
}

/// The signs of a tile that is in sight.
pub struct Source<'a> {
    pub id: TileId,
    pub signs: &'a [crate::build::Sign],
    pub kinds: &'a [Arc<SignKind>],
}

/// Seconds in which a sign comes or goes.
const FADE: f64 = 0.2;
/// So much a name along a line may turn, radians, over the height of its letters: more, and they stand in each other.
const BEND: f64 = 0.6;

struct Shown {
    layer: u16,
    text: Arc<str>,
    kind: Arc<SignKind>,
    block: Option<Arc<Block>>,
    stand: Stand,
    anchor: Anchor,
    /// 0…1, and where it goes.
    share: f64,
    is_there: bool,
}

#[derive(Clone)]
enum Stand {
    Spot(DVec2),
    /// A line, and how much of its length is before the middle of the name.
    Along(Arc<Vec<DVec2>>, f64),
}

/// Which point of the block is at the place: 0…1 from its left and its top; and how far it is moved from there, em.
#[derive(Clone, Copy, PartialEq)]
struct Anchor {
    at: [f32; 2],
    moved: [f32; 2],
    /// One of several it may stand at: then the room round the text keeps it off the place too, as in MapLibre.
    is_free: bool,
}

/// What is written, how, and in which typeface.
type BlockKey = (Arc<str>, Vec<u32>, Arc<str>);

#[derive(Default)]
pub struct Names {
    shown: Vec<Shown>,
    /// Texts that are set already.
    blocks: FxHashMap<BlockKey, Arc<Block>>,
    last: Option<f64>,
}

/// What a kind of sign is at a zoom.
#[derive(Clone, Copy)]
struct Now {
    icon: Option<Picture>,
    /// It is to have one that the sprite has not.
    lacks_icon: bool,
    icon_scale: f32,
    icon_turn: f64,
    icon_moved: [f32; 2],
    icon_anchor: [f32; 2],
    icon_opacity: f32,
    icon_room: f64,
    size: f32,
    opacity: f32,
    turn: f64,
    room: f64,
    /// How much larger it is than the style says, for being near.
    by: f32,
}

fn number(r: &crate::rule::Rule, zoom: f64) -> f32 {
    r.at(zoom).as_number().unwrap_or(0.) as f32
}

impl Now {
    fn of(kind: &SignKind, zoom: f64, sprite: &Sprite) -> Self {
        let l = &kind.look;
        let icon = l.icon.at(zoom);
        let name = icon.as_text().filter(|n| !n.is_empty());
        let icon = name.and_then(|n| sprite.picture(n));
        let size = number(&l.icon_size, zoom);
        Self {
            icon,
            lacks_icon: name.is_some() && icon.is_none(),
            icon_scale: icon.map_or(0., |i| size / i.ratio),
            icon_turn: number(&l.icon_turn, zoom).to_radians().into(),
            icon_moved: l.icon_moved.at(zoom).as_pair().unwrap_or_default().map(|v| v * size),
            icon_anchor: side(&l.icon_anchor.at(zoom)),
            icon_opacity: number(&l.icon_opacity, zoom).clamp(0., 1.),
            icon_room: number(&l.icon_room, zoom).into(),
            size: number(&l.size, zoom),
            opacity: number(&l.opacity, zoom).clamp(0., 1.),
            turn: number(&l.turn, zoom).to_radians().into(),
            room: number(&l.room, zoom).into(),
            by: 1.,
        }
    }
    /// As it is `share` as far away as the middle: smaller, but only half as much as the ground, or it could not be read.
    fn away(self, share: f64) -> Self {
        let by = (0.5 + 0.5 / share).min(1.6) as f32;
        Self {
            icon_scale: self.icon_scale * by,
            icon_moved: self.icon_moved.map(|v| v * by),
            size: self.size * by,
            by,
            ..self
        }
    }
    fn scale(&self) -> f32 {
        self.size / EM
    }
    fn icon_half(&self) -> DVec2 {
        let [w, h] = self.icon.map_or([0.; 2], |i| [f32::from(i.at[2]), f32::from(i.at[3])]);
        DVec2::new((w * self.icon_scale).into(), (h * self.icon_scale).into()) / 2.
    }
    /// From the place to the middle of the icon, before it is turned.
    fn icon_off(&self) -> DVec2 {
        let (half, a) = (self.icon_half(), self.icon_anchor);
        DVec2::new((0.5 - f64::from(a[0])) * half.x * 2., (0.5 - f64::from(a[1])) * half.y * 2.)
            + DVec2::new(self.icon_moved[0].into(), self.icon_moved[1].into())
    }
}

fn side(v: &Value) -> [f32; 2] {
    let name = v.as_text().unwrap_or("center");
    let x = if name.ends_with("left") {
        0.
    } else if name.ends_with("right") {
        1.
    } else {
        0.5
    };
    let y = if name.starts_with("top") {
        0.
    } else if name.starts_with("bottom") {
        1.
    } else {
        0.5
    };
    [x, y]
}

/// A box on the screen: its middle and half its size.
#[derive(Clone, Copy)]
struct Room(DVec2, DVec2);

impl Room {
    /// Round a block that is turned.
    fn turned(middle: DVec2, half: DVec2, turn: f64, more: f64) -> Self {
        let (s, c) = (turn.sin().abs(), turn.cos().abs());
        Self(middle, DVec2::new(half.x * c + half.y * s, half.x * s + half.y * c) + more)
    }
}

/// What is taken on the screen, by squares of it.
struct Taken {
    across: usize,
    cells: Vec<Vec<Room>>,
    size: DVec2,
}
const CELL: f64 = 64.;

impl Taken {
    fn new(size: DVec2) -> Self {
        let across = (size.x / CELL).ceil() as usize + 1;
        let down = (size.y / CELL).ceil() as usize + 1;
        Self { across, cells: vec![vec![]; across * down], size }
    }
    fn squares(&self, r: &Room) -> impl Iterator<Item = usize> + use<> {
        let cell = |v: f64, most: usize| ((v / CELL).max(0.) as usize).min(most - 1);
        let down = self.cells.len() / self.across;
        let (low, high) = (r.0 - r.1, r.0 + r.1);
        let (x0, x1) = (cell(low.x, self.across), cell(high.x, self.across));
        let (y0, y1) = (cell(low.y, down), cell(high.y, down));
        let across = self.across;
        (y0..=y1).flat_map(move |y| (x0..=x1).map(move |x| y * across + x))
    }
    fn is_free(&self, r: &Room) -> bool {
        self.squares(r).all(|i| self.cells[i].iter().all(|o| (r.0 - o.0).abs().cmpge(r.1 + o.1).any()))
    }
    /// Whether any of it is on the screen, or nearly.
    fn is_seen(&self, r: &Room) -> bool {
        (r.0 + r.1).cmpgt(DVec2::splat(-40.)).all() && (r.0 - r.1).cmplt(self.size + 40.).all()
    }
    fn take(&mut self, r: Room) {
        for i in self.squares(&r) {
            self.cells[i].push(r);
        }
    }
}

struct Candidate<'a> {
    source: usize,
    sign: &'a crate::build::Sign,
    number: usize,
    was_shown: bool,
}

impl Names {
    pub fn forget(&mut self) {
        self.blocks.clear();
        self.shown.clear();
    }

    /// Which signs are seen from here on.
    /// - `taken`: what lies over the map: left, top, right, bottom.
    /// - `giving`: the same of what makes way for the names of towns and villages.
    /// - Returns: whether all their letters are here.
    pub fn choose(
        &mut self,
        sources: &[Source],
        eye: &Eye,
        letters: &mut Letters,
        sprite: &Sprite,
        [taken, giving]: [&[[f64; 4]]; 2],
    ) -> bool {
        let camera = eye.camera;
        let zoom = camera.zoom;
        let mut room = Taken::new(camera.size);
        let mut given = Taken::new(camera.size);
        for (from, to) in [(taken, &mut room), (giving, &mut given)] {
            for t in from {
                let (low, high) = (DVec2::new(t[0], t[1]), DVec2::new(t[2], t[3]));
                to.take(Room((low + high) / 2., (high - low) / 2.));
            }
        }
        if self.blocks.len() > 6000 {
            self.blocks.clear();
        }
        let mut is_whole = true;
        // Who was there stays, where another of the same importance would take its room.
        let there: FxHashMap<(u16, Arc<str>), ()> =
            self.shown.iter().filter(|s| s.is_there).map(|s| ((s.layer, s.text.clone()), ())).collect();
        let mut candidates = vec![];
        for (source, s) in sources.iter().enumerate() {
            for (number, sign) in s.signs.iter().enumerate() {
                let kind = &s.kinds[usize::from(sign.look)];
                if zoom < kind.least.0 || zoom >= kind.most.0 {
                    continue;
                }
                let was_shown = match &sign.text {
                    crate::rule::Rule::Value(Value::Text(t)) => there.contains_key(&(sign.layer, t.clone())),
                    _ => false,
                };
                candidates.push(Candidate { source, sign, number, was_shown });
            }
        }
        candidates.sort_by(|a, b| {
            (b.sign.layer.cmp(&a.sign.layer))
                .then(a.sign.rank.total_cmp(&b.sign.rank))
                .then(b.was_shown.cmp(&a.was_shown))
                .then(sources[a.source].id.cmp(&sources[b.source].id))
                .then(a.number.cmp(&b.number))
        });
        let mut now: Vec<Vec<Option<Now>>> = sources.iter().map(|s| s.kinds.iter().map(|_| None).collect()).collect();
        let mut chosen: Vec<Shown> = vec![];
        // Where a text stands already: a street has its name again only so far away.
        let mut said: FxHashMap<Arc<str>, Vec<DVec2>> = FxHashMap::default();
        for c in candidates {
            let source = &sources[c.source];
            let kind = &source.kinds[usize::from(c.sign.look)];
            let is_free = |room: &Taken, r: &Room| room.is_free(r) && (kind.is_place || given.is_free(r));
            let now = *now[c.source][usize::from(c.sign.look)].get_or_insert_with(|| Now::of(kind, zoom, sprite));
            let text = match c.sign.text.at(zoom) {
                Value::Text(t) => t,
                Value::Number(n) => n.0.to_string().into(),
                _ => "".into(),
            };
            let has_text = !text.is_empty() && now.size > 0. && now.opacity > 0.;
            let icon = now.icon.filter(|_| now.icon_opacity > 0.);
            // (a name whose icon is still on its way would stand in the icon's place)
            if now.lacks_icon && !sprite.is_here {
                continue;
            }
            if !has_text && icon.is_none() {
                continue;
            }
            let (corner, side) = source.id.square();
            let world = |p: &Spot| corner + DVec2::new(p[0].into(), p[1].into()) / f64::from(EXTENT) * side;
            let spacing = f64::from(number(&kind.look.spacing, zoom));
            let stands: Vec<Stand> = match &c.sign.place {
                Place::Spot(p) => vec![Stand::Spot(world(p))],
                Place::Middle(line) => vec![Stand::Along(Arc::new(line.iter().map(world).collect()), 0.5)],
                Place::Line(line) => {
                    let line: Vec<DVec2> = line.iter().map(world).collect();
                    let long = length(&line) * camera.world();
                    if long < 12. {
                        continue;
                    }
                    let line = Arc::new(line);
                    // In its middle, then between that and its ends, and so on: those that are there stay as one zooms in.
                    // Twice as many places as names, for where the line is too bent or the room is taken.
                    let steps = 4usize << (long / spacing.max(50.)).max(1.).log2().floor().min(5.) as u32;
                    let mut at: Vec<usize> = (1..steps).collect();
                    at.sort_by_key(|i| std::cmp::Reverse(i.trailing_zeros()));
                    at.into_iter().map(|i| Stand::Along(line.clone(), i as f64 / steps as f64)).collect()
                }
            };
            for stand in stands {
                let place = match &stand {
                    Stand::Spot(p) => *p,
                    Stand::Along(line, share) => along(line, length(line) * share).0,
                };
                let Some((at, share)) = eye.see(place) else { continue };
                // (a name whose place is out of the picture may still reach into it; far behind, near the horizon, none is read)
                let margin = 150.;
                if at.min_element() < -margin || (at - camera.size).max_element() > margin || share > 3.5 {
                    continue;
                }
                let now = now.away(share);
                let is_line = matches!(stand, Stand::Along(..));
                if is_line && said.get(&text).is_some_and(|l| l.iter().any(|p| p.distance(at) < spacing * 0.8)) {
                    continue;
                }
                let anchors = anchors(kind, zoom);
                let mut block = None;
                if has_text {
                    match self.block(&text, kind, zoom, anchors[0].at[0], letters) {
                        Some(b) => block = Some(b),
                        None => {
                            is_whole = false;
                            break;
                        }
                    }
                }
                let icon_box = icon.map(|_| {
                    let turn = now.icon_turn + if kind.icon_turns { -camera.bearing.to_radians() } else { 0. };
                    Room::turned(at + turned(now.icon_off(), turn), now.icon_half(), turn, now.icon_room)
                });
                if icon_box.is_some_and(|b| !is_free(&room, &b)) {
                    continue;
                }
                let follows = kind.text_turns && is_line;
                let mut boxes = vec![];
                let anchor = match (&block, follows) {
                    (Some(b), true) => {
                        let Stand::Along(line, share) = &stand else { continue };
                        let Some(letters) = follow(line, *share, b, now.scale(), eye) else { continue };
                        let half = f64::from(now.size) * 0.5;
                        boxes.extend(letters.iter().map(|l| Room(l.0, DVec2::splat(half + now.room))));
                        boxes.iter().all(|b| is_free(&room, b)).then_some(anchors[0])
                    }
                    (Some(b), false) => anchors.iter().copied().find(|a| {
                        let turn = text_turn(kind, &now, camera);
                        let (off, half) = stands_at(b, a, &now);
                        let r = Room::turned(at + turned(off, turn), half, turn, now.room);
                        let free = is_free(&room, &r);
                        if free {
                            boxes = vec![r];
                        }
                        free
                    }),
                    (None, _) => Some(anchors[0]),
                };
                let Some(anchor) = anchor else { continue };
                boxes.extend(icon_box);
                if !boxes.iter().any(|b| room.is_seen(b)) {
                    continue;
                }
                boxes.into_iter().for_each(|b| room.take(b));
                if is_line {
                    said.entry(text.clone()).or_default().push(at);
                }
                chosen.push(Shown {
                    layer: c.sign.layer,
                    text: text.clone(),
                    kind: kind.clone(),
                    block,
                    stand,
                    anchor,
                    share: 0.,
                    is_there: true,
                });
            }
        }
        if !is_whole && !self.shown.is_empty() {
            // (letters are on their way: what stands stays until then, or it would go and come back)
            return false;
        }
        self.replace(chosen, eye);
        is_whole
    }

    /// The new ones take over from those that said the same at about the same place.
    fn replace(&mut self, mut chosen: Vec<Shown>, eye: &Eye) {
        let at = |s: &Shown| {
            let place = match &s.stand {
                Stand::Spot(p) => *p,
                Stand::Along(line, share) => along(line, length(line) * share).0,
            };
            eye.spot(place).map(|p| p.0)
        };
        let mut old: FxHashMap<(u16, Arc<str>), Vec<Shown>> = FxHashMap::default();
        for s in self.shown.drain(..) {
            old.entry((s.layer, s.text.clone())).or_default().push(s);
        }
        for s in &mut chosen {
            let Some(same) = old.get_mut(&(s.layer, s.text.clone())) else { continue };
            let here = at(s);
            let near = |o: &Shown| here.zip(at(o)).map_or(f64::MAX, |(a, b)| a.distance(b));
            let Some((i, far)) = same.iter().map(near).enumerate().min_by(|a, b| a.1.total_cmp(&b.1)) else { continue };
            if far < 30. {
                s.share = same.swap_remove(i).share;
            }
        }
        let gone = old.into_values().flatten().filter(|s| s.share > 0.).map(|s| Shown { is_there: false, ..s });
        self.shown = gone.collect();
        // (the most important last, over the others)
        self.shown.extend(chosen.into_iter().rev());
    }

    fn block(
        &mut self,
        text: &Arc<str>,
        kind: &SignKind,
        zoom: f64,
        side: f32,
        letters: &mut Letters,
    ) -> Option<Arc<Block>> {
        let l = &kind.look;
        let font: Arc<str> = match l.font.at(zoom) {
            Value::List(f) => f.first().and_then(Value::as_text).unwrap_or_default().into(),
            _ => "".into(),
        };
        let justify = match l.justify.at(zoom).as_text() {
            Some("left") => 0.,
            Some("right") => 1.,
            Some("auto") => side,
            _ => 0.5,
        };
        // (one kind along a line is never broken)
        let how = Setting {
            font: font.clone(),
            line: number(&l.line, zoom),
            widest: if kind.text_turns { 0. } else { number(&l.widest, zoom) },
            apart: number(&l.apart, zoom),
            justify,
        };
        let case = l.case.at(zoom);
        let upper = case.as_text() == Some("uppercase");
        let numbers = [how.line, how.widest, how.apart, how.justify, f32::from(u8::from(upper))].map(f32::to_bits);
        let key = (text.clone(), numbers.to_vec(), font);
        if let Some(b) = self.blocks.get(&key) {
            return Some(b.clone());
        }
        let words = if upper { text.to_uppercase() } else { text.to_string() };
        let block = Arc::new(letters.set(&words, &how)?);
        self.blocks.insert(key, block.clone());
        Some(block)
    }

    /// The quads of a frame. - Returns: whether something is still coming or going.
    pub fn draw(&mut self, eye: &Eye, sprite: &Sprite, ratio: f64, at: f64, out: &mut Vec<Quad>) -> bool {
        let step = self.last.map_or(0., |l| (at - l).clamp(0., 0.1)) / FADE;
        self.last = Some(at);
        let mut moves = false;
        self.shown.retain_mut(|s| {
            s.share = if s.is_there { (s.share + step).min(1.) } else { s.share - step };
            moves |= s.share < 1.;
            s.share > 0. || s.is_there
        });
        for s in &self.shown {
            s.draw(eye, sprite, ratio, out);
        }
        moves
    }

    /// Where the names of towns and villages stand: left, top, right, bottom.
    pub fn places(&self, eye: &Eye, sprite: &Sprite) -> Vec<[f64; 4]> {
        let mut out = vec![];
        for s in self.shown.iter().filter(|s| s.is_there && s.kind.is_place) {
            let (Stand::Spot(place), Some(block)) = (&s.stand, &s.block) else { continue };
            let Some((at, share)) = eye.spot(*place) else { continue };
            let now = Now::of(&s.kind, eye.camera.zoom, sprite).away(share);
            let (off, half) = stands_at(block, &s.anchor, &now);
            let (low, high) = (at + off - half, at + off + half);
            out.push([low.x, low.y, high.x, high.y]);
        }
        out
    }

    /// Whether a sign stands there that is all seen.
    pub fn count(&self) -> usize {
        self.shown.iter().filter(|s| s.is_there).count()
    }
}

fn anchors(kind: &SignKind, zoom: f64) -> Vec<Anchor> {
    let l = &kind.look;
    let away = number(&l.away, zoom);
    let moved = l.moved.at(zoom).as_pair().unwrap_or_default();
    let anchor = |v: &Value, is_free: bool| {
        let at = side(v);
        if away <= 0. {
            return Anchor { at, moved, is_free };
        }
        // (so far from the place, whichever way: a text's lower edge has room under its letters already)
        const UNDER: f32 = 7. / EM;
        let far = if at[0] != 0.5 && at[1] != 0.5 { away / std::f32::consts::SQRT_2 } else { away };
        let x = (0.5 - at[0]) * 2. * far;
        let y = (0.5 - at[1]) * 2. * (far - UNDER);
        Anchor { at, moved: [x, y], is_free }
    };
    match l.anchors.at(zoom) {
        Value::List(l) if !l.is_empty() => l.iter().map(|a| anchor(a, true)).collect(),
        _ => vec![anchor(&l.anchor.at(zoom), false)],
    }
}

fn text_turn(kind: &SignKind, now: &Now, camera: &crate::Camera) -> f64 {
    now.turn + if kind.text_turns { -camera.bearing.to_radians() } else { 0. }
}
fn turned(p: DVec2, angle: f64) -> DVec2 {
    DVec2::from_angle(angle).rotate(p)
}

/// From the place to the middle of a block, and half its size.
fn stands_at(b: &Block, a: &Anchor, now: &Now) -> (DVec2, DVec2) {
    let scale = now.scale();
    let half = b.size.map(|s| f64::from(s * scale / 2.));
    let room = if a.is_free { now.room } else { 0. };
    let off = |i: usize| f64::from(0.5 - a.at[i]) * 2. * (half[i] + room) + f64::from(a.moved[i] * EM * scale);
    (DVec2::new(off(0), off(1)), half.into())
}

fn length(line: &[DVec2]) -> f64 {
    line.windows(2).map(|w| w[0].distance(w[1])).sum()
}
/// A point of a line, and which way it goes there.
fn along(line: &[DVec2], mut far: f64) -> (DVec2, DVec2) {
    for w in line.windows(2) {
        let long = w[0].distance(w[1]);
        if far <= long && long > 0. {
            return (w[0].lerp(w[1], far / long), (w[1] - w[0]) / long);
        }
        far -= long;
    }
    (line.last().copied().unwrap_or_default(), DVec2::X)
}

/// Where each letter of a name along a line has its middle, and how it is turned; `None` where the line is too short or
/// too bent there.
pub(crate) fn follow(line: &[DVec2], share: f64, block: &Block, scale: f32, eye: &Eye) -> Option<Vec<(DVec2, f64)>> {
    let scale = f64::from(scale);
    let half = f64::from(block.size[0]) * scale / 2.;
    // The piece of the line that is needed, on the screen: from the middle both ways.
    let middle = length(line) * share;
    let mut walked = 0.;
    let mut split = 0;
    for (i, w) in line.windows(2).enumerate() {
        let long = w[0].distance(w[1]);
        split = i;
        if walked + long >= middle {
            break;
        }
        walked += long;
    }
    let centre = eye.spot(along(line, middle).0)?.0;
    let reach = |points: &mut dyn Iterator<Item = &DVec2>| {
        let (mut out, mut last, mut far) = (vec![], centre, 0.);
        for p in points {
            let p = eye.spot(*p)?.0;
            far += p.distance(last);
            last = p;
            out.push(p);
            if far >= half {
                return Some(out);
            }
        }
        None
    };
    let mut path = reach(&mut line[..=split].iter().rev())?;
    path.reverse();
    let before = length(&path) + path.last().map_or(0., |p| p.distance(centre));
    path.push(centre);
    path.extend(reach(&mut line[split + 1..].iter())?);

    let runs = |from: f64, to: f64| along(&path, to).0 - along(&path, from).0;
    // Upside down it is read from the other end.
    let whole = runs(before - half, before + half);
    let flip = whole.x < 0. || (whole.x.abs() < 1e-9 && whole.y > 0.);
    let way = if flip { -1. } else { 1. };
    if bend(&path, before - half, before + half, f64::from(EM) * scale) > BEND {
        return None;
    }
    let mut out: Vec<(DVec2, f64)> = Vec::with_capacity(block.letters.len());
    for l in &block.letters {
        let wide = f64::from(l.letter.wide * l.scale) * scale;
        let x = f64::from(l.x) * scale + wide / 2. - half;
        let at = before + x * way;
        let step = (wide / 2.).max(1.5);
        let d = runs(at - step * way, at + step * way);
        let angle = d.y.atan2(d.x);
        out.push((along(&path, at).0, angle));
    }
    Some(out)
}

/// The most a line turns between `from` and `to`, all its corners within `near` of each other added up.
fn bend(line: &[DVec2], from: f64, to: f64, near: f64) -> f64 {
    let (mut far, mut most) = (0., 0f64);
    let mut corners: Vec<(f64, f64)> = vec![];
    for w in line.windows(3) {
        far += w[0].distance(w[1]);
        let (a, b) = (w[1] - w[0], w[2] - w[1]);
        if far < from || far > to || a == DVec2::ZERO || b == DVec2::ZERO {
            continue;
        }
        corners.push((far, a.angle_to(b)));
        corners.retain(|c| far - c.0 < near);
        most = most.max(corners.iter().map(|c| c.1).sum::<f64>().abs());
    }
    most
}

impl Shown {
    fn draw(&self, eye: &Eye, sprite: &Sprite, ratio: f64, out: &mut Vec<Quad>) {
        let camera = eye.camera;
        let zoom = camera.zoom;
        let place = match &self.stand {
            Stand::Spot(p) => *p,
            Stand::Along(line, share) => along(line, length(line) * share).0,
        };
        let Some((at, share)) = eye.spot(place) else { return };
        let now = Now::of(&self.kind, zoom, sprite).away(share);
        // (what stands upright stands on whole pixels while nothing turns, or its letters are soft)
        let whole = |p: DVec2| (p * ratio).round() / ratio;
        if let Some(icon) = now.icon {
            let turn = now.icon_turn + if self.kind.icon_turns { -camera.bearing.to_radians() } else { 0. };
            let half = now.icon_half();
            let mut middle = at + turned(now.icon_off(), turn);
            if turn == 0. {
                middle = whole(middle - half) + half;
            }
            out.push(Quad {
                middle: middle.as_vec2().into(),
                half: half.as_vec2().into(),
                turn: DVec2::from_angle(turn).as_vec2().into(),
                picture: icon.at,
                colour: [255, 255, 255, byte(now.icon_opacity * self.share as f32)],
                edge: [-1., 0.],
            });
        }
        let Some(block) = &self.block else { return };
        let scale = now.scale();
        if scale <= 0. {
            return;
        }
        let mut letters: Vec<(DVec2, f64, &crate::letters::Set)> = vec![];
        let is_line = matches!(self.stand, Stand::Along(..));
        if self.kind.text_turns && is_line {
            let Stand::Along(line, share) = &self.stand else { return };
            let Some(places) = follow(line, *share, block, scale, eye) else { return };
            // The middle of a line of capitals lies on the line.
            for ((p, angle), l) in places.into_iter().zip(&block.letters) {
                let up = f64::from(l.y - block.size[1] / 2.) * f64::from(scale);
                let pen = p + turned(DVec2::new(-f64::from(l.letter.wide * l.scale * scale) / 2., up), angle);
                letters.push((pen, angle, l));
            }
        } else {
            let turn = text_turn(&self.kind, &now, camera);
            let (off, half) = stands_at(block, &self.anchor, &now);
            let mut corner = at + turned(off - half, turn);
            if turn == 0. {
                corner = whole(corner);
            }
            letters.extend(block.letters.iter().map(|l| {
                let p = DVec2::new(f64::from(l.x * scale), f64::from(l.y * scale));
                (corner + turned(p, turn), turn, l)
            }));
        }
        let l = &self.kind.look;
        let shown = now.opacity * self.share as f32;
        let ink = |r: &crate::rule::Rule| {
            let [r, g, b, a] = r.at(zoom).as_colour().unwrap_or([0.; 4]);
            let by = if a > 0. { 1. / a } else { 0. };
            [byte(r * by), byte(g * by), byte(b * by), byte(a * shown)]
        };
        let (ink, halo) = (ink(&l.colour), ink(&l.halo));
        write_letters(
            out,
            &letters,
            scale,
            ratio,
            ink,
            halo,
            number(&l.halo_width, zoom) * now.by,
            number(&l.halo_blur, zoom) * now.by,
        );
    }
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn write_letters(
    out: &mut Vec<Quad>,
    letters: &[(DVec2, f64, &crate::letters::Set)],
    scale: f32,
    ratio: f64,
    ink: [u8; 4],
    halo: [u8; 4],
    wide: f32,
    blur: f32,
) {
    // Distances in a letter's picture: 1/8 a pixel of the font file, 0.75 at the edge. As MapLibre has them.
    const EDGE: f32 = 0.75;
    let soft = 0.105 / ratio as f32 / scale;
    let mut write = |colour: [u8; 4], edge: [f32; 2]| {
        if colour[3] == 0 {
            return;
        }
        for (pen, angle, s) in letters {
            let [_, _, w, h] = s.letter.at;
            if w == 0 {
                continue;
            }
            let by = f64::from(scale * s.scale);
            let half = DVec2::new(w.into(), h.into()) / 2. * by;
            let low = DVec2::new((s.letter.left - BORDER).into(), (-s.letter.top - BORDER).into()) * by;
            out.push(Quad {
                middle: (*pen + turned(low + half, *angle)).as_vec2().into(),
                half: half.as_vec2().into(),
                turn: DVec2::from_angle(*angle).as_vec2().into(),
                picture: s.letter.at,
                colour,
                edge,
            });
        }
    };
    if wide > 0. {
        write(halo, [(6. - wide / scale) / 8., (blur * 1.19 / 8.) / scale + soft]);
    }
    write(ink, [EDGE, soft]);
}

fn byte(v: f32) -> u8 {
    (v * 255.).round().clamp(0., 255.) as u8
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::build::Sign;
    use crate::rule::{Bits, Rule};
    use crate::style::{Paint, Style};

    #[test]
    fn a_village_keeps_its_name_where_the_host_has_a_sign() {
        let layer = |of: &str| {
            serde_json::json!({"id": of, "type": "symbol", "source": "map", "source-layer": of,
                "layout": {"text-field": of, "text-font": ["F"]}})
        };
        let style = serde_json::json!({"sources": {"map": {"type": "vector", "tiles": ["t"]}},
            "layers": [layer("poi"), layer("place")]});
        let style = Style::read(&style.to_string()).unwrap();
        let kinds: Vec<_> = (style.layers.iter())
            .map(|l| {
                let Paint::Sign(rules) = &l.paint else { panic!() };
                let (least, most) = (Bits(0.), Bits(99.));
                let is_place = l.from == "place";
                Arc::new(SignKind {
                    least,
                    most,
                    text_turns: false,
                    icon_turns: false,
                    is_place,
                    look: rules.look.clone(),
                })
            })
            .collect();
        let sign = |layer: u16, x: f32| Sign {
            layer,
            look: layer,
            rank: 0.,
            text: Rule::Value(Value::Text(["Café", "Wengen"][usize::from(layer)].into())),
            place: Place::Spot([x, EXTENT / 2.]),
        };
        let signs = [sign(0, EXTENT * 0.25), sign(1, EXTENT * 0.75)];
        let id = TileId { z: 0, x: 0, y: 0 };
        let camera = crate::Camera {
            middle: DVec2::splat(0.5),
            zoom: 0.,
            bearing: 0.,
            pitch: 0.,
            size: DVec2::splat(512.),
            covered: [0.; 4],
        };
        let eye = Eye::new(&camera, None);
        let mut letters = Letters::new();
        letters.add(("F".into(), 0), None);
        let mut chosen = |room: [&[[f64; 4]]; 2]| {
            let mut names = Names::default();
            let sources = [Source { id, signs: &signs, kinds: &kinds }];
            assert!(names.choose(&sources, &eye, &mut letters, &Sprite::none(), room));
            let texts: Vec<_> = names.shown.iter().map(|s| s.text.to_string()).collect();
            (texts, names.places(&eye, &Sprite::none()))
        };
        let all = [[0., 0., 512., 512.]];
        let (texts, places) = chosen([&[], &[]]);
        assert_eq!(texts, ["Wengen", "Café"].map(String::from).into_iter().rev().collect::<Vec<_>>());
        let [[l, t, r, b]] = places[..] else { panic!("{places:?}") };
        assert_eq!(((l + r) / 2., (t + b) / 2.), (384., 256.));
        assert_eq!(chosen([&[], &all]).0, ["Wengen"]);
        assert!(chosen([&all, &[]]).0.is_empty());
    }
}
