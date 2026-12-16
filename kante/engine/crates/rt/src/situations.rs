//! Disruptions: the national SIRI-SX feed (situation exchange) of opentransportdata.swiss, parsed into
//! [`Situation`]s and tied to the timetable's stations and lines ([`SituationIndex`]).
//!
//! SIRI-SX carries the operators' service alerts: engineering works, strikes, a line closed, replacement buses, a lift
//! out of order. The feed is `GET https://api.opentransportdata.swiss/la/siri-sx` (XML, `Authorization: Bearer
//! <key>`, the same as SIRI-ET's; the key needs its own subscription to "SIRI-SX" in the API manager). It is a whole
//! document of every situation published now and later, in the Swiss profile of SIRI-SX 2.1 (VDV 736, "realization
//! guide SIRI-SX öV Schweiz" v1.0, tp-info.ch, 2024). What is read of each `PtSituationElement`:
//!
//! | Fact | Element |
//! |---|---|
//! | id | `SituationNumber` (`ch:1:sstid:<sboid>:<id>`), `Version` |
//! | when | `ValidityPeriod*` (`StartTime`, `EndTime`: none = open-ended); `Progress` `closed` is left out |
//! | how bad | `Severity` (situation, or the highest of its `Consequences/Consequence`), `Priority`, `AlertCause`, `Planned` |
//! | texts | `PublishingActions/PublishingAction/PassengerInformationAction/TextualContent`: `SummaryText`, `ReasonText`, `DescriptionText`, `ConsequenceText`, `RecommendationText`, `DurationText`, each with `xml:lang` (de, fr, it, en). Of several actions, the `general` perspective in the largest `TextualContentSize` (L) is taken; SIRI 2.0's `Summary`/`Description`/`Detail`/`Advice` when there are none |
//! | where | anywhere under `Affects` (also in a consequence or an action's scope): `StopPointRef`, `StopPlaceRef` (SLOIDs `ch:1:sloid:7000[:…]`, or UIC numbers) |
//! | lines | `AffectedLine`: `LineRef` (`ch:1:slnid:…`, or SIRI-ET's `ch:1:Line:<agency>:<name>`), `PublishedLineName`, its `AffectedOperator/OperatorRef` (`ch:1:sboid:…`) |
//! | operators | `AffectedOperator/OperatorRef` outside a line |
//!
//! The Swiss line ids (`slnid`) and business organisation ids (`sboid`) are not in the GTFS timetable. A line is
//! therefore found by its name and its operator: the GTFS agency an `sboid` stands for is learnt from SIRI-ET, whose
//! journeys carry both the `OperatorRef` (`sboid`) and a `LineRef` with the GTFS agency
//! (`ch:1:Line:11:IC1` → agency 11) (the server passes that map to [`SituationIndex::build`]). A line named without an
//! operator that can be told is matched only to lines of that name that call at one of the situation's own stops; with
//! neither, it stays a name (shown, and found by `Situations` asked for that name, but tied to no journey).
//!
//! The document is read whole (a few MB) with quick-xml's pull parser, keeping the path of open element names inside
//! a situation so that the same name in different places (`StartTime` of a validity period or of a consequence) is
//! told apart.

use crate::model::FeedMeta;
use crate::matcher::{sloid_number, trailing_number};
use crate::siri::{parse_bool, parse_time, push_entity, text_string, trim};
use anyhow::{Context, Result};
use kante_core::{LineIdx, StationIdx, Timetable};
use quick_xml::events::{BytesStart, Event};
use quick_xml::Reader;
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read};

/// How bad a situation is: SIRI's `Severity`, ordered.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Severity {
    #[default]
    Unknown,
    NoImpact,
    Slight,
    Normal,
    Severe,
    VerySevere,
}

impl Severity {
    /// SIRI's word (`slight`, `verySevere`, …); `unknown`, `undefined` and anything else are `Unknown`.
    pub fn of(word: &str) -> Severity {
        match word.trim() {
            "noImpact" => Severity::NoImpact,
            "verySlight" | "slight" => Severity::Slight,
            "normal" => Severity::Normal,
            "severe" => Severity::Severe,
            "verySevere" => Severity::VerySevere,
            _ => Severity::Unknown,
        }
    }
    pub fn as_str(self) -> &'static str {
        match self {
            Severity::Unknown => "unknown",
            Severity::NoImpact => "no-impact",
            Severity::Slight => "slight",
            Severity::Normal => "normal",
            Severity::Severe => "severe",
            Severity::VerySevere => "very-severe",
        }
    }
}

/// A situation's texts in one language. Empty where the feed gives none.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct SituationText {
    /// `de`, `fr`, `it`, `en` (lower case; empty when the feed did not say).
    pub lang: String,
    pub summary: String,
    pub reason: String,
    pub description: String,
    pub consequence: String,
    pub recommendation: String,
    pub duration: String,
}

/// A line a situation names.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AffectedLine {
    pub line_ref: String,
    /// `PublishedLineName`, else the name in a `ch:1:Line:<agency>:<name>` ref.
    pub name: String,
    pub operator_ref: String,
}

/// One `PtSituationElement`.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Situation {
    pub id: String,
    pub version: u32,
    /// Unix seconds; 0 when not given.
    pub created: i64,
    /// `(start, end)`, unix seconds; `end` none: open-ended. No period: valid always.
    pub periods: Vec<(i64, Option<i64>)>,
    pub severity: Severity,
    /// 1 (highest) … 10; 0 when not given.
    pub priority: u8,
    /// `AlertCause` as delivered (`constructionWork`, `industrialAction`, …).
    pub cause: String,
    pub planned: bool,
    pub texts: Vec<SituationText>,
    /// Stop references under `Affects`, as delivered (SLOID of a stop or boarding point, or a UIC number).
    pub stop_refs: Vec<String>,
    pub lines: Vec<AffectedLine>,
    /// Operators named outside a line.
    pub operators: Vec<String>,
}

impl Situation {
    /// Valid at some moment of `[from, to]`.
    pub fn active(&self, from: i64, to: i64) -> bool {
        self.periods.is_empty() || self.periods.iter().any(|&(s, e)| s <= to && e.is_none_or(|e| e >= from))
    }

    /// The texts in `lang`, else German (the feed's first language), else the first there are.
    pub fn text(&self, lang: &str) -> Option<&SituationText> {
        let lang = lang.trim().to_ascii_lowercase();
        let lang = lang.split(['-', '_']).next().unwrap_or("");
        self.texts
            .iter()
            .find(|t| t.lang == lang && !t.summary.is_empty())
            .or_else(|| self.texts.iter().find(|t| t.lang == "de" && !t.summary.is_empty()))
            .or_else(|| self.texts.iter().find(|t| !t.summary.is_empty()))
            .or(self.texts.first())
    }
}

// ------------------------------------------------------------------ parser

/// The texts of one `PassengerInformationAction`, and how well it suits a general list.
#[derive(Default)]
struct Action {
    general: bool,
    size: u8,
    texts: Vec<SituationText>,
}

impl Action {
    fn score(&self) -> u8 {
        (self.general as u8) * 4 + self.size
    }
}

fn lang_of(e: &BytesStart) -> String {
    e.attributes()
        .flatten()
        .find(|a| matches!(a.key.as_ref(), "xml:lang" | "lang"))
        .map(|a| a.value.trim().to_ascii_lowercase())
        .unwrap_or_default()
}

fn text_for<'a>(texts: &'a mut Vec<SituationText>, lang: &str) -> &'a mut SituationText {
    match texts.iter().position(|t| t.lang == lang) {
        Some(i) => &mut texts[i],
        None => {
            texts.push(SituationText { lang: lang.to_string(), ..Default::default() });
            texts.last_mut().unwrap()
        }
    }
}

/// Appends `v` to a text field: a field given twice (two `ConsequenceText`s) keeps both, a line apart.
fn add(field: &mut String, v: String) {
    if v.is_empty() || field.split('\n').any(|l| l == v) {
        return;
    }
    if !field.is_empty() {
        field.push('\n');
    }
    field.push_str(&v);
}

#[derive(Default)]
struct Sx {
    /// Open element names below `PtSituationElement` (empty: outside one).
    path: Vec<Vec<u8>>,
    in_situation: bool,
    s: Situation,
    closed: bool,
    period: (Option<i64>, Option<i64>),
    line: Option<AffectedLine>,
    action: Option<Action>,
    actions: Vec<Action>,
    /// SIRI 2.0's texts right under the situation.
    plain: Vec<SituationText>,
    /// `xml:lang` of the open text element.
    lang: String,
    response_ts: i64,
}

impl Sx {
    fn has(&self, name: &[u8]) -> bool {
        self.path.iter().any(|p| p == name)
    }
    fn parent(&self) -> &[u8] {
        self.path.len().checked_sub(2).map_or(&[][..], |i| &self.path[i])
    }

    fn open(&mut self, e: &BytesStart) {
        let name = e.local_name().as_ref().as_bytes().to_vec();
        if !self.in_situation {
            if name == b"PtSituationElement" {
                self.in_situation = true;
                self.s = Situation::default();
                self.closed = false;
                self.actions.clear();
                self.plain.clear();
            }
            return;
        }
        match name.as_slice() {
            b"ValidityPeriod" if self.path.is_empty() => self.period = (None, None),
            b"AffectedLine" => self.line = Some(AffectedLine::default()),
            b"PassengerInformationAction" => self.action = Some(Action::default()),
            b"SummaryText" | b"ReasonText" | b"DescriptionText" | b"ConsequenceText" | b"RecommendationText" | b"DurationText" => {
                self.lang = lang_of(e)
            }
            b"Summary" | b"Description" | b"Detail" | b"Advice" if self.path.is_empty() => self.lang = lang_of(e),
            _ => {}
        }
        self.path.push(name);
    }

    fn leaf(&mut self, text: &[u8]) {
        let Some(name) = self.path.last() else { return };
        let v = || text_string(text);
        let top = self.path.len() == 1;
        match name.as_slice() {
            b"SituationNumber" if top => self.s.id = v(),
            b"Version" if top => self.s.version = v().parse().unwrap_or(0),
            b"CreationTime" if top => self.s.created = parse_time(text).unwrap_or(0),
            b"Progress" if top => self.closed = trim(text) == b"closed",
            b"StartTime" if self.parent() == b"ValidityPeriod" && self.path.len() == 2 => self.period.0 = parse_time(text),
            b"EndTime" if self.parent() == b"ValidityPeriod" && self.path.len() == 2 => self.period.1 = parse_time(text),
            b"Severity" => self.s.severity = self.s.severity.max(Severity::of(&v())),
            b"Priority" if top => self.s.priority = v().parse::<u32>().unwrap_or(0).min(255) as u8,
            b"AlertCause" if top => self.s.cause = v(),
            b"Planned" if top => self.s.planned = parse_bool(text),
            b"Perspective" => {
                if let Some(a) = &mut self.action {
                    a.general = trim(text) == b"general";
                }
            }
            b"TextualContentSize" => {
                if let Some(a) = &mut self.action {
                    a.size = match trim(text) {
                        b"L" => 2,
                        b"M" => 1,
                        _ => 0,
                    };
                }
            }
            b"SummaryText" | b"ReasonText" | b"DescriptionText" | b"ConsequenceText" | b"RecommendationText" | b"DurationText" => {
                let field = name.clone();
                if let Some(a) = &mut self.action {
                    let t = text_for(&mut a.texts, &self.lang);
                    let f = match field.as_slice() {
                        b"SummaryText" => &mut t.summary,
                        b"ReasonText" => &mut t.reason,
                        b"DescriptionText" => &mut t.description,
                        b"ConsequenceText" => &mut t.consequence,
                        b"RecommendationText" => &mut t.recommendation,
                        _ => &mut t.duration,
                    };
                    add(f, v());
                }
            }
            b"Summary" | b"Description" | b"Detail" | b"Advice" if top => {
                let field = name.clone();
                let t = text_for(&mut self.plain, &self.lang);
                let f = match field.as_slice() {
                    b"Summary" => &mut t.summary,
                    b"Description" => &mut t.description,
                    b"Detail" => &mut t.consequence,
                    _ => &mut t.recommendation,
                };
                add(f, v());
            }
            b"StopPointRef" | b"StopPlaceRef" if self.has(b"Affects") => {
                let r = v();
                if !r.is_empty() && !self.s.stop_refs.contains(&r) {
                    self.s.stop_refs.push(r);
                }
            }
            b"LineRef" if self.has(b"Affects") => match &mut self.line {
                Some(l) => l.line_ref = v(),
                // a line of an affected journey, not in an AffectedLine
                None => {
                    let line_ref = v();
                    if !line_ref.is_empty() {
                        self.s.lines.push(AffectedLine { line_ref, ..Default::default() });
                    }
                }
            },
            b"PublishedLineName" if self.line.is_some() => {
                if let Some(l) = &mut self.line {
                    l.name = v();
                }
            }
            b"OperatorRef" if self.has(b"Affects") => {
                let r = v();
                match &mut self.line {
                    Some(l) => l.operator_ref = r,
                    None if !r.is_empty() && !self.s.operators.contains(&r) => self.s.operators.push(r),
                    None => {}
                }
            }
            _ => {}
        }
    }

    /// An element closed; the finished situation when it was one (and not closed).
    fn close(&mut self) -> Option<Situation> {
        if !self.in_situation {
            return None;
        }
        let Some(name) = self.path.pop() else {
            // `</PtSituationElement>`
            self.in_situation = false;
            let mut s = std::mem::take(&mut self.s);
            let best = std::mem::take(&mut self.actions).into_iter().filter(|a| a.texts.iter().any(|t| !t.summary.is_empty())).max_by_key(Action::score);
            s.texts = match best {
                Some(a) => a.texts,
                None => std::mem::take(&mut self.plain),
            };
            s.texts.retain(|t| !(t.summary.is_empty() && t.description.is_empty()));
            for l in &mut s.lines {
                if l.name.is_empty() {
                    l.name = line_ref_parts(&l.line_ref).map(|(_, n)| n.to_string()).unwrap_or_default();
                }
            }
            s.lines.dedup();
            return (!self.closed && !s.id.is_empty()).then_some(s);
        };
        match name.as_slice() {
            b"ValidityPeriod" if self.path.is_empty() => {
                if let (Some(a), b) = self.period {
                    self.s.periods.push((a, b));
                } else if let (None, Some(b)) = self.period {
                    self.s.periods.push((i64::MIN, Some(b)));
                }
            }
            b"AffectedLine" => {
                if let Some(l) = self.line.take() {
                    if !l.line_ref.is_empty() || !l.name.is_empty() {
                        self.s.lines.push(l);
                    }
                }
            }
            b"PassengerInformationAction" => self.actions.extend(self.action.take()),
            _ => {}
        }
        None
    }
}

/// Parse a SIRI-SX document: its time and every situation not closed, in document order.
pub fn parse_siri_sx<R: BufRead>(r: R) -> Result<(FeedMeta, Vec<Situation>)> {
    let mut reader = Reader::from_reader(r);
    {
        let cfg = reader.config_mut();
        cfg.check_end_names = false;
        cfg.check_comments = false;
    }
    let mut buf = Vec::with_capacity(4096);
    let mut text: Vec<u8> = Vec::with_capacity(256);
    let mut st = Sx::default();
    let mut out = Vec::new();
    let mut ts_open = false;
    loop {
        let ev = reader.read_event_into(&mut buf).with_context(|| format!("SIRI-SX: XML error at byte {}", reader.buffer_position()))?;
        match ev {
            Event::Start(e) => {
                ts_open = !st.in_situation && st.response_ts == 0 && e.local_name().as_ref().as_bytes() == b"ResponseTimestamp";
                st.open(&e);
                text.clear();
            }
            Event::Text(t) => text.extend_from_slice(t.as_bytes()),
            Event::GeneralRef(r) => push_entity(&mut text, r.as_bytes()),
            Event::CData(t) => text.extend_from_slice(t.as_bytes()),
            Event::End(_) => {
                if ts_open {
                    st.response_ts = parse_time(&text).unwrap_or(0);
                    ts_open = false;
                }
                if st.in_situation {
                    st.leaf(&text);
                }
                text.clear();
                out.extend(st.close());
            }
            Event::Empty(_) => text.clear(),
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    let meta = FeedMeta { timestamp: st.response_ts, journeys: out.len(), source: "siri-sx", feed_version: String::new() };
    Ok((meta, out))
}

/// [`parse_siri_sx`] of a document that may be gzipped (a saved file).
pub fn parse_siri_sx_auto<R: Read>(r: R) -> Result<(FeedMeta, Vec<Situation>)> {
    let mut r = BufReader::new(r);
    if crate::siri::is_gzip(r.fill_buf()?) {
        parse_siri_sx(BufReader::new(flate2::read::MultiGzDecoder::new(r)))
    } else {
        parse_siri_sx(r)
    }
}

/// `ch:1:Line:<agency>:<name>` → (agency, name).
fn line_ref_parts(r: &str) -> Option<(&str, &str)> {
    let rest = r.strip_prefix("ch:1:Line:")?;
    let (agency, name) = rest.split_once(':')?;
    (!agency.is_empty() && !name.is_empty()).then_some((agency, name))
}

/// The GTFS agency in a SIRI-ET `LineRef` (`ch:1:Line:11:IC1` → `11`): with the journey's `OperatorRef` it tells which
/// agency an `sboid` is ([`SituationIndex::build`]'s `operators`).
pub fn agency_of_line_ref(r: &str) -> Option<&str> {
    line_ref_parts(r).map(|(a, _)| a)
}

/// A line name as compared: lower case, no blanks ("S 1" = "S1").
pub fn norm_line(s: &str) -> String {
    s.chars().filter(|c| !c.is_whitespace()).flat_map(char::to_lowercase).collect()
}

// ------------------------------------------------------------------ matching

/// What situations are tied to the timetable by, made once per timetable: the stations by stop reference, the lines by
/// name, the stations each line calls at and the box around them.
pub struct SituationKeys {
    /// A boarding point's or stop's SLOID or GTFS id (lower case) → its station.
    stop_ref: HashMap<String, StationIdx>,
    /// A SLOID's service-point number → station.
    sloid_station: HashMap<u32, StationIdx>,
    /// DiDok (UIC) number → station.
    didok_station: HashMap<u32, StationIdx>,
    by_name: HashMap<String, Vec<LineIdx>>,
    /// Per line: the stations it calls at, sorted.
    stations: Vec<Vec<StationIdx>>,
    /// Per line: `[west, south, east, north]`, degrees; none for a line without placed stops.
    bbox: Vec<Option<[f64; 4]>>,
}

impl SituationKeys {
    pub fn new(tt: &Timetable) -> Self {
        let mut by_name: HashMap<String, Vec<LineIdx>> = HashMap::new();
        for (i, l) in tt.lines.iter().enumerate() {
            if !l.name.is_empty() {
                by_name.entry(norm_line(&l.name)).or_default().push(i as LineIdx);
            }
        }
        let mut stations: Vec<Vec<StationIdx>> = vec![Vec::new(); tt.lines.len()];
        for (p, pat) in tt.patterns.iter().enumerate() {
            stations[pat.line as usize].extend(tt.pattern_stops(p as u32).iter().map(|&s| tt.stops[s as usize].station));
        }
        let mut bbox = Vec::with_capacity(stations.len());
        for v in &mut stations {
            v.sort_unstable();
            v.dedup();
            bbox.push(box_of(tt, v));
        }
        let (mut stop_ref, mut sloid_station, mut didok_station) = (HashMap::new(), HashMap::new(), HashMap::new());
        for (i, st) in tt.stations.iter().enumerate() {
            if st.didok != 0 {
                didok_station.entry(st.didok).or_insert(i as StationIdx);
            }
        }
        for s in &tt.stops {
            for r in [&s.sloid, &s.gtfs_id] {
                if !r.is_empty() {
                    stop_ref.entry(r.to_ascii_lowercase()).or_insert(s.station);
                }
            }
            if let Some(n) = sloid_number(&s.sloid) {
                sloid_station.entry(n).or_insert(s.station);
            } else if let Some(n) = trailing_number(&s.sloid) {
                didok_station.entry(n).or_insert(s.station);
            }
        }
        SituationKeys { stop_ref, sloid_station, didok_station, by_name, stations, bbox }
    }

    /// The station a stop reference names: a boarding point's or a stop's SLOID, a GTFS stop id, a UIC number or
    /// `…:ScheduledStopPoint:<uic>` (as [`crate::Matcher::station_of_ref`], without the matcher's trip indexes).
    pub fn station_of(&self, r: &str) -> Option<StationIdx> {
        let r = r.trim();
        if r.is_empty() {
            return None;
        }
        if let Some(&s) = self.stop_ref.get(&r.to_ascii_lowercase()) {
            return Some(s);
        }
        if let Some(n) = sloid_number(r) {
            // the service-point number of a Swiss SLOID is the UIC number without the country's 85
            return self.sloid_station.get(&n).or_else(|| self.didok_station.get(&(8_500_000 + n))).copied();
        }
        self.didok_station.get(&trailing_number(r)?).copied()
    }

    /// The lines that call at `st`.
    pub fn lines_at(&self, tt: &Timetable, st: StationIdx) -> Vec<LineIdx> {
        let mut v: Vec<LineIdx> = tt.stations[st as usize]
            .stops
            .iter()
            .flat_map(|&s| tt.stop_patterns(s).iter().map(|&(p, _)| tt.patterns[p as usize].line))
            .collect();
        v.sort_unstable();
        v.dedup();
        v
    }

    fn calls_at(&self, line: LineIdx, stations: &[StationIdx]) -> bool {
        let at = &self.stations[line as usize];
        stations.iter().any(|s| at.binary_search(s).is_ok())
    }
}

fn box_of(tt: &Timetable, stations: &[StationIdx]) -> Option<[f64; 4]> {
    let mut b: Option<[f64; 4]> = None;
    for &s in stations {
        let p = tt.stations[s as usize].pos;
        let (lat, lon) = (p.lat_deg(), p.lon_deg());
        if !lat.is_finite() || !lon.is_finite() || (lat == 0.0 && lon == 0.0) {
            continue;
        }
        b = Some(match b {
            None => [lon, lat, lon, lat],
            Some([w, s, e, n]) => [w.min(lon), s.min(lat), e.max(lon), n.max(lat)],
        });
    }
    b
}

/// A situation tied to the timetable.
#[derive(Clone, Debug)]
pub struct Resolved {
    pub situation: Situation,
    /// The stations it names, sorted.
    pub stations: Vec<StationIdx>,
    /// The timetable's lines it names, sorted.
    pub lines: Vec<LineIdx>,
    /// Its line names, normalised ([`norm_line`]), also those tied to no line of the timetable.
    pub line_names: Vec<String>,
    /// `[west, south, east, north]` around its stations and lines.
    pub bbox: Option<[f64; 4]>,
}

impl Resolved {
    /// Tied to something in the timetable: a station or a line.
    pub fn placed(&self) -> bool {
        !self.stations.is_empty() || !self.lines.is_empty()
    }

    /// For a station's board: it names the station, or (naming no station) one of the lines calling there.
    pub fn at_station(&self, st: StationIdx, lines_here: &[LineIdx]) -> bool {
        if self.stations.binary_search(&st).is_ok() {
            return true;
        }
        self.stations.is_empty() && self.lines.iter().any(|l| lines_here.contains(l))
    }

    /// For a ride from `board` to `alight` on `line` passing `passed` (the stations between): it names the station
    /// boarded at or left at, or the ride's line, where it names no station or one the ride passes.
    pub fn on_ride(&self, board: StationIdx, alight: StationIdx, passed: &[StationIdx], line: Option<LineIdx>) -> bool {
        if self.stations.binary_search(&board).is_ok() || self.stations.binary_search(&alight).is_ok() {
            return true;
        }
        let Some(line) = line else { return false };
        self.lines.binary_search(&line).is_ok() && (self.stations.is_empty() || passed.iter().any(|s| self.stations.binary_search(s).is_ok()))
    }

    /// Its stations or lines reach into `[west, south, east, north]`.
    pub fn in_box(&self, b: [f64; 4]) -> bool {
        self.bbox.is_some_and(|[w, s, e, n]| w <= b[2] && e >= b[0] && s <= b[3] && n >= b[1])
    }
}

/// Every situation of the last document, tied to the timetable; swapped whole at every poll.
#[derive(Default)]
pub struct SituationIndex {
    /// The document's time (unix seconds).
    pub timestamp: i64,
    pub items: Vec<Resolved>,
}

impl SituationIndex {
    /// `operators` maps an `sboid` to its GTFS agency id, as learnt from SIRI-ET.
    pub fn build(
        tt: &Timetable,
        lines: &SituationKeys,
        operators: &HashMap<String, String>,
        timestamp: i64,
        situations: Vec<Situation>,
    ) -> Self {
        let agency_idx: HashMap<&str, u32> = tt.agencies.iter().enumerate().map(|(i, a)| (a.gtfs_id.as_str(), i as u32)).collect();
        // an operator ref → the GTFS agency: learnt from SIRI-ET, else a plain agency id ("11")
        let agency_of = |op: &str| -> Option<u32> {
            operators.get(op).and_then(|a| agency_idx.get(a.as_str())).or_else(|| agency_idx.get(op)).copied()
        };
        let items = situations
            .into_iter()
            .map(|s| {
                let mut stations: Vec<StationIdx> = s.stop_refs.iter().filter_map(|r| lines.station_of(r)).collect();
                stations.sort_unstable();
                stations.dedup();
                let mut found: Vec<LineIdx> = Vec::new();
                let mut line_names: Vec<String> = Vec::new();
                for l in &s.lines {
                    let (ref_agency, ref_name) = line_ref_parts(&l.line_ref).unzip();
                    let name = norm_line(if l.name.is_empty() { ref_name.unwrap_or("") } else { &l.name });
                    if name.is_empty() {
                        continue;
                    }
                    if !line_names.contains(&name) {
                        line_names.push(name.clone());
                    }
                    let Some(candidates) = lines.by_name.get(&name) else { continue };
                    let agencies: Vec<u32> = ref_agency
                        .and_then(|a| agency_idx.get(a).copied())
                        .into_iter()
                        .chain([&l.operator_ref].into_iter().chain(&s.operators).filter_map(|o| agency_of(o)))
                        .collect();
                    for &c in candidates {
                        let ok = if !agencies.is_empty() {
                            agencies.contains(&tt.lines[c as usize].agency)
                        } else {
                            // no operator to tell lines of one name apart: only those calling at its stations
                            !stations.is_empty() && lines.calls_at(c, &stations)
                        };
                        if ok {
                            found.push(c);
                        }
                    }
                }
                found.sort_unstable();
                found.dedup();
                let mut bbox = box_of(tt, &stations);
                for &l in &found {
                    if let Some([w, so, e, n]) = lines.bbox[l as usize] {
                        bbox = Some(match bbox {
                            None => [w, so, e, n],
                            Some(b) => [b[0].min(w), b[1].min(so), b[2].max(e), b[3].max(n)],
                        });
                    }
                }
                Resolved { situation: s, stations, lines: found, line_names, bbox }
            })
            .collect();
        SituationIndex { timestamp, items }
    }

    /// The situations valid at some moment of `[from, to]`, most severe first (then by priority, then id).
    pub fn active(&self, from: i64, to: i64) -> Vec<&Resolved> {
        let mut v: Vec<&Resolved> = self.items.iter().filter(|r| r.situation.active(from, to)).collect();
        v.sort_by(|a, b| {
            let (a, b) = (&a.situation, &b.situation);
            b.severity.cmp(&a.severity).then((a.priority == 0, a.priority).cmp(&(b.priority == 0, b.priority))).then(a.id.cmp(&b.id))
        });
        v
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::matcher::testkit::Tb;
    use crate::Matcher;
    use kante_core::{Agency, LatLon, Mode, Precision};

    const SAMPLE: &[u8] = include_bytes!("../testdata/siri-sx.xml");

    fn t(s: &str) -> i64 {
        parse_time(s.as_bytes()).unwrap()
    }

    #[test]
    fn parses_the_sample() {
        let (meta, all) = parse_siri_sx(SAMPLE).unwrap();
        assert_eq!(meta.timestamp, t("2026-12-16T09:30:00+01:00"));
        assert_eq!(meta.source, "siri-sx");
        let ids: Vec<&str> = all.iter().map(|s| s.id.as_str()).collect();
        assert_eq!(ids, ["ch:1:sstid:100001:works-bern-thun", "ch:1:sstid:100602:strike-101", "ch:1:sstid:100001:over"], "the closed one is left out");

        let w = &all[0];
        assert_eq!((w.version, w.priority, w.cause.as_str(), w.planned), (3, 2, "constructionWork", true));
        assert_eq!(w.severity, Severity::Severe, "from its consequence");
        assert_eq!(w.periods, vec![(t("2026-12-15T22:00:00+01:00"), Some(t("2026-12-21T05:00:00+01:00")))], "the consequence's StartTime is not a validity period");
        assert_eq!(w.stop_refs, ["ch:1:sloid:7000", "ch:1:sloid:7100:1:1"]);
        assert_eq!(w.lines, vec![AffectedLine { line_ref: "ch:1:slnid:1000001".into(), name: "S 1".into(), operator_ref: "ch:1:sboid:100001".into() }]);
        assert_eq!(w.operators, ["ch:1:sboid:100001"]);
        // the general action in size L, not the stop's short one
        let en = w.text("en").unwrap();
        assert_eq!(en.summary, "Bern – Thun: engineering works, replacement buses");
        assert_eq!(en.description, "No S1 trains run between Bern and Thun at night & at weekends.");
        assert_eq!((en.reason.as_str(), en.consequence.as_str()), ("Reason: engineering works.", "Replacement buses leave from Bern, Bahnhof."));
        assert_eq!((en.recommendation.as_str(), en.duration.as_str()), ("Allow 20 more minutes.", "Until 21 December."));
        assert_eq!(w.text("fr").unwrap().summary, "Berne – Thoune : travaux, bus de remplacement");
        assert_eq!(w.text("it-CH").unwrap().summary, "Berna – Thun: lavori, bus sostitutivi");
        assert_eq!(w.text("rm").unwrap().lang, "de", "a language it has not: German");

        let s = &all[1];
        assert_eq!(s.severity, Severity::Slight);
        assert_eq!(s.periods, vec![(t("2026-12-16T05:00:00+01:00"), None)], "open-ended");
        assert_eq!(s.lines[0].name, "101", "named by its ref");
        assert_eq!(s.text("fr").unwrap().summary, "Ligne 101 : grève", "SIRI 2.0's Summary");
        assert_eq!(s.text("en").unwrap().description, "Auf der Linie 101 fallen einzelne Kurse aus.");
        assert!(s.active(t("2027-01-01T00:00:00Z"), t("2027-01-01T00:00:00Z")));
        assert!(!s.active(t("2026-12-15T00:00:00Z"), t("2026-12-15T01:00:00Z")));

        assert_eq!(all[2].severity, Severity::VerySevere);
        assert!(!all[2].active(t("2026-12-16T09:30:00+01:00"), t("2026-12-16T10:30:00+01:00")));
    }

    #[test]
    fn broken_and_gzipped_documents() {
        // cut off in the middle of a situation: an error or nothing, never half a situation
        assert!(parse_siri_sx(&b"<Siri><PtSituationElement><SituationNumber>x</Situation"[..]).map_or(true, |(_, v)| v.is_empty()));
        let (_, none) = parse_siri_sx(&b"<Siri><ServiceDelivery/></Siri>"[..]).unwrap();
        assert!(none.is_empty());
        let mut gz = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
        std::io::Write::write_all(&mut gz, SAMPLE).unwrap();
        let (_, all) = parse_siri_sx_auto(&gz.finish().unwrap()[..]).unwrap();
        assert_eq!(all.len(), 3);
    }

    /// Bern, Thun and Brückfeld; S1 of SBB (agency 11) Bern → Thun, an S1 of another operator elsewhere, bus 101 of
    /// agency 801 Bern → Brückfeld, and a bus 101 of SBB's somewhere else.
    fn tt() -> (kante_core::Timetable, [StationIdx; 4], [LineIdx; 4]) {
        let mut b = Tb::new();
        b.tt.agencies.push(Agency { gtfs_id: "801".into(), name: "BERNMOBIL".into() });
        let all = b.service(&["2026-12-16"]);
        let bern = b.station("Bern", 8507000);
        let thun = b.station("Thun", 8507100);
        let bf = b.station("Bern, Brückfeld", 8590001);
        let far = b.station("Chur", 8509000);
        for (s, lat, lon) in [(bern, 46.949, 7.439), (thun, 46.755, 7.630), (bf, 46.960, 7.430), (far, 46.853, 9.529)] {
            b.tt.stations[s as usize].pos = LatLon::from_deg(lat, lon);
        }
        let b7 = b.stop(bern, "ch:1:sloid:7000:3:7", "7", "", Precision::Edge);
        let bay = b.stop(bern, "ch:1:sloid:76646:0:1", "A", "", Precision::Edge);
        let t1 = b.stop(thun, "ch:1:sloid:7100:1:1", "1", "", Precision::Edge);
        let bf1 = b.stop(bf, "ch:1:sloid:90001:0:1", "", "", Precision::Edge);
        let c1 = b.stop(far, "ch:1:sloid:9000:1:1", "1", "", Precision::Edge);
        let s1 = b.line("S1", Mode::Rail);
        let s1_far = b.line("S1", Mode::Rail);
        b.tt.lines[s1_far as usize].agency = 1;
        let bus = b.line("101", Mode::Bus);
        b.tt.lines[bus as usize].agency = 1;
        let bus_far = b.line("101", Mode::Bus);
        b.pattern(s1, &[b7, t1], &[("s1", "", all, &["10:00", "10:30"])]);
        b.pattern(s1_far, &[c1], &[("s1f", "", all, &["10:00"])]);
        b.pattern(bus, &[bay, bf1], &[("b", "", all, &["10:00", "10:10"])]);
        b.pattern(bus_far, &[c1], &[("bf", "", all, &["10:00"])]);
        (b.finish(), [bern, thun, bf, far], [s1, s1_far, bus, bus_far])
    }

    #[test]
    fn ties_situations_to_stations_and_lines() {
        let (tt, [bern, thun, bf, far], [s1, s1_far, bus, bus_far]) = tt();
        let m = Matcher::new(&tt);
        let lt = SituationKeys::new(&tt);
        let (meta, all) = parse_siri_sx(SAMPLE).unwrap();
        // learnt from SIRI-ET: sboid 100001 is agency 11
        let ops: HashMap<String, String> = [("ch:1:sboid:100001".to_string(), "11".to_string())].into();
        let idx = SituationIndex::build(&tt, &lt, &ops, meta.timestamp, all);
        let [works, strike, over] = &idx.items[..] else { panic!() };
        for r in ["ch:1:sloid:7000", "ch:1:sloid:7100:1:1", "8507000", "ch:1:ScheduledStopPoint:8507100", "ch:1:sloid:76646:0:1", "nowhere"] {
            assert_eq!(lt.station_of(r), m.station_of_ref(&tt, r), "{r}: as the matcher finds it");
        }
        assert_eq!(works.stations, {
            let mut v = vec![bern, thun];
            v.sort();
            v
        }, "a stop place's SLOID and a boarding point's");
        assert_eq!(works.lines, vec![s1], "the S1 of its operator, not the other one");
        assert_eq!(strike.lines, vec![bus], "ch:1:Line:801:101: agency 801's 101");
        assert!(strike.stations.is_empty());
        assert_eq!(over.stations, vec![bern], "a UIC number");

        // the board at Bern: works by name; the strike through bus 101, which calls here
        let here = lt.lines_at(&tt, bern);
        assert!(works.at_station(bern, &here) && strike.at_station(bern, &here));
        assert!(!works.at_station(bf, &lt.lines_at(&tt, bf)) && strike.at_station(bf, &lt.lines_at(&tt, bf)));
        assert!(!strike.at_station(far, &lt.lines_at(&tt, far)), "another operator's 101");
        // rides
        assert!(works.on_ride(bern, thun, &[], Some(s1)));
        assert!(!works.on_ride(far, far, &[], Some(s1_far)));
        assert!(strike.on_ride(bern, bf, &[], Some(bus)));
        assert!(!strike.on_ride(far, far, &[], Some(bus_far)));

        // now: works and strike, the most severe first; the one over is not
        let now = t("2026-12-16T09:30:00+01:00");
        let ids: Vec<&str> = idx.active(now, now + 3600).iter().map(|r| r.situation.id.as_str()).collect();
        assert_eq!(ids, ["ch:1:sstid:100001:works-bern-thun", "ch:1:sstid:100602:strike-101"]);
        // a box around Thun only: the works (its stations), not the strike (bus 101 runs in Bern)
        assert!(works.in_box([7.6, 46.7, 7.7, 46.8]) && !strike.in_box([7.6, 46.7, 7.7, 46.8]));
        assert!(strike.in_box([7.42, 46.94, 7.45, 46.97]));
    }

    #[test]
    fn a_line_without_an_operator_is_tied_only_where_it_calls_at_the_situations_stops() {
        let (tt, [bern, _, _, _], [s1, _, _, _]) = tt();
        let lt = SituationKeys::new(&tt);
        let (meta, all) = parse_siri_sx(SAMPLE).unwrap();
        // nothing learnt: sboid 100001 means nothing here, but the works name Bern and Thun, where only SBB's S1 calls
        let idx = SituationIndex::build(&tt, &lt, &HashMap::new(), meta.timestamp, all.clone());
        assert_eq!(idx.items[0].lines, vec![s1]);
        // and without its stops, the name alone ties it to nothing (S1 is everywhere)
        let mut bare = all[0].clone();
        bare.stop_refs.clear();
        let idx = SituationIndex::build(&tt, &lt, &HashMap::new(), meta.timestamp, vec![bare]);
        assert!(idx.items[0].lines.is_empty() && !idx.items[0].placed());
        assert_eq!(idx.items[0].line_names, ["s1"]);
        let _ = bern;
    }
}
