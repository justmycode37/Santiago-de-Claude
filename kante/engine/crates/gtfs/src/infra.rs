//! Railway infrastructure registry (`netex-oebb-infra`: ÖBB-Infrastruktur NeTEx, EU 2024/490, CC BY 3.0 AT).
//! Reads `NETEX_OEBB_SERVICEFRAME_<year>.xml` for `ScheduledStopPoint` track/sector labels ("G1 B-E") and
//! `SiteConnection` official SNNB change times ([`crate::import::Builder::add_infra`], [`crate::registry::Zhv::add_tracks`]);
//! skips the site frame because step-free platform access is not vehicle boarding (`QuayAccess`; docs/regions.md).

use crate::zipio;
use anyhow::{anyhow, Context, Result};
use kante_core::time::{self, Date};
use quick_xml::{events::Event, Reader};
use rustc_hash::FxHashMap;
use std::io::{BufRead, Read};
use std::path::Path;

/// `region::Source::format` for ÖBB-Infrastruktur NeTEx archives.
pub(crate) const FORMAT: &str = "netex-oebb-infra";

/// Parsed tracks (`quay_id -> (track, sectors)`), sorted SNNB change times (`(a, b, secs)`, longest kept), validity, and anomaly counts.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Infra {
    pub tracks: FxHashMap<String, (String, String)>, pub changes: Vec<(String, String, u16)>,
    pub valid: Option<(Date, Date)>, pub conflicts: u32, pub unnamed: u32,
}

/// Extracts `(track, sectors)` from "<station> G<track>[ <sectors>][ (<note>)]"; `None` if no track token.
fn track_of_name(name: &str) -> Option<(&str, &str)> {
    let name = name.trim();
    let name = name.rsplit_once(" (").filter(|(_, t)| t.ends_with(')')).map_or(name, |(h, _)| h);
    let rest = name.rsplit_once(" G")?.1;
    let (track, sectors) = rest.split_once(' ').unwrap_or((rest, ""));
    let ok = !track.is_empty() && track.len() <= 4 && track.starts_with(|c: char| c.is_ascii_digit()) && track.chars().all(|c| c.is_ascii_alphanumeric())
        && (sectors.is_empty() || (sectors.len() <= 5 && sectors.chars().all(|c| c.is_ascii_uppercase() || c == '-')));
    ok.then_some((track, sectors))
}

/// Parses ISO-8601 `PT…H…M…S` durations to seconds.
fn duration_s(s: &str) -> Option<u32> {
    let (mut rest, mut secs) = (s.trim().strip_prefix("PT").filter(|r| !r.is_empty())?, 0u32);
    while !rest.is_empty() {
        let at = rest.find(|c: char| !c.is_ascii_digit())?;
        let unit = match rest.as_bytes()[at] { b'H' => 3600, b'M' => 60, b'S' => 1, _ => return None };
        secs = secs.checked_add(rest[..at].parse::<u32>().ok()?.checked_mul(unit)?)?;
        rest = &rest[at + 1..];
    }
    Some(secs)
}

/// Parses `YYYY-MM-DD…` timestamp prefix to [`Date`].
fn day_of(s: &str) -> Option<Date> { time::parse_date(&s.trim().get(..10)?.replace('-', "")) }

pub(crate) enum XmlEv<'a> { Start(&'a str, &'a quick_xml::events::BytesStart<'a>, bool), End(&'a str) }

/// Streams XML events, invoking `on_ev(path, event)` on start/empty and end (`path` includes closing element on `End`).
pub(crate) fn xml_walk<R: BufRead>(r: R, mut on_ev: impl FnMut(&[String], XmlEv)) -> Result<()> {
    let mut reader = Reader::from_reader(r);
    reader.config_mut().check_end_names = false;
    let (mut buf, mut text, mut path) = (Vec::with_capacity(4096), String::with_capacity(64), Vec::<String>::new());
    loop {
        match reader.read_event_into(&mut buf).with_context(|| format!("XML error at byte {}", reader.buffer_position()))? {
            Event::Start(e) => { let name = e.local_name().as_ref().to_string(); on_ev(&path, XmlEv::Start(&name, &e, false)); path.push(name); text.clear(); }
            Event::Empty(e) => { let name = e.local_name().as_ref().to_string(); on_ev(&path, XmlEv::Start(&name, &e, true)); text.clear(); }
            Event::Text(t) => text.push_str(&t),
            Event::End(_) => { on_ev(&path, XmlEv::End(&text)); path.pop(); text.clear(); }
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

/// Parses the NeTEx service frame XML into [`Infra`].
pub(crate) fn parse<R: BufRead>(r: R) -> Result<Infra> {
    let mut out = Infra::default();
    let (mut point, mut from, mut to, mut both, mut secs) = (String::new(), String::new(), String::new(), false, None::<u32>);
    let (mut pairs, mut first, mut last) = (FxHashMap::<(String, String), u16>::default(), None::<Date>, None::<Date>);
    xml_walk(r, |path, ev| match ev {
        XmlEv::Start(name, e, _) => match name {
            "ScheduledStopPoint" => point = xml_attr(e, "id"),
            "SiteConnection" => (from, to, both, secs) = (String::new(), String::new(), false, None),
            "ScheduledStopPointRef" if path.last().map(String::as_str) == Some("From") => from = xml_attr(e, "ref"),
            "ScheduledStopPointRef" if path.last().map(String::as_str) == Some("To") => to = xml_attr(e, "ref"),
            _ => {}
        },
        XmlEv::End(text) => {
            let parent = path.len().checked_sub(2).map(|i| path[i].as_str());
            match path.last().map(String::as_str) {
                Some("Name") if parent == Some("ScheduledStopPoint") && !point.is_empty() => match track_of_name(text) {
                    Some((t, s)) => { out.tracks.insert(point.clone(), (t.into(), s.into())); }
                    None => out.unnamed += 1,
                },
                Some("FromDate") if parent == Some("ValidBetween") => first = [first, day_of(text)].into_iter().flatten().min(),
                Some("ToDate") if parent == Some("ValidBetween") => last = [last, day_of(text)].into_iter().flatten().max(),
                Some("DefaultDuration") if parent == Some("WalkTransferDuration") && path.get(path.len().wrapping_sub(3)).map(String::as_str) == Some("SiteConnection") => secs = duration_s(text),
                Some("BothWays") if parent == Some("SiteConnection") => both = text.trim() == "true",
                Some("SiteConnection") => if let (false, false, Some(s)) = (from.is_empty(), to.is_empty(), secs) {
                    let s = s.min(u16::MAX as u32) as u16;
                    let mut put = |a: &str, b: &str| { let e = pairs.entry((a.into(), b.into())).or_insert(s); let o = *e != s; *e = (*e).max(s); o };
                    let mut other = put(&from, &to);
                    if both && from != to { other |= put(&to, &from); }
                    out.conflicts += other as u32;
                },
                _ => {}
            }
        }
    })?;
    out.valid = first.zip(last);
    out.changes = pairs.into_iter().map(|((a, b), s)| (a, b, s)).collect();
    out.changes.sort_unstable();
    Ok(out)
}

/// Loads the `…SERVICEFRAME….xml` member from the published NeTEx zip archive.
pub(crate) fn load(path: &Path) -> Result<Infra> {
    let mut ar = zipio::open(path)?;
    let name = ar.file_names().flatten()
        .find(|n| n.rsplit('/').next().is_some_and(|f| f.contains("SERVICEFRAME") && f.to_ascii_lowercase().ends_with(".xml")))
        .map(std::borrow::Cow::into_owned)
        .ok_or_else(|| anyhow!("{}: no service frame (…SERVICEFRAME….xml)", path.display()))?;
    let f = ar.by_name(&name).map_err(|e| anyhow!("{name}: {e}"))?;
    parse(std::io::BufReader::with_capacity(1 << 16, f.take(1 << 30))).with_context(|| format!("{}: {name}", path.display()))
}

#[cfg(test)]
mod tests {
    use super::*;

    const DOC: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<PublicationDelivery xmlns="http://www.netex.org.uk/netex"><dataObjects><CompositeFrame><frames><ServiceFrame id="f"><scheduledStopPoints>
  <ScheduledStopPoint id="at:43:3004:0:1"><ValidBetween><FromDate>2026-12-13T00:00:00</FromDate><ToDate>2027-12-11T23:59:59</ToDate></ValidBetween><Name>Absdorf-Hippersdorf G1</Name></ScheduledStopPoint>
  <ScheduledStopPoint id="at:43:3004:0:5"><Name>Absdorf-Hippersdorf G2</Name></ScheduledStopPoint>
  <ScheduledStopPoint id="at:46:1:0:1"><Name>Graz Hbf G1 B-E</Name></ScheduledStopPoint>
  <ScheduledStopPoint id="at:46:1:0:9"><Name>Graz Hbf Ladestraße</Name></ScheduledStopPoint>
</scheduledStopPoints><connections>
  <SiteConnection id="a"><WalkTransferDuration><DefaultDuration>PT3M</DefaultDuration></WalkTransferDuration><BothWays>true</BothWays><From><ScheduledStopPointRef ref="at:43:3004:0:1"/></From><To><ScheduledStopPointRef ref="at:43:3004:0:5"/></To></SiteConnection>
  <SiteConnection id="b"><WalkTransferDuration><DefaultDuration>PT5M</DefaultDuration></WalkTransferDuration><BothWays>true</BothWays><From><ScheduledStopPointRef ref="at:43:3004:0:5"/></From><To><ScheduledStopPointRef ref="at:43:3004:0:1"/></To></SiteConnection>
  <SiteConnection id="c"><WalkTransferDuration><DefaultDuration>PT2M</DefaultDuration></WalkTransferDuration><BothWays>true</BothWays><From><ScheduledStopPointRef ref="at:43:3004:0:1"/></From><To><ScheduledStopPointRef ref="at:43:3004:0:1"/></To></SiteConnection>
  <SiteConnection id="d"><WalkTransferDuration><DefaultDuration>PT4M</DefaultDuration></WalkTransferDuration><BothWays>false</BothWays><From><ScheduledStopPointRef ref="at:46:1:0:1"/></From><To><ScheduledStopPointRef ref="at:43:3004:0:1"/></To></SiteConnection>
</connections></ServiceFrame></frames></CompositeFrame></dataObjects></PublicationDelivery>"#;

    #[test]
    fn names_and_service_frame() {
        for (s, want) in [
            ("Absdorf-Hippersdorf G2", Some(("2", ""))), ("Bad Gastein G13", Some(("13", ""))), ("Graz Hbf G1 B-E", Some(("1", "B-E"))),
            ("Wien Hauptbahnhof G1 (S-Bahn)", Some(("1", ""))), ("Wien Mitte G5 (CAT)", Some(("5", ""))), ("Graz Gösting", None), ("Absdorf G", None),
        ] { assert_eq!(track_of_name(s), want, "{s}"); }
        for (s, want) in [("PT3M", Some(180)), ("PT1M30S", Some(90)), ("PT90S", Some(90)), ("P1D", None), ("PT", None), ("PT4294967295H", None), ("PT3", None)] {
            assert_eq!(duration_s(s), want, "{s}");
        }
        let i = parse(DOC.as_bytes()).unwrap();
        assert_eq!((&i.tracks["at:43:3004:0:1"], &i.tracks["at:46:1:0:1"], i.tracks.len(), i.unnamed), (&("1".into(), "".into()), &("1".into(), "B-E".into()), 3, 1));
        // both-ways, duplicate keeps longest, self-change once, one-way stays one-way
        let c = |a: &str, b: &str| i.changes.iter().find(|x| x.0 == a && x.1 == b).map(|x| x.2);
        assert_eq!((c("at:43:3004:0:1", "at:43:3004:0:5"), c("at:43:3004:0:5", "at:43:3004:0:1"), c("at:43:3004:0:1", "at:43:3004:0:1")), (Some(300), Some(300), Some(120)));
        assert_eq!((c("at:46:1:0:1", "at:43:3004:0:1"), c("at:43:3004:0:1", "at:46:1:0:1")), (Some(240), None));
        assert_eq!((i.changes.len(), i.conflicts, i.valid), (4, 1, Some((time::parse_date("20261213").unwrap(), time::parse_date("20271211").unwrap()))));
    }
}
