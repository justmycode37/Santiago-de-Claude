//! Streaming parsers for SIRI-ET XML (`siri`) and GTFS-RT protobuf (`gtfsrt`).

pub mod siri {
    use crate::model::{FeedMeta, RtCall, RtJourney};
    use anyhow::{Context, Result};
    use quick_xml::events::Event;
    use quick_xml::Reader;
    use std::io::{BufRead, BufReader, Read};

    #[derive(Clone, Copy, PartialEq, Eq, Debug)]
    enum Tag {
        Other, Journey, RecordedCall, EstimatedCall, ArrAssign, DepAssign,
        ResponseTimestamp, RecordedAtTime, LineRef, DataFrameRef, DatedVehicleJourneyRef,
        JourneyCode, PublishedLineName, DirectionName, DestinationName, OriginName,
        OperatorRef, VehicleMode, Monitored, Cancellation, ExtraJourney, TrainNumberRef,
        VehicleJourneyName, PredictionInaccurate, InCongestion, StopPointRef, Order,
        VisitNumber, StopPointName, AimedArr, ExpectedArr, ActualArr, AimedDep, ExpectedDep,
        ActualDep, ArrPlatform, DepPlatform, ExtraCall, DestinationDisplay,
        AimedQuayName, ExpectedQuayName, ActualQuayName, ExpectedQuayRef, ActualQuayRef,
    }

    #[inline]
    fn tag_of(name: &[u8]) -> Tag {
        match name {
            b"EstimatedVehicleJourney" => Tag::Journey,
            b"RecordedCall" => Tag::RecordedCall,
            b"EstimatedCall" => Tag::EstimatedCall,
            b"ArrivalStopAssignment" => Tag::ArrAssign,
            b"DepartureStopAssignment" => Tag::DepAssign,
            b"ResponseTimestamp" => Tag::ResponseTimestamp,
            b"RecordedAtTime" => Tag::RecordedAtTime,
            b"LineRef" => Tag::LineRef,
            b"DataFrameRef" => Tag::DataFrameRef,
            b"DatedVehicleJourneyRef" => Tag::DatedVehicleJourneyRef,
            b"EstimatedVehicleJourneyCode" => Tag::JourneyCode,
            b"PublishedLineName" => Tag::PublishedLineName,
            b"DirectionName" => Tag::DirectionName,
            b"DestinationName" => Tag::DestinationName,
            b"OriginName" => Tag::OriginName,
            b"OperatorRef" => Tag::OperatorRef,
            b"VehicleMode" => Tag::VehicleMode,
            b"Monitored" => Tag::Monitored,
            b"Cancellation" => Tag::Cancellation,
            b"ExtraJourney" => Tag::ExtraJourney,
            b"TrainNumberRef" => Tag::TrainNumberRef,
            b"VehicleJourneyName" => Tag::VehicleJourneyName,
            b"PredictionInaccurate" => Tag::PredictionInaccurate,
            b"InCongestion" => Tag::InCongestion,
            b"StopPointRef" => Tag::StopPointRef,
            b"Order" => Tag::Order,
            b"VisitNumber" => Tag::VisitNumber,
            b"StopPointName" => Tag::StopPointName,
            b"AimedArrivalTime" => Tag::AimedArr,
            b"ExpectedArrivalTime" => Tag::ExpectedArr,
            b"ActualArrivalTime" => Tag::ActualArr,
            b"AimedDepartureTime" => Tag::AimedDep,
            b"ExpectedDepartureTime" => Tag::ExpectedDep,
            b"ActualDepartureTime" => Tag::ActualDep,
            b"ArrivalPlatformName" => Tag::ArrPlatform,
            b"DeparturePlatformName" => Tag::DepPlatform,
            b"ExtraCall" => Tag::ExtraCall,
            b"DestinationDisplay" => Tag::DestinationDisplay,
            b"AimedQuayName" => Tag::AimedQuayName,
            b"ExpectedQuayName" => Tag::ExpectedQuayName,
            b"ActualQuayName" => Tag::ActualQuayName,
            b"ExpectedQuayRef" => Tag::ExpectedQuayRef,
            b"ActualQuayRef" => Tag::ActualQuayRef,
            _ => Tag::Other,
        }
    }

    #[inline]
    fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
        let y = if m <= 2 { y - 1 } else { y };
        let era = if y >= 0 { y } else { y - 399 } / 400;
        let yoe = y - era * 400;
        let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
        era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
    }

    #[inline]
    fn trim(b: &[u8]) -> &[u8] {
        b.trim_ascii()
    }

    /// `YYYY-MM-DDTHH:MM:SS[.fff](Z|±HH[:MM])` → unix seconds; zone-less uses Europe/Zurich.
    pub fn parse_time(b: &[u8]) -> Option<i64> {
        let b = trim(b);
        if b.len() < 19 || b[4] != b'-' || b[7] != b'-' || (b[10] != b'T' && b[10] != b' ') || b[13] != b':' || b[16] != b':' {
            return None;
        }
        let two = |i: usize| {
            let (a, c) = (b[i].wrapping_sub(b'0'), b[i + 1].wrapping_sub(b'0'));
            (a < 10 && c < 10).then_some((a * 10 + c) as i64)
        };
        let (y, mo, d, h, mi, s) = (two(0)? * 100 + two(2)?, two(5)?, two(8)?, two(11)?, two(14)?, two(17)?);
        if !(1..=12).contains(&mo) || !(1..=31).contains(&d) || h > 24 || mi > 59 || s > 60 {
            return None;
        }
        let t = days_from_civil(y, mo, d) * 86_400 + h * 3600 + mi * 60 + s;
        let mut i = 19;
        if b.get(i).is_some_and(|&c| c == b'.' || c == b',') {
            i += 1;
            while b.get(i).is_some_and(u8::is_ascii_digit) {
                i += 1;
            }
        }
        match &b[i..] {
            b"Z" | b"z" => Some(t),
            [] => kante_core::time::parse_iso(std::str::from_utf8(&b[..19]).ok()?),
            z @ [sign @ (b'+' | b'-'), ..] => {
                let two_z = |j: usize| {
                    let (a, c) = (z[j].wrapping_sub(b'0'), z[j + 1].wrapping_sub(b'0'));
                    (a < 10 && c < 10).then_some((a * 10 + c) as i64)
                };
                let off = match z.len() {
                    3 => two_z(1)? * 3600,
                    5 => two_z(1)? * 3600 + two_z(3)? * 60,
                    6 if z[3] == b':' => two_z(1)? * 3600 + two_z(4)? * 60,
                    _ => return None,
                };
                Some(if *sign == b'+' { t - off } else { t + off })
            }
            _ => None,
        }
    }

    #[inline]
    fn parse_bool(b: &[u8]) -> bool { matches!(trim(b), b"true" | b"1" | b"TRUE" | b"True") }
    #[inline]
    fn text_string(b: &[u8]) -> String { String::from_utf8_lossy(trim(b)).into_owned() }
    fn parse_u16(b: &[u8]) -> u16 {
        trim(b).iter().take_while(|c| c.is_ascii_digit()).fold(0u32, |v, &c| (v * 10 + (c - b'0') as u32).min(u16::MAX as u32)) as u16
    }

    fn push_entity(text: &mut Vec<u8>, name: &[u8]) {
        match name {
            b"amp" => text.push(b'&'),
            b"lt" => text.push(b'<'),
            b"gt" => text.push(b'>'),
            b"quot" => text.push(b'"'),
            b"apos" => text.push(b'\''),
            [b'#', rest @ ..] => {
                let code = match rest {
                    [b'x' | b'X', hex @ ..] => std::str::from_utf8(hex).ok().and_then(|h| u32::from_str_radix(h, 16).ok()),
                    dec => std::str::from_utf8(dec).ok().and_then(|d| d.parse::<u32>().ok()),
                };
                if let Some(c) = code.and_then(char::from_u32) {
                    let mut tmp = [0u8; 4];
                    text.extend_from_slice(c.encode_utf8(&mut tmp).as_bytes());
                }
            }
            _ => {
                text.push(b'&');
                text.extend_from_slice(name);
                text.push(b';');
            }
        }
    }

    #[derive(Default)]
    struct State {
        depth: u32,
        journey_depth: u32,
        call_depth: u32,
        assign_depth: u32,
        assign_is_dep: bool,
        journey: RtJourney,
        call: RtCall,
        dep_platform: String,
        assign_platform: String,
        direction_name: String,
        destination_name: String,
        destination_display: String,
        journey_code: String,
        response_ts: i64,
        frame_ts: i64,
        n: usize,
    }

    impl State {
        #[inline]
        fn open(&mut self, name: &[u8]) -> Tag {
            self.depth += 1;
            let tag = tag_of(name);
            if tag == Tag::Other {
                return Tag::Other;
            }
            if self.journey_depth == 0 {
                return match tag {
                    Tag::Journey => {
                        self.journey_depth = self.depth;
                        self.journey = RtJourney::default();
                        self.direction_name.clear();
                        self.destination_name.clear();
                        self.destination_display.clear();
                        self.journey_code.clear();
                        Tag::Other
                    }
                    Tag::ResponseTimestamp if self.response_ts == 0 => tag,
                    Tag::RecordedAtTime if self.frame_ts == 0 => tag,
                    _ => Tag::Other,
                };
            }
            if self.call_depth == 0 {
                return match tag {
                    Tag::RecordedCall | Tag::EstimatedCall => {
                        self.call_depth = self.depth;
                        self.call = RtCall { recorded: tag == Tag::RecordedCall, ..Default::default() };
                        self.dep_platform.clear();
                        self.assign_platform.clear();
                        Tag::Other
                    }
                    Tag::DataFrameRef | Tag::DatedVehicleJourneyRef | Tag::TrainNumberRef => tag,
                    Tag::RecordedAtTime | Tag::LineRef | Tag::JourneyCode | Tag::PublishedLineName | Tag::DirectionName | Tag::DestinationName
                    | Tag::OriginName | Tag::OperatorRef | Tag::VehicleMode | Tag::Monitored | Tag::Cancellation | Tag::ExtraJourney
                    | Tag::VehicleJourneyName | Tag::PredictionInaccurate | Tag::InCongestion if self.depth == self.journey_depth + 1 => tag,
                    _ => Tag::Other,
                };
            }
            if self.assign_depth != 0 {
                return match tag {
                    Tag::AimedQuayName | Tag::ExpectedQuayName | Tag::ActualQuayName | Tag::ExpectedQuayRef | Tag::ActualQuayRef if self.depth == self.assign_depth + 1 => tag,
                    _ => Tag::Other,
                };
            }
            if self.depth != self.call_depth + 1 {
                return Tag::Other;
            }
            match tag {
                Tag::ArrAssign | Tag::DepAssign => {
                    (self.assign_depth, self.assign_is_dep) = (self.depth, tag == Tag::DepAssign);
                    Tag::Other
                }
                Tag::StopPointRef | Tag::Order | Tag::VisitNumber | Tag::StopPointName | Tag::AimedArr | Tag::ExpectedArr | Tag::ActualArr
                | Tag::AimedDep | Tag::ExpectedDep | Tag::ActualDep | Tag::ArrPlatform | Tag::DepPlatform | Tag::ExtraCall | Tag::Cancellation | Tag::DestinationDisplay => tag,
                _ => Tag::Other,
            }
        }

        #[inline]
        fn leaf(&mut self, tag: Tag, text: &[u8]) {
            let (j, c) = (&mut self.journey, &mut self.call);
            match tag {
                Tag::ResponseTimestamp => self.response_ts = parse_time(text).unwrap_or(0),
                Tag::RecordedAtTime => {
                    let t = parse_time(text).unwrap_or(0);
                    if self.journey_depth == 0 {
                        self.frame_ts = t;
                    } else {
                        (j.recorded_at, j.recorded_at_own) = (t, t != 0);
                    }
                }
                Tag::LineRef => j.line_ref = text_string(text),
                Tag::DataFrameRef => j.operating_day = text_string(text),
                Tag::DatedVehicleJourneyRef => j.journey_ref = text_string(text),
                Tag::JourneyCode => self.journey_code = text_string(text),
                Tag::PublishedLineName => j.line_name = text_string(text),
                Tag::DirectionName => self.direction_name = text_string(text),
                Tag::DestinationName => self.destination_name = text_string(text),
                Tag::OriginName => j.origin = text_string(text),
                Tag::OperatorRef => j.operator_ref = text_string(text),
                Tag::VehicleMode => j.mode = text_string(text),
                Tag::Monitored => j.monitored = parse_bool(text),
                Tag::ExtraJourney => j.extra = parse_bool(text),
                Tag::TrainNumberRef | Tag::VehicleJourneyName if j.train_number.is_empty() => j.train_number = text_string(text),
                Tag::PredictionInaccurate => j.prediction_inaccurate = parse_bool(text),
                Tag::InCongestion => j.in_congestion = parse_bool(text),
                Tag::Cancellation if self.call_depth == 0 => j.cancelled = parse_bool(text),
                Tag::Cancellation => c.cancelled = parse_bool(text),
                Tag::StopPointRef => c.stop_ref = text_string(text),
                Tag::Order => c.order = parse_u16(text),
                Tag::VisitNumber if c.order == 0 => c.order = parse_u16(text),
                Tag::StopPointName => c.stop_name = text_string(text),
                Tag::AimedArr => c.aimed_arr = parse_time(text),
                Tag::ExpectedArr => c.expected_arr = parse_time(text),
                Tag::ActualArr => c.actual_arr = parse_time(text),
                Tag::AimedDep => c.aimed_dep = parse_time(text),
                Tag::ExpectedDep => c.expected_dep = parse_time(text),
                Tag::ActualDep => c.actual_dep = parse_time(text),
                Tag::ArrPlatform => c.arr_platform = text_string(text),
                Tag::DepPlatform => self.dep_platform = text_string(text),
                Tag::ExtraCall => c.extra_call = parse_bool(text),
                Tag::DestinationDisplay => self.destination_display = text_string(text),
                Tag::AimedQuayName if self.assign_is_dep || c.planned_platform.is_empty() => c.planned_platform = text_string(text),
                Tag::ExpectedQuayName | Tag::ActualQuayName if self.assign_is_dep || self.assign_platform.is_empty() => self.assign_platform = text_string(text),
                Tag::ExpectedQuayRef | Tag::ActualQuayRef if self.assign_is_dep || c.quay_ref.is_empty() => c.quay_ref = text_string(text),
                _ => {}
            }
        }

        #[inline]
        fn close(&mut self) -> Option<RtJourney> {
            let d = self.depth;
            self.depth = self.depth.saturating_sub(1);
            if self.journey_depth == 0 {
                return None;
            }
            if self.assign_depth == d {
                self.assign_depth = 0;
            } else if self.call_depth == d {
                self.call_depth = 0;
                let mut c = std::mem::take(&mut self.call);
                c.platform = if !self.dep_platform.is_empty() {
                    std::mem::take(&mut self.dep_platform)
                } else if !self.assign_platform.is_empty() {
                    std::mem::take(&mut self.assign_platform)
                } else {
                    c.arr_platform.clone()
                };
                self.journey.calls.push(c);
            } else if self.journey_depth == d {
                self.journey_depth = 0;
                let mut j = std::mem::take(&mut self.journey);
                if j.journey_ref.is_empty() {
                    j.journey_ref = std::mem::take(&mut self.journey_code);
                }
                j.destination = if !self.destination_name.is_empty() {
                    std::mem::take(&mut self.destination_name)
                } else if !self.direction_name.is_empty() {
                    std::mem::take(&mut self.direction_name)
                } else {
                    std::mem::take(&mut self.destination_display)
                };
                if j.operating_day.is_empty() {
                    if let Some(t) = j.calls.iter().find_map(|c| c.aimed_dep.or(c.aimed_arr)) {
                        j.operating_day = kante_core::time::fmt_date(kante_core::time::from_unix(t).0);
                    }
                }
                if j.recorded_at == 0 {
                    j.recorded_at = if self.frame_ts != 0 { self.frame_ts } else { self.response_ts };
                }
                self.n += 1;
                return Some(j);
            }
            None
        }
    }

    pub fn parse_siri_et<R: BufRead>(r: R, mut sink: impl FnMut(RtJourney)) -> Result<FeedMeta> {
        let mut reader = Reader::from_reader(r);
        (reader.config_mut().check_end_names, reader.config_mut().check_comments) = (false, false);
        let (mut buf, mut text, mut st, mut cur) = (Vec::with_capacity(4096), Vec::with_capacity(256), State::default(), Tag::Other);
        loop {
            match reader.read_event_into(&mut buf).with_context(|| format!("SIRI-ET: XML error at byte {}", reader.buffer_position()))? {
                Event::Start(e) => {
                    cur = st.open(e.local_name().as_ref().as_bytes());
                    text.clear();
                }
                Event::Text(t) if cur != Tag::Other => text.extend_from_slice(t.as_bytes()),
                Event::GeneralRef(r) if cur != Tag::Other => push_entity(&mut text, r.as_bytes()),
                Event::CData(t) if cur != Tag::Other => text.extend_from_slice(t.as_bytes()),
                Event::End(_) => {
                    if cur != Tag::Other {
                        st.leaf(cur, &text);
                        cur = Tag::Other;
                    }
                    if let Some(j) = st.close() {
                        sink(j);
                    }
                }
                Event::Empty(_) => cur = Tag::Other,
                Event::Eof => break,
                _ => {}
            }
            buf.clear();
        }
        Ok(FeedMeta { timestamp: if st.response_ts != 0 { st.response_ts } else { st.frame_ts }, journeys: st.n, source: "siri-et", feed_version: String::new() })
    }

    pub fn parse_siri_et_gz<R: Read>(r: R, sink: impl FnMut(RtJourney)) -> Result<FeedMeta> {
        parse_siri_et(BufReader::with_capacity(1 << 18, flate2::read::MultiGzDecoder::new(r)), sink)
    }

    pub fn parse_siri_et_auto<R: BufRead>(mut r: R, sink: impl FnMut(RtJourney)) -> Result<FeedMeta> {
        if is_gzip(r.fill_buf()?) { parse_siri_et_gz(r, sink) } else { parse_siri_et(r, sink) }
    }

    #[inline]
    pub(crate) fn is_gzip(head: &[u8]) -> bool { head.len() >= 2 && head[0] == 0x1f && head[1] == 0x8b }

    #[cfg(test)]
    mod tests {
        use super::*;

        fn parse(xml: &str) -> (FeedMeta, Vec<RtJourney>) {
            let mut out = Vec::new();
            (parse_siri_et(xml.as_bytes(), |j| out.push(j)).unwrap(), out)
        }

        const DOC: &str = r#"<?xml version="1.0" encoding="utf-8"?>
<Siri xmlns="http://www.siri.org.uk/siri" version="2.0"><ServiceDelivery>
<ResponseTimestamp>2026-11-20T21:55:05.525534Z</ResponseTimestamp><ProducerRef>test</ProducerRef>
<EstimatedTimetableDelivery><ResponseTimestamp>2026-11-20T21:55:06Z</ResponseTimestamp>
<EstimatedJourneyVersionFrame><RecordedAtTime>2026-11-20T21:54:51Z</RecordedAtTime>
<EstimatedVehicleJourney>
  <RecordedAtTime>2026-11-20T21:54:00Z</RecordedAtTime>
  <LineRef>ch:1:Line:11:IC1</LineRef><DirectionRef>ch:1:Direction:1</DirectionRef>
  <FramedVehicleJourneyRef><DataFrameRef>2026-11-20</DataFrameRef>
    <DatedVehicleJourneyRef>ch:1:sjyid:100001:733-001</DatedVehicleJourneyRef></FramedVehicleJourneyRef>
  <VehicleMode>rail</VehicleMode><PublishedLineName>IC 1</PublishedLineName>
  <DirectionName>St. Gallen</DirectionName><OriginName>Gen&#232;ve &amp; A&#xE9;roport</OriginName>
  <OperatorRef>ch:1:sboid:100001</OperatorRef><Monitored>true</Monitored>
  <TrainNumbers><TrainNumberRef>733</TrainNumberRef></TrainNumbers>
  <RecordedCalls><RecordedCall>
    <StopPointRef>ch:1:sloid:1008</StopPointRef><VisitNumber>1</VisitNumber><StopPointName>Genève</StopPointName>
    <AimedDepartureTime>2026-11-20T21:42:00Z</AimedDepartureTime><ActualDepartureTime>2026-11-20T21:43:12Z</ActualDepartureTime>
    <DeparturePlatformName>4</DeparturePlatformName>
  </RecordedCall></RecordedCalls>
  <EstimatedCalls>
  <EstimatedCall>
    <StopPointRef>ch:1:sloid:7000</StopPointRef><VisitNumber>2</VisitNumber><StopPointName>Bern</StopPointName>
    <AimedArrivalTime>2026-11-20T23:26:00Z</AimedArrivalTime><ExpectedArrivalTime>2026-11-21T00:28:30+01:00</ExpectedArrivalTime>
    <ArrivalPlatformName>5</ArrivalPlatformName><ArrivalBoardingActivity>alighting</ArrivalBoardingActivity>
    <AimedDepartureTime>2026-11-20T23:32:00Z</AimedDepartureTime><ExpectedDepartureTime>2026-11-20T23:33:00Z</ExpectedDepartureTime>
    <DeparturePlatformName>7</DeparturePlatformName><CallNote>Cancellation</CallNote>
  </EstimatedCall>
  <EstimatedCall>
    <StopPointRef>ch:1:sloid:3000</StopPointRef><Order>9</Order><VisitNumber>3</VisitNumber>
    <ExtraCall>true</ExtraCall><Cancellation>true</Cancellation>
    <AimedArrivalTime>2026-11-21T00:28:00Z</AimedArrivalTime><ArrivalPlatformName>33</ArrivalPlatformName>
    <DepartureStopAssignment><AimedQuayRef>q1</AimedQuayRef><AimedQuayName>31</AimedQuayName>
      <ExpectedQuayRef>ch:1:sloid:3000:501:34</ExpectedQuayRef><ExpectedQuayName>34</ExpectedQuayName></DepartureStopAssignment>
  </EstimatedCall>
  </EstimatedCalls><IsCompleteStopSequence>true</IsCompleteStopSequence>
</EstimatedVehicleJourney>
<EstimatedVehicleJourney>
  <LineRef>ch:1:Line:801:101</LineRef>
  <FramedVehicleJourneyRef><DataFrameRef>2026-11-20</DataFrameRef><DatedVehicleJourneyRef>ch:1:ServiceJourney:801:24125-3541</DatedVehicleJourneyRef></FramedVehicleJourneyRef>
  <PublishedLineName>101</PublishedLineName><DirectionName>Hinterkappelen</DirectionName><DestinationName>Hinterkappelen, Post</DestinationName>
  <OperatorRef>ch:1:sboid:100602</OperatorRef><ExtraJourney>true</ExtraJourney><Cancellation>true</Cancellation><Monitored>false</Monitored>
  <PredictionInaccurate>true</PredictionInaccurate>
</EstimatedVehicleJourney>
</EstimatedJourneyVersionFrame></EstimatedTimetableDelivery></ServiceDelivery></Siri>"#;

        #[test]
        fn journeys_and_calls() {
            let (meta, js) = parse(DOC);
            assert_eq!((meta.source, meta.journeys, meta.timestamp), ("siri-et", 2, parse_time(b"2026-11-20T21:55:05Z").unwrap()));
            let j = &js[0];
            assert_eq!(
                (j.journey_ref.as_str(), j.operating_day.as_str(), j.line_ref.as_str(), j.line_name.as_str(), j.operator_ref.as_str()),
                ("ch:1:sjyid:100001:733-001", "2026-11-20", "ch:1:Line:11:IC1", "IC 1", "ch:1:sboid:100001")
            );
            assert_eq!((j.destination.as_str(), j.origin.as_str(), j.mode.as_str(), j.train_number.as_str()), ("St. Gallen", "Genève & Aéroport", "rail", "733"));
            assert!(j.monitored && !j.cancelled && !j.extra && j.recorded_at == parse_time(b"2026-11-20T21:54:00Z").unwrap() && j.calls.len() == 3);
            let (c0, c1, c2) = (&j.calls[0], &j.calls[1], &j.calls[2]);
            assert!(c0.recorded && c0.aimed_arr.is_none() && c0.actual_dep.unwrap() - c0.aimed_dep.unwrap() == 72 && c0.platform == "4");
            assert_eq!((c0.stop_ref.as_str(), c0.order, c0.stop_name.as_str()), ("ch:1:sloid:1008", 1, "Genève"));
            assert!(!c1.recorded && !c1.cancelled && !c1.extra_call && c1.expected_arr.unwrap() - c1.aimed_arr.unwrap() == 150 && c1.expected_dep.unwrap() - c1.aimed_dep.unwrap() == 60);
            assert_eq!((c1.arr_platform.as_str(), c1.platform.as_str(), c1.planned_platform.as_str()), ("5", "7", ""));
            assert!(c2.cancelled && c2.extra_call && c2.order == 9 && c2.aimed_dep.is_none());
            assert_eq!((c2.planned_platform.as_str(), c2.platform.as_str(), c2.quay_ref.as_str(), c2.arr_platform.as_str()), ("31", "34", "ch:1:sloid:3000:501:34", "33"));
            let j1 = &js[1];
            assert!(
                j1.journey_ref == "ch:1:ServiceJourney:801:24125-3541"
                    && j1.cancelled && j1.extra && !j1.monitored && j1.prediction_inaccurate
                    && j1.destination == "Hinterkappelen, Post" && j1.calls.is_empty()
            );
            assert_eq!(j1.recorded_at, parse_time(b"2026-11-20T21:54:51Z").unwrap());
        }

        #[test]
        fn times() {
            let base = 1_795_211_705;
            let good: [&[u8]; 6] = [
                b"2026-11-20T21:55:05Z", b"2026-11-20T21:55:05.525534Z", b"2026-11-20T22:55:05+01:00",
                b"2026-11-20T22:55:05+0100", b" 2026-11-20T16:55:05.1-05:00 ", b"2026-11-20T22:55:05",
            ];
            for s in good {
                assert_eq!(parse_time(s), Some(base));
            }
            assert_eq!(parse_time(b"2026-07-01T12:00:00"), parse_time(b"2026-07-01T10:00:00Z"));
            assert_eq!((parse_time(b"1970-01-01T00:00:00Z"), parse_time(b"2024-02-29T00:00:00Z")), (Some(0), Some(1_709_164_800)));
            for bad in [b"".as_slice(), b"2026-11-20", b"2026-13-20T21:55:05Z", b"2026-11-20T21:55:05X"] {
                assert_eq!(parse_time(bad), None);
            }
        }

        #[test]
        fn overnight_operating_day_is_kept() {
            let xml = r#"<Siri><ServiceDelivery><EstimatedTimetableDelivery><EstimatedJourneyVersionFrame>
<EstimatedVehicleJourney><FramedVehicleJourneyRef><DataFrameRef>2026-11-20</DataFrameRef><DatedVehicleJourneyRef>x</DatedVehicleJourneyRef></FramedVehicleJourneyRef>
<EstimatedCalls><EstimatedCall><StopPointRef>a</StopPointRef><AimedDepartureTime>2026-11-20T23:25:30Z</AimedDepartureTime></EstimatedCall></EstimatedCalls></EstimatedVehicleJourney>
<EstimatedVehicleJourney><DatedVehicleJourneyRef>y</DatedVehicleJourneyRef>
<EstimatedCalls><EstimatedCall><StopPointRef>a</StopPointRef><AimedDepartureTime>2026-11-20T23:25:30Z</AimedDepartureTime></EstimatedCall></EstimatedCalls></EstimatedVehicleJourney>
</EstimatedJourneyVersionFrame></EstimatedTimetableDelivery></ServiceDelivery></Siri>"#;
            let (meta, js) = parse(xml);
            assert_eq!((meta.timestamp, js[0].operating_day.as_str(), js[1].journey_ref.as_str(), js[1].operating_day.as_str()), (0, "2026-11-20", "y", "2026-11-21"));
            let (date, secs) = kante_core::time::from_unix(js[0].calls[0].aimed_dep.unwrap());
            assert_eq!((kante_core::time::fmt_date(date).as_str(), secs), ("2026-11-21", 25 * 60 + 30));
        }

        #[test]
        fn gzip_is_sniffed() {
            use std::io::Write;
            let mut enc = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
            enc.write_all(DOC.as_bytes()).unwrap();
            let (gz, mut a, mut c) = (enc.finish().unwrap(), Vec::new(), Vec::new());
            let (m1, (m2, b)) = (parse_siri_et_auto(&gz[..], |j| a.push(j)).unwrap(), parse(DOC));
            parse_siri_et_auto(DOC.as_bytes(), |j| c.push(j)).unwrap();
            assert_eq!((m1, a, c), (m2, b.clone(), b));
        }

        #[test]
        fn malformed_xml_is_an_error() {
            assert!(parse_siri_et(&b"<Siri><EstimatedVehicleJourney><LineRef>x</LineRef"[..], |_| {}).is_err());
        }
    }
}

pub mod gtfsrt {
    use crate::model::{FeedMeta, RtCall, RtJourney};
    use anyhow::{bail, Result};
    use std::borrow::Cow;
    use std::io::Read;

    struct Pb<'a> { b: &'a [u8], i: usize }
    enum Val<'a> { Varint(u64), Bytes(&'a [u8]), Fixed }

    impl<'a> Pb<'a> {
        fn new(b: &'a [u8]) -> Self { Pb { b, i: 0 } }
        #[inline]
        fn varint(&mut self) -> Result<u64> {
            let (mut v, mut shift) = (0u64, 0u32);
            loop {
                let Some(&c) = self.b.get(self.i) else { bail!("protobuf: truncated varint at byte {}", self.i) };
                self.i += 1;
                if shift < 64 {
                    v |= ((c & 0x7f) as u64) << shift;
                }
                if c < 0x80 {
                    return Ok(v);
                }
                shift += 7;
                if shift > 70 {
                    bail!("protobuf: varint too long at byte {}", self.i);
                }
            }
        }
        #[inline]
        fn next(&mut self) -> Result<Option<(u32, Val<'a>)>> {
            if self.i >= self.b.len() {
                return Ok(None);
            }
            let key = self.varint()?;
            let field = (key >> 3) as u32;
            let val = match key & 7 {
                0 => Val::Varint(self.varint()?),
                1 => {
                    self.skip(8)?;
                    Val::Fixed
                }
                2 => {
                    let (len, start) = (self.varint()? as usize, self.i);
                    self.skip(len)?;
                    Val::Bytes(&self.b[start..start + len])
                }
                5 => {
                    self.skip(4)?;
                    Val::Fixed
                }
                w => bail!("protobuf: unsupported wire type {w} for field {field} at byte {}", self.i),
            };
            Ok(Some((field, val)))
        }
        #[inline]
        fn skip(&mut self, n: usize) -> Result<()> {
            match self.i.checked_add(n) {
                Some(end) if end <= self.b.len() => {
                    self.i = end;
                    Ok(())
                }
                _ => bail!("protobuf: field of {n} bytes runs past end at byte {}", self.i),
            }
        }
    }

    #[inline]
    fn string(b: &[u8]) -> String { String::from_utf8_lossy(b).into_owned() }

    fn iso_date(b: &[u8]) -> String {
        if b.len() == 8 && b.iter().all(u8::is_ascii_digit) {
            let s = std::str::from_utf8(b).unwrap();
            format!("{}-{}-{}", &s[0..4], &s[4..6], &s[6..8])
        } else {
            string(b)
        }
    }

    fn stop_time_event(b: &[u8]) -> Result<(Option<i32>, Option<i64>)> {
        let (mut pb, mut delay, mut time) = (Pb::new(b), None, None);
        while let Some((f, v)) = pb.next()? {
            match (f, v) {
                (1, Val::Varint(x)) => delay = Some(x as i64 as i32),
                (2, Val::Varint(x)) => time = Some(x as i64),
                _ => {}
            }
        }
        Ok((delay, time))
    }

    fn stop_time_update(b: &[u8]) -> Result<RtCall> {
        let (mut pb, mut c) = (Pb::new(b), RtCall::default());
        while let Some((f, v)) = pb.next()? {
            match (f, v) {
                (1, Val::Varint(x)) => c.order = x.min(u16::MAX as u64) as u16,
                (2, Val::Bytes(m)) => (c.arr_delay, c.expected_arr) = stop_time_event(m)?,
                (3, Val::Bytes(m)) => (c.dep_delay, c.expected_dep) = stop_time_event(m)?,
                (4, Val::Bytes(s)) => c.stop_ref = string(s),
                (5, Val::Varint(x)) => (c.cancelled, c.no_data) = (x == 1, x == 2),
                (6, Val::Bytes(m)) => {
                    let mut p = Pb::new(m);
                    while let Some((f, v)) = p.next()? {
                        if let (1, Val::Bytes(s)) = (f, v) { c.quay_ref = string(s); }
                    }
                }
                _ => {}
            }
        }
        Ok(c)
    }

    fn trip_descriptor(b: &[u8], j: &mut RtJourney) -> Result<()> {
        let mut pb = Pb::new(b);
        while let Some((f, v)) = pb.next()? {
            match (f, v) {
                (1, Val::Bytes(s)) => j.trip_id = string(s),
                (2, Val::Bytes(s)) => j.start_time = string(s),
                (3, Val::Bytes(s)) => j.operating_day = iso_date(s),
                (4, Val::Varint(x)) => (j.cancelled, j.extra) = (matches!(x, 3 | 7), matches!(x, 1 | 5 | 6)),
                (5, Val::Bytes(s)) => j.line_ref = string(s),
                (8, Val::Bytes(s)) => j.journey_ref = string(s),
                _ => {}
            }
        }
        Ok(())
    }

    fn trip_update(b: &[u8], feed_ts: i64) -> Result<RtJourney> {
        let (mut pb, mut j) = (Pb::new(b), RtJourney { monitored: true, recorded_at: feed_ts, ..Default::default() });
        while let Some((f, v)) = pb.next()? {
            match (f, v) {
                (1, Val::Bytes(m)) => trip_descriptor(m, &mut j)?,
                (2, Val::Bytes(m)) => j.calls.push(stop_time_update(m)?),
                (4, Val::Varint(x)) if x != 0 => (j.recorded_at, j.recorded_at_own) = (x as i64, true),
                _ => {}
            }
        }
        Ok(j)
    }

    pub fn parse_gtfs_rt(bytes: &[u8], mut sink: impl FnMut(RtJourney)) -> Result<FeedMeta> {
        let bytes: Cow<[u8]> = if super::siri::is_gzip(bytes) {
            let mut out = Vec::with_capacity(bytes.len() * 4);
            flate2::read::MultiGzDecoder::new(bytes).read_to_end(&mut out)?;
            Cow::Owned(out)
        } else {
            Cow::Borrowed(bytes)
        };
        let mut meta = FeedMeta { source: "gtfs-rt", ..Default::default() };
        let mut pb = Pb::new(&bytes);
        while let Some((f, v)) = pb.next()? {
            if let (1, Val::Bytes(m)) = (f, v) {
                let mut h = Pb::new(m);
                while let Some((f, v)) = h.next()? {
                    match (f, v) {
                        (3, Val::Varint(x)) => meta.timestamp = x as i64,
                        (4, Val::Bytes(s)) => meta.feed_version = string(s),
                        _ => {}
                    }
                }
            }
        }
        let mut pb = Pb::new(&bytes);
        while let Some((f, v)) = pb.next()? {
            if let (2, Val::Bytes(m)) = (f, v) {
                let (mut e, mut deleted, mut raw_tu) = (Pb::new(m), false, None);
                while let Some((f, v)) = e.next()? {
                    match (f, v) {
                        (2, Val::Varint(x)) => deleted = x != 0,
                        (3, Val::Bytes(tu)) => raw_tu = Some(tu),
                        _ => {}
                    }
                }
                if let (Some(tu), false) = (raw_tu, deleted) {
                    meta.journeys += 1;
                    sink(trip_update(tu, meta.timestamp)?);
                }
            }
        }
        Ok(meta)
    }

    #[cfg(test)]
    pub(crate) mod enc {
        pub fn varint(out: &mut Vec<u8>, mut v: u64) {
            loop {
                let b = (v & 0x7f) as u8;
                v >>= 7;
                if v == 0 {
                    out.push(b);
                    return;
                }
                out.push(b | 0x80);
            }
        }
        pub fn bytes(out: &mut Vec<u8>, field: u32, b: &[u8]) {
            varint(out, ((field as u64) << 3) | 2);
            varint(out, b.len() as u64);
            out.extend_from_slice(b);
        }
        pub fn msg(field: u32, parts: &[Vec<u8>]) -> Vec<u8> {
            let mut out = Vec::new();
            bytes(&mut out, field, &parts.concat());
            out
        }
        pub fn s(field: u32, v: &str) -> Vec<u8> {
            let mut out = Vec::new();
            bytes(&mut out, field, v.as_bytes());
            out
        }
        pub fn i(field: u32, v: i64) -> Vec<u8> {
            let mut out = Vec::new();
            varint(&mut out, (field as u64) << 3);
            varint(&mut out, v as u64);
            out
        }
        pub fn stu(seq: i64, stop: &str, arr_delay: Option<i64>, dep_delay: Option<i64>, rel: i64) -> Vec<u8> {
            let mut parts = vec![i(1, seq)];
            if let Some(d) = arr_delay { parts.push(msg(2, &[i(1, d)])); }
            if let Some(d) = dep_delay { parts.push(msg(3, &[i(1, d)])); }
            parts.extend([s(4, stop), i(5, rel)]);
            msg(2, &parts)
        }
        pub fn header(ts: i64, version: &str) -> Vec<u8> { msg(1, &[s(1, "2.0"), i(2, 0), i(3, ts), s(4, version)]) }
        pub fn entity(id: &str, trip: &[Vec<u8>], stus: &[Vec<u8>]) -> Vec<u8> {
            let mut tu = vec![msg(1, trip)];
            tu.extend_from_slice(stus);
            msg(2, &[s(1, id), msg(3, &tu)])
        }
    }

    #[cfg(test)]
    mod tests {
        use super::enc::*;
        use super::*;

        fn parse(b: &[u8]) -> (FeedMeta, Vec<RtJourney>) {
            let mut out = Vec::new();
            (parse_gtfs_rt(b, |j| out.push(j)).unwrap(), out)
        }

        fn feed() -> Vec<u8> {
            let mut f = header(1_795_211_721, "20261118");
            f.extend(entity(
                "e1",
                &[s(1, ".ojp-91-1-D.1.TA.1063.j26"), s(2, "18:25:00"), s(3, "20261120"), i(4, 0), s(5, "91-1-D-j26-1"), s(8, "ch:1:sjyid:100001:733-001")],
                &[stu(1, "ch:1:sloid:1026:2:4", None, Some(66), 0), stu(2, "ch:1:sloid:1008:3:4", Some(-30), Some(72), 0), stu(4, "ch:1:sloid:7000:4:8", None, None, 1)],
            ));
            let mut unknown = Vec::new();
            varint(&mut unknown, (15 << 3) | 1);
            unknown.extend_from_slice(&[0; 8]);
            varint(&mut unknown, (16 << 3) | 5);
            unknown.extend_from_slice(&[0; 4]);
            let abs = msg(2, &[i(1, 3), msg(2, &[i(2, 1_795_212_000), i(3, 30)]), msg(3, &[i(2, 1_795_212_060)]), s(4, "8507000"), msg(6, &[s(1, "ch:1:sloid:7000:3:5")]), unknown]);
            f.extend(entity("e2", &[s(1, "ojp:added"), s(3, "20261121"), i(4, 1)], &[abs]));
            f.extend(entity("e3", &[s(1, ".ojp-91-2-H.1.TA.1270.j26"), s(3, "20261120"), i(4, 3)], &[]));
            f.extend(msg(2, &[s(1, "e4"), msg(5, &[s(1, "x")])]));
            f
        }

        #[test]
        fn decodes_trip_updates() {
            let (meta, js) = parse(&feed());
            assert_eq!(meta, FeedMeta { timestamp: 1_795_211_721, journeys: 3, source: "gtfs-rt", feed_version: "20261118".into() });
            let j = &js[0];
            assert_eq!(
                (j.journey_ref.as_str(), j.trip_id.as_str(), j.operating_day.as_str(), j.start_time.as_str(), j.line_ref.as_str()),
                ("ch:1:sjyid:100001:733-001", ".ojp-91-1-D.1.TA.1063.j26", "2026-11-20", "18:25:00", "91-1-D-j26-1")
            );
            assert!(j.monitored && !j.cancelled && !j.extra && j.recorded_at == 1_795_211_721 && j.calls.len() == 3);
            assert_eq!((j.calls[0].order, j.calls[0].arr_delay, j.calls[0].dep_delay), (1, None, Some(66)));
            assert_eq!((j.calls[1].arr_delay, j.calls[1].dep_delay, j.calls[1].stop_ref.as_str()), (Some(-30), Some(72), "ch:1:sloid:1008:3:4"));
            assert!(j.calls[2].cancelled && j.calls[2].order == 4 && j.calls[2].dep_delay.is_none());
            assert!(js[1].extra && !js[1].cancelled && js[1].operating_day == "2026-11-21");
            let c = &js[1].calls[0];
            assert_eq!(
                (c.expected_arr, c.expected_dep, c.arr_delay, c.dep_delay, c.stop_ref.as_str(), c.quay_ref.as_str()),
                (Some(1_795_212_000), Some(1_795_212_060), None, None, "8507000", "ch:1:sloid:7000:3:5")
            );
            assert!(js[2].cancelled && js[2].journey_ref.is_empty() && js[2].calls.is_empty());
        }

        #[test]
        fn the_header_after_the_entities() {
            let (f, head) = (feed(), header(1_795_211_721, "20261118"));
            let mut late = f[head.len()..].to_vec();
            late.extend(&head);
            let (meta, js) = parse(&late);
            assert_eq!((meta.timestamp, meta.journeys, meta.feed_version.as_str()), (1_795_211_721, 3, "20261118"));
            assert!(js.iter().all(|j| j.recorded_at == 1_795_211_721));
        }

        #[test]
        fn deleted_entity_skips_trip_update_decode() {
            let mut f = header(1_795_211_721, "20261118");
            f.extend(msg(2, &[s(1, "del"), msg(3, &[vec![0xff, 0xff]]), i(2, 1)]));
            let (meta, js) = parse(&f);
            assert!(meta.journeys == 0 && js.is_empty());
        }

        #[test]
        fn gzip_and_truncation() {
            use std::io::Write;
            let f = feed();
            let mut enc = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
            enc.write_all(&f).unwrap();
            assert_eq!(parse(&enc.finish().unwrap()), parse(&f));
            assert!(parse_gtfs_rt(&f[..f.len() - 3], |_| {}).is_err());
            assert_eq!(parse(&[]).0.journeys, 0);
        }
    }
}
