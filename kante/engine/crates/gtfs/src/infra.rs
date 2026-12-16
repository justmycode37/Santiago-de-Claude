//! A railway infrastructure manager's description of its stations' tracks, a station registry of format
//! `netex-oebb-infra`: ÖBB-Infrastruktur's NeTEx (`data.oebb.at`, the data set of EU regulation 2024/490, CC BY 3.0
//! AT, "Datenquelle: ÖBB-Infrastruktur AG"; a file a timetable year). Its service frame (`NETEX_OEBB_SERVICEFRAME_<year>.xml`) is read:
//!
//! - **Tracks**: a `ScheduledStopPoint` is a platform edge under the IFOPT id the timetable's feeds give the quay
//!   (`at:43:3004:0:4`), named "<station> G<track>" ("Absdorf-Hippersdorf G2"; "Graz Hbf G1 B-E" with its sectors;
//!   "Wien Mitte G5 (CAT)" with a word on the line). The track is what the station's signs say, as Germany's zHV
//!   names its tracks: the label of the quay where trains call, with its sectors ([`crate::import::Builder::add_infra`]),
//!   and its station is one with tracks ([`crate::registry::Zhv::add_tracks`]).
//! - **Change times**: a `SiteConnection` between two of them is the least time of a change between the two tracks
//!   (ÖBB's network statement, SNNB), one track to itself included: the official minimum change time of those two
//!   stops where trains call ([`crate::import::Builder::add_infra`]).
//!
//! Its site frame (accessibility of stations and platforms, lifts, ticket offices, car parks) is not read: the
//! engine has no such fact of a station, and ÖBB's step-free access is using the platform on one's own, not boarding
//! the vehicle that `QuayAccess` says (docs/regions.md, "Austria").

use crate::zipio;
use anyhow::{anyhow, Context, Result};
use kante_core::time::{self, Date};
use quick_xml::{events::Event, Reader};
use rustc_hash::FxHashMap;
use std::io::{BufRead, Read};
use std::path::Path;

/// The region table's format of such a file (`kante_core::region::Source::format`).
pub(crate) const FORMAT: &str = "netex-oebb-infra";

/// What an infrastructure manager's file says of its tracks.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Infra {
    /// By quay id: the track ("2") and its sectors ("B-E"; empty for none).
    pub tracks: FxHashMap<String, (String, String)>,
    /// Least change times between two quays (ids), seconds: both ways where the file says so, one pair once (the
    /// longest the file gives it).
    pub changes: Vec<(String, String, u16)>,
    /// The days it holds for, first and last.
    pub valid: Option<(Date, Date)>,
    /// Connections that give a pair another time than one before them (the longest is kept).
    pub conflicts: u32,
    /// Platform edges whose name says no track.
    pub unnamed: u32,
}

/// The track and its sectors in a platform edge's name: "Absdorf-Hippersdorf G2" is ("2", ""), "Graz Hbf G1 B-E"
/// ("1", "B-E"), "Wien Hauptbahnhof G1 (S-Bahn)" ("1", ""). `None` where the name says none.
fn track_of_name(name: &str) -> Option<(&str, &str)> {
    let name = match name.trim().rsplit_once(" (") {
        Some((head, tail)) if tail.ends_with(')') => head,
        _ => name.trim(),
    };
    let (_, rest) = name.rsplit_once(" G")?;
    let (track, sectors) = rest.split_once(' ').unwrap_or((rest, ""));
    let track_ok = !track.is_empty() && track.len() <= 4 && track.starts_with(|c: char| c.is_ascii_digit()) && track.chars().all(|c| c.is_ascii_alphanumeric());
    let sectors_ok = sectors.is_empty() || (sectors.len() <= 5 && sectors.chars().all(|c| c.is_ascii_uppercase() || c == '-'));
    (track_ok && sectors_ok).then_some((track, sectors))
}

/// `PT3M`, `PT90S`, `PT1M30S`: seconds.
fn duration_s(s: &str) -> Option<u32> {
    let mut rest = s.trim().strip_prefix("PT").filter(|r| !r.is_empty())?;
    let mut secs = 0u32;
    while !rest.is_empty() {
        let at = rest.find(|c: char| !c.is_ascii_digit())?;
        let n: u32 = rest[..at].parse().ok()?;
        let unit = match rest.as_bytes()[at] {
            b'H' => 3600,
            b'M' => 60,
            b'S' => 1,
            _ => return None,
        };
        secs = secs.checked_add(n.checked_mul(unit)?)?;
        rest = &rest[at + 1..];
    }
    Some(secs)
}

/// `2026-12-13T00:00:00`: the day.
fn day_of(s: &str) -> Option<Date> {
    time::parse_date(&s.trim().get(..10)?.replace('-', ""))
}

pub(crate) enum XmlEv<'a> {
    Start(&'a str, &'a quick_xml::events::BytesStart<'a>, bool),
    End(&'a str),
}

/// Reads an XML stream, invoking `on_ev(path, event)` on `<Start>`/`<Empty>` (`empty` flag) and `</End>` (with `path`
/// including the closing element on `End`).
pub(crate) fn xml_walk<R: BufRead>(r: R, mut on_ev: impl FnMut(&[String], XmlEv)) -> Result<()> {
    let mut reader = Reader::from_reader(r);
    reader.config_mut().check_end_names = false;
    let (mut buf, mut text, mut path) = (Vec::with_capacity(4096), String::with_capacity(64), Vec::<String>::new());
    loop {
        match reader.read_event_into(&mut buf).with_context(|| format!("XML error at byte {}", reader.buffer_position()))? {
            Event::Start(e) => {
                let name = e.local_name().as_ref().to_string();
                on_ev(&path, XmlEv::Start(&name, &e, false));
                path.push(name);
                text.clear();
            }
            Event::Empty(e) => {
                let name = e.local_name().as_ref().to_string();
                on_ev(&path, XmlEv::Start(&name, &e, true));
                text.clear();
            }
            Event::Text(t) => text.push_str(&t),
            Event::End(_) => {
                on_ev(&path, XmlEv::End(&text));
                path.pop();
                text.clear();
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    Ok(())
}

pub(crate) fn xml_attr(e: &quick_xml::events::BytesStart, name: &str) -> String {
    e.try_get_attribute(name).ok().flatten().map(|a| a.value.into_owned()).unwrap_or_default()
}

/// The service frame of the file.
pub(crate) fn parse<R: BufRead>(r: R) -> Result<Infra> {
    let mut out = Infra::default();
    // the element being read: a platform edge's id, a connection's ends, both ways, time
    let (mut point, mut from, mut to, mut both, mut secs) = (String::new(), String::new(), String::new(), false, None::<u32>);
    let mut pairs: FxHashMap<(String, String), u16> = FxHashMap::default();
    let (mut first, mut last) = (None::<Date>, None::<Date>);
    xml_walk(r, |path, ev| match ev {
        XmlEv::Start(name, e, _) => match name {
            "ScheduledStopPoint" => point = xml_attr(e, "id"),
            "SiteConnection" => (from, to, both, secs) = (String::new(), String::new(), false, None),
            "ScheduledStopPointRef" if path.last().is_some_and(|p| p == "From") => from = xml_attr(e, "ref"),
            "ScheduledStopPointRef" if path.last().is_some_and(|p| p == "To") => to = xml_attr(e, "ref"),
            _ => {}
        },
        XmlEv::End(text) => {
            let n = path.len();
            let in_validity = n >= 2 && path[n - 2] == "ValidBetween";
            match path.last().map(String::as_str) {
                Some("Name") if n >= 2 && path[n - 2] == "ScheduledStopPoint" && !point.is_empty() => match track_of_name(text) {
                    Some((t, s)) => { out.tracks.insert(point.clone(), (t.to_string(), s.to_string())); }
                    None => out.unnamed += 1,
                },
                Some("FromDate") if in_validity => first = [first, day_of(text)].into_iter().flatten().min(),
                Some("ToDate") if in_validity => last = [last, day_of(text)].into_iter().flatten().max(),
                Some("DefaultDuration") if n >= 3 && path[n - 2] == "WalkTransferDuration" && path[n - 3] == "SiteConnection" => secs = duration_s(text),
                Some("BothWays") if n >= 2 && path[n - 2] == "SiteConnection" => both = text.trim() == "true",
                Some("SiteConnection") => {
                    if let (false, false, Some(s)) = (from.is_empty(), to.is_empty(), secs) {
                        let s = s.min(u16::MAX as u32) as u16;
                        // (whether the file gave the pair another time before)
                        let mut put = |a: &str, b: &str| {
                            let e = pairs.entry((a.to_string(), b.to_string())).or_insert(s);
                            let other = *e != s;
                            *e = (*e).max(s);
                            other
                        };
                        let mut other = put(&from, &to);
                        if both && from != to {
                            other |= put(&to, &from);
                        }
                        out.conflicts += other as u32;
                    }
                }
                _ => {}
            }
        }
    })?;
    out.valid = first.zip(last);
    out.changes = pairs.into_iter().map(|((a, b), s)| (a, b, s)).collect();
    out.changes.sort_unstable();
    Ok(out)
}

/// The file as published: the archive with the service frame in it (in a folder of the year's name).
pub(crate) fn load(path: &Path) -> Result<Infra> {
    let mut ar = zipio::open(path)?;
    let name = ar
        .file_names()
        .flatten()
        .find(|n| n.rsplit('/').next().is_some_and(|f| f.contains("SERVICEFRAME") && f.to_ascii_lowercase().ends_with(".xml")))
        .map(|n| n.into_owned())
        .ok_or_else(|| anyhow!("{}: no service frame (…SERVICEFRAME….xml)", path.display()))?;
    let f = ar.by_name(&name).map_err(|e| anyhow!("{name}: {e}"))?;
    parse(std::io::BufReader::with_capacity(1 << 16, f.take(1 << 30))).with_context(|| format!("{}: {name}", path.display()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        assert_eq!(track_of_name("Absdorf-Hippersdorf G2"), Some(("2", "")));
        assert_eq!(track_of_name("Bad Gastein G13"), Some(("13", "")));
        assert_eq!(track_of_name("Graz Hbf G1 B-E"), Some(("1", "B-E")));
        assert_eq!(track_of_name("Wien Hauptbahnhof G1 (S-Bahn)"), Some(("1", "")));
        assert_eq!(track_of_name("Wien Mitte G5 (CAT)"), Some(("5", "")));
        assert_eq!(track_of_name("Graz Gösting"), None);
        assert_eq!(track_of_name("Absdorf G"), None);
        assert_eq!((duration_s("PT3M"), duration_s("PT1M30S"), duration_s("PT90S"), duration_s("P1D")), (Some(180), Some(90), Some(90), None));
        assert_eq!((duration_s("PT"), duration_s("PT4294967295H"), duration_s("PT3")), (None, None, None));
    }

    const DOC: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<PublicationDelivery xmlns="http://www.netex.org.uk/netex"><dataObjects><CompositeFrame><frames><ServiceFrame id="f">
<scheduledStopPoints>
  <ScheduledStopPoint id="at:43:3004:0:1"><ValidBetween><FromDate>2026-12-13T00:00:00</FromDate><ToDate>2027-12-11T23:59:59</ToDate></ValidBetween><Name>Absdorf-Hippersdorf G1</Name></ScheduledStopPoint>
  <ScheduledStopPoint id="at:43:3004:0:5"><Name>Absdorf-Hippersdorf G2</Name></ScheduledStopPoint>
  <ScheduledStopPoint id="at:46:1:0:1"><Name>Graz Hbf G1 B-E</Name></ScheduledStopPoint>
  <ScheduledStopPoint id="at:46:1:0:9"><Name>Graz Hbf Ladestraße</Name></ScheduledStopPoint>
</scheduledStopPoints>
<connections>
  <SiteConnection id="a"><WalkTransferDuration><DefaultDuration>PT3M</DefaultDuration></WalkTransferDuration><BothWays>true</BothWays>
    <From><ScheduledStopPointRef ref="at:43:3004:0:1"/></From><To><ScheduledStopPointRef ref="at:43:3004:0:5"/></To></SiteConnection>
  <SiteConnection id="b"><WalkTransferDuration><DefaultDuration>PT5M</DefaultDuration></WalkTransferDuration><BothWays>true</BothWays>
    <From><ScheduledStopPointRef ref="at:43:3004:0:5"/></From><To><ScheduledStopPointRef ref="at:43:3004:0:1"/></To></SiteConnection>
  <SiteConnection id="c"><WalkTransferDuration><DefaultDuration>PT2M</DefaultDuration></WalkTransferDuration><BothWays>true</BothWays>
    <From><ScheduledStopPointRef ref="at:43:3004:0:1"/></From><To><ScheduledStopPointRef ref="at:43:3004:0:1"/></To></SiteConnection>
  <SiteConnection id="d"><WalkTransferDuration><DefaultDuration>PT4M</DefaultDuration></WalkTransferDuration><BothWays>false</BothWays>
    <From><ScheduledStopPointRef ref="at:46:1:0:1"/></From><To><ScheduledStopPointRef ref="at:43:3004:0:1"/></To></SiteConnection>
</connections></ServiceFrame></frames></CompositeFrame></dataObjects></PublicationDelivery>"#;

    #[test]
    fn service_frame() {
        let i = parse(DOC.as_bytes()).unwrap();
        assert_eq!(i.tracks["at:43:3004:0:1"], ("1".into(), "".into()));
        assert_eq!(i.tracks["at:46:1:0:1"], ("1".into(), "B-E".into()));
        assert_eq!((i.tracks.len(), i.unnamed), (3, 1));
        // both ways; a pair given twice keeps the longest; a track to itself once; one way where the file says so
        let c = |a: &str, b: &str| i.changes.iter().find(|x| x.0 == a && x.1 == b).map(|x| x.2);
        assert_eq!((c("at:43:3004:0:1", "at:43:3004:0:5"), c("at:43:3004:0:5", "at:43:3004:0:1")), (Some(300), Some(300)));
        assert_eq!(c("at:43:3004:0:1", "at:43:3004:0:1"), Some(120));
        assert_eq!((c("at:46:1:0:1", "at:43:3004:0:1"), c("at:43:3004:0:1", "at:46:1:0:1")), (Some(240), None));
        // (connection b says another time than a: one connection that contradicts another)
        assert_eq!((i.changes.len(), i.conflicts), (4, 1));
        assert_eq!(i.valid, Some((time::parse_date("20261213").unwrap(), time::parse_date("20271211").unwrap())));
    }
}
