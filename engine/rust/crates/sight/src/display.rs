//! Which departure a vehicle's display shows. The text is only compared with what can really leave here, and a departure is
//! named only when it explains the text clearly better than every other one.

use crate::text::{alike, alike_above, is_route, line_key, says_much, side, side_read, words, Print};
use crate::{rows, Area, Seen};
use std::cmp::Ordering;
use std::collections::hash_map::Entry;
use std::collections::{HashMap, HashSet};

/// Something that leaves here soon, as the timetable names it.
#[derive(Clone, Debug, Default)]
pub struct Departure {
    pub line: String,
    pub destination: String,
    pub vias: Vec<String>,
}

/// A way a display may write a name, and how much that way says.
#[derive(Clone, Debug)]
struct Form {
    text: String,
    /// The place in front of the comma, if there is one.
    town: String,
    side: Option<&'static str>,
    weight: f64,
}

/// Departures with one and the same display.
#[derive(Clone, Debug)]
struct Shown {
    line: String,
    forms: Vec<Form>,
    /// They only count where the display says "via": the 10 that shows a stop on the way ends there.
    vias: Vec<Form>,
    departures: Vec<usize>,
}

/// What can stop here, made ready once for many pictures.
pub struct Board {
    shown: Vec<Shown>,
    /// The first of `shown` is the ride one wants.
    has_wanted: bool,
    /// All departures have one and the same display.
    pub(crate) alone: bool,
    /// The wanted ride's stops before one gets off.
    before: Vec<Vec<Form>>,
    /// "Winterthur, Depot": where such a word is a destination it does not say "out of service".
    places: HashSet<String>,
}

/// How the number on the display goes with a departure's line.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Number {
    Same,
    /// The same but for lamps that look alike ("I0" for "10").
    LooksSame,
    /// None was read, or a part of it ("9" of "19").
    NotRead,
    Other,
}

impl Number {
    fn adds(self) -> f64 {
        match self {
            Self::Same => 0.6,
            Self::LooksSame => 0.45,
            Self::NotRead => 0.0,
            Self::Other => -0.6,
        }
    }
    fn trust(self) -> f64 {
        match self {
            Self::Same => 1.0,
            Self::LooksSame => 0.85,
            Self::NotRead => 0.7,
            Self::Other => 0.3,
        }
    }
    fn was_read(self) -> bool {
        matches!(self, Self::Same | Self::LooksSame)
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum Shows {
    /// Too little text.
    Nothing,
    /// "Not in service", "Dienstfahrt", "Hors service".
    OutOfService,
    One(One),
    /// It fits several departures about as well, and the wanted one clearly not: whichever it is, it is not the wanted one.
    /// For each display its departures, by the line's number.
    NotWanted(Vec<Vec<usize>>),
    /// The wanted line, but it ends at this stop on the way (its place among those given), before one gets off.
    EndsBefore(usize),
    /// A number and a name that fit nothing that leaves here.
    Unlisted,
    /// Text that could be something, without it being clear what.
    Unclear,
}

#[derive(Clone, Debug, PartialEq)]
pub struct One {
    /// All departures with this display: which of them it is, the display does not say.
    pub departures: Vec<usize>,
    pub wanted: bool,
    /// The wanted line, but it ends at this stop before one gets off.
    pub ends_before: Option<usize>,
    pub number: Number,
    /// How well the destination fits, 0 to 1.
    pub destination: f64,
    /// The text that said so.
    pub text: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Reading {
    pub shows: Shows,
    /// How far this one picture can be trusted, 0 to 1. Two pictures from 0.35, or one from 0.6, are what the apps take for enough.
    pub sure: f64,
}

impl Reading {
    fn new(shows: Shows, sure: f64) -> Self {
        Self { shows, sure }
    }
}

const ENDS: [&str; 6] = ["endstation", "busendstation", "tramendstation", "schleife", "post", "dorf"];
const COMMON: [&str; 5] = ["zentrum", "bahnhof", "gare", "stazione", "station"];

/// "Bern, Wankdorf Bahnhof" is also "Wankdorf Bahnhof"; "Wabern, Tram-Endstation" also "Wabern"; "Bern, Bahnhof" is hardly "Bahnhof".
fn forms(name: &str) -> Vec<Form> {
    let mut out: Vec<Form> = Vec::new();
    let place = name.split_once(',').map_or(String::new(), |(town, _)| words(town).concat());
    let mut add = |ws: &[String], weight: f64| {
        let text = ws.concat();
        if !text.is_empty() && !out.iter().any(|f| f.text == text) {
            out.push(Form { text, town: place.clone(), side: side(ws), weight });
        }
    };
    add(&words(name), 1.0);
    if let Some((town, stop)) = name.split_once(',') {
        let (town, stop) = (words(town), words(stop));
        let all = |of: &dyn Fn(&str) -> bool| of(&stop.concat()) || stop.iter().all(|w| of(w));
        if town.len() >= 2 {
            add(&[&town[1..], &stop[..]].concat(), 1.0);
        }
        if all(&|w| ENDS.contains(&w) || COMMON.contains(&w)) {
            if all(&|w| ENDS.contains(&w)) {
                add(&town, 0.92);
            }
            add(&stop, 0.75);
        } else {
            add(&stop, 1.0);
        }
    }
    out
}

fn same_place(a: &[Form], b: &[Form]) -> bool {
    let full = |f: &&Form| f.weight >= 1.0;
    // ("Bern, Markt" is not "Thun, Markt")
    let is_town = |a: &str, b: &str| a.is_empty() || b.is_empty() || alike(a, b, Print::Lamps) >= 0.9;
    if let (Some(x), Some(y)) = (a.first(), b.first()) {
        if !is_town(&x.town, &y.town) {
            return false;
        }
    }
    a.iter().filter(full).any(|x| b.iter().filter(full).any(|y| alike(&x.text, &y.text, Print::Lamps) >= 0.9))
}
fn same_display(a: &Shown, b: &Shown) -> bool {
    a.line == b.line && same_place(&a.forms, &b.forms)
}

/// Letters of lamps with the same shape, as one of them.
fn shape(route: &str) -> String {
    route
        .chars()
        .map(|c| match c {
            'o' => '0',
            'i' | 'l' => '1',
            's' => '5',
            'b' => '8',
            'z' => '2',
            'g' => '6',
            c => c,
        })
        .collect()
}

impl Board {
    /// `wanted`: which of the departures one waits for; `before`: the stops where that one stops before one gets off.
    pub fn new(departures: &[Departure], wanted: Option<usize>, before: &[String]) -> Self {
        let ready = |i: usize| {
            let d = &departures[i];
            let vias = d.vias.iter().take(4).flat_map(|v| forms(v));
            let (line, forms) = (line_key(&d.line), forms(&d.destination));
            let usable = !line.is_empty() && !forms.is_empty();
            usable.then(|| Shown { line, forms, vias: vias.collect(), departures: vec![i] })
        };
        let mut shown: Vec<Shown> = wanted.filter(|&w| w < departures.len()).and_then(ready).into_iter().collect();
        let has_wanted = !shown.is_empty();
        let mut known: HashMap<(String, String), usize> = HashMap::new();
        for own in (0..departures.len()).filter(|&i| Some(i) != wanted).filter_map(ready) {
            // (what looks like the wanted one is it, however the timetable writes it)
            if has_wanted && same_display(&shown[0], &own) {
                shown[0].departures.extend(own.departures);
                continue;
            }
            match known.entry((own.line.clone(), own.forms[0].text.clone())) {
                Entry::Occupied(at) => shown[*at.get()].departures.extend(own.departures),
                Entry::Vacant(at) => {
                    at.insert(shown.len());
                    shown.push(own);
                }
            }
        }
        let places = departures.iter().flat_map(|d| words(&d.destination)).filter(|w| ALONE.contains(&w.as_str()));
        let alone = shown.first().is_some_and(|one| shown.iter().all(|s| same_display(s, one)));
        Self { shown, has_wanted, alone, places: places.collect(), before: before.iter().map(|s| forms(s)).collect() }
    }

    /// For each of the `len` departures given a name for its display: the same for all that look alike on it, and as good for
    /// another board. None where the line or the destination is not known.
    pub fn displays(&self, len: usize) -> Vec<Option<String>> {
        let mut out = vec![None; len];
        for (i, s) in self.shown.iter().enumerate() {
            let first = self.shown[..i].iter().find(|o| same_display(o, s)).unwrap_or(s);
            for &d in &s.departures {
                out[d] = Some(format!("{}|{}", first.line, first.forms[0].text));
            }
        }
        out
    }

    fn wanted(&self) -> Option<&Shown> {
        self.shown.first().filter(|_| self.has_wanted)
    }
    fn is_wanted(&self, s: &Shown) -> bool {
        self.wanted().is_some_and(|w| std::ptr::eq(w, s))
    }
    /// The stop on the way where the wanted line would end, if that is what the display names.
    fn ends_before(&self, s: &Shown) -> Option<usize> {
        let wanted = self.wanted()?;
        if s.line != wanted.line || self.is_wanted(s) {
            return None;
        }
        self.before.iter().position(|stop| same_place(stop, &s.forms))
    }
}

/// A vehicle in the picture, and how sure its finder is.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Vehicle {
    pub at: Area,
    pub score: f64,
}

/// What stands on one vehicle's display in one picture. It can be kept and compared with a newer board later.
#[derive(Clone, Debug, PartialEq, Default)]
pub struct Observation {
    pub texts: Vec<Seen>,
    /// How far a vehicle of this size, found this surely, can be trusted: 0.56 to 1.
    pub quality: f64,
}

/// The text on the display of a vehicle: in its upper part, and in no `other` vehicle.
pub fn observe(texts: &[Seen], vehicle: Vehicle, others: &[Area]) -> Observation {
    let at = vehicle.at;
    let mut own: Vec<Seen> = Vec::new();
    for t in texts.iter().filter(|t| t.score >= 0.3 && t.is_usable()) {
        let mid = t.at.mid();
        if !at.holds(mid) || mid.1 >= at.y + at.h * 0.65 || others.iter().any(|o| o.holds(mid)) {
            continue;
        }
        if own.len() == 24 {
            break;
        }
        // (two looks at one part of the picture read the same twice)
        match own.iter_mut().find(|o| o.text == t.text && o.at.alike(&t.at) > 0.5) {
            Some(o) if t.score > o.score => *o = t.clone(),
            Some(_) => {}
            None => own.push(t.clone()),
        }
    }
    let share = |v: f64, full: f64| if v > 0.0 { (v / full).min(1.0) } else { 0.0 };
    Observation { texts: own, quality: (0.7 + 0.3 * share(vehicle.score, 0.6)) * (0.8 + 0.2 * share(at.h, 0.3)) }
}

/// Not part of a name: who runs it, and the word "line".
const IGNORED: [&str; 13] =
    ["bernmobil", "hybrid", "postauto", "sbb", "bls", "vbz", "bvb", "tpg", "tl", "rbs", "linie", "line", "ligne"];
/// "via", also as lamps are misread.
const VIA: [&str; 8] = ["via", "uber", "ia", "vla", "vio", "va", "ria", "wia"];

const CLOSED: [&str; 8] = [
    "ausser betrieb",
    "nicht einsteigen",
    "out of service",
    "not in service",
    "hors service",
    "ne pas monter",
    "fuori servizio",
    "non salire",
];
/// These say so only when no other word stands beside them: "Garage Wenger AG" is an advert.
const ALONE: [&str; 4] = ["dienstfahrt", "extrafahrt", DEPOT[0], DEPOT[1]];
/// And these not beside a line's number: "9 Depot" is a tram that still takes people there.
const DEPOT: [&str; 2] = ["depot", "garage"];

fn is_closed(texts: &[Seen], board: &Board) -> bool {
    rows(texts.iter().filter(|t| t.score >= 0.7 && t.is_usable()), 0.35).iter().any(|row| {
        let all: Vec<String> = row.iter().flat_map(|t| words(&t.text)).collect();
        let text = all.join(" ");
        let (numbers, names): (Vec<_>, Vec<_>) = all.iter().map(String::as_str).partition(|w| is_route(w));
        let names: Vec<&str> = names.into_iter().filter(|w| !IGNORED.contains(w)).collect();
        let is_alone =
            |w: &str| ALONE.contains(&w) && !board.places.contains(w) && (numbers.is_empty() || !DEPOT.contains(&w));
        CLOSED.iter().any(|c| text.contains(c)) || matches!(names[..], [w] if is_alone(w))
    })
}

/// One row of a display, or one piece of it.
struct Row {
    words: Vec<String>,
    /// The numbers in the whole row, by their place in `Text::routes`.
    group: usize,
    /// It stands behind "via".
    via: bool,
    /// Another word stands close before it, or behind it, in a piece of its own.
    follows: bool,
    goes_on: bool,
    /// Its pieces stand close together.
    is_close: bool,
    /// Smaller text says less.
    weight: f64,
    score: f64,
}

/// What stands before the number of some lines: "S 7" is the S7.
const KINDS: [&str; 16] = ["s", "sn", "sl", "ir", "ic", "ec", "ice", "re", "r", "rb", "te", "pe", "n", "m", "b", "t"];

/// The lines' numbers in a row, in order; `text` is told of every other word.
fn numbers(texts: &[&Seen], is_line: &impl Fn(&str) -> bool, mut text: impl FnMut(&str, usize)) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let mut before = String::new();
    for w in texts.iter().flat_map(|t| words(&t.text)) {
        if is_route(&w) {
            let kind = if w.starts_with(|c: char| c.is_ascii_digit()) { before.as_str() } else { "" };
            let line = line_key(&format!("{kind}{w}"));
            if is_line(&line) {
                out.push(line);
            }
        } else {
            text(&w, out.len());
        }
        before = if KINDS.contains(&w.as_str()) { w } else { String::new() };
    }
    out
}

/// Could be of a name, if only "Au".
fn is_named(word: &str) -> bool {
    word.len() >= 2 && ![&IGNORED[..], &KINDS, &VIA].iter().any(|not| not.contains(&word))
}

/// How far `next` stands behind `own`, in letters.
fn gap(own: &Seen, next: &Seen) -> f64 {
    (next.at.x - own.at.right()) * own.text.chars().count().max(1) as f64 / own.at.w
}
/// Words nearer to each other than so many letters are one name.
const NEAR: f64 = 3.0;

/// Whether `next` goes on with the name in `own`, and is not the same read twice.
fn goes_on(own: &Seen, next: &Seen) -> bool {
    // (a display may slope)
    let is_beside = (own.at.mid().1 - next.at.mid().1).abs() <= 0.6 * own.at.h.max(next.at.h);
    if !is_beside || !(-1.0..NEAR).contains(&gap(own, next)) {
        return false;
    }
    let (own, next) = (words(&own.text), words(&next.text));
    let is_long = |w: &&String| w.len() >= 3 && is_named(w) && !is_route(w);
    let is_new = |w: &String| own.iter().all(|o| alike(o, w, Print::Lamps) < 0.6);
    next.first().is_some_and(|w| !VIA.contains(&w.as_str()) && !is_route(w))
        && own.iter().any(|w| is_long(&w))
        && next.iter().filter(is_long).any(is_new)
}

/// Stands for the number where several names and numbers are mixed up: that of no line.
const NO_LINE: &str = "?";

/// Two displays side by side stand in one row: each has a number (of whatever line) and a name, and between them is the widest gap.
fn displays<'a>(row: &[&'a Seen], out: &mut Vec<Vec<&'a Seen>>) {
    let is_whole = |part: &[&Seen]| {
        let mut named = false;
        !numbers(part, &|_| true, |w, _| named |= is_named(w)).is_empty() && named
    };
    let gap = |i: usize| row[i].at.x - row[..i].iter().map(|t| t.at.right()).fold(f64::NEG_INFINITY, f64::max);
    let cuts = (1..row.len()).filter(|&i| is_whole(&row[..i]) && is_whole(&row[i..]));
    match cuts.max_by(|&a, &b| gap(a).total_cmp(&gap(b))) {
        Some(i) => {
            displays(&row[..i], out);
            displays(&row[i..], out);
        }
        None => out.push(row.to_vec()),
    }
}

/// A display's rows, and the numbers that go with the text of each: with two displays in one box each has its own.
fn display_rows(texts: &[&Seen], is_line: &impl Fn(&str) -> bool) -> (Vec<Row>, Vec<Vec<String>>) {
    let named = texts.iter().filter(|t| t.text.chars().any(char::is_alphabetic));
    let tallest = named.map(|t| t.at.h).fold(0.0, f64::max);
    let (mut out, mut routes, mut alone) = (Vec::<Row>::new(), Vec::<Vec<String>>::new(), Vec::new());
    let mut split: Vec<bool> = Vec::new();
    let mut known: HashSet<String> = HashSet::new();
    let mut groups = Vec::new();
    for row in rows(texts.iter().copied(), 0.35) {
        let from = groups.len();
        displays(&row, &mut groups);
        split.resize(groups.len(), groups.len() > from + 1);
    }
    let every = texts;
    for (group, texts) in groups.iter().enumerate() {
        // (beside another display with its number, three digits are a line's too)
        let mut own = numbers(texts, &|r| split[group] || is_line(r), |_, _| {});
        let mut names = Vec::new();
        let all = numbers(texts, &|_| true, |w, count| {
            if is_named(w) && names.last() != Some(&count) {
                names.push(count);
            }
        });
        let has_name = !names.is_empty();
        if !has_name {
            alone.extend(own.iter().cloned());
        }
        // ("9 Rüti 101 Wabern" in one piece: which number goes with which name?)
        let differ = |all: &[String]| all.iter().any(|n| *n != all[0]);
        let is_mixed = has_name && (names.len() > 1 && differ(&all) || differ(&own));
        if is_mixed {
            own = vec![NO_LINE.into()];
        }
        routes.push(own);
        let whole = (texts.len() > 1).then_some(&texts[..]);
        // (what follows "via" in a row, in the same piece or the next, is on the way)
        let mut via = false;
        let near = |i: usize| (every.iter().any(|t| goes_on(t, texts[i])), every.iter().any(|t| goes_on(texts[i], t)));
        let named: Vec<_> = texts.iter().filter(|t| words(&t.text).iter().any(|w| !is_route(w))).collect();
        let is_close = named.windows(2).all(|t| gap(t[0], t[1]) < NEAR);
        let parts = texts.chunks(1).enumerate().map(|(i, part)| (part, near(i)));
        let outside: Vec<_> = every.iter().filter(|t| !texts.iter().any(|own| std::ptr::eq(*own, **t))).collect();
        let around = (
            outside.iter().any(|t| texts.iter().any(|own| goes_on(t, own))),
            outside.iter().any(|t| texts.iter().any(|own| goes_on(own, t))),
        );
        for (part, (follows, goes_on)) in whole.map(|w| (w, around)).into_iter().chain(parts) {
            let all =
                part.iter().flat_map(|t| words(&t.text)).filter(|w| !IGNORED.contains(&w.as_str()) && !is_route(w));
            let all: Vec<String> = all.collect();
            let starts = all.first().is_some_and(|w| VIA.contains(&w.as_str()));
            let at = if starts { Some(0) } else { all.iter().position(|w| w == "via" || w == "uber") };
            let (here, on_the_way) = all.split_at(at.unwrap_or(all.len()));
            let height = part.iter().map(|t| t.at.h).fold(0.0, f64::max);
            let weight = if height < tallest * 0.75 { 0.8 } else { 1.0 };
            let score = part.iter().map(|t| t.score).fold(1.0, f64::min);
            for (words, via) in [(here, via), (on_the_way.get(1..).unwrap_or(&[]), true)] {
                if !words.is_empty() && known.insert(format!("{group} {via} {}", words.join(" "))) {
                    out.push(Row {
                        words: words.to_vec(),
                        group,
                        via,
                        follows,
                        goes_on,
                        is_close: part.len() == 1 || is_close,
                        weight,
                        score,
                    });
                }
            }
            via |= starts || (part.len() == 1 && at.is_some());
        }
    }
    // (a row without a number belongs to a number that stands without a name)
    let with = |own: Vec<String>| if own.is_empty() { alone.clone() } else { own };
    (out, routes.into_iter().map(with).collect())
}

/// Up to six words in a row, written together.
struct Run {
    text: String,
    side: Option<&'static str>,
    words: String,
    group: usize,
    via: bool,
    is_close: bool,
    weight: f64,
    /// The weight without regard to the words beside it.
    whole: f64,
    score: f64,
}

fn runs(rows: &[Row]) -> Vec<Run> {
    let mut out: Vec<Run> = Vec::new();
    let mut known: HashMap<(String, usize, bool), usize> = HashMap::new();
    for row in rows {
        for from in 0..row.words.len() {
            for to in from + 1..=row.words.len().min(from + 6) {
                let part = &row.words[from..to];
                let text = part.concat();
                if text.len() > 48 {
                    break;
                }
                let Row { group, via, is_close, score, .. } = *row;
                // A word behind the name makes another place of it ("Kreuzlingen Hafen"), one before it seldom does: the 12 to
                // Holligen shows "Inselspital-Holligen". But "gare" is only that of the place before it.
                let more = |words: &[String]| words.iter().any(|w| w.len() >= 3);
                let before = row.follows && from == 0 || more(&row.words[..from]);
                let behind = row.goes_on && to == row.words.len() || more(&row.words[to..]);
                let is_part = behind || before && !part.iter().any(|w| says_much(w));
                let weight = row.weight * if is_part { PART } else { 1.0 };
                let (side, words) = (side_read(part), part.join(" "));
                let run =
                    Run { text: text.clone(), side, words, group, via, is_close, weight, whole: row.weight, score };
                match known.entry((text, group, via)) {
                    Entry::Occupied(at) => {
                        let old = &mut out[*at.get()];
                        if (old.weight, old.score) < (weight, score) {
                            *old = run;
                        }
                    }
                    Entry::Vacant(at) => {
                        at.insert(out.len());
                        out.push(run);
                    }
                }
            }
        }
    }
    out
}

/// What some of the words of a text count for: too little to be that destination on their own.
const PART: f64 = 0.65;

fn number(line: &str, routes: &[&str]) -> Number {
    if routes.contains(&line) {
        Number::Same
    } else if routes.iter().any(|r| shape(r) == shape(line)) {
        Number::LooksSame
    } else if routes.is_empty() || routes.iter().any(|r| line.starts_with(r) || line.ends_with(r)) {
        Number::NotRead
    } else {
        Number::Other
    }
}

/// What "via Bern" counts for against a destination: too little to be the 9 to Bern on its own.
const ON_THE_WAY: f64 = 0.65;
/// And against a stop on the way.
const VIA_FITS: f64 = 0.9;

/// How well one display goes with what was read.
struct Fit<'a> {
    shown: &'a Shown,
    destination: f64,
    number: Number,
    run: Option<&'a Run>,
    /// What it counts for against another departure, and the text for that. (Words beside a name make it doubtful, but the other one no better.)
    against: f64,
    rival: Option<(&'a Run, Number)>,
}

impl<'a> Fit<'a> {
    /// `routes`: the numbers that go with the text of each group.
    fn new(shown: &'a Shown, runs: &'a [Run], all: &[&str], routes: &[Vec<&str>]) -> Self {
        let numbers: Vec<Number> = routes.iter().map(|r| number(&shown.line, r)).collect();
        let none = number(&shown.line, all);
        let mut best = Self { shown, destination: 0.0, number: none, run: None, against: none.adds(), rival: None };
        for run in runs {
            let number = numbers[run.group];
            let ways = shown.forms.iter().map(|f| (f, if run.via { ON_THE_WAY } else { 1.0 }));
            let vias = shown.vias.iter().filter(|_| run.via).map(|f| (f, VIA_FITS));
            for (form, share) in ways.chain(vias) {
                let (a, b, share) = (form.text.len() as f64, run.text.len() as f64, form.weight * share);
                let (weight, whole) = (run.weight * share, run.whole * share);
                // (two texts are never more alike than they are long)
                let needed = if best.run.is_some() { best.total() - number.adds() } else { 0.0 };
                let against = if best.rival.is_some() { best.against - number.adds() } else { 0.0 };
                let at_least = (needed / weight).min(against / whole).max(0.0);
                let other_side = form.side != run.side && form.side.is_some() && run.side.is_some();
                if other_side || a.min(b) / a.max(b) <= at_least {
                    continue;
                }
                let fits = alike_above(&form.text, &run.text, Print::Lamps, at_least);
                if fits * weight > needed.max(0.0) {
                    (best.destination, best.number, best.run) = (fits * weight, number, Some(run));
                }
                if fits * whole > against.max(0.0) {
                    (best.against, best.rival) = (fits * whole + number.adds(), Some((run, number)));
                }
            }
        }
        best
    }
    fn total(&self) -> f64 {
        self.destination + self.number.adds()
    }
    fn is_enough(&self) -> bool {
        self.number != Number::Other && self.destination >= if self.number.was_read() { 0.7 } else { 0.8 }
    }
    /// Where "Thun Markt" is read, it is "Thun, Markt" and not "Bern, Markt", though both have a "Markt".
    fn says_more(&self, other: &Self) -> bool {
        let (Some(own), Some((its, number))) = (self.run, other.rival) else { return false };
        let is_more = own.text.len() > its.text.len() && own.text.contains(&its.text);
        self.destination >= 0.95 && self.number == number && own.group == its.group && own.is_close && is_more
    }
    fn sure(&self) -> f64 {
        self.destination * self.number.trust() * (0.6 + 0.4 * self.run.map_or(0.0, |r| r.score.clamp(0.0, 1.0)))
    }
}

/// How much better than every other departure the best one has to fit.
const CLEARLY: f64 = 0.25;
/// Below this, the text is not that destination.
const NOT_IT: f64 = 0.5;

/// What was read on a vehicle, against what leaves here.
pub fn compare(seen: &Observation, board: &Board) -> Reading {
    if is_closed(&seen.texts, board) {
        return Reading::new(Shows::OutOfService, seen.quality);
    }
    // (with one display to choose from, nothing else could prove a misreading wrong)
    let alone = board.alone;
    let clear: Vec<&Seen> = seen.texts.iter().filter(|t| t.is_usable() && (!alone || t.score >= 0.7)).collect();
    // (three digits that are no line here are the vehicle's own number, and few lines begin with 0)
    let is_line = |r: &str| {
        let other =
            r.len() == 3 && r.bytes().all(|b| b.is_ascii_digit()) || r.bytes().find(u8::is_ascii_digit) == Some(b'0');
        !other || board.shown.iter().any(|s| s.line == r)
    };
    let (all, by_group) = display_rows(&clear, &is_line);
    let routes = numbers(&clear, &is_line, |_, _| {});
    let routes: Vec<&str> = routes.iter().map(String::as_str).collect();
    let by_group: Vec<Vec<&str>> = by_group.iter().map(|g| g.iter().map(String::as_str).collect()).collect();
    let letters = |r: &Row| r.words.iter().flat_map(|w| w.bytes()).filter(u8::is_ascii_lowercase).count();
    let letters = all.iter().map(letters).max().unwrap_or(0);
    if letters < 3 && routes.is_empty() {
        return Reading::new(Shows::Nothing, 0.0);
    }

    let runs = runs(&all);
    let mut fits: Vec<Fit> = board.shown.iter().map(|s| Fit::new(s, &runs, &routes, &by_group)).collect();
    let length = |f: &Fit| f.run.map_or(0, |r| r.text.len());
    fits.sort_by(|a, b| b.total().total_cmp(&a.total()).then(length(b).cmp(&length(a))));
    let Some(best) = fits.first() else {
        return Reading::new(if routes.is_empty() { Shows::Unclear } else { Shows::Unlisted }, 0.0);
    };
    let is_best = |f: &&Fit| same_display(f.shown, best.shown);
    let others = fits.iter().filter(|f| !is_best(f) && !best.says_more(f));
    let margin = best.total() - others.map(|f| f.against).reduce(f64::max).unwrap_or(0.0);

    if best.is_enough() && margin >= CLEARLY {
        if alone && (best.number != Number::Same || best.destination < 0.85) {
            return Reading::new(Shows::Unclear, 0.0);
        }
        if board.is_wanted(best.shown) && fits_before(best, &runs, board) {
            return match ends_unlisted(&runs, &routes, board) {
                Some(stop) => Reading::new(Shows::EndsBefore(stop), 0.8 * seen.quality),
                None => Reading::new(Shows::Unclear, 0.0),
            };
        }
        let one = One {
            departures: fits.iter().filter(is_best).flat_map(|f| f.shown.departures.iter().copied()).collect(),
            wanted: board.is_wanted(best.shown),
            ends_before: board.ends_before(best.shown),
            number: best.number,
            destination: best.destination,
            text: best.run.map_or(String::new(), |r| r.words.clone()),
        };
        return Reading::new(Shows::One(one), best.sure() * (0.5 + margin.min(0.5)) * seen.quality);
    }
    if best.is_enough() {
        return match not_wanted(&fits, board) {
            Some(others) => Reading::new(Shows::NotWanted(others), best.sure() * seen.quality),
            None => Reading::new(Shows::Unclear, 0.0),
        };
    }
    if let Some(stop) = ends_unlisted(&runs, &routes, board) {
        return Reading::new(Shows::EndsBefore(stop), 0.8 * seen.quality);
    }
    let shows = match letters {
        0..=3 => Shows::Nothing,
        // (letters without a number are as often a misreading)
        _ if best.destination < NOT_IT && !routes.is_empty() => Shows::Unlisted,
        _ => Shows::Unclear,
    };
    Reading::new(shows, 0.0)
}

/// Whether a stop before one gets off fits as well as the wanted destination: then the vehicle may end there.
fn fits_before(best: &Fit, runs: &[Run], board: &Board) -> bool {
    let stops = board.before.iter().filter(|s| !same_place(s, &best.shown.forms));
    let mut ways = stops.flatten().flat_map(|f| runs.iter().filter(|r| !r.via).map(move |r| (f, r)));
    ways.any(|(f, r)| {
        let fits = alike(&f.text, &r.text, Print::Lamps) * f.weight * r.whole;
        fits >= best.destination && best.destination < 1.0
    })
}

/// Up to three displays that fit the text about as well as the best, when the wanted one is clearly none of them.
fn not_wanted(fits: &[Fit], board: &Board) -> Option<Vec<Vec<usize>>> {
    let best = &fits[0];
    let wanted = fits.iter().find(|f| board.is_wanted(f.shown))?;
    if wanted.destination >= NOT_IT || wanted.number.was_read() || best.total() - wanted.total() < CLEARLY {
        return None;
    }
    let mut kinds: Vec<(&Shown, Vec<usize>)> = Vec::new();
    for f in fits.iter().take_while(|f| best.total() - f.total() < CLEARLY) {
        match kinds.iter_mut().find(|(s, _)| same_display(s, f.shown)) {
            Some((_, all)) => all.extend(&f.shown.departures),
            None => kinds.push((f.shown, f.shown.departures.clone())),
        }
    }
    kinds.sort_by(|(a, _), (b, _)| by_number(&a.line, &b.line));
    (kinds.len() <= 3).then(|| kinds.into_iter().map(|(_, all)| all).collect())
}

/// "9" before "19", "s7" before "s12".
fn by_number(a: &str, b: &str) -> Ordering {
    let parts = |s: &str| {
        let (kind, rest) = s.split_at(s.find(|c: char| c.is_ascii_digit()).unwrap_or(s.len()));
        let digits: String = rest.chars().take_while(char::is_ascii_digit).collect();
        (kind.to_owned(), digits.parse::<u64>().unwrap_or(0))
    };
    parts(a).cmp(&parts(b)).then_with(|| a.cmp(b))
}

/// The wanted line's number and exactly the name of one stop on the way, though no such departure is listed.
fn ends_unlisted(runs: &[Run], routes: &[&str], board: &Board) -> Option<usize> {
    let wanted = board.wanted()?;
    if routes.is_empty() || routes.iter().any(|r| *r != wanted.line) {
        return None;
    }
    let is_read = |f: &Form| {
        f.weight >= 1.0 && runs.iter().any(|r| !r.via && r.weight >= 1.0 && r.score >= 0.8 && r.text == f.text)
    };
    let mut stops = board.before.iter().enumerate();
    let mut next = || stops.find(|(_, s)| s.iter().any(is_read) && !same_place(s, &wanted.forms));
    let (at, _) = next()?;
    next().is_none().then_some(at)
}
