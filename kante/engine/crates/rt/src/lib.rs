//! kante-rt — live data for the Kante engine: SIRI-ET XML and GTFS-RT protobuf
//! fetching, streaming parsing, timetable matching, and immutable `LiveSnapshot`.
//!
//! ```no_run
//! use kante_rt::{FeedKind, Fetcher, LiveSnapshotBuilder, Matcher, Poller};
//! use std::sync::{atomic::AtomicBool, Arc, RwLock};
//! # fn timetable() -> Arc<kante_core::Timetable> { unimplemented!() }
//! let tt = timetable();
//! let matcher = Matcher::new(&tt);
//! let live: Arc<RwLock<Arc<kante_rt::LiveSnapshot>>> = Default::default();
//! let stop = AtomicBool::new(false);
//! let key = std::env::var("KANTE_OTD_KEY").unwrap_or_default();
//! Poller::new(FeedKind::SiriEt).run(
//!     &Fetcher::new(),
//!     &key,
//!     &stop,
//!     |bytes| {
//!         let mut b = LiveSnapshotBuilder::with_capacity(8192);
//!         if b.add_siri_et(&tt, &matcher, &bytes[..]).is_ok() {
//!             *live.write().unwrap() = Arc::new(b.build());
//!         }
//!     },
//!     |err| eprintln!("siri-et: {err}"),
//! );
//! ```

mod feeds;
pub mod matcher;

pub use feeds::{gtfsrt, siri};
pub use fetch::{fetch, FetchError, Fetcher, PollPolicy, Poller};
pub use gtfsrt::parse_gtfs_rt;
pub use matcher::{snapshot, MatchMethod, MatchOptions, MatchedTrip, Matcher, Unmatched, REPORTED_ARR, REPORTED_DEP, REPORTED_SKIP};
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
                FeedKind::SiriEt => "siri-et",
                FeedKind::GtfsRt => "gtfs-rt",
            }
        }
        pub fn path(self) -> &'static str {
            match self {
                FeedKind::SiriEt => "/la/siri-et",
                FeedKind::GtfsRt => "/la/gtfs-rt",
            }
        }
    }
}

/// Polling opentransportdata.swiss with rate limits and error backoff.
pub mod fetch {
    use crate::model::FeedKind;
    use std::collections::VecDeque;
    use std::fmt;
    use std::io::Read;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::OnceLock;
    use std::time::{Duration, Instant};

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
                Self::MissingKey => write!(f, "no API key configured for opentransportdata.swiss; real-time data is off"),
                Self::InvalidKey => write!(f, "the API key contains characters that are not allowed in an HTTP header"),
                Self::Unauthorized => write!(f, "HTTP 401 Unauthorized: API key rejected"),
                Self::Forbidden => write!(f, "HTTP 403 Forbidden: API key not subscribed to this API"),
                Self::RateLimited { retry_after: Some(d) } => write!(f, "HTTP 429 Too Many Requests: retry after {} s", d.as_secs()),
                Self::RateLimited { retry_after: None } => write!(f, "HTTP 429 Too Many Requests: quota exceeded"),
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
        fn default() -> Self { Self::new() }
    }

    impl Fetcher {
        pub fn new() -> Self { Self::with_base_url(DEFAULT_BASE_URL) }

        pub fn with_base_url(base_url: &str) -> Self {
            let config = ureq::Agent::config_builder()
                .user_agent(USER_AGENT)
                .http_status_as_error(false)
                .max_redirects(5)
                .redirect_auth_headers(ureq::config::RedirectAuthHeaders::SameHost)
                .timeout_connect(Some(Duration::from_secs(15)))
                .timeout_global(Some(Duration::from_secs(180)))
                .build();
            Fetcher { agent: ureq::Agent::new_with_config(config), base_url: base_url.trim_end_matches('/').to_string(), max_body: 1 << 30 }
        }

        pub fn url(&self, kind: FeedKind) -> String { format!("{}{}", self.base_url, kind.path()) }

        fn request(&self, kind: FeedKind, api_key: &str) -> Result<ureq::Body, FetchError> {
            let key = api_key.trim();
            if key.is_empty() {
                return Err(FetchError::MissingKey);
            }
            if !key.bytes().all(|b| (0x21..0x7f).contains(&b)) {
                return Err(FetchError::InvalidKey);
            }
            let resp = self
                .agent
                .get(self.url(kind))
                .header("Authorization", format!("Bearer {key}"))
                .header("Accept", match kind { FeedKind::SiriEt => "application/xml", FeedKind::GtfsRt => "application/octet-stream" })
                .call()
                .map_err(|e| FetchError::Transport(e.to_string()))?;
            match resp.status().as_u16() {
                200..=299 => Ok(resp.into_body()),
                401 => Err(FetchError::Unauthorized),
                403 => Err(FetchError::Forbidden),
                429 => {
                    let retry_after = resp.headers().get("retry-after").and_then(|v| v.to_str().ok()).and_then(|v| v.trim().parse::<u64>().ok()).map(Duration::from_secs);
                    Err(FetchError::RateLimited { retry_after })
                }
                code => Err(FetchError::Status(code)),
            }
        }

        pub fn fetch(&self, kind: FeedKind, api_key: &str) -> Result<Vec<u8>, FetchError> {
            self.request(kind, api_key)?.into_with_config().limit(self.max_body).read_to_vec().map_err(|e| FetchError::Transport(e.to_string()))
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
            let (interval, max_per_day) = match kind {
                FeedKind::SiriEt => (60, 3000),
                FeedKind::GtfsRt => (32, 2800),
            };
            PollPolicy {
                interval: Duration::from_secs(interval),
                min_interval: Duration::from_secs(30),
                max_per_day,
                max_backoff: Duration::from_secs(900),
                max_transient_backoff: Duration::from_secs(120),
            }
        }
    }

    /// Rate limiter and backoff for one feed.
    ///
    /// ```no_run
    /// # use kante_rt::{FeedKind, Fetcher, Poller};
    /// # let stop = std::sync::atomic::AtomicBool::new(false);
    /// let mut poller = Poller::new(FeedKind::SiriEt);
    /// poller.run(&Fetcher::new(), "key", &stop, |bytes| { /* parse, match, swap snapshot */ }, |err| eprintln!("{err}"));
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
        pub fn new(kind: FeedKind) -> Self { Self::with_policy(kind, PollPolicy::for_kind(kind)) }
        pub fn with_policy(kind: FeedKind, mut policy: PollPolicy) -> Self {
            policy.interval = policy.interval.max(policy.min_interval);
            policy.max_backoff = policy.max_backoff.max(policy.interval);
            Poller { kind, policy, sent: VecDeque::new(), next_at: None, failures: 0, last_error: None }
        }
        pub fn kind(&self) -> FeedKind { self.kind }
        pub fn policy(&self) -> &PollPolicy { &self.policy }
        pub fn failures(&self) -> u32 { self.failures }
        pub fn last_error(&self) -> Option<&FetchError> { self.last_error.as_ref() }
        pub fn auth_failed(&self) -> bool { self.last_error.as_ref().is_some_and(FetchError::is_auth) }

        pub fn wait(&self, now: Instant) -> Duration {
            let mut at = self.next_at.unwrap_or(now);
            if let Some(&last) = self.sent.back() {
                at = at.max(last + self.policy.min_interval);
            }
            let in_window = self.sent.iter().filter(|&&t| now.saturating_duration_since(t) < DAY).count();
            if in_window >= self.policy.max_per_day as usize && self.policy.max_per_day > 0 {
                at = at.max(self.sent[self.sent.len() - self.policy.max_per_day as usize] + DAY);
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
                Ok(()) => {
                    (self.failures, self.last_error, self.next_at) = (0, None, Some(started + p.interval));
                }
                Err(e) => {
                    self.failures += 1;
                    let exp = p.interval.saturating_mul(1u32 << self.failures.min(8)).min(p.max_backoff);
                    let delay = match e {
                        e if e.is_auth() => p.max_backoff,
                        FetchError::RateLimited { retry_after } => retry_after.unwrap_or(Duration::ZERO).max(exp).max(Duration::from_secs(60)).min(DAY),
                        _ => exp.min(p.max_transient_backoff.max(p.interval)),
                    };
                    (self.next_at, self.last_error) = (Some(now + delay), Some(e.clone()));
                }
            }
        }

        pub fn poll_once(&mut self, fetcher: &Fetcher, api_key: &str, stop: &AtomicBool) -> Option<Result<Vec<u8>, FetchError>> {
            loop {
                if stop.load(Ordering::Relaxed) {
                    return None;
                }
                let wait = self.wait(Instant::now());
                if wait.is_zero() {
                    break;
                }
                std::thread::sleep(wait.min(Duration::from_millis(250)));
            }
            let started = Instant::now();
            self.on_request(started);
            let res = fetcher.fetch(self.kind, api_key);
            self.on_result(started, Instant::now(), res.as_ref().map(|_| ()));
            Some(res)
        }

        pub fn run(&mut self, fetcher: &Fetcher, api_key: &str, stop: &AtomicBool, mut on_data: impl FnMut(Vec<u8>), mut on_error: impl FnMut(&FetchError)) {
            while let Some(res) = self.poll_once(fetcher, api_key, stop) {
                match res {
                    Ok(bytes) => on_data(bytes),
                    Err(e) => on_error(&e),
                }
            }
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use std::io::{BufRead, BufReader, Write};
        use std::net::TcpListener;
        use std::sync::mpsc;

        const S: Duration = Duration::from_secs(1);

        fn serve(responses: Vec<Vec<u8>>) -> (String, mpsc::Receiver<String>) {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let addr = listener.local_addr().unwrap();
            let (tx, rx) = mpsc::channel();
            std::thread::spawn(move || {
                for resp in responses {
                    let Ok((mut sock, _)) = listener.accept() else { return };
                    let (mut head, mut r) = (String::new(), BufReader::new(sock.try_clone().unwrap()));
                    loop {
                        let mut line = String::new();
                        if r.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                            break;
                        }
                        head.push_str(&line);
                    }
                    let _ = tx.send(head);
                    let _ = sock.write_all(&resp);
                    let _ = sock.flush();
                }
            });
            (format!("http://{addr}"), rx)
        }

        fn response(status: &str, headers: &[(&str, &str)], body: &[u8]) -> Vec<u8> {
            let mut out = format!("HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n", body.len()).into_bytes();
            for (k, v) in headers {
                out.extend_from_slice(format!("{k}: {v}\r\n").as_bytes());
            }
            out.extend_from_slice(b"\r\n");
            out.extend_from_slice(body);
            out
        }

        fn header<'a>(head: &'a str, name: &str) -> Option<&'a str> {
            head.lines().find_map(|l| l.split_once(':').and_then(|(k, v)| k.eq_ignore_ascii_case(name).then_some(v.trim())))
        }

        #[test]
        fn request_shape_and_gzip() {
            let xml = b"<Siri><ServiceDelivery/></Siri>".repeat(100);
            let mut enc = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
            enc.write_all(&xml).unwrap();
            let gz = enc.finish().unwrap();
            let (base, rx) = serve(vec![
                response("200 OK", &[("Content-Encoding", "gzip"), ("Content-Type", "application/xml")], &gz),
                response("200 OK", &[], b"\x0a\x00"),
            ]);
            let f = Fetcher::with_base_url(&format!("{base}/"));
            assert_eq!(f.url(FeedKind::SiriEt), format!("{base}/la/siri-et"));
            assert_eq!(f.fetch(FeedKind::SiriEt, " secret-key-123\n").unwrap(), xml);
            let head = rx.recv().unwrap();
            assert!(head.starts_with("GET /la/siri-et HTTP/1.1\r\n"));
            assert_eq!((header(&head, "authorization"), header(&head, "user-agent")), (Some("Bearer secret-key-123"), Some(USER_AGENT)));
            assert!(header(&head, "accept-encoding").unwrap().contains("gzip"));
            let mut body = Vec::new();
            f.open(FeedKind::GtfsRt, "k").unwrap().read_to_end(&mut body).unwrap();
            assert_eq!(body, b"\x0a\x00");
            assert!(rx.recv().unwrap().starts_with("GET /la/gtfs-rt HTTP/1.1\r\n"));
        }

        #[test]
        fn status_mapping() {
            let (base, _rx) = serve(vec![
                response("401 Unauthorized", &[], b"no"),
                response("403 Forbidden", &[], b"no"),
                response("429 Too Many Requests", &[("Retry-After", "17")], b"slow down"),
                response("429 Too Many Requests", &[], b""),
                response("503 Service Unavailable", &[], b""),
            ]);
            let f = Fetcher::with_base_url(&base);
            let get = || f.fetch(FeedKind::SiriEt, "k").unwrap_err();
            assert_eq!(get(), FetchError::Unauthorized);
            assert_eq!(get(), FetchError::Forbidden);
            assert_eq!(get(), FetchError::RateLimited { retry_after: Some(17 * S) });
            assert_eq!(get(), FetchError::RateLimited { retry_after: None });
            assert_eq!(get(), FetchError::Status(503));
            assert!(matches!(get(), FetchError::Transport(_)));
            assert!(FetchError::Unauthorized.to_string().contains("401") && FetchError::Forbidden.to_string().contains("403"));
            assert!(FetchError::RateLimited { retry_after: Some(17 * S) }.to_string().contains("17 s"));
        }

        #[test]
        fn redirect_keeps_the_token_on_the_same_host() {
            let (base, rx) = serve(vec![response("302 Found", &[("Location", "/v2/siri-et")], b""), response("200 OK", &[], b"ok")]);
            assert_eq!(Fetcher::with_base_url(&base).fetch(FeedKind::SiriEt, "k").unwrap(), b"ok");
            assert!(rx.recv().unwrap().starts_with("GET /la/siri-et "));
            let second = rx.recv().unwrap();
            assert!(second.starts_with("GET /v2/siri-et ") && header(&second, "authorization") == Some("Bearer k"));
        }

        #[test]
        fn no_request_without_a_usable_key() {
            let f = Fetcher::with_base_url("http://127.0.0.1:9");
            assert_eq!(f.fetch(FeedKind::SiriEt, "  ").unwrap_err(), FetchError::MissingKey);
            assert_eq!(f.fetch(FeedKind::SiriEt, "a b").unwrap_err(), FetchError::InvalidKey);
            assert_eq!(f.fetch(FeedKind::SiriEt, "a\r\nX-Evil: 1").unwrap_err(), FetchError::InvalidKey);
            let err: anyhow::Error = f.fetch(FeedKind::GtfsRt, "").unwrap_err().into();
            assert_eq!(err.downcast_ref::<FetchError>(), Some(&FetchError::MissingKey));
        }

        #[test]
        fn poller_cadence_and_backoff() {
            let (t0, mut p) = (Instant::now(), Poller::new(FeedKind::SiriEt));
            assert_eq!(p.wait(t0), Duration::ZERO);
            p.on_request(t0);
            p.on_result(t0, t0 + 8 * S, Ok(()));
            assert_eq!((p.wait(t0 + 8 * S), p.wait(t0 + 61 * S)), (52 * S, Duration::ZERO));
            let t1 = t0 + 60 * S;
            p.on_request(t1);
            p.on_result(t1, t1 + S, Err(&FetchError::Status(503)));
            assert_eq!(p.wait(t1 + S), 120 * S);
            let t2 = t1 + 121 * S;
            p.on_request(t2);
            p.on_result(t2, t2, Err(&FetchError::Transport("x".into())));
            assert_eq!((p.wait(t2), p.failures()), (120 * S, 2));
            for _ in 0..10 {
                p.on_result(t2, t2, Err(&FetchError::Status(500)));
            }
            assert_eq!(p.wait(t2), 120 * S);
            p.on_result(t2, t2, Err(&FetchError::Unauthorized));
            assert_eq!(p.wait(t2), 900 * S);
            let t3 = t2 + 1000 * S;
            p.on_request(t3);
            p.on_result(t3, t3 + S, Ok(()));
            assert_eq!((p.failures(), p.wait(t3 + S), p.last_error().is_none()), (0, 59 * S, true));
        }

        #[test]
        fn poller_rate_limit_and_auth() {
            let (t0, mut p) = (Instant::now(), Poller::new(FeedKind::GtfsRt));
            p.on_request(t0);
            p.on_result(t0, t0, Err(&FetchError::RateLimited { retry_after: Some(300 * S) }));
            assert_eq!(p.wait(t0), 300 * S);
            p.on_result(t0, t0, Ok(()));
            p.on_result(t0, t0, Err(&FetchError::RateLimited { retry_after: None }));
            assert_eq!((p.wait(t0), p.auth_failed()), (64 * S, false));
            p.on_result(t0, t0, Err(&FetchError::Unauthorized));
            assert_eq!((p.auth_failed(), p.wait(t0)), (true, 900 * S));
        }

        #[test]
        fn poller_never_exceeds_the_limits() {
            let policy = PollPolicy { interval: S, min_interval: 30 * S, max_per_day: 3, max_backoff: 900 * S, max_transient_backoff: 120 * S };
            let mut p = Poller::with_policy(FeedKind::SiriEt, policy);
            assert_eq!(p.policy().interval, 30 * S);
            let t0 = Instant::now();
            let (mut now, mut times) = (t0, Vec::new());
            for _ in 0..5 {
                now += p.wait(now);
                p.on_request(now);
                p.on_result(now, now, Ok(()));
                times.push(now.duration_since(t0).as_secs());
            }
            assert_eq!(times, vec![0, 30, 60, 86_400, 86_430]);
            for kind in [FeedKind::SiriEt, FeedKind::GtfsRt] {
                let (mut p, mut now, mut n, mut last) = (Poller::new(kind), t0, 0u32, None::<Instant>);
                while now.duration_since(t0) < DAY {
                    now += p.wait(now);
                    if let Some(l) = last {
                        assert!(now.duration_since(l) >= 30 * S);
                    }
                    last = Some(now);
                    p.on_request(now);
                    p.on_result(now, now, Ok(()));
                    n += 1;
                }
                assert!(n <= 3000, "{kind:?}: {n} requests");
            }
        }

        #[test]
        fn poller_run_stops() {
            let (base, _rx) = serve(vec![response("200 OK", &[], b"one")]);
            let (f, stop, mut p, mut got) = (Fetcher::with_base_url(&base), AtomicBool::new(false), Poller::new(FeedKind::SiriEt), Vec::new());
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
            assert_eq!(got, vec![b"one".to_vec()]);
        }
    }
}
