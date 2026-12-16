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
//! | id | `SituationNumber` (`ch:1:sstid:<sboid>:<id>`), `Version`: of one number given twice, the highest version |
//! | when | `ValidityPeriod*` (`StartTime`, `EndTime`: none = open-ended); `Progress` `closed` is left out, and so are `draft` and `pendingApproval` (not published yet) |
//! | how bad | `Severity` (situation, or the highest of its `Consequences/Consequence`), `Priority`, `AlertCause`, `Planned` |
//! | texts | `PublishingActions/PublishingAction/PassengerInformationAction`: one or more `Perspective`s and one `TextualContent` per `TextualContentSize` (S, M, L), each with `SummaryText`, `ReasonText`, `DescriptionText`, `ConsequenceText`, `RecommendationText`, `DurationText` in `xml:lang`s (`de`, `de-CH`, `fr`, `it`, `en`: the region is dropped). Of several actions, one with the `general` perspective, then the one with the largest content; of its contents, per language, the summary of the largest one that has a summary and the other texts of the largest one that has any (never sizes mixed in one field). SIRI 2.0's `Summary`/`Description`/`Detail`/`Advice` when there are none |
//! | where | anywhere under `Affects` (also in a consequence or an action's scope): `StopPointRef`, `StopPlaceRef` (SLOIDs `ch:1:sloid:7000[:…]`, or UIC numbers) |
//! | lines | `AffectedLine`, `AffectedVehicleJourney`: `LineRef` (`ch:1:slnid:…`, or SIRI-ET's `ch:1:Line:<agency>:<name>`), `PublishedLineName`, its `OperatorRef` (`ch:1:sboid:…`) |
//! | operators | `AffectedOperator/OperatorRef` outside a line |
//!
//! A document without a `SituationExchangeDelivery`, or whose delivery says `Status` false (an error the portal
//! answers with HTTP 200), is an error, not "no situations": the server then keeps the situations it has.
//!
//! The Swiss line ids (`slnid`) and business organisation ids (`sboid`) are not in the GTFS timetable. A line is
//! therefore found by its name and its operator: the GTFS agencies an `sboid` stands for are learnt from SIRI-ET, whose
//! journeys carry both the `OperatorRef` (`sboid`) and a `LineRef` with the GTFS agency
//! (`ch:1:Line:11:IC1` → agency 11) (the server passes that map to [`SituationIndex::build`]). The line's own operator
//! counts; the situation's operators only for a line that names none. A line named without an operator that can be
//! told is matched only to lines of that name that call at one of the situation's own stops; with neither, it stays a
//! name (shown, and found by `Situations` asked for that name, but tied to no journey).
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

/// One `TextualContent`: its size (S 1, M 2, L 3; 0 not given) and its texts per language.
#[derive(Default)]
struct Content {
    size: u8,
    texts: Vec<SituationText>,
}

/// One `PassengerInformationAction`: whether it is meant for everyone (one of its `Perspective`s is `general`), and
/// its contents, one per size.
#[derive(Default)]
struct Action {
    general: bool,
    contents: Vec<Content>,
}

/// It has some text beyond the summary.
fn full_text(t: &SituationText) -> bool {
    !(t.reason.is_empty() && t.description.is_empty() && t.consequence.is_empty() && t.recommendation.is_empty() && t.duration.is_empty())
}

impl Action {
    fn has_summary(&self) -> bool {
        self.contents.iter().any(|c| c.texts.iter().any(|t| !t.summary.is_empty()))
    }
    fn score(&self) -> (bool, u8) {
        (self.general, self.contents.iter().map(|c| c.size).max().unwrap_or(0))
    }

    /// Its texts per language: the summary of the largest content with one in that language, and the other texts of
    /// the largest content with any (a short content's words never mixed into a long one's).
    fn texts(mut self) -> Vec<SituationText> {
        self.contents.sort_by_key(|c| std::cmp::Reverse(c.size));
        let mut out: Vec<SituationText> = Vec::new();
        for c in &self.contents {
            for t in &c.texts {
                let o = text_for(&mut out, &t.lang);
                if o.summary.is_empty() {
                    o.summary = t.summary.clone();
                }
                if !full_text(o) && full_text(t) {
                    let summary = std::mem::take(&mut o.summary);
                    *o = SituationText { summary, ..t.clone() };
                }
            }
        }
        out
    }
}

/// An element's `xml:lang`, the language alone (`de-CH` → `de`), lower case.
fn lang_of(e: &BytesStart) -> String {
    e.attributes()
        .flatten()
        .find(|a| matches!(a.key.as_ref(), "xml:lang" | "lang"))
        .map(|a| {
            let v = a.value.trim().to_ascii_lowercase();
            v.split(['-', '_']).next().unwrap_or("").to_string()
        })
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

/// Appends `v` to a text field: a field given twice in one content (two `ConsequenceText`s) keeps both, a line apart.
fn add(field: &mut String, v: String) {
    if v.is_empty() || field.split('\n').any(|l| l == v) {
        return;
    }
    if !field.is_empty() {
        field.push('\n');
    }
    field.push_str(&v);
}

/// A situation's `Progress`, as far as it matters here.
#[derive(Clone, Copy, Default, PartialEq, Eq)]
enum Progress {
    #[default]
    Open,
    Closed,
    /// `draft`, `pendingApproval`: not published yet.
    Unpublished,
}

#[derive(Default)]
struct Sx {
    /// Open element names below `PtSituationElement` (empty: outside one).
    path: Vec<Vec<u8>>,
    in_situation: bool,
    s: Situation,
    progress: Progress,
    period: (Option<i64>, Option<i64>),
    /// The open `AffectedLine` or `AffectedVehicleJourney`, and the depth of `path` it was opened at.
    line: Option<AffectedLine>,
    line_at: usize,
    action: Option<Action>,
    content: Option<Content>,
    actions: Vec<Action>,
    /// SIRI 2.0's texts right under the situation.
    plain: Vec<SituationText>,
    /// `xml:lang` of the open text element.
    lang: String,
    response_ts: i64,
    /// Outside the situations: a `SituationExchangeDelivery` was opened, and its `Status`/`ErrorCondition`.
    delivery: bool,
    status_false: bool,
    error_text: String,
    /// Names of the open elements outside a situation (for the delivery's `Status`).
    outer: Vec<Vec<u8>>,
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
                self.progress = Progress::Open;
                self.line = None;
                self.action = None;
                self.content = None;
                self.actions.clear();
                self.plain.clear();
            } else {
                self.delivery |= name == b"SituationExchangeDelivery";
                self.outer.push(name);
            }
            return;
        }
        match name.as_slice() {
            b"ValidityPeriod" if self.path.is_empty() => self.period = (None, None),
            b"AffectedLine" | b"AffectedVehicleJourney" if self.line.is_none() => {
                self.line = Some(AffectedLine::default());
                self.line_at = self.path.len();
            }
            b"PassengerInformationAction" => self.action = Some(Action::default()),
            b"TextualContent" if self.action.is_some() => self.content = Some(Content::default()),
            b"SummaryText" | b"ReasonText" | b"DescriptionText" | b"ConsequenceText" | b"RecommendationText" | b"DurationText" => {
                self.lang = lang_of(e)
            }
            b"Summary" | b"Description" | b"Detail" | b"Advice" if self.path.is_empty() => self.lang = lang_of(e),
            _ => {}
        }
        self.path.push(name);
    }

    /// An element outside the situations closed with `text`: the delivery's own status.
    fn outer_leaf(&mut self, text: &[u8]) {
        let Some(name) = self.outer.last() else { return };
        let in_delivery = self.outer.iter().any(|p| p == b"SituationExchangeDelivery");
        match name.as_slice() {
            b"Status" if in_delivery => self.status_false |= trim(text) == b"false",
            b"ErrorText" | b"Description" if in_delivery && self.error_text.is_empty() && self.outer.iter().any(|p| p == b"ErrorCondition") => {
                self.error_text = text_string(text);
            }
            _ => {}
        }
    }

    fn leaf(&mut self, text: &[u8]) {
        let Some(name) = self.path.last() else { return };
        let v = || text_string(text);
        let top = self.path.len() == 1;
        match name.as_slice() {
            b"SituationNumber" if top => self.s.id = v(),
            b"Version" if top => self.s.version = v().parse().unwrap_or(0),
            b"CreationTime" if top => self.s.created = parse_time(text).unwrap_or(0),
            b"Progress" if top => {
                self.progress = match trim(text) {
                    b"closed" => Progress::Closed,
                    b"draft" | b"pendingApproval" => Progress::Unpublished,
                    _ => Progress::Open,
                }
            }
            b"StartTime" if self.parent() == b"ValidityPeriod" && self.path.len() == 2 => self.period.0 = parse_time(text),
            b"EndTime" if self.parent() == b"ValidityPeriod" && self.path.len() == 2 => self.period.1 = parse_time(text),
            b"Severity" => self.s.severity = self.s.severity.max(Severity::of(&v())),
            b"Priority" if top => self.s.priority = v().parse::<u32>().unwrap_or(0).min(255) as u8,
            b"AlertCause" if top => self.s.cause = v(),
            b"Planned" if top => self.s.planned = parse_bool(text),
            b"Perspective" => {
                if let Some(a) = &mut self.action {
                    a.general |= trim(text) == b"general";
                }
            }
            b"TextualContentSize" => {
                if let Some(c) = &mut self.content {
                    c.size = match trim(text) {
                        b"L" => 3,
                        b"M" => 2,
                        b"S" => 1,
                        _ => 0,
                    };
                }
            }
            b"SummaryText" | b"ReasonText" | b"DescriptionText" | b"ConsequenceText" | b"RecommendationText" | b"DurationText" => {
                let field = name.clone();
                if let Some(c) = &mut self.content {
                    let t = text_for(&mut c.texts, &self.lang);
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
                // a line named on its own, not in an AffectedLine or AffectedVehicleJourney
                None => {
                    let line_ref = v();
                    if !line_ref.is_empty() {
                        self.s.lines.push(AffectedLine { line_ref, ..Default::default() });
                    }
                }
            },
            b"PublishedLineName" => {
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

    /// An element closed; the finished situation when it was one (with whether it is closed), unless it is not
    /// published yet.
    fn close(&mut self) -> Option<(Situation, bool)> {
        if !self.in_situation {
            self.outer.pop();
            return None;
        }
        let Some(name) = self.path.pop() else {
            // `</PtSituationElement>`
            self.in_situation = false;
            let mut s = std::mem::take(&mut self.s);
            let best = std::mem::take(&mut self.actions).into_iter().filter(Action::has_summary).max_by_key(Action::score);
            s.texts = match best {
                Some(a) => a.texts(),
                None => std::mem::take(&mut self.plain),
            };
            s.texts.retain(|t| !(t.summary.is_empty() && t.description.is_empty()));
            for l in &mut s.lines {
                if l.name.is_empty() {
                    l.name = line_ref_parts(&l.line_ref).map(|(_, n)| n.to_string()).unwrap_or_default();
                }
            }
            let mut seen = Vec::with_capacity(s.lines.len());
            s.lines.retain(|l| {
                let new = !seen.contains(l);
                if new {
                    seen.push(l.clone());
                }
                new
            });
            return (self.progress != Progress::Unpublished && !s.id.is_empty()).then(|| (s, self.progress == Progress::Closed));
        };
        match name.as_slice() {
            b"ValidityPeriod" if self.path.is_empty() => {
                if let (Some(a), b) = self.period {
                    self.s.periods.push((a, b));
                } else if let (None, Some(b)) = self.period {
                    self.s.periods.push((i64::MIN, Some(b)));
                }
            }
            b"AffectedLine" | b"AffectedVehicleJourney" if self.path.len() == self.line_at => {
                if let Some(l) = self.line.take() {
                    if !l.line_ref.is_empty() || !l.name.is_empty() {
                        self.s.lines.push(l);
                    }
                }
            }
            b"TextualContent" => {
                if let (Some(a), Some(c)) = (&mut self.action, self.content.take()) {
                    a.contents.push(c);
                }
            }
            b"PassengerInformationAction" => self.actions.extend(self.action.take()),
            _ => {}
        }
        None
    }
}

/// Parse a SIRI-SX document: its time and every situation not closed, in document order (a number given more than
/// once: its highest version, where it first came). An error for a document that is no SIRI-SX delivery, or whose
/// delivery says it failed.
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
    let mut all: Vec<(Situation, bool)> = Vec::new();
    let mut at: HashMap<String, usize> = HashMap::new();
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
                } else {
                    st.outer_leaf(&text);
                }
                text.clear();
                if let Some((s, closed)) = st.close() {
                    match at.get(&s.id) {
                        Some(&i) if all[i].0.version <= s.version => all[i] = (s, closed),
                        Some(_) => {}
                        None => {
                            at.insert(s.id.clone(), all.len());
                            all.push((s, closed));
                        }
                    }
                }
            }
            Event::Empty(e) => {
                text.clear();
                if !st.in_situation {
                    st.delivery |= e.local_name().as_ref().as_bytes() == b"SituationExchangeDelivery";
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    if !st.delivery {
        anyhow::bail!("SIRI-SX: no SituationExchangeDelivery in the document");
    }
    if st.status_false {
        anyhow::bail!("SIRI-SX: the delivery failed (Status false){}", if st.error_text.is_empty() { String::new() } else { format!(": {}", st.error_text) });
    }
    let out: Vec<Situation> = all.into_iter().filter(|(_, closed)| !closed).map(|(s, _)| s).collect();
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
    for (lon, lat) in stations.iter().filter_map(|&s| lon_lat(tt, s)) {
        b = Some(match b {
            None => [lon, lat, lon, lat],
            Some([w, s, e, n]) => [w.min(lon), s.min(lat), e.max(lon), n.max(lat)],
        });
    }
    b
}

/// A station's place as (lon, lat), none where it has no position.
fn lon_lat(tt: &Timetable, st: StationIdx) -> Option<(f64, f64)> {
    let p = tt.stations[st as usize].pos;
    let (lat, lon) = (p.lat_deg(), p.lon_deg());
    (lat.is_finite() && lon.is_finite() && !(lat == 0.0 && lon == 0.0)).then_some((lon, lat))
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
    /// `[west, south, east, north]` around its stations, else (naming none) around its lines' stations.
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

    /// For a ride from `board` to `alight` on `line` passing `passed` (the stations between). One that names no line
    /// concerns every ride boarded or left at its stations; one that names lines only a ride on one of them, and
    /// where it also names stations, only where the ride boards, leaves or passes one (at a hub, the S1's works are
    /// not the bus's).
    pub fn on_ride(&self, board: StationIdx, alight: StationIdx, passed: &[StationIdx], line: Option<LineIdx>) -> bool {
        let named = |s: &StationIdx| self.stations.binary_search(s).is_ok();
        let at_ends = named(&board) || named(&alight);
        if self.line_names.is_empty() {
            return at_ends;
        }
        let Some(line) = line else { return false };
        self.lines.binary_search(&line).is_ok() && (self.stations.is_empty() || at_ends || passed.iter().any(named))
    }

    /// Its stations (naming none: its lines' stations) reach into `[west, south, east, north]`: an overlap of its box
    /// first, then a station inside (two stations on either side of a town do not make the town's area).
    pub fn in_area(&self, tt: &Timetable, keys: &SituationKeys, b: [f64; 4]) -> bool {
        let Some([w, s, e, n]) = self.bbox else { return false };
        if !(w <= b[2] && e >= b[0] && s <= b[3] && n >= b[1]) {
            return false;
        }
        let inside = |st: &StationIdx| lon_lat(tt, *st).is_some_and(|(lon, lat)| lon >= b[0] && lon <= b[2] && lat >= b[1] && lat <= b[3]);
        if !self.stations.is_empty() {
            return self.stations.iter().any(inside);
        }
        self.lines.iter().any(|&l| keys.stations[l as usize].iter().any(inside))
    }
}

/// Every situation of the last document, tied to the timetable; swapped whole at every poll.
#[derive(Default)]
pub struct SituationIndex {
    /// The document's time (unix seconds).
    pub timestamp: i64,
    /// Most severe first, then by priority, then id.
    pub items: Vec<Resolved>,
    /// A station → the situations naming it, and a line → those naming it (indexes into `items`, ascending).
    by_station: HashMap<StationIdx, Vec<u32>>,
    by_line: HashMap<LineIdx, Vec<u32>>,
}

/// Operator id (`ch:1:sboid:…`) → the GTFS agency ids it runs lines of (learnt from SIRI-ET).
pub type OperatorAgencies = HashMap<String, Vec<String>>;

impl SituationIndex {
    /// `operators` maps an `sboid` to its GTFS agencies, as learnt from SIRI-ET.
    pub fn build(tt: &Timetable, lines: &SituationKeys, operators: &OperatorAgencies, timestamp: i64, situations: Vec<Situation>) -> Self {
        let agency_idx: HashMap<&str, u32> = tt.agencies.iter().enumerate().map(|(i, a)| (a.gtfs_id.as_str(), i as u32)).collect();
        // an operator ref → its GTFS agencies: learnt from SIRI-ET, else a plain agency id ("11")
        let agencies_of = |op: &str| -> Vec<u32> {
            let mut v: Vec<u32> = operators.get(op).into_iter().flatten().filter_map(|a| agency_idx.get(a.as_str()).copied()).collect();
            v.extend(agency_idx.get(op).copied());
            v
        };
        let mut items: Vec<Resolved> = situations
            .into_iter()
            .map(|s| {
                let mut stations: Vec<StationIdx> = s.stop_refs.iter().filter_map(|r| lines.station_of(r)).collect();
                stations.sort_unstable();
                stations.dedup();
                // (the situation's operators: for a line that names none of its own)
                let shared: Vec<u32> = s.operators.iter().flat_map(|o| agencies_of(o)).collect();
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
                    let mut agencies: Vec<u32> = ref_agency.and_then(|a| agency_idx.get(a).copied()).into_iter().chain(agencies_of(&l.operator_ref)).collect();
                    if agencies.is_empty() {
                        agencies.clone_from(&shared);
                    }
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
                if stations.is_empty() {
                    for &l in &found {
                        if let Some([w, so, e, n]) = lines.bbox[l as usize] {
                            bbox = Some(match bbox {
                                None => [w, so, e, n],
                                Some(b) => [b[0].min(w), b[1].min(so), b[2].max(e), b[3].max(n)],
                            });
                        }
                    }
                }
                Resolved { situation: s, stations, lines: found, line_names, bbox }
            })
            .collect();
        items.sort_by(|a, b| {
            let (a, b) = (&a.situation, &b.situation);
            b.severity.cmp(&a.severity).then((a.priority == 0, a.priority).cmp(&(b.priority == 0, b.priority))).then(a.id.cmp(&b.id))
        });
        let (mut by_station, mut by_line): (HashMap<StationIdx, Vec<u32>>, HashMap<LineIdx, Vec<u32>>) = Default::default();
        for (i, r) in items.iter().enumerate() {
            for &st in &r.stations {
                by_station.entry(st).or_default().push(i as u32);
            }
            for &l in &r.lines {
                by_line.entry(l).or_default().push(i as u32);
            }
        }
        SituationIndex { timestamp, items, by_station, by_line }
    }

    /// The situations valid at some moment of `[from, to]`, most severe first (then by priority, then id).
    pub fn active(&self, from: i64, to: i64) -> impl Iterator<Item = &Resolved> {
        self.items.iter().filter(move |r| r.situation.active(from, to))
    }

    /// Those of `stations` and `lines` (from the indexes, in order), valid in `[from, to]` and kept by `keep`.
    fn of<'a>(&'a self, stations: &[StationIdx], lines: &[LineIdx], from: i64, to: i64, keep: impl Fn(&Resolved) -> bool) -> Vec<&'a Resolved> {
        let mut at: Vec<u32> = stations.iter().filter_map(|s| self.by_station.get(s)).flatten().copied().collect();
        at.extend(lines.iter().filter_map(|l| self.by_line.get(l)).flatten().copied());
        at.sort_unstable();
        at.dedup();
        at.into_iter().map(|i| &self.items[i as usize]).filter(|r| r.situation.active(from, to) && keep(r)).collect()
    }

    /// A station's board's: valid in `[from, to]`, naming the station or (naming none) a line of `lines_here`.
    pub fn at_station(&self, st: StationIdx, lines_here: &[LineIdx], from: i64, to: i64) -> Vec<&Resolved> {
        self.of(&[st], lines_here, from, to, |r| r.at_station(st, lines_here))
    }

    /// A ride's ([`Resolved::on_ride`]), valid in `[from, to]`.
    pub fn on_ride(&self, board: StationIdx, alight: StationIdx, passed: &[StationIdx], line: Option<LineIdx>, from: i64, to: i64) -> Vec<&Resolved> {
        self.of(&[board, alight], line.as_slice(), from, to, |r| r.on_ride(board, alight, passed, line))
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
        assert_eq!(
            ids,
            ["ch:1:sstid:100001:works-bern-thun", "ch:1:sstid:100602:strike-101", "ch:1:sstid:100001:over"],
            "the closed one, the draft and the lift closed in its later version left out"
        );
        assert_eq!(meta.journeys, 3);

        let w = &all[0];
        assert_eq!((w.version, w.priority, w.cause.as_str(), w.planned), (3, 2, "constructionWork", true), "version 3, not the older 2 after it");
        assert_eq!(w.severity, Severity::Severe, "from its consequence");
        assert_eq!(w.periods, vec![(t("2026-12-15T22:00:00+01:00"), Some(t("2026-12-21T05:00:00+01:00")))], "the consequence's StartTime is not a validity period");
        assert_eq!(w.stop_refs, ["ch:1:sloid:7000", "ch:1:sloid:7100:1:1"]);
        assert_eq!(w.lines, vec![AffectedLine { line_ref: "ch:1:slnid:1000001".into(), name: "S 1".into(), operator_ref: "ch:1:sboid:100001".into() }]);
        assert_eq!(w.operators, ["ch:1:sboid:100001"]);
        // the general action (general among its perspectives, not the last one), its large content whole: the medium
        // and small ones' words not mixed in
        let en = w.text("en").unwrap();
        assert_eq!(en.summary, "Bern – Thun: engineering works, replacement buses");
        assert_eq!(en.description, "No S1 trains run between Bern and Thun at night & at weekends.");
        assert_eq!((en.reason.as_str(), en.consequence.as_str()), ("Reason: engineering works.", "Replacement buses leave from Bern, Bahnhof."));
        assert_eq!((en.recommendation.as_str(), en.duration.as_str()), ("Allow 20 more minutes.", "Until 21 December."));
        // de-CH is German
        let de = w.text("de").unwrap();
        assert_eq!((de.lang.as_str(), de.summary.as_str()), ("de", "Bern – Thun: Bauarbeiten, Ersatzbusse"));
        assert_eq!(de.description, "Zwischen Bern und Thun verkehren nachts keine Züge der Linie S1.");
        assert_eq!(w.text("fr").unwrap().summary, "Berne – Thoune : travaux, bus de remplacement");
        assert_eq!(w.text("it-CH").unwrap().summary, "Berna – Thun: lavori, bus sostitutivi");
        // a language only the small content has: its summary
        assert_eq!(w.text("rm").unwrap().summary, "Bus da substituziun");
        assert_eq!(w.text("es").unwrap().lang, "de", "a language it has not: German");

        let s = &all[1];
        assert_eq!(s.severity, Severity::Slight);
        assert_eq!(s.periods, vec![(t("2026-12-16T05:00:00+01:00"), None)], "open-ended");
        assert_eq!(s.lines[0].name, "101", "named by its ref");
        assert_eq!(
            s.lines[1],
            AffectedLine { line_ref: String::new(), name: "N 1".into(), operator_ref: "ch:1:sboid:100602".into() },
            "an affected journey's own line name and operator"
        );
        assert_eq!(s.text("fr").unwrap().summary, "Ligne 101 : grève", "SIRI 2.0's Summary");
        assert_eq!(s.text("en").unwrap().description, "Auf der Linie 101 fallen einzelne Kurse aus.");
        assert!(s.active(t("2027-01-01T00:00:00Z"), t("2027-01-01T00:00:00Z")));
        assert!(!s.active(t("2026-12-15T00:00:00Z"), t("2026-12-15T01:00:00Z")));

        assert_eq!(all[2].severity, Severity::VerySevere);
        assert!(!all[2].active(t("2026-12-16T09:30:00+01:00"), t("2026-12-16T10:30:00+01:00")));
    }

    #[test]
    fn broken_failed_and_gzipped_documents() {
        // cut off in the middle of a situation: an error or nothing, never half a situation
        assert!(parse_siri_sx(&b"<Siri><SituationExchangeDelivery><PtSituationElement><SituationNumber>x</Situation"[..]).map_or(true, |(_, v)| v.is_empty()));
        // an answer that is no SIRI-SX delivery (an error page, another service's document): an error, not "none"
        assert!(parse_siri_sx(&b"<Siri><ServiceDelivery/></Siri>"[..]).is_err());
        assert!(parse_siri_sx(&b"<html><body>Service unavailable</body></html>"[..]).is_err());
        let failed = b"<Siri><ServiceDelivery><SituationExchangeDelivery><Status>false</Status>\
            <ErrorCondition><OtherError/><Description>quota exceeded</Description></ErrorCondition></SituationExchangeDelivery></ServiceDelivery></Siri>";
        let e = parse_siri_sx(&failed[..]).unwrap_err().to_string();
        assert!(e.contains("Status false") && e.contains("quota exceeded"), "{e}");
        // a delivery with no situations: none
        let (_, none) = parse_siri_sx(&b"<Siri><ServiceDelivery><SituationExchangeDelivery><Status>true</Status><Situations/></SituationExchangeDelivery></ServiceDelivery></Siri>"[..]).unwrap();
        assert!(none.is_empty());
        let (_, none) = parse_siri_sx(&b"<Siri><ServiceDelivery><SituationExchangeDelivery/></ServiceDelivery></Siri>"[..]).unwrap();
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

    fn by_id<'a>(idx: &'a SituationIndex, id: &str) -> &'a Resolved {
        idx.items.iter().find(|r| r.situation.id.ends_with(id)).unwrap()
    }

    fn ops(v: &[(&str, &[&str])]) -> OperatorAgencies {
        v.iter().map(|(o, a)| (o.to_string(), a.iter().map(|a| a.to_string()).collect())).collect()
    }

    #[test]
    fn ties_situations_to_stations_and_lines() {
        let (tt, [bern, thun, bf, far], [s1, s1_far, bus, bus_far]) = tt();
        let m = Matcher::new(&tt);
        let lt = SituationKeys::new(&tt);
        let (meta, all) = parse_siri_sx(SAMPLE).unwrap();
        // learnt from SIRI-ET: sboid 100001 is agency 11
        let idx = SituationIndex::build(&tt, &lt, &ops(&[("ch:1:sboid:100001", &["11"])]), meta.timestamp, all);
        let (works, strike, over) = (by_id(&idx, "works-bern-thun"), by_id(&idx, "strike-101"), by_id(&idx, "over"));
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
        assert_eq!(strike.line_names, ["101", "n1"]);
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
        assert!(!works.on_ride(bf, bern, &[], Some(bus)), "the S1's works are not the bus's, though it ends at Bern");
        assert!(!works.on_ride(bern, thun, &[], None), "a ride of a line not known: not the S1's");
        assert!(strike.on_ride(bern, bf, &[], Some(bus)));
        assert!(!strike.on_ride(far, far, &[], Some(bus_far)));
        // a situation of a station alone: every ride boarded or left there
        let mut lift = over.clone();
        lift.situation.periods.clear();
        assert!(lift.on_ride(bf, bern, &[], Some(bus)) && lift.on_ride(bern, thun, &[], None) && !lift.on_ride(thun, far, &[bern], Some(s1)));

        // now: works and strike, the most severe first; the one over is not
        let now = t("2026-12-16T09:30:00+01:00");
        let ids: Vec<&str> = idx.active(now, now + 3600).map(|r| r.situation.id.as_str()).collect();
        assert_eq!(ids, ["ch:1:sstid:100001:works-bern-thun", "ch:1:sstid:100602:strike-101"]);
        let ids = |v: Vec<&Resolved>| v.iter().map(|r| r.situation.id.rsplit(':').next().unwrap().to_string()).collect::<Vec<_>>();
        assert_eq!(ids(idx.at_station(bern, &here, now, now + 3600)), ["works-bern-thun", "strike-101"], "from the indexes, in order");
        assert_eq!(ids(idx.at_station(bern, &here, t("2026-11-01T12:00:00+01:00"), t("2026-11-01T13:00:00+01:00"))), ["over"]);
        assert_eq!(ids(idx.on_ride(bf, bern, &[], Some(bus), now, now + 600)), ["strike-101"]);
        assert_eq!(ids(idx.on_ride(bern, thun, &[], Some(s1), now, now + 1800)), ["works-bern-thun"]);

        // a box around Thun only: the works (its stations), not the strike (bus 101 runs in Bern)
        let thun_box = [7.6, 46.7, 7.7, 46.8];
        assert!(works.in_area(&tt, &lt, thun_box) && !strike.in_area(&tt, &lt, thun_box));
        assert!(strike.in_area(&tt, &lt, [7.42, 46.94, 7.45, 46.97]));
        // between Bern and Thun: inside the box around both, yet neither is there
        assert!(!works.in_area(&tt, &lt, [7.50, 46.80, 7.58, 46.90]));
    }

    #[test]
    fn a_lines_own_operator_comes_before_the_situations() {
        let (tt, _, [s1, s1_far, _, _]) = tt();
        let lt = SituationKeys::new(&tt);
        // the situation is operator A's (SBB, agency 11); the line it names is operator B's S1 (agency 801)
        let s = Situation {
            id: "x".into(),
            operators: vec!["ch:1:sboid:A".into()],
            lines: vec![AffectedLine { name: "S1".into(), operator_ref: "ch:1:sboid:B".into(), ..Default::default() }],
            ..Default::default()
        };
        let known = ops(&[("ch:1:sboid:A", &["11"]), ("ch:1:sboid:B", &["801"])]);
        let idx = SituationIndex::build(&tt, &lt, &known, 0, vec![s.clone()]);
        assert_eq!(idx.items[0].lines, vec![s1_far], "B's S1 only, not A's of the same name");
        // a line naming no operator: the situation's
        let mut bare = s.clone();
        bare.lines[0].operator_ref.clear();
        assert_eq!(SituationIndex::build(&tt, &lt, &known, 0, vec![bare]).items[0].lines, vec![s1]);
        // an operator that runs lines under two agencies: both its S1s
        let both = ops(&[("ch:1:sboid:B", &["11", "801"])]);
        assert_eq!(SituationIndex::build(&tt, &lt, &both, 0, vec![s]).items[0].lines, vec![s1, s1_far]);
    }

    #[test]
    fn a_line_without_an_operator_is_tied_only_where_it_calls_at_the_situations_stops() {
        let (tt, [bern, _, _, _], [s1, _, _, _]) = tt();
        let lt = SituationKeys::new(&tt);
        let (meta, all) = parse_siri_sx(SAMPLE).unwrap();
        // nothing learnt: sboid 100001 means nothing here, but the works name Bern and Thun, where only SBB's S1 calls
        let idx = SituationIndex::build(&tt, &lt, &HashMap::new(), meta.timestamp, all.clone());
        assert_eq!(by_id(&idx, "works-bern-thun").lines, vec![s1]);
        // and without its stops, the name alone ties it to nothing (S1 is everywhere)
        let mut bare = all[0].clone();
        bare.stop_refs.clear();
        let idx = SituationIndex::build(&tt, &lt, &HashMap::new(), meta.timestamp, vec![bare]);
        assert!(idx.items[0].lines.is_empty() && !idx.items[0].placed());
        assert_eq!(idx.items[0].line_names, ["s1"]);
        let _ = bern;
    }
}
