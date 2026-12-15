//! DB InfraGO's OpenStation NeTEx (`bahnhof.de/daten/netex`, CC0, daily): the stations of DB's network with their
//! railway numbers (EVA). Only the numbers are read: a station's first `EVA` key, by its DHID (the key of the
//! station in zHV, [`kante_core::station_key_of`]).
//!
//! A station is a `StopPlace` whose `id` is a DHID in the `dhid` codespace ("dhid:de:06412:10:EdB": the station
//! `de:06412:10`); its numbers are the `EVA` keys of its own `keyList`, the station's own first ("8000105", then
//! "8098105" for its low-level station). Every element and key name this reads is here, at the top: the format
//! changes on 2027-04-01 (OpenStation NeTEx v2.0), and that change is made here.

use anyhow::{Context, Result};
use quick_xml::events::Event;
use quick_xml::Reader;
use rustc_hash::FxHashMap;
use std::io::BufRead;
use std::path::Path;

/// A station.
const STOP_PLACE: &str = "StopPlace";
/// Its keys: `<keyList><KeyValue><Key>EVA</Key><Value>8000105</Value></KeyValue>…</keyList>`.
const KEY_LIST: &str = "keyList";
const KEY_VALUE: &str = "KeyValue";
const KEY: &str = "Key";
const VALUE: &str = "Value";
/// The key of a railway number.
const EVA: &str = "EVA";
/// The codespace of an id that is a DHID.
const DHID: &str = "dhid:";

/// The stations' railway numbers by station key ("de:06412:10" → 8000105). A key two stations give different
/// numbers has none.
pub(crate) fn read(path: &Path) -> Result<FxHashMap<String, u32>> {
    let f = std::fs::File::open(path).with_context(|| format!("open {}", path.display()))?;
    let gz = flate2::read::MultiGzDecoder::new(f);
    parse(std::io::BufReader::with_capacity(1 << 16, gz)).with_context(|| format!("{}", path.display()))
}

/// [`read`] of the document itself.
pub(crate) fn parse<R: BufRead>(r: R) -> Result<FxHashMap<String, u32>> {
    let mut reader = Reader::from_reader(r);
    reader.config_mut().check_end_names = false;
    let (mut buf, mut text, mut key) = (Vec::with_capacity(4096), String::with_capacity(64), String::with_capacity(16));
    // the elements open; the station being read, at its depth in `path`, with its first number
    let mut path: Vec<String> = Vec::new();
    let mut station: Option<(usize, String, u32)> = None;
    let mut out: FxHashMap<String, u32> = FxHashMap::default();
    loop {
        match reader.read_event_into(&mut buf).with_context(|| format!("XML error at byte {}", reader.buffer_position()))? {
            Event::Start(e) => {
                let name = e.local_name().as_ref().to_string();
                if name == STOP_PLACE && station.is_none() {
                    let id = e.try_get_attribute("id").ok().flatten().map(|a| a.value.into_owned()).unwrap_or_default();
                    let key = id.strip_prefix(DHID).map(|v| kante_core::station_key_of(v, 0).0).unwrap_or_default();
                    station = Some((path.len(), key, 0));
                }
                path.push(name);
                text.clear();
            }
            Event::Text(t) => text.push_str(&t),
            Event::End(_) => {
                let n = path.len();
                // (the station's own keys: StopPlace > keyList > KeyValue > Key or Value, not its quays')
                if let Some((d, _, number)) = station.as_mut() {
                    let own = n == *d + 4 && path[*d + 1] == KEY_LIST && path[*d + 2] == KEY_VALUE;
                    if own && path[n - 1] == KEY {
                        key = text.trim().to_string();
                    } else if own && path[n - 1] == VALUE && key == EVA && *number == 0 {
                        *number = text.trim().parse().unwrap_or(0);
                    } else if n == *d + 3 && path[n - 1] == KEY_VALUE {
                        key.clear();
                    }
                }
                path.pop();
                if station.as_ref().is_some_and(|s| s.0 == path.len()) {
                    let (_, k, number) = station.take().expect("checked");
                    if !k.is_empty() && number != 0 {
                        let e = out.entry(k).or_insert(number);
                        if *e != number {
                            *e = 0;
                        }
                    }
                }
                text.clear();
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    out.retain(|_, n| *n != 0);
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// As the file has them (2026-12-15): a station with two numbers (its own first), one whose id is not a DHID,
    /// a quay's keys (not the station's), and two stations of one key that disagree.
    const DOC: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<PublicationDelivery xmlns="http://www.netex.org.uk/netex"><dataObjects><SiteFrame><stopPlaces>
  <StopPlace version="1" id="dhid:de:06412:10:EdB">
    <keyList>
      <KeyValue><Key>NORMALIZED_ID_URI</Key><Value>https://id.vdv.de/dhid/de%3A06412%3A10%3AEdB</Value></KeyValue>
      <KeyValue><Key>EVA</Key><Value>8000105</Value></KeyValue>
      <KeyValue><Key>EVA</Key><Value>8098105</Value></KeyValue>
      <KeyValue><Key>RIL</Key><Value>FF</Value></KeyValue>
    </keyList>
    <Name lang="de">Frankfurt (Main) Hbf<Text lang="de">Frankfurt (Main) Hbf</Text></Name>
    <ParentSiteRef ref="dhid:de:06412:10" versionRef="any"/>
    <quays><Quay version="0" id="dhid:de:06412:10:1:1">
      <keyList><KeyValue><Key>EVA</Key><Value>1234567</Value></KeyValue></keyList>
    </Quay></quays>
  </StopPlace>
  <StopPlace version="0" id="dhid:de:06633:201485:EdB">
    <keyList><KeyValue><Key>RIL</Key><Value>FAHN</Value></KeyValue><KeyValue><Key>EVA</Key><Value>8000530</Value></KeyValue></keyList>
  </StopPlace>
  <StopPlace version="0" id="dbinfrago-temporary:63af3314"><keyList><KeyValue><Key>EVA</Key><Value>8000001</Value></KeyValue></keyList></StopPlace>
  <StopPlace version="0" id="dhid:de:05334:1:EdB"><keyList><KeyValue><Key>EVA</Key><Value>8000002</Value></KeyValue></keyList></StopPlace>
  <StopPlace version="0" id="dhid:de:05334:1:EdC"><keyList><KeyValue><Key>EVA</Key><Value>8000003</Value></KeyValue></keyList></StopPlace>
  <StopPlace version="0" id="dhid:de:08111:6115:EdB"><keyList><KeyValue><Key>RIL</Key><Value>TS</Value></KeyValue></keyList></StopPlace>
</stopPlaces></SiteFrame></dataObjects></PublicationDelivery>"#;

    #[test]
    fn a_stations_first_eva_by_its_key() {
        let m = parse(DOC.as_bytes()).unwrap();
        assert_eq!(m.get("de:06412:10"), Some(&8000105));
        assert_eq!(m.get("de:06633:201485"), Some(&8000530));
        // (two stations of one key with two numbers; one without a number; one not a DHID)
        assert_eq!(m.len(), 2, "{m:?}");
    }

    #[test]
    fn reads_the_gzip_as_published() {
        use std::io::Write;
        let p = std::env::temp_dir().join(format!("kante-openstation-{}.xml.gz", std::process::id()));
        let mut enc = flate2::write::GzEncoder::new(std::fs::File::create(&p).unwrap(), flate2::Compression::fast());
        enc.write_all(DOC.as_bytes()).unwrap();
        enc.finish().unwrap();
        assert_eq!(read(&p).unwrap().get("de:06412:10"), Some(&8000105));
        let _ = std::fs::remove_file(&p);
    }
}
