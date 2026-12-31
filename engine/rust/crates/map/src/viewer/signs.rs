//! What is written in a station by itself: what each sign says and how it looks. Which of them there is room for, and where, is
//! told by kante_station's `viewer::labels`.
use super::look::Look;
use super::make::Head;
use super::trip::{Role, Step, Trip, Vehicle, Words};
use super::Scene;
use crate::layers::Frame;
use crate::transit::paint::{art, glyph, plate, rgba};
use glam::{DMat4, DVec2, DVec3};
use kante_station::architecture::levels::signs::signed;
use kante_station::architecture::viewer::labels::{Item, Labels, View};
use kante_ways::cues::{beacon, Cue};
use kante_ways::level_number;

/// A name or a sign, and how it looks.
#[derive(Clone, Default, PartialEq)]
pub struct Label {
    /// As the rules for the room know it (`labels::Item`), and whether it is the traveller's own.
    pub kind: &'static str,
    pub chosen: bool,
    pub text: String,
    /// Said more quietly before and after it.
    pub before: String,
    pub after: String,
    pub glyph: &'static str,
    /// The sign the other way round: an escalator down.
    pub mirrored: bool,
    pub closed: bool,
    /// Where its foot is, and the height of its floor, in the scene.
    pub at: DVec3,
    pub floor: f64,
    pub priority: f64,
    pub near: f64,
    pub room: Option<usize>,
    pub aside: bool,
}

pub fn tag(head: &Head, level: f64) -> String {
    let floors: Vec<_> = head.floors.iter().map(|f| f.level.clone()).collect();
    signed(level_number(&floors, level))
}
/// "−1 Underpasses".
pub fn level_name(head: &Head, words: &Words, level: f64) -> String {
    let find = |id: f64| head.floors.iter().find(|f| f.level.id == id);
    match find(level).or_else(|| find(level.round())) {
        Some(f) if !f.level.name.is_empty() => format!("{} {}", tag(head, f.level.id), words.say(&f.level.name)),
        Some(f) => tag(head, f.level.id),
        None => tag(head, level),
    }
}
pub fn arrow(s: &Step, cue: Option<&Cue>) -> &'static str {
    match s.dir.as_deref() {
        Some("up") => "↑",
        Some("down") => "↓",
        _ if cue.is_some_and(|c| c.level_change) => {
            if s.to_level > s.level {
                "↑"
            } else {
                "↓"
            }
        }
        _ => "",
    }
}
fn kind_name(kind: &str) -> &'static str {
    match kind {
        "escalator" => "Escalator",
        "stairs" => "Stairs",
        "elevator" => "Lift",
        "ramp" => "Ramp",
        "arrive" => "Arrive",
        _ => "Walk",
    }
}
fn kind_glyph(kind: &str) -> &'static str {
    match kind {
        "escalator" => "escalator",
        "stairs" => "stairs",
        "elevator" => "lift",
        "ramp" => "ramp",
        _ => "",
    }
}
/// A ticket machine and the like: its English name, and its sign.
fn facility(kind: &str) -> (String, &'static str) {
    let known = match kind {
        "tickets" => ("Tickets", "ticket"),
        "toilets" => ("Toilets", "wc"),
        "info" => ("Information", "info"),
        "meeting-point" => ("Meeting point", "people"),
        "lockers" => ("Lockers", "lock"),
        _ => {
            let mut rest = kind.replace('-', " ");
            if let Some(first) = rest.get_mut(..1) {
                first.make_ascii_uppercase();
            }
            return (rest, "pin");
        }
    };
    (known.0.to_owned(), known.1)
}
/// "Platform 7", "Tram Bahnhof 3".
fn end_name(head: &Head, words: &Words) -> String {
    let Some(stop) = &head.end else { return words.say("Destination").into() };
    let (platform, mode) = (stop.platform(), stop.mode.as_deref().unwrap_or_default());
    if mode == "train" && !platform.is_empty() {
        return words.with("Platform {}", &[&platform]);
    }
    let name = stop.name.as_deref().unwrap_or_default();
    // (without the town before it)
    let name = name.split_once(',').map_or(name, |(_, rest)| rest.trim_start());
    let line = words.with(if mode == "tram" { "Tram {}" } else { "Bus {}" }, &[name]);
    [line, platform].join(" ").trim_end().to_owned()
}

/// All English that is written here, for a host to translate.
pub const WORDS: [&str; 32] = [
    "Starting point",
    "Destination",
    "Platform {}",
    "Tram {}",
    "Bus {}",
    "Tram",
    "Bus",
    "Escalator",
    "Stairs",
    "Lift",
    "Ramp",
    "In {} m",
    "Tickets",
    "Toilets",
    "Information",
    "Meeting point",
    "Lockers",
    "you arrive · approximate",
    "get on · approximate",
    "Restaurant",
    "Sleeper",
    "closed",
    "open to all",
    "sector {}",
    "sectors {}–{}",
    "You get off here",
    "Nearest door",
    "Get on here",
    "Train stops in sector {}",
    "Train stops in sectors {}–{}",
    "Walk",
    "Arrive",
];

/// What stands in the station whatever step is shown.
pub fn fixed(scene: &Scene, trip: Option<&Trip>, platform: Option<&str>, words: &Words) -> Vec<Label> {
    let head = &scene.head;
    let label = |l: &kante_station::architecture::viewer::world::Label| {
        let name = || words.say(&l.text).to_owned();
        let mut out = Label {
            at: scene.at([l.x, l.y], l.z, l.up),
            floor: l.z * scene.stretch,
            priority: l.priority.into(),
            near: l.near.into(),
            room: l.room,
            aside: l.aside,
            text: l.text.clone(),
            ..Default::default()
        };
        match &*l.kind {
            "level" => (out.kind, out.text) = ("level", format!("{}  {}", tag(head, l.level), name())),
            "platform" => (out.kind, out.chosen) = ("platform", platform == Some(&l.text)),
            "place" => (out.kind, out.text) = ("place", name()),
            "entrance" => (out.kind, out.text) = ("entrance", name()),
            "sector" => out.kind = "sector",
            "landmark" => out.kind = "landmark",
            "facility" => {
                let (text, sign) = facility(&l.text);
                (out.kind, out.text, out.glyph) = ("facility", words.say(&text).to_owned(), sign);
            }
            _ => out.kind = "shop",
        }
        out
    };
    let mut out: Vec<Label> = head.labels.iter().map(label).collect();
    if let Some((a, b)) = trip.and_then(|t| Some((t.points.first()?, t.points.last()?))) {
        let ends = [("start", words.say("Starting point").to_owned(), a), ("end", end_name(head, words), b)];
        out.extend(ends.map(|(kind, text, p)| Label { kind, text, ..scene.foot([p[0], p[1]], p[2], 3.2) }));
    }
    out
}

/// The changes of floor on the way, the next one with how far it is.
/// - `along`: metres one has come
pub fn steps(
    scene: &Scene,
    (trip, cues): (&Trip, &[Cue]),
    step: Option<usize>,
    along: Option<f64>,
    words: &Words,
) -> Vec<Label> {
    let next = step.and_then(|i| cues.get(i)?.next);
    let label = |(i, (s, cue)): (usize, (&Step, &Cue))| {
        let is_next = Some(i) == next;
        if !is_next && !cue.changes {
            return None;
        }
        let [x, y, level] = trip.points[s.from];
        let name = format!("{} {}", words.say(kind_name(&s.kind)), arrow(s, Some(cue)));
        let mut out = Label {
            kind: if is_next { "next" } else { "step" },
            glyph: kind_glyph(&s.kind),
            mirrored: s.dir.as_deref() == Some("down"),
            ..scene.foot([x, y], level, if is_next { 3.4 } else { 3. })
        };
        let Some(step) = step.filter(|_| is_next) else {
            out.text = format!("{name} {}", signed(cue.to_number));
            return Some(out);
        };
        out.text = name.trim_end().to_owned();
        let here = along.unwrap_or(trip.dists[trip.steps[step].from]);
        if let Some(metres) = beacon(if i > step { trip.dists[s.from] - here } else { 0. }) {
            out.before = words.with("In {} m", &[&metres.to_string()]);
        }
        if cue.changes {
            out.after = level_name(&scene.head, words, s.to_level);
        }
        Some(out)
    };
    trip.steps.iter().zip(cues).enumerate().filter_map(label).collect()
}

/// What is said of a vehicle.
/// - `shown`: coaches that are looked at
pub fn vehicle(scene: &Scene, v: &Vehicle, shown: Option<&[i32]>, words: &Words) -> Vec<Label> {
    let cars = &v.layout.cars;
    if v.usual || cars.is_empty() {
        return vec![];
    }
    let is_end = v.role == Role::Alight;
    let label = |kind, text: String, p: [f64; 2], up, after: String| Label {
        kind,
        text,
        after,
        chosen: !is_end,
        ..scene.foot(p, v.layout.level, up)
    };
    let middle = |c: &super::trip::Car| [(c.a[0] + c.b[0]) / 2., (c.a[1] + c.b[1]) / 2.];
    let half = middle(&cars[cars.len() / 2]);
    if v.layout.kind != "train" {
        let name = if !v.title.is_empty() {
            &*v.title
        } else {
            words.say(if v.layout.kind == "tram" { "Tram" } else { "Bus" })
        };
        let after = words.say(if is_end { "you arrive · approximate" } else { "get on · approximate" });
        return vec![label("vehicle", name.to_owned(), half, 4.6, after.to_owned())];
    }
    let mut out = vec![];
    for car in cars {
        let Some(c) = &car.coach else { continue };
        let name = match (c.kind.as_deref(), c.cls) {
            _ if c.sign.is_some() => c.sign.clone().unwrap_or_default(),
            (Some("loco" | "luggage" | "other"), _) => continue,
            (Some("restaurant"), _) => words.say("Restaurant").to_owned(),
            (Some("sleeper"), _) => words.say("Sleeper").to_owned(),
            (_, Some(12)) => "1 | 2".to_owned(),
            (_, cls) => cls.map(|n| n.to_string()).unwrap_or_default(),
        };
        let note = if c.closed {
            words.say("closed")
        } else if c.declassed {
            words.say("open to all")
        } else {
            ""
        };
        if name.is_empty() && note.is_empty() {
            continue;
        }
        let shown = shown.filter(|s| !is_end && !s.is_empty()).unwrap_or(&v.targets);
        let chosen = shown.contains(&car.idx);
        out.push(Label { chosen, closed: c.closed, ..label("coach", name, middle(car), 5.3, note.to_owned()) });
    }
    let on: Vec<_> = cars.iter().filter(|c| v.targets.contains(&c.idx)).collect();
    if let Some(car) = on.get(on.len().saturating_sub(1) / 2) {
        let mut sectors: Vec<&String> = match &v.sector {
            Some(s) => vec![s],
            None => on.iter().filter_map(|c| c.coach.as_ref()).flat_map(|c| &c.sectors).collect(),
        };
        sectors.sort();
        sectors.dedup();
        let place = match &sectors[..] {
            [] => String::new(),
            [one] => words.with("sector {}", &[one]),
            [a, .., b] => words.with("sectors {}–{}", &[a, b]),
        };
        let what = if is_end {
            "You get off here"
        } else if v.nearest {
            "Nearest door"
        } else {
            "Get on here"
        };
        let ([x, y], side) = (middle(car), v.layout.side);
        out.push(label("board", words.say(what).to_owned(), [x + side[0] * 3., y + side[1] * 3.], 1.4, place));
    } else if let (true, Some(a), Some(b)) =
        (cars.iter().all(|c| c.coach.is_none()), v.sectors.first(), v.sectors.last())
    {
        let text = match a == b {
            true => words.with("Train stops in sector {}", &[a]),
            false => words.with("Train stops in sectors {}–{}", &[a, b]),
        };
        out.push(label("stops", text, half, 5.3, String::new()));
    }
    out
}

/// How a sign looks: points, before the reader's own size of letters.
struct Style {
    size: f64,
    fill: Option<u32>,
    ink: u32,
    /// Of the plate; without one it is as round as it can be.
    corner: Option<f64>,
    pad: DVec2,
}
fn style(l: &Label, look: Look) -> Style {
    let (paper, ink, soft) = (Some(look.paper()), look.ink(), look.soft());
    let plain = Style { size: 12., fill: paper, ink, corner: None, pad: DVec2::new(8., 3.5) };
    let rim = Style { fill: None, pad: DVec2::new(3., 2.), ..plain };
    let mine = |s: Style, size| Style { size, fill: Some(look.accent()), ink: look.on_accent(), ..s };
    let square = |pad| Style { corner: Some(6.), pad: DVec2::new(pad, 3.5), ..plain };
    match (l.kind, l.chosen) {
        ("platform", true) => mine(square(6.), 15.),
        ("platform", false) => Style { size: 13., ..square(6.) },
        ("coach", true) => mine(square(8.), 14.),
        ("coach", false) => Style { ink: if l.closed { soft } else { ink }, ..square(8.) },
        ("next" | "board", _) => mine(Style { pad: DVec2::new(11., 6.), ..plain }, 14.),
        ("end", _) => mine(plain, 13.),
        ("vehicle" | "stops", _) => Style { size: 13., ..plain },
        ("start" | "step", _) => plain,
        ("level" | "place", _) => rim,
        _ => Style { size: 11., ink: soft, ..rim },
    }
}

struct Shown {
    label: Label,
    is_wanted: bool,
    alpha: f64,
    /// Points it moves to the side, and up over another one: to where, and where it is.
    aside: f64,
    raise: f64,
    raised: f64,
    rank: f64,
}
#[derive(Default)]
pub struct Signs {
    pub all: Vec<Label>,
    shown: Vec<Shown>,
    /// What they were placed for last.
    placed: Option<[f64; 18]>,
    pub is_stale: bool,
    now: f64,
}
/// The pieces of a sign's line with what each is wide, and its size.
type Line = (Vec<(String, f64, f64)>, f64, DVec2);

impl Signs {
    fn line(f: &mut Frame, l: &Label, s: &Style, scale: f64) -> Line {
        let size = s.size * scale;
        let mut parts = vec![];
        let (gap, small) = (size * 0.45, size * 0.93);
        for (text, size, quiet) in [(&l.before, small, 0.75), (&l.text, size, 1.), (&l.after, small, 0.75)] {
            if !text.is_empty() {
                parts.push((text.clone(), f64::from(f.measure(text, size as f32)[0]), quiet));
            }
        }
        let icon = if l.glyph.is_empty() { 0. } else { size * 1.05 + 4. * scale };
        let long = parts.iter().map(|p| p.1).sum::<f64>() + gap * parts.len().saturating_sub(1) as f64 + icon;
        let high = size * 1.2 + 2. * s.pad.y * scale;
        let least = if s.corner.is_some() { size * 1.08 + 2. * s.pad.y * scale } else { 0. };
        (parts, icon, DVec2::new((long + 2. * s.pad.x * scale).max(least), high))
    }

    /// Puts them in their places in this frame. - Returns: whether some are on their way still.
    /// - `view`: what is shown now. `rider`: somebody on the next change of floor, who takes its name along
    pub fn draw(&mut self, f: &mut Frame, to: DMat4, mut view: View, look: Look, scale: f64) -> bool {
        let dt = (f.now - self.now).clamp(0., 0.1);
        self.now = f.now;
        let calm = f.calm;
        let size = f.camera.size;
        view.matrix = to.to_cols_array();
        view.size = size.into();
        let mut key = [0.; 18];
        key[..16].copy_from_slice(&view.matrix);
        key[16..].copy_from_slice(&view.size);
        let rider = view.rider.map(DVec3::from_array);
        // (letters that come make a sign wider)
        if self.is_stale || self.placed != Some(key) || !f.letters.wanted.is_empty() {
            (self.is_stale, self.placed) = (false, Some(key));
            let items = (self.all.iter())
                .map(|l| Item {
                    kind: l.kind.into(),
                    at: l.at.to_array(),
                    floor: l.floor,
                    priority: l.priority,
                    near: l.near,
                    room: l.room,
                    aside: l.aside,
                    chosen: l.chosen,
                    size: Some(Self::line(f, l, &style(l, look), scale).2.into()),
                })
                .collect();
            self.shown.iter_mut().for_each(|s| s.is_wanted = false);
            for (i, _, _, aside, down, rank) in (Labels { view, items }).place().placed {
                let label = &self.all[i];
                let n = self.shown.iter().position(|s| s.label == *label).unwrap_or_else(|| {
                    let label = label.clone();
                    let (is_wanted, raise) = (true, -down);
                    self.shown.push(Shown { label, is_wanted, alpha: 0., aside, raise, raised: raise, rank });
                    self.shown.len() - 1
                });
                let s = &mut self.shown[n];
                (s.is_wanted, s.aside, s.raise, s.rank) = (true, aside, -down, rank);
            }
            self.shown.sort_by(|a, b| a.rank.total_cmp(&b.rank));
        }
        let mut moves = false;
        for s in &mut self.shown {
            let goal = f64::from(u8::from(s.is_wanted));
            if s.alpha != goal {
                let by = if calm { 1. } else { dt * 8. };
                s.alpha = if s.alpha < goal { (s.alpha + by).min(goal) } else { (s.alpha - by).max(goal) };
                moves |= s.alpha != goal;
            }
            if (s.raise - s.raised).abs() > 0.5 {
                s.raised += (s.raise - s.raised) * if calm { 1. } else { (dt * 14.).min(1.) };
                moves = true;
            }
        }
        self.shown.retain(|s| s.alpha > 0. || s.is_wanted);
        for s in &self.shown {
            let l = &s.label;
            let at = rider.filter(|_| l.kind == "next").map_or(l.at, |r| r + DVec3::Y * 3.4);
            let p = to * at.extend(1.);
            if p.w <= 0. || s.alpha <= 0. {
                continue;
            }
            let foot = DVec2::new((p.x / p.w + 1.) / 2. * size.x, (1. - p.y / p.w) / 2. * size.y);
            Self::write(f, l, look, scale, foot + DVec2::new(s.aside, -s.raised), s.alpha);
        }
        moves
    }

    fn write(f: &mut Frame, l: &Label, look: Look, scale: f64, foot: DVec2, alpha: f64) {
        let s = style(l, look);
        let (parts, icon, size) = Self::line(f, l, &s, scale);
        let middle = foot - DVec2::new(0., size.y / 2.);
        if let Some(fill) = s.fill {
            let r = s.corner.map_or(size.y / 2., |r| (r * scale).min(size.y / 2.));
            for (by, dark) in [(2., 0.05), (1., 0.08)] {
                plate(f, middle + DVec2::Y, size / 2. + by, r + by, rgba(0, dark * alpha));
            }
            plate(f, middle, size / 2., r, rgba(fill, alpha));
        }
        let height = s.size * scale;
        let halo = rgba(look.paper(), if s.fill.is_none() { alpha } else { 0. });
        let long = parts.iter().map(|p| p.1).sum::<f64>() + height * 0.45 * parts.len().saturating_sub(1) as f64 + icon;
        let mut x = middle.x - long / 2.;
        if icon > 0. {
            let mut lines = art(l.glyph);
            if l.mirrored && l.glyph == "escalator" {
                lines.iter_mut().for_each(|(a, b)| (a.x, b.x) = (-a.x, -b.x));
            }
            let r = (icon - 4. * scale) * 2. / 3.;
            glyph(f, DVec2::new(x + (icon - 4. * scale) / 2., middle.y), &lines, r, rgba(s.ink, alpha));
            x += icon;
        }
        for (text, wide, quiet) in &parts {
            let small = if *quiet < 1. { 0.93 } else { 1. };
            let at = DVec2::new(x + wide / 2., middle.y).as_vec2().to_array();
            let ink = rgba(s.ink, alpha * quiet);
            f.text(at, text, (height * small) as f32, ink, halo, if s.fill.is_none() { 1.5 } else { 0. });
            x += wide + height * 0.45;
        }
    }
}
