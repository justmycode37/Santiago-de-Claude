//! kante-rt — live data for the Kante engine: SIRI-ET XML and GTFS-RT protobuf
//! fetching, streaming parsing, timetable matching, and immutable `LiveSnapshot`.
//!
//! ```no_run
//! use kante_rt::{FeedKind, Fetcher, LiveSnapshotBuilder, Matcher, Poller};
//! use std::sync::{atomic::AtomicBool, Arc, RwLock};
//! # fn timetable() -> Arc<kante_core::Timetable> { unimplemented!() }
//! let (tt, live, stop) = (timetable(), Arc::new(RwLock::new(Arc::new(kante_rt::LiveSnapshot::default()))), AtomicBool::new(false));
//! let (matcher, key) = (Matcher::new(&tt), std::env::var("KANTE_OTD_KEY").unwrap_or_default());
//! Poller::new(FeedKind::SiriEt).run(&Fetcher::new(), &key, &stop, |bytes| {
//!     let mut b = LiveSnapshotBuilder::with_capacity(8192);
//!     if b.add_siri_et(&tt, &matcher, &bytes[..]).is_ok() { *live.write().unwrap() = Arc::new(b.build()); }
//! }, |err| eprintln!("siri-et: {err}"));
//! ```

pub mod matcher;
pub use fetch::{fetch, FetchError, Fetcher, PollPolicy, Poller};
pub use gtfsrt::parse_gtfs_rt;
pub use matcher::{
    snapshot, MatchMethod, MatchOptions, MatchedTrip, Matcher, Unmatched, REPORTED_ARR, REPORTED_DEP, REPORTED_SKIP,
};
pub use model::{FeedKind, FeedMeta, RtCall, RtJourney};
pub use siri::{parse_siri_et, parse_siri_et_auto, parse_siri_et_gz};
pub use snapshot::{LiveSnapshot, LiveSnapshotBuilder, MatchCounts, Merge, LATE_THRESHOLD};

/// Source-independent real-time model shared by SIRI-ET and GTFS-RT.
pub mod model {
    #[derive(Clone, Debug, Default, PartialEq)]
    pub struct RtJourney {
        pub journey_ref: String,
        pub operating_day: String,
        pub line_ref: String,
        pub operator_ref: String,
        pub line_name: String,
        pub destination: String,
        pub cancelled: bool,
        pub extra: bool,
        pub monitored: bool,
        pub calls: Vec<RtCall>,
        pub trip_id: String,
        pub start_time: String,
        pub mode: String,
        pub train_number: String,
        pub origin: String,
        pub recorded_at: i64,
        pub recorded_at_own: bool,
        pub prediction_inaccurate: bool,
        pub in_congestion: bool,
    }
    #[derive(Clone, Debug, Default, PartialEq)]
    pub struct RtCall {
        pub stop_ref: String,
        pub order: u16,
        pub aimed_arr: Option<i64>,
        pub expected_arr: Option<i64>,
        pub actual_arr: Option<i64>,
        pub aimed_dep: Option<i64>,
        pub expected_dep: Option<i64>,
        pub actual_dep: Option<i64>,
        pub planned_platform: String,
        pub platform: String,
        pub cancelled: bool,
        pub extra_call: bool,
        pub arr_platform: String,
        pub quay_ref: String,
        pub stop_name: String,
        pub arr_delay: Option<i32>,
        pub dep_delay: Option<i32>,
        pub recorded: bool,
        pub no_data: bool,
    }
    #[derive(Clone, Debug, Default, PartialEq)]
    pub struct FeedMeta {
        pub timestamp: i64,
        pub journeys: usize,
        pub source: &'static str,
        pub feed_version: String,
    }
    #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
    pub enum FeedKind {
        SiriEt,
        GtfsRt,
    }
    impl FeedKind {
        pub fn as_str(self) -> &'static str {
            match self {
                Self::SiriEt => "siri-et",
                Self::GtfsRt => "gtfs-rt",
            }
        }
        pub fn path(self) -> &'static str {
            match self {
                Self::SiriEt => "/la/siri-et",
                Self::GtfsRt => "/la/gtfs-rt",
            }
        }
    }
}

/// Polling opentransportdata.swiss with rate limits and error backoff.
pub mod fetch {
    use crate::model::FeedKind;
    use std::{
        collections::VecDeque,
        fmt,
        io::Read,
        sync::{
            atomic::{AtomicBool, Ordering},
            OnceLock,
        },
        time::{Duration, Instant},
    };

    pub const DEFAULT_BASE_URL: &str = "https://api.opentransportdata.swiss";
    pub const USER_AGENT: &str = "kante-prototype/0.1";
    const DAY: Duration = Duration::from_secs(86_400);
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum FetchError {
        MissingKey,
        InvalidKey,
        Unauthorized,
        Forbidden,
        RateLimited { retry_after: Option<Duration> },
        Status(u16),
        Transport(String),
    }
    impl fmt::Display for FetchError {
        fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            match self {
                Self::MissingKey => {
                    f.write_str("no API key configured for opentransportdata.swiss; real-time data is off")
                }
                Self::InvalidKey => {
                    f.write_str("the API key contains characters that are not allowed in an HTTP header")
                }
                Self::Unauthorized => f.write_str("HTTP 401 Unauthorized: API key rejected"),
                Self::Forbidden => f.write_str("HTTP 403 Forbidden: API key not subscribed to this API"),
                Self::RateLimited { retry_after: Some(d) } => {
                    write!(f, "HTTP 429 Too Many Requests: retry after {} s", d.as_secs())
                }
                Self::RateLimited { retry_after: None } => f.write_str("HTTP 429 Too Many Requests: quota exceeded"),
                Self::Status(code) => write!(f, "unexpected HTTP status {code}"),
                Self::Transport(e) => write!(f, "transport error: {e}"),
            }
        }
    }
    impl std::error::Error for FetchError {}
    impl FetchError {
        pub fn is_auth(&self) -> bool {
            matches!(self, Self::MissingKey | Self::InvalidKey | Self::Unauthorized | Self::Forbidden)
        }
    }
    #[derive(Clone)]
    pub struct Fetcher {
        agent: ureq::Agent,
        base_url: String,
        max_body: u64,
    }
    impl Default for Fetcher {
        fn default() -> Self {
            Self::new()
        }
    }
    impl Fetcher {
        pub fn new() -> Self {
            Self::with_base_url(DEFAULT_BASE_URL)
        }
        pub fn with_base_url(base_url: &str) -> Self {
            let cfg = ureq::Agent::config_builder()
                .user_agent(USER_AGENT)
                .http_status_as_error(false)
                .max_redirects(5)
                .redirect_auth_headers(ureq::config::RedirectAuthHeaders::SameHost)
                .timeout_connect(Some(Duration::from_secs(15)))
                .timeout_global(Some(Duration::from_secs(180)))
                .build();
            Fetcher {
                agent: ureq::Agent::new_with_config(cfg),
                base_url: base_url.trim_end_matches('/').into(),
                max_body: 1 << 30,
            }
        }
        pub fn url(&self, kind: FeedKind) -> String {
            format!("{}{}", self.base_url, kind.path())
        }
        fn request(&self, kind: FeedKind, api_key: &str) -> Result<ureq::Body, FetchError> {
            let key = api_key.trim();
            if key.is_empty() {
                return Err(FetchError::MissingKey);
            }
            if !key.bytes().all(|b| (0x21..0x7f).contains(&b)) {
                return Err(FetchError::InvalidKey);
            }
            let accept = match kind {
                FeedKind::SiriEt => "application/xml",
                FeedKind::GtfsRt => "application/octet-stream",
            };
            let resp = self
                .agent
                .get(self.url(kind))
                .header("Authorization", format!("Bearer {key}"))
                .header("Accept", accept)
                .call()
                .map_err(|e| FetchError::Transport(e.to_string()))?;
            match resp.status().as_u16() {
                200..=299 => Ok(resp.into_body()),
                401 => Err(FetchError::Unauthorized),
                403 => Err(FetchError::Forbidden),
                429 => Err(FetchError::RateLimited {
                    retry_after: resp
                        .headers()
                        .get("retry-after")
                        .and_then(|v| v.to_str().ok())
                        .and_then(|v| v.trim().parse().ok())
                        .map(Duration::from_secs),
                }),
                code => Err(FetchError::Status(code)),
            }
        }
        pub fn fetch(&self, kind: FeedKind, api_key: &str) -> Result<Vec<u8>, FetchError> {
            self.request(kind, api_key)?
                .into_with_config()
                .limit(self.max_body)
                .read_to_vec()
                .map_err(|e| FetchError::Transport(e.to_string()))
        }
        pub fn open(&self, kind: FeedKind, api_key: &str) -> Result<Box<dyn Read + Send + Sync>, FetchError> {
            Ok(Box::new(self.request(kind, api_key)?.into_with_config().limit(self.max_body).reader()))
        }
    }
    pub fn fetch(kind: FeedKind, api_key: &str) -> anyhow::Result<Vec<u8>> {
        static F: OnceLock<Fetcher> = OnceLock::new();
        Ok(F.get_or_init(Fetcher::new).fetch(kind, api_key)?)
    }
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub struct PollPolicy {
        pub interval: Duration,
        pub min_interval: Duration,
        pub max_per_day: u32,
        pub max_backoff: Duration,
        pub max_transient_backoff: Duration,
    }
    impl PollPolicy {
        pub fn for_kind(kind: FeedKind) -> Self {
            let (iv, max_per_day) = match kind {
                FeedKind::SiriEt => (60, 3000),
                FeedKind::GtfsRt => (32, 2800),
            };
            let s = Duration::from_secs;
            Self {
                interval: s(iv),
                min_interval: s(30),
                max_per_day,
                max_backoff: s(900),
                max_transient_backoff: s(120),
            }
        }
    }
    /// Rate limiter and backoff for one feed.
    ///
    /// ```no_run
    /// # use kante_rt::{FeedKind, Fetcher, Poller};
    /// # let stop = std::sync::atomic::AtomicBool::new(false);
    /// Poller::new(FeedKind::SiriEt).run(&Fetcher::new(), "key", &stop, |_bytes| {}, |err| eprintln!("{err}"));
    /// ```
    #[derive(Debug)]
    pub struct Poller {
        kind: FeedKind,
        policy: PollPolicy,
        sent: VecDeque<Instant>,
        next_at: Option<Instant>,
        failures: u32,
        last_error: Option<FetchError>,
    }
    impl Poller {
        pub fn new(kind: FeedKind) -> Self {
            Self::with_policy(kind, PollPolicy::for_kind(kind))
        }
        pub fn with_policy(kind: FeedKind, mut policy: PollPolicy) -> Self {
            (policy.interval, policy.max_backoff) = (
                policy.interval.max(policy.min_interval),
                policy.max_backoff.max(policy.interval.max(policy.min_interval)),
            );
            Self { kind, policy, sent: VecDeque::new(), next_at: None, failures: 0, last_error: None }
        }
        pub fn kind(&self) -> FeedKind {
            self.kind
        }
        pub fn policy(&self) -> &PollPolicy {
            &self.policy
        }
        pub fn failures(&self) -> u32 {
            self.failures
        }
        pub fn last_error(&self) -> Option<&FetchError> {
            self.last_error.as_ref()
        }
        pub fn auth_failed(&self) -> bool {
            self.last_error.as_ref().is_some_and(FetchError::is_auth)
        }
        pub fn wait(&self, now: Instant) -> Duration {
            let mut at = self.next_at.unwrap_or(now);
            if let Some(&last) = self.sent.back() {
                at = at.max(last + self.policy.min_interval);
            }
            let n = self.policy.max_per_day as usize;
            if n > 0 && self.sent.iter().filter(|&&t| now.saturating_duration_since(t) < DAY).count() >= n {
                at = at.max(self.sent[self.sent.len() - n] + DAY);
            }
            at.saturating_duration_since(now)
        }
        pub fn on_request(&mut self, now: Instant) {
            while self.sent.front().is_some_and(|&t| now.saturating_duration_since(t) >= DAY) {
                self.sent.pop_front();
            }
            self.sent.push_back(now);
        }
        pub fn on_result(&mut self, started: Instant, now: Instant, result: Result<(), &FetchError>) {
            let p = &self.policy;
            match result {
                Ok(()) => (self.failures, self.last_error, self.next_at) = (0, None, Some(started + p.interval)),
                Err(e) => {
                    self.failures += 1;
                    let exp = p.interval.saturating_mul(1u32 << self.failures.min(8)).min(p.max_backoff);
                    let delay = match e {
                        e if e.is_auth() => p.max_backoff,
                        FetchError::RateLimited { retry_after } => {
                            retry_after.unwrap_or(Duration::ZERO).max(exp).max(Duration::from_secs(60)).min(DAY)
                        }
                        _ => exp.min(p.max_transient_backoff.max(p.interval)),
                    };
                    (self.next_at, self.last_error) = (Some(now + delay), Some(e.clone()));
                }
            }
        }
        pub fn poll_once(
            &mut self,
            fetcher: &Fetcher,
            api_key: &str,
            stop: &AtomicBool,
        ) -> Option<Result<Vec<u8>, FetchError>> {
            while !stop.load(Ordering::Relaxed) {
                let wait = self.wait(Instant::now());
                if wait.is_zero() {
                    let started = Instant::now();
                    self.on_request(started);
                    let res = fetcher.fetch(self.kind, api_key);
                    self.on_result(started, Instant::now(), res.as_ref().map(|_| ()));
                    return Some(res);
                }
                std::thread::sleep(wait.min(Duration::from_millis(250)));
            }
            None
        }
        pub fn run(
            &mut self,
            fetcher: &Fetcher,
            api_key: &str,
            stop: &AtomicBool,
            mut on_data: impl FnMut(Vec<u8>),
            mut on_error: impl FnMut(&FetchError),
        ) {
            while let Some(res) = self.poll_once(fetcher, api_key, stop) {
                match res {
                    Ok(b) => on_data(b),
                    Err(e) => on_error(&e),
                }
            }
        }
    }
    #[cfg(test)]
    mod tests {
        use super::*;
        use std::{
            io::{BufRead, BufReader, Write},
            net::TcpListener,
            sync::mpsc,
        };
        const S: Duration = Duration::from_secs(1);
        fn serve(responses: Vec<Vec<u8>>) -> (String, mpsc::Receiver<String>) {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let (addr, (tx, rx)) = (listener.local_addr().unwrap(), mpsc::channel());
            std::thread::spawn(move || {
                for resp in responses {
                    let Ok((mut sock, _)) = listener.accept() else { return };
                    let (mut head, mut r, mut line) =
                        (String::new(), BufReader::new(sock.try_clone().unwrap()), String::new());
                    while r.read_line(&mut line).unwrap_or(0) > 0 && line != "\r\n" {
                        head.push_str(&line);
                        line.clear();
                    }
                    let _ = tx.send(head);
                    let _ = sock.write_all(&resp).and_then(|_| sock.flush());
                }
            });
            (format!("http://{addr}"), rx)
        }
        fn resp(status: &str, headers: &[(&str, &str)], body: &[u8]) -> Vec<u8> {
            let mut out =
                format!("HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n", body.len()).into_bytes();
            for (k, v) in headers {
                out.extend_from_slice(format!("{k}: {v}\r\n").as_bytes());
            }
            [out, b"\r\n".to_vec(), body.to_vec()].concat()
        }
        fn hdr<'a>(head: &'a str, name: &str) -> Option<&'a str> {
            head.lines()
                .find_map(|l| l.split_once(':').and_then(|(k, v)| k.eq_ignore_ascii_case(name).then_some(v.trim())))
        }
        #[test]
        fn http_fetch_gzip_redirect_status_and_keys() {
            let xml = b"<Siri><ServiceDelivery/></Siri>".repeat(100);
            let mut enc = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
            enc.write_all(&xml).unwrap();
            let (base, rx) = serve(vec![
                resp(
                    "200 OK",
                    &[("Content-Encoding", "gzip"), ("Content-Type", "application/xml")],
                    &enc.finish().unwrap(),
                ),
                resp("200 OK", &[], b"\x0a\x00"),
                resp("302 Found", &[("Location", "/v2/siri-et")], b""),
                resp("200 OK", &[], b"ok"),
                resp("401 Unauthorized", &[], b"no"),
                resp("403 Forbidden", &[], b"no"),
                resp("429 Too Many Requests", &[("Retry-After", "17")], b"slow down"),
                resp("429 Too Many Requests", &[], b""),
                resp("503 Service Unavailable", &[], b""),
            ]);
            let f = Fetcher::with_base_url(&format!("{base}/"));
            assert_eq!(
                (f.url(FeedKind::SiriEt), f.fetch(FeedKind::SiriEt, " secret-key-123\n").unwrap()),
                (format!("{base}/la/siri-et"), xml)
            );
            let head = rx.recv().unwrap();
            assert!(
                head.starts_with("GET /la/siri-et HTTP/1.1\r\n")
                    && hdr(&head, "accept-encoding").unwrap().contains("gzip")
            );
            assert_eq!(
                (hdr(&head, "authorization"), hdr(&head, "user-agent")),
                (Some("Bearer secret-key-123"), Some(USER_AGENT))
            );
            let mut body = Vec::new();
            f.open(FeedKind::GtfsRt, "k").unwrap().read_to_end(&mut body).unwrap();
            assert!(body == b"\x0a\x00" && rx.recv().unwrap().starts_with("GET /la/gtfs-rt HTTP/1.1\r\n"));
            assert!(
                f.fetch(FeedKind::SiriEt, "k").unwrap() == b"ok" && rx.recv().unwrap().starts_with("GET /la/siri-et ")
            );
            let second = rx.recv().unwrap();
            assert!(second.starts_with("GET /v2/siri-et ") && hdr(&second, "authorization") == Some("Bearer k"));
            for want in [
                FetchError::Unauthorized,
                FetchError::Forbidden,
                FetchError::RateLimited { retry_after: Some(17 * S) },
                FetchError::RateLimited { retry_after: None },
                FetchError::Status(503),
            ] {
                assert_eq!(f.fetch(FeedKind::SiriEt, "k").unwrap_err(), want);
            }
            assert!(matches!(f.fetch(FeedKind::SiriEt, "k").unwrap_err(), FetchError::Transport(_)));
            assert!(
                FetchError::Unauthorized.to_string().contains("401")
                    && FetchError::Forbidden.to_string().contains("403")
            );
            assert!(FetchError::RateLimited { retry_after: Some(17 * S) }.to_string().contains("17 s"));
            let dead = Fetcher::with_base_url("http://127.0.0.1:9");
            for (k, w) in [
                ("  ", FetchError::MissingKey),
                ("a b", FetchError::InvalidKey),
                ("a\r\nX-Evil: 1", FetchError::InvalidKey),
            ] {
                assert_eq!(dead.fetch(FeedKind::SiriEt, k).unwrap_err(), w);
            }
            let err: anyhow::Error = dead.fetch(FeedKind::GtfsRt, "").unwrap_err().into();
            assert_eq!(err.downcast_ref::<FetchError>(), Some(&FetchError::MissingKey));
        }
        #[test]
        fn poller_cadence_backoff_limits_and_stop() {
            let (t0, mut p) = (Instant::now(), Poller::new(FeedKind::SiriEt));
            let step = |p: &mut Poller, s: Instant, end: Instant, r: Result<(), &FetchError>| {
                p.on_request(s);
                p.on_result(s, end, r);
            };
            assert_eq!(p.wait(t0), Duration::ZERO);
            step(&mut p, t0, t0 + 8 * S, Ok(()));
            assert_eq!((p.wait(t0 + 8 * S), p.wait(t0 + 61 * S)), (52 * S, Duration::ZERO));
            let (t1, t2) = (t0 + 60 * S, t0 + 181 * S);
            step(&mut p, t1, t1 + S, Err(&FetchError::Status(503)));
            assert_eq!(p.wait(t1 + S), 120 * S);
            step(&mut p, t2, t2, Err(&FetchError::Transport("x".into())));
            assert_eq!((p.wait(t2), p.failures()), (120 * S, 2));
            for _ in 0..10 {
                p.on_result(t2, t2, Err(&FetchError::Status(500)));
            }
            assert_eq!(p.wait(t2), 120 * S);
            p.on_result(t2, t2, Err(&FetchError::Unauthorized));
            assert_eq!(p.wait(t2), 900 * S);
            let t3 = t2 + 1000 * S;
            step(&mut p, t3, t3 + S, Ok(()));
            assert_eq!((p.failures(), p.wait(t3 + S), p.last_error().is_none()), (0, 59 * S, true));
            let mut p = Poller::new(FeedKind::GtfsRt);
            p.on_request(t0);
            for (res, wait, auth) in [
                (Err(&FetchError::RateLimited { retry_after: Some(300 * S) }), 300 * S, false),
                (Ok(()), 32 * S, false),
                (Err(&FetchError::RateLimited { retry_after: None }), 64 * S, false),
                (Err(&FetchError::Unauthorized), 900 * S, true),
            ] {
                p.on_result(t0, t0, res);
                assert_eq!((p.wait(t0), p.auth_failed()), (wait, auth));
            }
            let policy = PollPolicy {
                interval: S,
                min_interval: 30 * S,
                max_per_day: 3,
                max_backoff: 900 * S,
                max_transient_backoff: 120 * S,
            };
            let (mut p, mut now, mut times) = (Poller::with_policy(FeedKind::SiriEt, policy), t0, Vec::new());
            assert_eq!(p.policy().interval, 30 * S);
            for _ in 0..5 {
                now += p.wait(now);
                step(&mut p, now, now, Ok(()));
                times.push(now.duration_since(t0).as_secs());
            }
            assert_eq!(times, [0, 30, 60, 86_400, 86_430]);
            for kind in [FeedKind::SiriEt, FeedKind::GtfsRt] {
                let (mut p, mut now, mut n, mut last) = (Poller::new(kind), t0, 0u32, None::<Instant>);
                while now.duration_since(t0) < DAY {
                    now += p.wait(now);
                    assert!(last.is_none_or(|l| now.duration_since(l) >= 30 * S));
                    last = Some(now);
                    step(&mut p, now, now, Ok(()));
                    n += 1;
                }
                assert!(n <= 3000, "{kind:?}: {n} requests");
            }
            let (base, _rx) = serve(vec![resp("200 OK", &[], b"one")]);
            let (f, stop, mut p, mut got) =
                (Fetcher::with_base_url(&base), AtomicBool::new(false), Poller::new(FeedKind::SiriEt), Vec::new());
            p.run(
                &f,
                "k",
                &stop,
                |b| {
                    got.push(b);
                    stop.store(true, Ordering::Relaxed);
                },
                |_| {},
            );
            assert_eq!(got, [b"one".to_vec()]);
        }
    }
}

/// Streaming SIRI-ET XML parser.
pub mod siri {
    use crate::model::{FeedMeta, RtCall, RtJourney};
    use anyhow::{bail, Context, Result};
    use quick_xml::{events::Event, Reader};
    use std::io::{BufRead, BufReader, Read};

    #[derive(Clone, Copy, PartialEq, Eq)]
    enum Scope {
        Special,
        Top,
        Jrn,
        JrnAny,
        Call,
        Assign,
    }
    macro_rules! tags {
        ($($var:ident => ($lit:literal, $scope:ident)),* $(,)?) => {
            #[derive(Clone, Copy, PartialEq, Eq, Debug)] enum Tag { Other, $($var),* }
            impl Tag {
                #[inline] fn of(name: &[u8]) -> Self { match name { $($lit => Self::$var,)* _ => Self::Other } }
                #[inline] fn scope(self) -> Scope { match self { Self::Other => Scope::Special, $(Self::$var => Scope::$scope),* } }
            }
        };
    }
    tags! {
        Journey => (b"EstimatedVehicleJourney", Special), RecordedCall => (b"RecordedCall", Special), EstimatedCall => (b"EstimatedCall", Special),
        ArrAssign => (b"ArrivalStopAssignment", Special), DepAssign => (b"DepartureStopAssignment", Special),
        ResponseTimestamp => (b"ResponseTimestamp", Top), Status => (b"Status", Top), ErrorCondition => (b"ErrorCondition", Top), RecordedAtTime => (b"RecordedAtTime", Special),
        DataFrameRef => (b"DataFrameRef", JrnAny), DatedVehicleJourneyRef => (b"DatedVehicleJourneyRef", JrnAny), TrainNumberRef => (b"TrainNumberRef", JrnAny),
        LineRef => (b"LineRef", Jrn), JourneyCode => (b"EstimatedVehicleJourneyCode", Jrn), PublishedLineName => (b"PublishedLineName", Jrn),
        DirectionName => (b"DirectionName", Jrn), DestinationName => (b"DestinationName", Jrn), OriginName => (b"OriginName", Jrn),
        OperatorRef => (b"OperatorRef", Jrn), VehicleMode => (b"VehicleMode", Jrn), Monitored => (b"Monitored", Jrn),
        Cancellation => (b"Cancellation", Special), ExtraJourney => (b"ExtraJourney", Jrn), VehicleJourneyName => (b"VehicleJourneyName", Jrn),
        PredictionInaccurate => (b"PredictionInaccurate", Jrn), InCongestion => (b"InCongestion", Jrn),
        StopPointRef => (b"StopPointRef", Call), Order => (b"Order", Call), VisitNumber => (b"VisitNumber", Call), StopPointName => (b"StopPointName", Call),
        AimedArr => (b"AimedArrivalTime", Call), ExpectedArr => (b"ExpectedArrivalTime", Call), ActualArr => (b"ActualArrivalTime", Call),
        AimedDep => (b"AimedDepartureTime", Call), ExpectedDep => (b"ExpectedDepartureTime", Call), ActualDep => (b"ActualDepartureTime", Call),
        ArrPlatform => (b"ArrivalPlatformName", Call), DepPlatform => (b"DeparturePlatformName", Call), ExtraCall => (b"ExtraCall", Call),
        DestinationDisplay => (b"DestinationDisplay", Call), AimedQuayName => (b"AimedQuayName", Assign), ExpectedQuayName => (b"ExpectedQuayName", Assign),
        ActualQuayName => (b"ActualQuayName", Assign), ExpectedQuayRef => (b"ExpectedQuayRef", Assign), ActualQuayRef => (b"ActualQuayRef", Assign),
    }

    #[inline]
    fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
        let y = y - i64::from(m <= 2);
        let era = if y >= 0 { y } else { y - 399 } / 400;
        let (yoe, doy) = (y - era * 400, (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1);
        era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
    }
    #[inline]
    fn two_digits(b: &[u8], i: usize) -> Option<i64> {
        let (a, c) = (b[i].wrapping_sub(b'0'), b[i + 1].wrapping_sub(b'0'));
        (a < 10 && c < 10).then_some((a * 10 + c) as i64)
    }
    /// `YYYY-MM-DDTHH:MM:SS[.fff](Z|±HH[:MM])` → unix seconds; zone-less uses Europe/Zurich.
    pub fn parse_time(b: &[u8]) -> Option<i64> {
        let b = b.trim_ascii();
        if b.len() < 19
            || b[4] != b'-'
            || b[7] != b'-'
            || !matches!(b[10], b'T' | b' ')
            || b[13] != b':'
            || b[16] != b':'
        {
            return None;
        }
        let (y, mo, d, h, mi, s) = (
            two_digits(b, 0)? * 100 + two_digits(b, 2)?,
            two_digits(b, 5)?,
            two_digits(b, 8)?,
            two_digits(b, 11)?,
            two_digits(b, 14)?,
            two_digits(b, 17)?,
        );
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
                let off = match z.len() {
                    3 => two_digits(z, 1)? * 3600,
                    5 => two_digits(z, 1)? * 3600 + two_digits(z, 3)? * 60,
                    6 if z[3] == b':' => two_digits(z, 1)? * 3600 + two_digits(z, 4)? * 60,
                    _ => return None,
                };
                Some(if *sign == b'+' { t - off } else { t + off })
            }
            _ => None,
        }
    }
    #[inline]
    fn parse_bool(b: &[u8]) -> bool {
        matches!(b.trim_ascii(), b"true" | b"1" | b"TRUE" | b"True")
    }
    #[inline]
    fn text_string(b: &[u8]) -> String {
        String::from_utf8_lossy(b.trim_ascii()).into_owned()
    }
    fn parse_u16(b: &[u8]) -> u16 {
        b.trim_ascii()
            .iter()
            .take_while(|c| c.is_ascii_digit())
            .fold(0u32, |v, &c| (v * 10 + (c - b'0') as u32).min(u16::MAX as u32)) as u16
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
                    [b'x' | b'X', hex @ ..] => {
                        std::str::from_utf8(hex).ok().and_then(|h| u32::from_str_radix(h, 16).ok())
                    }
                    dec => std::str::from_utf8(dec).ok().and_then(|d| d.parse::<u32>().ok()),
                };
                if let Some(c) = code.and_then(char::from_u32) {
                    text.extend_from_slice(c.encode_utf8(&mut [0u8; 4]).as_bytes());
                }
            }
            _ => text.extend_from_slice(&[b"&", name, b";"].concat()),
        }
    }
    fn take_first(xs: &mut [&mut String], fallback: impl FnOnce() -> String) -> String {
        xs.iter_mut().find(|s| !s.is_empty()).map_or_else(fallback, |s| std::mem::take(s))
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
        refused: bool,
        n: usize,
    }
    impl State {
        #[inline]
        fn open(&mut self, name: &[u8]) -> Tag {
            self.depth += 1;
            let tag = Tag::of(name);
            if tag == Tag::Other {
                return Tag::Other;
            }
            if self.journey_depth == 0 {
                return match tag {
                    Tag::Journey => {
                        (self.journey_depth, self.journey) = (self.depth, RtJourney::default());
                        for s in [
                            &mut self.direction_name,
                            &mut self.destination_name,
                            &mut self.destination_display,
                            &mut self.journey_code,
                        ] {
                            s.clear();
                        }
                        Tag::Other
                    }
                    Tag::ResponseTimestamp if self.response_ts == 0 => tag,
                    Tag::RecordedAtTime if self.frame_ts == 0 => tag,
                    Tag::Status => tag,
                    Tag::ErrorCondition => (self.refused = true, Tag::Other).1,
                    _ => Tag::Other,
                };
            }
            if self.call_depth == 0 {
                return match tag {
                    Tag::RecordedCall | Tag::EstimatedCall => {
                        (self.call_depth, self.call) =
                            (self.depth, RtCall { recorded: tag == Tag::RecordedCall, ..Default::default() });
                        (self.dep_platform, self.assign_platform) = (String::new(), String::new());
                        Tag::Other
                    }
                    t if t.scope() == Scope::JrnAny => t,
                    t if (t.scope() == Scope::Jrn || matches!(t, Tag::RecordedAtTime | Tag::Cancellation))
                        && self.depth == self.journey_depth + 1 =>
                    {
                        t
                    }
                    _ => Tag::Other,
                };
            }
            if self.assign_depth != 0 {
                return if tag.scope() == Scope::Assign && self.depth == self.assign_depth + 1 {
                    tag
                } else {
                    Tag::Other
                };
            }
            if self.depth != self.call_depth + 1 {
                return Tag::Other;
            }
            match tag {
                Tag::ArrAssign | Tag::DepAssign => {
                    ((self.assign_depth, self.assign_is_dep) = (self.depth, tag == Tag::DepAssign), Tag::Other).1
                }
                t if t.scope() == Scope::Call || t == Tag::Cancellation => t,
                _ => Tag::Other,
            }
        }
        #[inline]
        fn leaf(&mut self, tag: Tag, text: &[u8]) {
            let (j, c) = (&mut self.journey, &mut self.call);
            let mut dst = None;
            match tag {
                Tag::LineRef => dst = Some(&mut j.line_ref),
                Tag::DataFrameRef => dst = Some(&mut j.operating_day),
                Tag::DatedVehicleJourneyRef => dst = Some(&mut j.journey_ref),
                Tag::JourneyCode => dst = Some(&mut self.journey_code),
                Tag::PublishedLineName => dst = Some(&mut j.line_name),
                Tag::DirectionName => dst = Some(&mut self.direction_name),
                Tag::DestinationName => dst = Some(&mut self.destination_name),
                Tag::OriginName => dst = Some(&mut j.origin),
                Tag::OperatorRef => dst = Some(&mut j.operator_ref),
                Tag::VehicleMode => dst = Some(&mut j.mode),
                Tag::TrainNumberRef | Tag::VehicleJourneyName if j.train_number.is_empty() => {
                    dst = Some(&mut j.train_number)
                }
                Tag::StopPointRef => dst = Some(&mut c.stop_ref),
                Tag::StopPointName => dst = Some(&mut c.stop_name),
                Tag::ArrPlatform => dst = Some(&mut c.arr_platform),
                Tag::DepPlatform => dst = Some(&mut self.dep_platform),
                Tag::DestinationDisplay => dst = Some(&mut self.destination_display),
                Tag::AimedQuayName if self.assign_is_dep || c.planned_platform.is_empty() => {
                    dst = Some(&mut c.planned_platform)
                }
                Tag::ExpectedQuayName | Tag::ActualQuayName
                    if self.assign_is_dep || self.assign_platform.is_empty() =>
                {
                    dst = Some(&mut self.assign_platform)
                }
                Tag::ExpectedQuayRef | Tag::ActualQuayRef if self.assign_is_dep || c.quay_ref.is_empty() => {
                    dst = Some(&mut c.quay_ref)
                }
                Tag::Monitored => j.monitored = parse_bool(text),
                Tag::ExtraJourney => j.extra = parse_bool(text),
                Tag::PredictionInaccurate => j.prediction_inaccurate = parse_bool(text),
                Tag::InCongestion => j.in_congestion = parse_bool(text),
                Tag::Cancellation if self.call_depth == 0 => j.cancelled = parse_bool(text),
                Tag::Cancellation => c.cancelled = parse_bool(text),
                Tag::ExtraCall => c.extra_call = parse_bool(text),
                Tag::AimedArr => c.aimed_arr = parse_time(text),
                Tag::ExpectedArr => c.expected_arr = parse_time(text),
                Tag::ActualArr => c.actual_arr = parse_time(text),
                Tag::AimedDep => c.aimed_dep = parse_time(text),
                Tag::ExpectedDep => c.expected_dep = parse_time(text),
                Tag::ActualDep => c.actual_dep = parse_time(text),
                Tag::ResponseTimestamp => self.response_ts = parse_time(text).unwrap_or(0),
                Tag::Status => self.refused |= matches!(text.trim_ascii(), b"false" | b"0"),
                Tag::RecordedAtTime => {
                    let t = parse_time(text).unwrap_or(0);
                    if self.journey_depth == 0 {
                        self.frame_ts = t;
                    } else {
                        (j.recorded_at, j.recorded_at_own) = (t, t != 0);
                    }
                }
                Tag::Order => c.order = parse_u16(text),
                Tag::VisitNumber if c.order == 0 => c.order = parse_u16(text),
                _ => {}
            }
            if let Some(d) = dst {
                *d = text_string(text);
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
                c.platform =
                    take_first(&mut [&mut self.dep_platform, &mut self.assign_platform], || c.arr_platform.clone());
                self.journey.calls.push(c);
            } else if self.journey_depth == d {
                self.journey_depth = 0;
                let mut j = std::mem::take(&mut self.journey);
                if j.journey_ref.is_empty() {
                    j.journey_ref = std::mem::take(&mut self.journey_code);
                }
                j.destination = take_first(
                    &mut [&mut self.destination_name, &mut self.direction_name, &mut self.destination_display],
                    String::new,
                );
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
        let (mut buf, mut text, mut st, mut cur) =
            (Vec::with_capacity(4096), Vec::with_capacity(256), State::default(), Tag::Other);
        loop {
            match reader
                .read_event_into(&mut buf)
                .with_context(|| format!("SIRI-ET: XML error at byte {}", reader.buffer_position()))?
            {
                Event::Start(e) => {
                    cur = st.open(e.local_name().as_ref().as_bytes());
                    text.clear();
                }
                Event::Text(t) if cur != Tag::Other => text.extend_from_slice(t.as_bytes()),
                Event::CData(t) if cur != Tag::Other => text.extend_from_slice(t.as_bytes()),
                Event::GeneralRef(r) if cur != Tag::Other => push_entity(&mut text, r.as_bytes()),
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
        if st.refused {
            bail!("SIRI-ET: the service answered with an error");
        }
        let timestamp = if st.response_ts != 0 { st.response_ts } else { st.frame_ts };
        if timestamp == 0 {
            bail!("SIRI-ET: no ResponseTimestamp, not a feed");
        }
        Ok(FeedMeta { timestamp, journeys: st.n, source: "siri-et", feed_version: String::new() })
    }
    pub fn parse_siri_et_gz<R: Read>(r: R, sink: impl FnMut(RtJourney)) -> Result<FeedMeta> {
        parse_siri_et(BufReader::with_capacity(1 << 18, flate2::read::MultiGzDecoder::new(r)), sink)
    }
    pub fn parse_siri_et_auto<R: BufRead>(mut r: R, sink: impl FnMut(RtJourney)) -> Result<FeedMeta> {
        if is_gzip(r.fill_buf()?) {
            parse_siri_et_gz(r, sink)
        } else {
            parse_siri_et(r, sink)
        }
    }
    #[inline]
    pub(crate) fn is_gzip(head: &[u8]) -> bool {
        head.len() >= 2 && head[0] == 0x1f && head[1] == 0x8b
    }
    #[cfg(test)]
    mod tests {
        use super::*;
        fn parse(xml: &str) -> (FeedMeta, Vec<RtJourney>) {
            let mut out = Vec::new();
            (parse_siri_et(xml.as_bytes(), |j| out.push(j)).unwrap(), out)
        }
        const DOC: &str = "<?xml version=\"1.0\" encoding=\"utf-8\"?><Siri xmlns=\"http://www.siri.org.uk/siri\" version=\"2.0\"><ServiceDelivery>\
            <ResponseTimestamp>2026-11-20T21:55:05.525534Z</ResponseTimestamp><ProducerRef>test</ProducerRef>\
            <EstimatedTimetableDelivery><ResponseTimestamp>2026-11-20T21:55:06Z</ResponseTimestamp>\
            <EstimatedJourneyVersionFrame><RecordedAtTime>2026-11-20T21:54:51Z</RecordedAtTime>\
            <EstimatedVehicleJourney><RecordedAtTime>2026-11-20T21:54:00Z</RecordedAtTime>\
            <LineRef>ch:1:Line:11:IC1</LineRef><DirectionRef>ch:1:Direction:1</DirectionRef><FramedVehicleJourneyRef>\
            <DataFrameRef>2026-11-20</DataFrameRef><DatedVehicleJourneyRef>ch:1:sjyid:100001:733-001</DatedVehicleJourneyRef>\
            </FramedVehicleJourneyRef><VehicleMode>rail</VehicleMode><PublishedLineName>IC 1</PublishedLineName>\
            <DirectionName>St. Gallen</DirectionName><OriginName>Gen&#232;ve &amp; A&#xE9;roport</OriginName>\
            <OperatorRef>ch:1:sboid:100001</OperatorRef><Monitored>true</Monitored><TrainNumbers><TrainNumberRef>733</TrainNumberRef></TrainNumbers>\
            <RecordedCalls><RecordedCall><StopPointRef>ch:1:sloid:1008</StopPointRef><VisitNumber>1</VisitNumber><StopPointName>Genève</StopPointName>\
            <AimedDepartureTime>2026-11-20T21:42:00Z</AimedDepartureTime><ActualDepartureTime>2026-11-20T21:43:12Z</ActualDepartureTime>\
            <DeparturePlatformName>4</DeparturePlatformName></RecordedCall></RecordedCalls><EstimatedCalls>\
            <EstimatedCall><StopPointRef>ch:1:sloid:7000</StopPointRef><VisitNumber>2</VisitNumber><StopPointName>Bern</StopPointName>\
            <AimedArrivalTime>2026-11-20T23:26:00Z</AimedArrivalTime><ExpectedArrivalTime>2026-11-21T00:28:30+01:00</ExpectedArrivalTime>\
            <ArrivalPlatformName>5</ArrivalPlatformName><ArrivalBoardingActivity>alighting</ArrivalBoardingActivity>\
            <AimedDepartureTime>2026-11-20T23:32:00Z</AimedDepartureTime><ExpectedDepartureTime>2026-11-20T23:33:00Z</ExpectedDepartureTime>\
            <DeparturePlatformName>7</DeparturePlatformName><CallNote>Cancellation</CallNote></EstimatedCall>\
            <EstimatedCall><StopPointRef>ch:1:sloid:3000</StopPointRef><Order>9</Order><VisitNumber>3</VisitNumber><ExtraCall>true</ExtraCall>\
            <Cancellation>true</Cancellation><AimedArrivalTime>2026-11-21T00:28:00Z</AimedArrivalTime><ArrivalPlatformName>33</ArrivalPlatformName>\
            <DepartureStopAssignment><AimedQuayRef>q1</AimedQuayRef><AimedQuayName>31</AimedQuayName>\
            <ExpectedQuayRef>ch:1:sloid:3000:501:34</ExpectedQuayRef><ExpectedQuayName>34</ExpectedQuayName></DepartureStopAssignment>\
            </EstimatedCall></EstimatedCalls><IsCompleteStopSequence>true</IsCompleteStopSequence></EstimatedVehicleJourney>\
            <EstimatedVehicleJourney><LineRef>ch:1:Line:801:101</LineRef><FramedVehicleJourneyRef><DataFrameRef>2026-11-20</DataFrameRef>\
            <DatedVehicleJourneyRef>ch:1:ServiceJourney:801:24125-3541</DatedVehicleJourneyRef></FramedVehicleJourneyRef>\
            <PublishedLineName>101</PublishedLineName><DirectionName>Hinterkappelen</DirectionName><DestinationName>Hinterkappelen, Post</DestinationName>\
            <OperatorRef>ch:1:sboid:100602</OperatorRef><ExtraJourney>true</ExtraJourney><Cancellation>true</Cancellation><Monitored>false</Monitored>\
            <PredictionInaccurate>true</PredictionInaccurate></EstimatedVehicleJourney>\
            </EstimatedJourneyVersionFrame></EstimatedTimetableDelivery></ServiceDelivery></Siri>";
        #[test]
        fn siri_parsing_gzip_overnight_and_errors() {
            let (meta, js) = parse(DOC);
            assert_eq!(
                (meta.source, meta.journeys, meta.timestamp),
                ("siri-et", 2, parse_time(b"2026-11-20T21:55:05Z").unwrap())
            );
            let j = &js[0];
            assert_eq!(
                [
                    &j.journey_ref,
                    &j.operating_day,
                    &j.line_ref,
                    &j.line_name,
                    &j.operator_ref,
                    &j.destination,
                    &j.origin,
                    &j.mode,
                    &j.train_number
                ],
                [
                    "ch:1:sjyid:100001:733-001",
                    "2026-11-20",
                    "ch:1:Line:11:IC1",
                    "IC 1",
                    "ch:1:sboid:100001",
                    "St. Gallen",
                    "Genève & Aéroport",
                    "rail",
                    "733"
                ]
            );
            assert!(
                j.monitored
                    && !j.cancelled
                    && !j.extra
                    && j.recorded_at == parse_time(b"2026-11-20T21:54:00Z").unwrap()
                    && j.calls.len() == 3
            );
            let (c0, c1, c2) = (&j.calls[0], &j.calls[1], &j.calls[2]);
            assert!(
                c0.recorded
                    && c0.aimed_arr.is_none()
                    && c0.actual_dep.unwrap() - c0.aimed_dep.unwrap() == 72
                    && c0.platform == "4"
            );
            assert_eq!((c0.stop_ref.as_str(), c0.order, c0.stop_name.as_str()), ("ch:1:sloid:1008", 1, "Genève"));
            assert!(
                !c1.recorded
                    && !c1.cancelled
                    && !c1.extra_call
                    && c1.expected_arr.unwrap() - c1.aimed_arr.unwrap() == 150
            );
            assert_eq!(
                (
                    c1.expected_dep.unwrap() - c1.aimed_dep.unwrap(),
                    c1.arr_platform.as_str(),
                    c1.platform.as_str(),
                    c1.planned_platform.as_str()
                ),
                (60, "5", "7", "")
            );
            assert!(c2.cancelled && c2.extra_call && c2.order == 9 && c2.aimed_dep.is_none());
            assert_eq!(
                (c2.planned_platform.as_str(), c2.platform.as_str(), c2.quay_ref.as_str(), c2.arr_platform.as_str()),
                ("31", "34", "ch:1:sloid:3000:501:34", "33")
            );
            let j1 = &js[1];
            assert!(
                j1.journey_ref == "ch:1:ServiceJourney:801:24125-3541"
                    && j1.cancelled
                    && j1.extra
                    && !j1.monitored
                    && j1.prediction_inaccurate
            );
            assert_eq!(
                (j1.destination.as_str(), j1.calls.is_empty(), j1.recorded_at),
                ("Hinterkappelen, Post", true, parse_time(b"2026-11-20T21:54:51Z").unwrap())
            );
            let call = "<EstimatedCalls><EstimatedCall><StopPointRef>a</StopPointRef>\
                <AimedDepartureTime>2026-11-20T23:25:30Z</AimedDepartureTime></EstimatedCall></EstimatedCalls>";
            let overnight = format!("<Siri><ServiceDelivery><ResponseTimestamp>2026-11-20T21:55:05Z</ResponseTimestamp><EstimatedTimetableDelivery><EstimatedJourneyVersionFrame>\
                <EstimatedVehicleJourney><FramedVehicleJourneyRef><DataFrameRef>2026-11-20</DataFrameRef><DatedVehicleJourneyRef>x</DatedVehicleJourneyRef>\
                </FramedVehicleJourneyRef>{call}</EstimatedVehicleJourney>\
                <EstimatedVehicleJourney><DatedVehicleJourneyRef>y</DatedVehicleJourneyRef>{call}</EstimatedVehicleJourney>\
                </EstimatedJourneyVersionFrame></EstimatedTimetableDelivery></ServiceDelivery></Siri>");
            let (om, oj) = parse(&overnight);
            assert_eq!(
                (om.journeys, oj[0].operating_day.as_str(), oj[1].journey_ref.as_str(), oj[1].operating_day.as_str()),
                (2, "2026-11-20", "y", "2026-11-21")
            );
            let (date, secs) = kante_core::time::from_unix(oj[0].calls[0].aimed_dep.unwrap());
            assert_eq!((kante_core::time::fmt_date(date).as_str(), secs), ("2026-11-21", 25 * 60 + 30));
            let mut enc = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
            std::io::Write::write_all(&mut enc, DOC.as_bytes()).unwrap();
            let (gz, mut a, mut c) = (enc.finish().unwrap(), Vec::new(), Vec::new());
            let m1 = parse_siri_et_auto(&gz[..], |j| a.push(j)).unwrap();
            parse_siri_et_auto(DOC.as_bytes(), |j| c.push(j)).unwrap();
            assert_eq!((m1, a, c), (meta, js.clone(), js));
            assert!(parse_siri_et(&b"<Siri><EstimatedVehicleJourney><LineRef>x</LineRef"[..], |_| {}).is_err());
            let reply = |x: &str| {
                parse_siri_et(format!("<Siri><ServiceDelivery><ResponseTimestamp>2026-11-20T21:55:05Z</ResponseTimestamp>{x}</ServiceDelivery></Siri>").as_bytes(), |_| {})
            };
            assert!(reply("<Status>true</Status>").is_ok() && reply("<Status>false</Status>").is_err());
            assert!(
                reply("<ErrorCondition><OtherError><ErrorText>down</ErrorText></OtherError></ErrorCondition>").is_err()
            );
            for body in [
                "",
                r#"{"error":"backend"}"#,
                "<!DOCTYPE html><html><body><p>Down for maintenance</p></body></html>",
                "<Siri><ServiceDelivery/></Siri>",
            ] {
                assert!(parse_siri_et_auto(body.as_bytes(), |_| {}).is_err(), "{body:?} is not a feed");
            }
        }
        #[test]
        fn times() {
            let base = 1_795_211_705;
            for (raw, want) in [
                (&b"2026-11-20T21:55:05Z"[..], Some(base)),
                (b"2026-11-20T21:55:05.525534Z", Some(base)),
                (b"2026-11-20T22:55:05+01:00", Some(base)),
                (b"2026-11-20T22:55:05+0100", Some(base)),
                (b" 2026-11-20T16:55:05.1-05:00 ", Some(base)),
                (b"2026-11-20T22:55:05", Some(base)),
                (b"1970-01-01T00:00:00Z", Some(0)),
                (b"2024-02-29T00:00:00Z", Some(1_709_164_800)),
                (b"", None),
                (b"2026-11-20", None),
                (b"2026-13-20T21:55:05Z", None),
                (b"2026-11-20T21:55:05X", None),
            ] {
                assert_eq!(parse_time(raw), want);
            }
            assert_eq!(parse_time(b"2026-07-01T12:00:00"), parse_time(b"2026-07-01T10:00:00Z"));
        }
    }
}

/// Streaming GTFS-RT protobuf parser.
pub mod gtfsrt {
    use crate::model::{FeedMeta, RtCall, RtJourney};
    use anyhow::{bail, Result};
    use std::{borrow::Cow, io::Read};

    struct Pb<'a> {
        b: &'a [u8],
        i: usize,
    }
    enum Val<'a> {
        Varint(u64),
        Bytes(&'a [u8]),
        Fixed,
    }
    impl<'a> Pb<'a> {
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
        fn skip(&mut self, n: usize) -> Result<()> {
            self.i = self
                .i
                .checked_add(n)
                .filter(|&e| e <= self.b.len())
                .ok_or_else(|| anyhow::anyhow!("protobuf: field of {n} bytes runs past end at byte {}", self.i))?;
            Ok(())
        }
        #[inline]
        fn next(&mut self) -> Result<Option<(u32, Val<'a>)>> {
            if self.i >= self.b.len() {
                return Ok(None);
            }
            let key = self.varint()?;
            let val = match key & 7 {
                0 => Val::Varint(self.varint()?),
                1 => self.skip(8).map(|()| Val::Fixed)?,
                5 => self.skip(4).map(|()| Val::Fixed)?,
                2 => {
                    let (len, start) = (self.varint()? as usize, self.i);
                    self.skip(len)?;
                    Val::Bytes(&self.b[start..start + len])
                }
                w => bail!("protobuf: unsupported wire type {w} for field {} at byte {}", key >> 3, self.i),
            };
            Ok(Some(((key >> 3) as u32, val)))
        }
    }
    macro_rules! scan_pb {
        ($bytes:expr, $($arm:tt)*) => {{
            let mut pb = Pb { b: $bytes, i: 0 };
            while let Some(fv) = pb.next()? { match fv { $($arm)* _ => {} } }
        }};
    }
    #[inline]
    fn string(b: &[u8]) -> String {
        String::from_utf8_lossy(b).into_owned()
    }
    fn iso_date(b: &[u8]) -> String {
        if b.len() == 8 && b.iter().all(u8::is_ascii_digit) {
            let s = std::str::from_utf8(b).unwrap();
            format!("{}-{}-{}", &s[0..4], &s[4..6], &s[6..8])
        } else {
            string(b)
        }
    }
    fn stop_time_event(b: &[u8]) -> Result<(Option<i32>, Option<i64>)> {
        let (mut delay, mut time) = (None, None);
        scan_pb!(b, (1, Val::Varint(x)) => delay = Some(x as i64 as i32), (2, Val::Varint(x)) => time = Some(x as i64),);
        Ok((delay, time))
    }
    fn stop_time_update(b: &[u8]) -> Result<RtCall> {
        let mut c = RtCall::default();
        scan_pb!(b,
            (1, Val::Varint(x)) => c.order = x.min(u16::MAX as u64) as u16,
            (2, Val::Bytes(m)) => (c.arr_delay, c.expected_arr) = stop_time_event(m)?,
            (3, Val::Bytes(m)) => (c.dep_delay, c.expected_dep) = stop_time_event(m)?,
            (4, Val::Bytes(s)) => c.stop_ref = string(s),
            (5, Val::Varint(x)) => (c.cancelled, c.no_data) = (x == 1, x == 2),
            (6, Val::Bytes(m)) => scan_pb!(m, (1, Val::Bytes(s)) => c.quay_ref = string(s),),
        );
        Ok(c)
    }
    fn trip_update(b: &[u8], feed_ts: i64) -> Result<RtJourney> {
        let mut j = RtJourney { monitored: true, recorded_at: feed_ts, ..Default::default() };
        scan_pb!(b,
            (1, Val::Bytes(m)) => scan_pb!(m,
                (1, Val::Bytes(s)) => j.trip_id = string(s), (2, Val::Bytes(s)) => j.start_time = string(s),
                (3, Val::Bytes(s)) => j.operating_day = iso_date(s),
                (4, Val::Varint(x)) => (j.cancelled, j.extra) = (matches!(x, 3 | 7), matches!(x, 1 | 5 | 6)),
                (5, Val::Bytes(s)) => j.line_ref = string(s), (8, Val::Bytes(s)) => j.journey_ref = string(s),
            ),
            (2, Val::Bytes(m)) => j.calls.push(stop_time_update(m)?),
            (4, Val::Varint(x)) if x != 0 => (j.recorded_at, j.recorded_at_own) = (x as i64, true),
        );
        Ok(j)
    }

    pub fn parse_gtfs_rt(bytes: &[u8], mut sink: impl FnMut(RtJourney)) -> Result<FeedMeta> {
        let bytes: Cow<[u8]> = if crate::siri::is_gzip(bytes) {
            let mut out = Vec::with_capacity(bytes.len() * 4);
            flate2::read::MultiGzDecoder::new(bytes).read_to_end(&mut out)?;
            Cow::Owned(out)
        } else {
            Cow::Borrowed(bytes)
        };
        let mut meta = FeedMeta { source: "gtfs-rt", ..Default::default() };
        scan_pb!(&bytes, (1, Val::Bytes(m)) => scan_pb!(m, (3, Val::Varint(x)) => meta.timestamp = x as i64, (4, Val::Bytes(s)) => meta.feed_version = string(s),),);
        if meta.timestamp == 0 {
            bail!("GTFS-RT: no header timestamp, not a feed");
        }
        scan_pb!(&bytes, (2, Val::Bytes(m)) => {
            let (mut deleted, mut raw_tu) = (false, None);
            scan_pb!(m, (2, Val::Varint(x)) => deleted = x != 0, (3, Val::Bytes(tu)) => raw_tu = Some(tu),);
            if let (Some(tu), false) = (raw_tu, deleted) {
                meta.journeys += 1;
                sink(trip_update(tu, meta.timestamp)?);
            }
        },);
        Ok(meta)
    }

    #[cfg(test)]
    pub(crate) mod enc {
        pub fn varint(out: &mut Vec<u8>, mut v: u64) {
            loop {
                let b = (v & 0x7f) as u8;
                v >>= 7;
                out.push(if v == 0 { b } else { b | 0x80 });
                if v == 0 {
                    return;
                }
            }
        }
        pub fn bytes(field: u32, b: &[u8]) -> Vec<u8> {
            let mut out = Vec::new();
            varint(&mut out, ((field as u64) << 3) | 2);
            varint(&mut out, b.len() as u64);
            out.extend_from_slice(b);
            out
        }
        pub fn msg(field: u32, parts: &[Vec<u8>]) -> Vec<u8> {
            bytes(field, &parts.concat())
        }
        pub fn s(field: u32, v: &str) -> Vec<u8> {
            bytes(field, v.as_bytes())
        }
        pub fn i(field: u32, v: i64) -> Vec<u8> {
            let mut out = Vec::new();
            varint(&mut out, (field as u64) << 3);
            varint(&mut out, v as u64);
            out
        }
        pub fn stu(seq: i64, stop: &str, arr_delay: Option<i64>, dep_delay: Option<i64>, rel: i64) -> Vec<u8> {
            let mut p = vec![i(1, seq)];
            if let Some(d) = arr_delay {
                p.push(msg(2, &[i(1, d)]));
            }
            if let Some(d) = dep_delay {
                p.push(msg(3, &[i(1, d)]));
            }
            p.extend([s(4, stop), i(5, rel)]);
            msg(2, &p)
        }
        pub fn header(ts: i64, version: &str) -> Vec<u8> {
            msg(1, &[s(1, "2.0"), i(2, 0), i(3, ts), s(4, version)])
        }
        pub fn entity(id: &str, trip: &[Vec<u8>], stus: &[Vec<u8>]) -> Vec<u8> {
            msg(2, &[s(1, id), msg(3, &[&[msg(1, trip)], stus].concat())])
        }
    }
    #[cfg(test)]
    mod tests {
        use super::{enc::*, *};
        fn parse(b: &[u8]) -> (FeedMeta, Vec<RtJourney>) {
            let mut out = Vec::new();
            (parse_gtfs_rt(b, |j| out.push(j)).unwrap(), out)
        }
        #[test]
        fn decodes_trip_updates_header_order_deleted_and_gzip() {
            let mut unknown = Vec::new();
            for (tag, n) in [((15 << 3) | 1, 8), ((16 << 3) | 5, 4)] {
                varint(&mut unknown, tag);
                unknown.resize(unknown.len() + n, 0);
            }
            let abs = msg(
                2,
                &[
                    i(1, 3),
                    msg(2, &[i(2, 1_795_212_000), i(3, 30)]),
                    msg(3, &[i(2, 1_795_212_060)]),
                    s(4, "8507000"),
                    msg(6, &[s(1, "ch:1:sloid:7000:3:5")]),
                    unknown,
                ],
            );
            let head = header(1_795_211_721, "20261118");
            let e1_trip = [
                s(1, ".ojp-91-1-D.1.TA.1063.j26"),
                s(2, "18:25:00"),
                s(3, "20261120"),
                i(4, 0),
                s(5, "91-1-D-j26-1"),
                s(8, "ch:1:sjyid:100001:733-001"),
            ];
            let e1_stus = [
                stu(1, "ch:1:sloid:1026:2:4", None, Some(66), 0),
                stu(2, "ch:1:sloid:1008:3:4", Some(-30), Some(72), 0),
                stu(4, "ch:1:sloid:7000:4:8", None, None, 1),
            ];
            let f = [
                head.clone(),
                entity("e1", &e1_trip, &e1_stus),
                entity("e2", &[s(1, "ojp:added"), s(3, "20261121"), i(4, 1)], &[abs]),
                entity("e3", &[s(1, ".ojp-91-2-H.1.TA.1270.j26"), s(3, "20261120"), i(4, 3)], &[]),
                msg(2, &[s(1, "e4"), msg(5, &[s(1, "x")])]),
            ]
            .concat();
            let (meta, js) = parse(&f);
            assert_eq!(
                meta,
                FeedMeta { timestamp: 1_795_211_721, journeys: 3, source: "gtfs-rt", feed_version: "20261118".into() }
            );
            let j = &js[0];
            assert_eq!(
                [&j.journey_ref, &j.trip_id, &j.operating_day, &j.start_time, &j.line_ref],
                ["ch:1:sjyid:100001:733-001", ".ojp-91-1-D.1.TA.1063.j26", "2026-11-20", "18:25:00", "91-1-D-j26-1"]
            );
            assert!(j.monitored && !j.cancelled && !j.extra && j.recorded_at == 1_795_211_721 && j.calls.len() == 3);
            assert_eq!((j.calls[0].order, j.calls[0].arr_delay, j.calls[0].dep_delay), (1, None, Some(66)));
            assert_eq!(
                (j.calls[1].arr_delay, j.calls[1].dep_delay, j.calls[1].stop_ref.as_str()),
                (Some(-30), Some(72), "ch:1:sloid:1008:3:4")
            );
            assert!(
                j.calls[2].cancelled
                    && j.calls[2].order == 4
                    && j.calls[2].dep_delay.is_none()
                    && js[1].extra
                    && !js[1].cancelled
                    && js[1].operating_day == "2026-11-21"
            );
            let c = &js[1].calls[0];
            assert_eq!(
                (c.expected_arr, c.expected_dep, c.arr_delay, c.dep_delay, c.stop_ref.as_str(), c.quay_ref.as_str()),
                (Some(1_795_212_000), Some(1_795_212_060), None, None, "8507000", "ch:1:sloid:7000:3:5")
            );
            assert!(js[2].cancelled && js[2].journey_ref.is_empty() && js[2].calls.is_empty());
            let head_len = head.len();
            let (lm, ljs) = parse(&[&f[head_len..], &head[..]].concat());
            assert_eq!((lm.timestamp, lm.journeys, lm.feed_version.as_str()), (1_795_211_721, 3, "20261118"));
            assert!(ljs.iter().all(|j| j.recorded_at == 1_795_211_721));
            let (dm, djs) = parse(&[head, msg(2, &[s(1, "del"), msg(3, &[vec![0xff, 0xff]]), i(2, 1)])].concat());
            assert!(dm.journeys == 0 && djs.is_empty());
            let mut enc = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
            std::io::Write::write_all(&mut enc, &f).unwrap();
            assert!(parse(&enc.finish().unwrap()) == (meta, js) && parse_gtfs_rt(&f[..f.len() - 3], |_| {}).is_err());
            for body in ["", r#"{"error":"backend"}"#, "<html><body>Down for maintenance</body></html>"] {
                assert!(parse_gtfs_rt(body.as_bytes(), |_| {}).is_err(), "{body:?} is not a feed");
            }
            assert!(parse_gtfs_rt(&f[head_len..], |_| {}).is_err());
        }
    }
}
