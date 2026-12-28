//! Which stop a sign names, and which of its edges (bays, platforms) it stands at. The stops nearby come first; a stop
//! elsewhere is only looked for where the position is unknown, or where the sign says something bigger than a nearby name.

use crate::text::{alike, alike_above, is_route, line_key, says_much, side, side_read, words, Print};
use crate::{rows, Area, Seen};
use std::collections::{BTreeMap, HashMap, HashSet};

/// A stop near the phone.
#[derive(Clone, Debug, Default)]
pub struct Stop {
    pub name: String,
    /// Metres from the phone to its nearest edge.
    pub distance: f64,
    /// What stands on the post of each edge ("A", "7", "7A-D"), empty where nothing does.
    pub edges: Vec<String>,
    pub services: Vec<Service>,
}

/// What leaves from one edge, or from the stop where the edge is not known.
#[derive(Clone, Debug, Default)]
pub struct Service {
    pub edge: Option<usize>,
    pub lines: Vec<String>,
    pub destinations: Vec<String>,
}

/// How far away a stop can be while one looks at its sign, by how exact the position is (both in metres).
pub fn reach(accuracy: f64) -> f64 {
    if accuracy.is_finite() {
        (3.0 * accuracy + 60.0).clamp(150.0, 600.0)
    } else {
        600.0
    }
}

const CANTONS: &str = "AG AI AR BE BL BS FR GE GL GR JU LU NE NW OW SG SH SO SZ TG TI UR VD VS ZG ZH";

fn numbers(words: &[String]) -> String {
    words.iter().filter(|w| w.bytes().all(|b| b.is_ascii_digit())).map(String::as_str).collect::<Vec<_>>().join(" ")
}

/// One way a sign may write a stop's name.
struct Name {
    words: usize,
    text: String,
    side: Option<&'static str>,
    distinctive: bool,
    /// The numbers in it: "Centro Studi 1" is not "Centro Studi 2".
    numbers: String,
    /// The place in front of the comma, where this way leaves it out.
    town: Vec<String>,
}

/// "Genève, Uni-Mail" is also "Uni-Mail"; "Roche VD" is "Roche" where one stands beside it.
fn names(name: &str, here: bool) -> Vec<Name> {
    let mut out: Vec<Name> = Vec::new();
    let mut add = |text: &str, town: &str| {
        let ws = words(text);
        let text = ws.concat();
        if text.len() >= 4 && !out.iter().any(|n| n.text == text) {
            let distinctive = ws.iter().any(|w| says_much(w));
            out.push(Name {
                words: ws.len(),
                text,
                side: side(&ws),
                distinctive,
                numbers: numbers(&ws),
                town: words(town),
            });
        }
    };
    add(name, "");
    if let Some((town, stop)) = name.rsplit_once(',') {
        add(stop, town);
    }
    if let Some((stop, canton)) = name.rsplit_once(' ') {
        if CANTONS.split(' ').any(|c| c == canton) {
            add(stop, if here { "" } else { canton });
        }
    }
    out
}

struct Known {
    names: Vec<Name>,
    distance: f64,
    edges: Vec<Post>,
    lines: HashSet<String>,
    destinations: Vec<Destination>,
}

/// Where vehicles go from here.
struct Destination {
    /// The words a sign has to show: those of the stop, or of the town where the stop's say nothing ("Villars, gare").
    words: Vec<String>,
    /// All of its words, the town's too.
    all: HashSet<String>,
    /// Where it leaves from, if from one edge only.
    edge: Option<usize>,
}

/// The stops around, made ready once for many pictures.
#[derive(Default)]
pub struct Nearby(Vec<Known>);

impl Nearby {
    pub fn new(stops: &[Stop]) -> Self {
        Self(stops.iter().map(Known::new).collect())
    }
}

/// From which edges something leaves; none where the edge is not known.
type Edges = HashSet<Option<usize>>;

impl Known {
    fn new(stop: &Stop) -> Self {
        let mut lines = HashSet::new();
        let mut to: BTreeMap<Vec<String>, (HashSet<String>, Edges)> = BTreeMap::new();
        for s in &stop.services {
            lines.extend(s.lines.iter().map(|l| line_key(l)));
            for d in &s.destinations {
                let telling = |name: &str| words(name).into_iter().filter(|w| says_much(w)).collect::<Vec<_>>();
                let (stop, whole) = (telling(d.rsplit(',').next().unwrap_or(d)), telling(d));
                let (all, edges) = to.entry(if stop.is_empty() { whole.clone() } else { stop }).or_default();
                all.extend(whole);
                edges.insert(s.edge);
            }
        }
        to.retain(|words, _| !words.is_empty());
        let one = |(words, (all, edges)): (_, (_, Edges))| {
            let edge = only(edges.into_iter()).flatten().filter(|&e| e < stop.edges.len());
            Destination { words, all, edge }
        };
        Self {
            names: names(&stop.name, stop.distance <= 80.0),
            distance: stop.distance,
            edges: stop.edges.iter().map(|e| Post::new(e)).collect(),
            lines,
            destinations: to.into_iter().map(one).collect(),
        }
    }
}

/// Every stop of the country by its name, made ready once. It is only looked into by how a word starts.
#[derive(Default)]
pub struct Country {
    stops: Vec<(Vec<Name>, (f64, f64))>,
    starts: HashMap<[u8; 3], Vec<u32>>,
}

impl Country {
    /// Each stop's name, and where it is (longitude and latitude in degrees).
    pub fn new<'a>(stops: impl IntoIterator<Item = (&'a str, (f64, f64))>) -> Self {
        let mut all = Self::default();
        for (i, (name, at)) in stops.into_iter().enumerate() {
            for w in words(name).iter().filter(|w| says_much(w)) {
                let list = all.starts.entry(start(w)).or_default();
                if list.last() != Some(&(i as u32)) {
                    list.push(i as u32);
                }
            }
            all.stops.push((names(name, false), at));
        }
        all
    }
    /// The stops with a word that starts like one of these.
    fn like<'a>(&self, words: impl Iterator<Item = &'a String>) -> Vec<usize> {
        let starts: HashSet<[u8; 3]> = words.filter(|w| says_much(w)).map(|w| start(w)).collect();
        let mut out: Vec<usize> =
            starts.iter().filter_map(|s| self.starts.get(s)).flatten().map(|&i| i as usize).collect();
        out.sort_unstable();
        out.dedup();
        out
    }
}
fn start(word: &str) -> [u8; 3] {
    let b = word.as_bytes();
    [b[0], b[1], b[2]]
}

/// Where the phone is.
#[derive(Clone, Copy)]
pub enum Here<'a> {
    Unknown,
    At {
        /// Longitude and latitude in degrees.
        position: (f64, f64),
        nearby: &'a Nearby,
        /// The stop the app takes for the one here while no name is read.
        likely: Option<usize>,
    },
}

/// A stop whose name fits something in the picture.
#[derive(Clone, Debug, PartialEq)]
pub struct Hit {
    /// Its place among the stops nearby, or in the country where the position is unknown.
    pub stop: usize,
    /// How well the name fits, 0 to 1.
    pub score: f64,
    /// Not only a word like "Bahnhof".
    pub distinctive: bool,
    /// The name in the picture.
    pub at: Area,
    /// The name as it was compared: small letters without spaces.
    pub name: String,
}

#[derive(Clone, Debug, PartialEq)]
pub enum By {
    /// "Kante B" stands on the sign.
    Label,
    /// Its destination leaves from this edge only.
    Destination(String),
}

#[derive(Clone, Debug, PartialEq)]
pub struct Edge {
    pub edge: usize,
    pub by: By,
    /// The stop itself is not sure, or no name was read and it is the `likely` one's edge.
    pub maybe: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Elsewhere {
    /// Its place in the country.
    pub hit: Hit,
    /// Metres from the phone.
    pub distance: f64,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct SignRead {
    /// The stop the sign names.
    pub stop: Option<Hit>,
    /// Whether that is enough to say so. If not, it is one of several hints.
    pub sure: bool,
    /// The other names that fit; signs also list destinations.
    pub others: Vec<Hit>,
    /// The sign: the name with the smaller text that belongs to it.
    pub plate: Option<Area>,
    pub edge: Option<Edge>,
    /// How many of the stop's lines are on the sign; 0 for fewer than two.
    pub lines: usize,
    /// The sign clearly names a stop far from the phone; then `stop` is none.
    pub elsewhere: Option<Elsewhere>,
}

struct Word {
    raw: String,
    text: String,
    at: Area,
    score: f64,
}

fn is_name(text: &str) -> bool {
    text.bytes().filter(u8::is_ascii_lowercase).count() >= 3
}

/// The text of one picture, in heights of the picture.
struct Page {
    rows: Vec<Vec<Word>>,
    runs: Vec<Run>,
    median: f64,
    largest: f64,
    /// How many pieces have a word: with fewer than four there is little to compare a name with.
    clear: usize,
    /// Each piece as it was read, with its words together.
    pieces: Vec<(String, Area)>,
}

impl Page {
    /// The words in a row that are most like a name of so many words, if more than `at_least`.
    fn best_run(&self, name: &str, side: Option<&str>, count: usize, at_least: f64) -> Option<(f64, &Run)> {
        let (mut best, mut by) = (at_least, None);
        for run in self.runs.iter().filter(|r| r.to - r.from <= count + 1) {
            let (a, b) = (run.text.len() as f64, name.len() as f64);
            // (also where the run leaves the "Ost" behind it out)
            let next = self.rows[run.row].get(run.to).and_then(|w| crate::text::side(std::slice::from_ref(&w.text)));
            let other_side = side.is_some() && run.side.or(next).is_some_and(|s| side != Some(s));
            if other_side || a < b * 0.6 || a > b * 1.4 || a.min(b) / a.max(b) <= best {
                continue;
            }
            let score = alike_above(&run.text, name, Print::Paper, best);
            if score > best {
                (best, by) = (score, Some(run));
            }
        }
        by.map(|r| (best, r))
    }
    fn new(texts: &[Seen], aspect: f64) -> Self {
        let wide = |a: &Area| Area { x: a.x * aspect, w: a.w * aspect, ..*a };
        let texts: Vec<Seen> = texts
            .iter()
            .filter(|t| t.score >= 0.5 && t.is_usable())
            .take(200)
            .map(|t| Seen { at: wide(&t.at), ..t.clone() })
            .collect();
        let mut out: Vec<Vec<Word>> = Vec::new();
        for row in rows(texts.iter(), 0.4) {
            let mut end = f64::NEG_INFINITY;
            for t in row {
                // (two signs beside each other are not one)
                if t.at.x - end > 2.0 * t.at.h {
                    out.push(Vec::new());
                }
                end = end.max(t.at.right());
                out.last_mut().unwrap().extend(split(t));
            }
        }
        let pieces: Vec<(String, Area)> = texts.iter().map(|t| (words(&t.text).concat(), t.at)).collect();

        let mut heights: Vec<f64> = out.iter().flatten().filter(|w| is_name(&w.text)).map(|w| w.at.h).collect();
        heights.sort_by(f64::total_cmp);
        let at = |i: usize| heights.get(i).copied().unwrap_or(0.0);
        Self {
            median: at(heights.len() / 2),
            largest: heights.last().copied().unwrap_or(0.0),
            clear: pieces.iter().filter(|p| is_name(&p.0)).count(),
            runs: runs(&out),
            rows: out,
            pieces,
        }
    }
    fn words(&self) -> impl Iterator<Item = &Word> {
        self.rows.iter().flatten()
    }
    /// Surely the name of the place, where nothing nearby speaks for it: not one of several names, nor where a vehicle goes.
    fn is_title(&self, name: &Hit) -> bool {
        // ("3,3 DELÉMONT" and "Oberegg - Heiden" say where to go; so does a line's number twice as large as the name)
        let stands_alone = self.pieces.iter().any(|(t, _)| *t == name.name);
        // (three letters in the name's size are mostly who runs it: "tpg", "SBB")
        let as_large = |t: &str| if t.len() > 3 { 0.85 } else { 1.25 };
        let is_other = |(t, at): &(String, Area)| *t != name.name && is_name(t) && at.h >= as_large(t) * name.at.h;
        let is_number = |w: &Word| w.at.h >= 2.0 * name.at.h && is_route(&w.text);
        stands_alone && !self.pieces.iter().any(is_other) && !self.words().any(is_number)
    }
    /// Written large, as a sign writes its name.
    fn is_header(&self, h: f64) -> bool {
        h >= 1.25 * self.median || h >= 0.85 * self.largest
    }
}

/// The words of a piece of text, each with its share of the box.
fn split(t: &Seen) -> Vec<Word> {
    let letters = t.text.chars().count().max(1) as f64;
    let mut out = Vec::new();
    let mut from = 0;
    for raw in t.text.split(char::is_whitespace) {
        let long = raw.chars().count();
        let at = Area { x: t.at.x + t.at.w * from as f64 / letters, w: t.at.w * long as f64 / letters, ..t.at };
        out.extend(words(raw).into_iter().map(|text| Word { raw: raw.to_owned(), text, at, score: t.score }));
        from += long + 1;
    }
    out
}

/// Words that follow each other in a row, written together.
struct Run {
    text: String,
    side: Option<&'static str>,
    row: usize,
    from: usize,
    to: usize,
}

/// Every run that could be a name of the length names have.
fn runs(rows: &[Vec<Word>]) -> Vec<Run> {
    let mut out = Vec::new();
    for (row, words) in rows.iter().enumerate() {
        for from in 0..words.len() {
            let (mut text, mut own_side) = (String::new(), None);
            for to in from + 1..=words.len().min(from + 9) {
                text.push_str(&words[to - 1].text);
                own_side = side_read(std::slice::from_ref(&words[to - 1].text)).or(own_side);
                if text.len() > 64 {
                    break;
                }
                out.push(Run { text: text.clone(), side: own_side, row, from, to });
            }
        }
    }
    out
}

/// Fewer letters right than this is no hit.
const FITS: f64 = 0.72;
/// From here on a distinctive name is one.
const NAMED: f64 = 0.8;

struct Found {
    hit: Hit,
    /// How well the letters fit, whatever else is known of the name.
    letters: f64,
    /// The name's numbers were read, and no other.
    same_numbers: bool,
}

/// The way of writing its name that fits best. Without a position, the town on the sign counts too.
fn find(stop: usize, names: &[Name], page: &Page, located: bool) -> Option<Found> {
    let mut best: Option<Found> = None;
    for name in names {
        let factor = if name.distinctive { 1.0 } else { 0.85 };
        let Some((letters, run)) = page.best_run(&name.text, name.side, name.words, FITS - 0.01) else { continue };
        let mut score = letters * factor;
        if !located && !name.town.is_empty() {
            let town = name.town.concat();
            let read = page.best_run(&town, None, name.town.len(), 0.0).map_or(0.0, |r| r.0);
            score = score * 0.8 + 0.2 * read;
        }
        if score >= FITS && best.as_ref().is_none_or(|b| score > b.hit.score) {
            let run = &page.rows[run.row][run.from..run.to];
            let box_ = run[1..].iter().fold(run[0].at, |a, w| a.union(&w.at));
            // (the height of the letters, where a sign hangs askew)
            let h = run.iter().map(|w| w.at.h).sum::<f64>() / run.len() as f64;
            let at = Area { y: box_.y + (box_.h - h) / 2.0, h, ..box_ };
            let hit = Hit { stop, score, distinctive: name.distinctive, at, name: name.text.clone() };
            let read: Vec<String> = run.iter().map(|w| w.text.clone()).collect();
            best = Some(Found { hit, letters, same_numbers: numbers(&read) == name.numbers });
        }
    }
    best
}

/// The name's sign: the name and the smaller rows right under it. A poster beside it stays out.
fn plate(name: &Area, page: &Page) -> Area {
    let h = name.h;
    let belongs = |w: &&Word| {
        w.at.h <= h * 0.9
            && w.at.y > name.bottom() - h * 0.2
            && w.at.bottom() < name.bottom() + 3.0 * h
            && w.at.right() > name.x - 0.3 * name.w
            && w.at.x < name.right() + 0.6 * name.w
    };
    let all = page.words().filter(belongs).fold(*name, |a, w| a.union(&w.at));
    Area { x: all.x - h * 0.35, y: all.y - h * 0.3, w: all.w + h * 0.7, h: all.h + h * 0.6 }
}

/// What one picture says about which stop this is. `aspect`: the picture's width by its height.
pub fn read(texts: &[Seen], aspect: f64, here: Here, country: Option<&Country>) -> SignRead {
    let aspect = if (0.01..=100.0).contains(&aspect) { aspect } else { 1.0 };
    let page = Page::new(texts, aspect);
    let mut out = match here {
        Here::At { position, nearby, likely } => read_here(&page, position, nearby, likely, country),
        Here::Unknown => country.map_or(SignRead::default(), |c| read_anywhere(&page, c)),
    };
    let narrow = |a: &mut Area| (a.x, a.w) = (a.x / aspect, a.w / aspect);
    let hits = out.stop.iter_mut().chain(&mut out.others).chain(out.elsewhere.as_mut().map(|e| &mut e.hit));
    hits.map(|h| &mut h.at).chain(&mut out.plate).for_each(narrow);
    out
}

/// The hit that stands clearly larger than any other name.
fn largest(hits: &[Found]) -> Option<usize> {
    let first = (0..hits.len()).max_by(|&a, &b| hits[a].hit.at.h.total_cmp(&hits[b].hit.at.h))?;
    let others = hits.iter().filter(|h| h.hit.name != hits[first].hit.name);
    let next = others.map(|h| h.hit.at.h).fold(0.0, f64::max);
    (next > 0.0 && hits[first].hit.at.h >= 1.25 * next).then_some(first)
}

fn read_here(
    page: &Page,
    position: (f64, f64),
    nearby: &Nearby,
    likely: Option<usize>,
    country: Option<&Country>,
) -> SignRead {
    let mut hits: Vec<Found> = nearby.0.iter().enumerate().filter_map(|(i, s)| find(i, &s.names, page, true)).collect();
    let same_text =
        |a: &Hit, b: &Hit| a.name != b.name && a.at.overlap(&b.at) >= 0.5 * (a.at.w * a.at.h).min(b.at.w * b.at.h);
    // One text is one name. "Wankdorf" in "Wankdorf Center" is not the stop Wankdorf, and else the one that fits better counts.
    let longer = |b: &Hit, a: &Hit| b.name.len() > a.name.len() && b.score >= 0.9 && b.at.w > a.at.w * 1.05;
    let beats = |b: &Hit, a: &Hit| same_text(a, b) && (longer(b, a) || !longer(a, b) && b.score > a.score);
    let parts: Vec<bool> = hits.iter().map(|a| hits.iter().any(|b| beats(&b.hit, &a.hit))).collect();
    let by_size = largest(&hits);
    let good = |i: &usize| hits[*i].hit.score >= NAMED && !parts[*i];
    let some_good = (0..hits.len()).any(|i| good(&i));
    let near = |i: &usize| nearby.0[hits[*i].hit.stop].distance;
    let nearest = (0..hits.len()).filter(|i| !some_good || good(i)).min_by(|a, b| near(a).total_cmp(&near(b)));
    let chosen = by_size.filter(|i| !some_good || good(i)).or(nearest);

    let mut out = SignRead::default();
    let Some(first) = chosen else {
        out.elsewhere = country.and_then(|c| elsewhere(page, None, position, c));
        out.plate = out.elsewhere.as_ref().map(|e| plate(&e.hit.at, page));
        if let Some(stop) = likely.and_then(|i| nearby.0.get(i)).filter(|_| out.elsewhere.is_none()) {
            let all: Vec<&Word> = page.words().collect();
            out.edge = by_destination(stop, &all, true);
            out.lines = lines(stop, &all);
        }
        return out;
    };
    let Found { mut hit, letters, same_numbers } = hits.swap_remove(first);
    let is_doubtful = letters < 1.0 && hits.iter().any(|h| same_text(&h.hit, &hit) && h.hit.score >= hit.score - 0.05);
    // (small print between larger text: a destination, or the next poster)
    let is_title =
        by_size.is_some() || page.clear < 4 || hit.at.h >= 1.15 * page.median || hit.at.h >= 0.85 * page.largest;
    let strong = hit.distinctive && hit.score >= NAMED && (letters >= 1.0 || hit.name.len() > 5) && same_numbers;
    out.elsewhere = country.and_then(|c| elsewhere(page, Some((&hit, strong)), position, c));
    out.others = hits.into_iter().map(|f| f.hit).collect();
    if out.elsewhere.is_some() {
        out.others.insert(0, hit);
        out.plate = out.elsewhere.as_ref().map(|e| plate(&e.hit.at, page));
        return out;
    }
    let sign = plate(&hit.at, page);
    let sure = strong && is_title && !is_doubtful;
    // (a train that ends here has the stop's own name for a destination)
    let is_name = |w: &Word| w.at.overlap(&hit.at) > 0.5 * w.at.w * w.at.h;
    let on_sign: Vec<&Word> = page.words().filter(|w| sign.contains(&w.at) && !is_name(w)).collect();
    let label = label(page, &sign, &hit.at);
    let edge = |stop: &Known| match &label {
        Label::None => by_destination(stop, &on_sign, false),
        Label::One(read) => only((0..stop.edges.len()).filter(|&i| stop.edges[i] == *read))
            .or_else(|| only((0..stop.edges.len()).filter(|&i| stop.edges[i].can_be(read))))
            .map(|edge| Edge { edge, by: By::Label, maybe: false }),
        Label::Several => None,
    };
    // (or one of several: "Gleis 2" may be 2B or 2C)
    let has_edge = |stop: &Known| match &label {
        Label::One(read) => stop.edges.iter().any(|e| e.can_be(read)),
        _ => edge(stop).is_some(),
    };
    out.edge = edge(&nearby.0[hit.stop]);
    // (a station and the bus stop in front of it have one name: the bay tells which of them it is)
    let twins = (0..out.others.len()).filter(|&i| out.others[i].name == hit.name);
    let twins: Vec<usize> = twins.filter(|&i| has_edge(&nearby.0[out.others[i].stop])).collect();
    if let (false, &[other]) = (has_edge(&nearby.0[hit.stop]), &twins[..]) {
        std::mem::swap(&mut hit, &mut out.others[other]);
        out.edge = edge(&nearby.0[hit.stop]);
    } else if let Some(e) = &mut out.edge {
        e.maybe = !twins.is_empty();
    }
    out.edge.iter_mut().for_each(|e| e.maybe |= !sure);
    out.lines = lines(&nearby.0[hit.stop], &on_sign);
    (out.sure, out.plate, out.stop) = (sure, Some(sign), Some(hit));
    out
}

/// Without a position: the one name in the country that fits clearly best.
fn read_anywhere(page: &Page, country: &Country) -> SignRead {
    let mut hits: Vec<Found> = country
        .like(page.words().map(|w| &w.text))
        .into_iter()
        .filter_map(|i| find(i, &country.stops[i].0, page, false))
        .collect();
    hits.sort_by(|a, b| b.hit.score.total_cmp(&a.hit.score));
    let lead = hits.first().map(|h| h.hit.score - hits.get(1).map_or(0.0, |n| n.hit.score));
    // (of several equally large names the first is as good as any: only a single one is the largest)
    let single = |i: &usize| hits.iter().filter(|h| h.hit.name == hits[*i].hit.name).count() == 1;
    let chosen = largest(&hits).filter(single).or((lead >= Some(0.1)).then_some(0));
    let mut out = SignRead::default();
    if let Some(i) = chosen {
        let Found { hit, letters, same_numbers } = hits.remove(i);
        // ("Kehlhof" is a stop, and "Stäfa, Kehlhof" another: signs leave the town out)
        let is_single = !hits.iter().any(|h| h.hit.name == hit.name);
        out.sure = hit.distinctive && letters >= 0.94 && same_numbers && is_single && page.is_title(&hit);
        (out.plate, out.stop) = (Some(plate(&hit.at, page)), Some(hit));
    }
    out.others = hits.into_iter().take(8).map(|f| f.hit).collect();
    out
}

/// Nearer than this, a stop that is not in `Nearby` is no contradiction to the position.
const FAR: f64 = 1500.0;

/// A stop far away that the sign names in large letters, larger than what fits nearby.
fn elsewhere(page: &Page, near: Option<(&Hit, bool)>, position: (f64, f64), country: &Country) -> Option<Elsewhere> {
    let is_large = |h: f64| page.is_header(h) && near.is_none_or(|(n, strong)| !strong || h >= 1.25 * n.at.h);
    let large = page.words().filter(|w| w.score >= 0.8 && is_large(w.at.h)).map(|w| &w.text);
    let mut hits: Vec<(Hit, f64)> = country
        .like(large)
        .into_iter()
        .filter_map(|i| {
            let (names, at) = &country.stops[i];
            let distance = metres(position, *at);
            let found = find(i, names, page, false).filter(|_| distance > FAR)?;
            let hit = found.hit;
            let is_new = near.is_none_or(|(n, _)| n.name != hit.name);
            (hit.score >= 0.88 && hit.distinctive && is_large(hit.at.h) && is_new).then_some((hit, distance))
        })
        .collect();
    hits.sort_by(|(a, _), (b, _)| b.score.total_cmp(&a.score).then(b.at.h.total_cmp(&a.at.h)));
    let (hit, distance) = hits.first()?.clone();
    if let Some((next, _)) = hits.get(1) {
        if hit.score - next.score < 0.05 && hit.at.h < 1.25 * next.at.h {
            return None;
        }
    }
    page.is_title(&hit).then_some(Elsewhere { hit, distance })
}

fn metres(a: (f64, f64), b: (f64, f64)) -> f64 {
    const DEGREE: f64 = 111_195.0;
    ((a.0 - b.0) * ((a.1 + b.1) / 2.0).to_radians().cos()).hypot(a.1 - b.1) * DEGREE
}

fn only<T>(mut all: impl Iterator<Item = T>) -> Option<T> {
    let first = all.next()?;
    all.next().is_none().then_some(first)
}

/// The words before what stands on a post.
const POST: [&str; 20] = [
    "kante",
    "steig",
    "bussteig",
    "gleis",
    "gleise",
    "gl",
    "voie",
    "voies",
    "quai",
    "binario",
    "binari",
    "bin",
    "banchina",
    "bay",
    "platform",
    "platforms",
    "track",
    "tracks",
    "perron",
    "bahnsteig",
];

/// "A-D" is A, B, C and D.
fn sectors(letters: &str) -> String {
    let mut ends = letters.split(['-', '–']).map(str::trim);
    match (ends.next().map(str::as_bytes), ends.next().map(str::as_bytes), ends.next()) {
        (Some(&[a]), Some(&[b]), None) if a.is_ascii_uppercase() && a < b && b.is_ascii_uppercase() => {
            (a..=b).map(char::from).collect()
        }
        _ => letters.chars().filter(char::is_ascii_alphanumeric).collect(),
    }
}

/// What stands on a post: "Gleis 3" is number 3, "a" only a letter, "7A-D" number 7 with its sectors.
#[derive(Clone, Debug, PartialEq)]
struct Post {
    number: String,
    letters: String,
}

impl Post {
    fn new(edge: &str) -> Self {
        let words: Vec<&str> = edge.split(|c: char| c.is_whitespace() || c == '.').collect();
        let named = words.len() > 1 && POST.contains(&words[0].to_ascii_lowercase().as_str());
        let own = words[usize::from(named)..].concat().to_ascii_uppercase();
        let (number, letters) = own.split_at(own.bytes().take_while(u8::is_ascii_digit).count());
        Self { number: number.into(), letters: sectors(letters) }
    }
    /// Whether the sign can mean this one: "7" and "7B" can be 7A-D, but 7B is not 7A, nor 7E.
    fn can_be(&self, read: &Self) -> bool {
        let fits = self.letters.is_empty() || read.letters.chars().all(|c| self.letters.contains(c));
        self.number == read.number && (self.letters == read.letters || !self.number.is_empty() && fits)
    }
}

enum Label {
    None,
    One(Post),
    Several,
}

/// "Kante B" on the sign, or right above its name.
fn label(page: &Page, sign: &Area, name: &Area) -> Label {
    let belongs = |w: &&Word| {
        let above = w.at.y > name.y - 3.0 * name.h && w.at.bottom() < name.bottom();
        let beside = w.at.right() > name.x - 0.3 * name.w && w.at.x < name.right() + 0.6 * name.w;
        w.score >= 0.75 && (above && beside || sign.contains(&w.at))
    };
    let mut found: Option<Post> = None;
    for row in &page.rows {
        let row: Vec<&Word> = row.iter().filter(belongs).collect();
        for (i, _) in row.iter().enumerate().filter(|(_, w)| POST.contains(&w.text.as_str())) {
            let Some(next) = row.get(i + 1) else { continue };
            let raw = next.raw.trim_matches(|c: char| !c.is_alphanumeric());
            let after = row.get(i + 2);
            let digits = raw.bytes().take_while(u8::is_ascii_digit).count();
            let is_number = (1..=3).contains(&digits) && raw[digits..].len() <= 1 && raw.is_ascii();
            // ("Quai d'Ouchy", "QUAI D OUCHY" is a street)
            let is_letter = matches!(raw.as_bytes(), [b'A'..=b'Z']) && !(matches!(raw, "D" | "L") && after.is_some());
            // ("Kante A / B" and "Kante A, B" too)
            let more = |w: &&&Word| {
                let raw = w.raw.trim_matches(|c: char| !c.is_alphanumeric());
                let is_letter = matches!(raw.as_bytes(), [b'A'..=b'Z']);
                is_letter || is_route(&w.text) || ["und", "et", "e", "and"].contains(&w.text.as_str())
            };
            let is_list = next.raw.contains(['/', '-', '–', '+', '&']) || after.filter(more).is_some();
            if is_list && raw.starts_with(|c: char| c.is_ascii_digit() || c.is_ascii_uppercase()) {
                return Label::Several;
            }
            if is_number || is_letter {
                let key = Post::new(raw);
                if found.as_ref().is_some_and(|f| *f != key) {
                    return Label::Several;
                }
                found = Some(key);
            }
        }
    }
    found.map_or(Label::None, Label::One)
}

/// The one edge all destinations on the sign leave from.
fn by_destination(stop: &Known, words: &[&Word], maybe: bool) -> Option<Edge> {
    let has = |word: &String, share: f64| words.iter().any(|w| alike(&w.text, word, Print::Paper) >= share);
    // ("Villars" is not read where "Villars-sur-Ollon" stands)
    let is_part = |d: &Destination| {
        let is_longer = |l: &&Destination| l.all.len() > d.words.len() && d.words.iter().all(|w| l.all.contains(w));
        let longer = stop.destinations.iter().filter(is_longer).flat_map(|l| &l.all);
        longer.filter(|w| !d.all.contains(*w)).any(|w| has(w, 0.6))
    };
    let read = |d: &Destination| {
        d.edge.filter(|_| d.words.iter().all(|w| has(w, 0.85)) && !is_part(d)).map(|e| (e, d.words.join(" ")))
    };
    let read: Vec<(usize, String)> = stop.destinations.iter().filter_map(read).collect();
    let (edge, first) = read.first()?;
    let is_clear = read.iter().all(|(e, _)| e == edge) && (!maybe || read.len() >= 2);
    is_clear.then(|| Edge { edge: *edge, by: By::Destination(first.clone()), maybe })
}

fn lines(stop: &Known, words: &[&Word]) -> usize {
    let read: HashSet<&str> =
        words.iter().map(|w| w.text.as_str()).filter(|w| is_route(w) && stop.lines.contains(*w)).collect();
    if read.len() >= 2 {
        read.len()
    } else {
        0
    }
}
