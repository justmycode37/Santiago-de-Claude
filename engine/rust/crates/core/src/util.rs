//! Shared utilities: FNV-1a hashing, CSR builder, CLI arg parser, `dsu`, `pool`, `swiss`, `text`, `time`, `hours`.

/// 64-bit FNV-1a streaming hasher for cache fingerprints and compact lookup hashes.
#[derive(Clone, Copy, Debug)]
pub struct Fnv(pub u64);

impl Default for Fnv {
    fn default() -> Self {
        Self::new()
    }
}

impl Fnv {
    pub const OFFSET: u64 = 0xcbf2_9ce4_8422_2325;
    pub const PRIME: u64 = 0x0000_0100_0000_01b3;

    #[inline]
    pub const fn new() -> Self {
        Fnv(Self::OFFSET)
    }
    #[inline]
    pub fn mix(&mut self, v: u64) {
        self.0 = (self.0 ^ v).wrapping_mul(Self::PRIME);
    }
    #[inline]
    pub fn bytes(&mut self, b: &[u8]) {
        for &x in b {
            self.mix(x as u64);
        }
    }
    #[inline]
    pub fn bytes_ci(s: &str) -> u64 {
        let mut h = Self::new();
        for &b in s.as_bytes() {
            h.mix(b.to_ascii_lowercase() as u64);
        }
        h.0
    }
}

/// Builds undirected CSR incidence lists `(off, adj)` from edge endpoints `(a, b)`.
pub fn build_csr(n_nodes: usize, ends: impl ExactSizeIterator<Item = (u32, u32)> + Clone) -> (Vec<u32>, Vec<u32>) {
    let mut off = vec![0u32; n_nodes + 1];
    for (a, b) in ends.clone() {
        off[a as usize + 1] += 1;
        if b != a {
            off[b as usize + 1] += 1;
        }
    }
    for i in 0..n_nodes {
        off[i + 1] += off[i];
    }
    let (mut pos, mut adj) = (off.clone(), vec![0u32; off[n_nodes] as usize]);
    for (e, (a, b)) in ends.enumerate() {
        let (a, b) = (a as usize, b as usize);
        adj[pos[a] as usize] = e as u32;
        pos[a] += 1;
        if b != a {
            adj[pos[b] as usize] = e as u32;
            pos[b] += 1;
        }
    }
    (off, adj)
}

/// Minimal `--flag [value]` CLI flag parser shared across engine binaries.
#[derive(Clone, Debug, Default)]
pub struct Args {
    flags: Vec<(String, Option<String>)>,
}

impl Args {
    pub fn parse(raw: &[String]) -> anyhow::Result<Args> {
        let (mut flags, mut i) = (Vec::new(), 0);
        while i < raw.len() {
            let a = &raw[i];
            let Some(name) = a.strip_prefix("--") else { anyhow::bail!("unexpected argument {a:?}") };
            if let Some((k, v)) = name.split_once('=') {
                flags.push((k.to_string(), Some(v.to_string())));
            } else if i + 1 < raw.len() && !raw[i + 1].starts_with("--") {
                flags.push((name.to_string(), Some(raw[i + 1].clone())));
                i += 1;
            } else {
                flags.push((name.to_string(), None));
            }
            i += 1;
        }
        Ok(Args { flags })
    }
    pub fn get(&self, name: &str) -> Option<&str> {
        self.flags.iter().find(|f| f.0 == name).and_then(|f| f.1.as_deref())
    }
    pub fn has(&self, name: &str) -> bool {
        self.flags.iter().any(|f| f.0 == name)
    }
    pub fn data_dir(&self) -> std::path::PathBuf {
        self.get("data")
            .map(std::path::PathBuf::from)
            .or_else(|| std::env::var_os("KANTE_DATA").map(std::path::PathBuf::from))
            .unwrap_or_else(|| std::path::PathBuf::from("data"))
    }
}

/// Union–find over `0..n` keeping the smaller root with path halving.
pub mod dsu {
    #[derive(Clone, Debug)]
    pub struct Dsu {
        parent: Vec<u32>,
    }

    impl Dsu {
        pub fn new(n: usize) -> Self {
            assert!(n <= u32::MAX as usize, "Dsu holds at most u32::MAX elements");
            Dsu { parent: (0..n as u32).collect() }
        }
        pub fn len(&self) -> usize {
            self.parent.len()
        }
        pub fn is_empty(&self) -> bool {
            self.parent.is_empty()
        }
        #[inline]
        pub fn find(&mut self, mut x: u32) -> u32 {
            while self.parent[x as usize] != x {
                let up = self.parent[self.parent[x as usize] as usize];
                self.parent[x as usize] = up;
                x = up;
            }
            x
        }
        #[inline]
        pub fn union(&mut self, a: u32, b: u32) -> bool {
            let (ra, rb) = (self.find(a), self.find(b));
            if ra == rb {
                return false;
            }
            let (lo, hi) = if ra < rb { (ra, rb) } else { (rb, ra) };
            self.parent[hi as usize] = lo;
            true
        }
        pub fn roots(&mut self) -> Vec<u32> {
            (0..self.parent.len() as u32).map(|x| self.find(x)).collect()
        }
    }
}

/// Shared reusable scratch-buffer pool with idle trimming.
pub mod pool {
    use std::sync::{Mutex, Once};
    use std::time::Duration;
    #[cfg(not(all(target_arch = "wasm32", target_os = "unknown")))]
    use std::time::Instant;
    #[cfg(all(target_arch = "wasm32", target_os = "unknown"))]
    use web_time::Instant;

    pub struct Pool<T: Send + 'static> {
        idle: Mutex<Vec<(Instant, Box<T>)>>,
        make: fn() -> T,
        listed: Once,
    }
    trait Trim: Sync {
        fn trim(&self, now: Instant, after: Duration) -> usize;
    }
    static POOLS: Mutex<Vec<&'static dyn Trim>> = Mutex::new(Vec::new());

    impl<T: Send + 'static> Pool<T> {
        pub const fn new(make: fn() -> T) -> Self {
            Pool { idle: Mutex::new(Vec::new()), make, listed: Once::new() }
        }
        pub fn take(&'static self) -> Box<T> {
            self.listed.call_once(|| POOLS.lock().unwrap_or_else(|e| e.into_inner()).push(self));
            self.idle
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .pop()
                .map(|(_, s)| s)
                .unwrap_or_else(|| Box::new((self.make)()))
        }
        pub fn give(&'static self, s: Box<T>) {
            self.idle.lock().unwrap_or_else(|e| e.into_inner()).push((Instant::now(), s));
        }
        pub fn with<R>(&'static self, f: impl FnOnce(&mut T) -> R) -> R {
            let mut s = self.take();
            let r = f(&mut s);
            self.give(s);
            r
        }
    }

    impl<T: Send + 'static> Trim for Pool<T> {
        fn trim(&self, now: Instant, after: Duration) -> usize {
            let old: Vec<_> = {
                let mut idle = self.idle.lock().unwrap_or_else(|e| e.into_inner());
                let (keep, old) = std::mem::take(&mut *idle)
                    .into_iter()
                    .partition(|(t, _)| now.saturating_duration_since(*t) < after);
                *idle = keep;
                old
            };
            old.len()
        }
    }

    pub fn trim(after: Duration) -> usize {
        let (pools, now) = (POOLS.lock().unwrap_or_else(|e| e.into_inner()).clone(), Instant::now());
        pools.iter().map(|p| p.trim(now, after)).sum()
    }

    /// Release freed heap memory back to the OS immediately (glibc keeps freed blocks up to 32 MB until trimmed).
    pub fn released() {
        #[cfg(all(target_os = "linux", target_env = "gnu"))]
        // SAFETY: malloc_trim only releases free heap memory; no Rust object is touched.
        unsafe {
            libc::malloc_trim(0);
        }
        #[cfg(target_vendor = "apple")]
        {
            extern "C" {
                fn malloc_zone_pressure_relief(zone: *mut std::ffi::c_void, goal: usize) -> usize;
            }
            // SAFETY: as above, for all zones.
            unsafe { malloc_zone_pressure_relief(std::ptr::null_mut(), 0) };
        }
        #[cfg(target_os = "android")]
        {
            extern "C" {
                fn mallopt(what: i32, value: i32) -> i32;
            }
            const M_PURGE: i32 = -101;
            // SAFETY: as above.
            unsafe { mallopt(M_PURGE, 0) };
        }
    }
}

/// Swiss LV95 coordinate conversion and swisstopo CSV splitting.
pub mod swiss {
    use crate::geo::LatLon;

    pub const LV95_E: std::ops::RangeInclusive<f64> = 2_480_000.0..=2_840_000.0;
    pub const LV95_N: std::ops::RangeInclusive<f64> = 1_070_000.0..=1_300_000.0;

    pub fn lv95_to_wgs84(e: f64, n: f64) -> LatLon {
        let (y, x) = ((e - 2_600_000.0) / 1e6, (n - 1_200_000.0) / 1e6);
        let lon = 2.6779094 + 4.728982 * y + 0.791484 * y * x + 0.1306 * y * x * x - 0.0436 * y * y * y;
        let lat =
            16.9023892 + 3.238272 * x - 0.270978 * y * y - 0.002528 * x * x - 0.0447 * y * y * x - 0.0140 * x * x * x;
        LatLon::from_deg(lat * 100.0 / 36.0, lon * 100.0 / 36.0)
    }

    pub fn split_csv(line: &str, sep: u8, out: &mut Vec<String>) {
        out.clear();
        let b = line.trim_end_matches(['\r', '\n']).as_bytes();
        let mut i = 0;
        loop {
            let mut f = Vec::new();
            if b.get(i) == Some(&b'"') {
                i += 1;
                while i < b.len() {
                    if b[i] == b'"' {
                        if b.get(i + 1) == Some(&b'"') {
                            f.push(b'"');
                            i += 2;
                            continue;
                        }
                        i += 1;
                        break;
                    }
                    f.push(b[i]);
                    i += 1;
                }
            }
            while i < b.len() && b[i] != sep {
                f.push(b[i]);
                i += 1;
            }
            out.push(String::from_utf8(f).unwrap_or_else(|e| String::from_utf8_lossy(e.as_bytes()).into_owned()));
            if i >= b.len() {
                break;
            }
            i += 1;
        }
    }
}

/// Diacritic-folding lowercase alphanumeric text normalization.
pub mod text {
    pub fn normalize(s: &str) -> String {
        let mut out = String::with_capacity(s.len());
        let mut space = true;
        for ch in s.chars() {
            if is_mark(ch) {
                continue;
            }
            let folded = match ch {
                'ä' | 'à' | 'á' | 'â' | 'ã' | 'å' | 'Ä' | 'À' | 'Á' | 'Â' | 'Ã' | 'Å' | 'ą' | 'ă' | 'Ą' | 'Ă' => {
                    "a"
                }
                'ö' | 'ò' | 'ó' | 'ô' | 'õ' | 'ø' | 'Ö' | 'Ò' | 'Ó' | 'Ô' | 'Õ' | 'Ø' | 'ő' | 'Ő' => "o",
                'ü' | 'ù' | 'ú' | 'û' | 'Ü' | 'Ù' | 'Ú' | 'Û' | 'ű' | 'ů' | 'Ű' | 'Ů' => "u",
                'é' | 'è' | 'ê' | 'ë' | 'É' | 'È' | 'Ê' | 'Ë' | 'ě' | 'ę' | 'Ě' | 'Ę' => "e",
                'í' | 'ì' | 'î' | 'ï' | 'Í' | 'Ì' | 'Î' | 'Ï' | 'ı' => "i",
                'ç' | 'Ç' | 'č' | 'ć' | 'Č' | 'Ć' => "c",
                'ñ' | 'Ñ' | 'ň' | 'ń' | 'Ň' | 'Ń' => "n",
                'ý' | 'ÿ' | 'Ý' | 'Ÿ' => "y",
                'ž' | 'ż' | 'ź' | 'Ž' | 'Ż' | 'Ź' => "z",
                'š' | 'ś' | 'ș' | 'ş' | 'Š' | 'Ś' | 'Ș' | 'Ş' => "s",
                'ł' | 'ľ' | 'ĺ' | 'Ł' | 'Ľ' | 'Ĺ' => "l",
                'ř' | 'Ř' => "r",
                'ț' | 'ţ' | 'ť' | 'Ț' | 'Ţ' | 'Ť' => "t",
                'ď' | 'Ď' | 'đ' | 'Đ' => "d",
                'ğ' | 'Ğ' => "g",
                'ß' | 'ẞ' => "ss",
                'æ' | 'Æ' => "ae",
                'œ' | 'Œ' => "oe",
                _ => "",
            };
            if !folded.is_empty() {
                out.push_str(folded);
                space = false;
            } else if ch.is_alphanumeric() {
                out.extend(ch.to_lowercase().filter(|&c| !is_mark(c)));
                space = false;
            } else if !space {
                out.push(' ');
                space = true;
            }
        }
        while out.ends_with(' ') {
            out.pop();
        }
        out
    }

    pub fn is_mark(c: char) -> bool {
        matches!(c, '\u{300}'..='\u{36f}' | '\u{1ab0}'..='\u{1aff}' | '\u{1dc0}'..='\u{1dff}' | '\u{20d0}'..='\u{20ff}' | '\u{fe20}'..='\u{fe2f}')
    }
}

/// Service days and Europe/Zurich wall-clock conversions.
pub mod time {
    use chrono::{Datelike, NaiveDate, TimeZone, Timelike};
    use chrono_tz::Europe::Zurich;

    pub type Date = i32;
    pub type Secs = i32;
    pub const DAY: Secs = 86_400;

    fn epoch() -> NaiveDate {
        NaiveDate::from_ymd_opt(1970, 1, 1).unwrap()
    }
    pub fn date_from_ymd(y: i32, m: u32, d: u32) -> Option<Date> {
        NaiveDate::from_ymd_opt(y, m, d).map(|n| (n - epoch()).num_days() as Date)
    }
    pub fn parse_date(s: &str) -> Option<Date> {
        let digits: String = s.chars().filter(|c| c.is_ascii_digit()).collect();
        (digits.len() == 8)
            .then(|| date_from_ymd(digits[0..4].parse().ok()?, digits[4..6].parse().ok()?, digits[6..8].parse().ok()?))
            .flatten()
    }
    pub fn naive(date: Date) -> NaiveDate {
        epoch() + chrono::Duration::days(date as i64)
    }
    pub fn fmt_date(date: Date) -> String {
        naive(date).format("%Y-%m-%d").to_string()
    }
    pub fn weekday(date: Date) -> u32 {
        naive(date).weekday().num_days_from_monday()
    }
    pub fn service_day_start_unix(date: Date) -> i64 {
        let noon = naive(date).and_hms_opt(12, 0, 0).unwrap();
        Zurich.from_local_datetime(&noon).single().expect("noon is never ambiguous").timestamp() - 12 * 3600
    }
    pub fn to_unix(date: Date, secs: Secs) -> i64 {
        service_day_start_unix(date) + secs as i64
    }
    pub fn from_unix(unix: i64) -> (Date, Secs) {
        let local = Zurich.timestamp_opt(unix, 0).single().expect("valid timestamp");
        let date = (local.date_naive() - epoch()).num_days() as Date;
        (date, (unix - service_day_start_unix(date)) as Secs)
    }
    pub fn local_hour(unix: i64) -> Option<u8> {
        Zurich.timestamp_opt(unix, 0).single().map(|t| t.hour() as u8)
    }
    pub fn parse_hms(s: &str) -> Option<Secs> {
        let (mut parts, mut idx, mut any) = ([0i32; 3], 0usize, false);
        for &c in s.as_bytes() {
            match c {
                b'0'..=b'9' => {
                    parts[idx] = parts[idx] * 10 + (c - b'0') as i32;
                    any = true;
                }
                b':' if idx < 2 => idx += 1,
                b' ' => {}
                _ => return None,
            }
        }
        (any && idx == 2).then_some(parts[0] * 3600 + parts[1] * 60 + parts[2])
    }
    pub fn fmt_iso(unix: i64) -> String {
        Zurich.timestamp_opt(unix, 0).single().expect("valid timestamp").to_rfc3339()
    }
    pub fn parse_iso(s: &str) -> Option<i64> {
        if let Ok(dt) = chrono::DateTime::parse_from_rfc3339(s) {
            return Some(dt.timestamp());
        }
        for f in ["%Y-%m-%dT%H:%M:%S", "%Y-%m-%dT%H:%M", "%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M"] {
            if let Ok(n) = chrono::NaiveDateTime::parse_from_str(s, f) {
                return Zurich.from_local_datetime(&n).earliest().map(|d| d.timestamp());
            }
        }
        None
    }
}

/// Conservative parser for OSM `opening_hours` and `*:conditional` closing rules.
pub mod hours {
    use serde::{Deserialize, Serialize};

    #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
    pub struct WalkTime {
        pub month: u8,
        pub mday: u8,
        pub wday: u8,
        pub minute: u16,
    }

    impl WalkTime {
        pub fn from_unix(t: i64) -> WalkTime {
            use chrono::{Datelike, TimeZone, Timelike};
            let dt = chrono_tz::Europe::Zurich
                .timestamp_opt(t, 0)
                .single()
                .unwrap_or_else(|| chrono_tz::Europe::Zurich.timestamp_opt(0, 0).unwrap());
            WalkTime {
                month: dt.month() as u8,
                mday: dt.day() as u8,
                wday: dt.weekday().num_days_from_monday() as u8,
                minute: (dt.hour() * 60 + dt.minute()) as u16,
            }
        }
        fn day_before(self) -> WalkTime {
            const LEN: [u8; 13] = [0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
            let (month, mday) = if self.mday > 1 {
                (self.month, self.mday - 1)
            } else {
                let m = if self.month == 1 { 12 } else { self.month - 1 };
                (m, LEN[m as usize])
            };
            WalkTime { month, mday, wday: (self.wday + 6) % 7, minute: self.minute }
        }
        fn ordinal(self) -> u16 {
            self.month as u16 * 32 + self.mday as u16
        }
    }

    #[derive(Clone, Debug, Default, PartialEq)]
    struct Rule {
        dates: Vec<(u16, u16)>,
        wdays: u8,
        times: Vec<(u16, u16)>,
        off: bool,
        additional: bool,
    }

    impl Rule {
        fn on(&self, t: WalkTime) -> bool {
            let o = t.ordinal();
            (self.wdays == 0 || self.wdays & (1 << t.wday) != 0)
                && (self.dates.is_empty()
                    || self.dates.iter().any(|&(a, b)| if a <= b { o >= a && o <= b } else { o >= a || o <= b }))
        }
    }

    #[derive(Clone, Debug, PartialEq)]
    pub struct Hours {
        sets: Vec<Vec<Rule>>,
        closed_when: bool,
    }

    impl Hours {
        fn set_holds(rules: &[Rule], t: WalkTime) -> bool {
            if rules.is_empty() {
                return true;
            }
            let ranges = |d: WalkTime| -> Option<Vec<(u16, u16)>> {
                let mut cur: Option<Vec<(u16, u16)>> = None;
                for r in rules.iter().filter(|r| r.on(d)) {
                    let add = if r.off {
                        Vec::new()
                    } else if r.times.is_empty() {
                        vec![(0, 1440)]
                    } else {
                        r.times.clone()
                    };
                    match (&mut cur, r.additional, r.off) {
                        (Some(c), true, false) => c.extend(add),
                        _ => cur = Some(add),
                    }
                }
                cur
            };
            let m = t.minute;
            ranges(t).is_some_and(|v| v.iter().any(|&(a, b)| m >= a && m < b))
                || ranges(t.day_before())
                    .is_some_and(|v| v.iter().any(|&(a, b)| b > 1440 && m + 1440 >= a.max(1440) && m + 1440 < b))
        }
        pub fn closed_at(&self, t: WalkTime) -> bool {
            self.sets.iter().any(|s| Self::set_holds(s, t)) == self.closed_when
        }
    }

    const MONTHS: [&str; 12] = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];
    const DAYS: [&str; 7] = ["mo", "tu", "we", "th", "fr", "sa", "su"];

    struct P<'a> {
        s: &'a [u8],
        i: usize,
    }

    impl<'a> P<'a> {
        fn ws(&mut self) {
            while self.i < self.s.len() && self.s[self.i] == b' ' {
                self.i += 1;
            }
        }
        fn eof(&mut self) -> bool {
            self.ws();
            self.i >= self.s.len()
        }
        fn eat(&mut self, c: u8) -> bool {
            self.ws();
            if self.s.get(self.i) == Some(&c) {
                self.i += 1;
                true
            } else {
                false
            }
        }
        fn word(&mut self) -> Option<String> {
            self.ws();
            let st = self.i;
            while self.i < self.s.len() && self.s[self.i].is_ascii_alphabetic() {
                self.i += 1;
            }
            (self.i > st).then(|| String::from_utf8_lossy(&self.s[st..self.i]).to_ascii_lowercase())
        }
        fn num(&mut self) -> Option<u16> {
            self.ws();
            let st = self.i;
            while self.i < self.s.len() && self.s[self.i].is_ascii_digit() {
                self.i += 1;
            }
            if self.i == st || self.i - st > 2 {
                self.i = st;
                return None;
            }
            std::str::from_utf8(&self.s[st..self.i]).ok()?.parse().ok()
        }
        fn peek_word(&mut self) -> Option<String> {
            let save = self.i;
            let w = self.word();
            self.i = save;
            w
        }
        fn peek_month(&mut self) -> bool {
            self.peek_word().is_some_and(|w| MONTHS.contains(&w.as_str()))
        }
        fn peek_day(&mut self) -> bool {
            self.peek_word().is_some_and(|w| DAYS.contains(&w.as_str()) || w == "ph" || w == "sh")
        }
        fn peek_time(&mut self) -> bool {
            self.ws();
            let r = &self.s[self.i.min(self.s.len())..];
            r.len() >= 4
                && r[0].is_ascii_digit()
                && (r[1] == b':' || (r[1].is_ascii_digit() && r.get(2) == Some(&b':')))
        }
        fn time(&mut self) -> Option<u16> {
            let h = self.num()?;
            self.eat(b':').then_some(())?;
            let m = self.num()?;
            (h <= 24 && m < 60 && h * 60 + m <= 1440).then_some(h * 60 + m)
        }
        fn month_day(&mut self) -> Option<(u16, u16)> {
            let w = self.word()?;
            let m = MONTHS.iter().position(|&x| x == w)? as u16 + 1;
            let save = self.i;
            match self.num() {
                Some(d) if (1..=31).contains(&d) && self.s.get(self.i) != Some(&b':') => Some((m, d)),
                Some(_) => {
                    self.i = save;
                    Some((m, 0))
                }
                None => Some((m, 0)),
            }
        }
    }

    fn rule(p: &mut P, ph: &mut bool) -> Option<Rule> {
        let mut r = Rule::default();
        while p.peek_month() {
            let (m0, d0) = p.month_day()?;
            let (m1, d1) = if p.eat(b'-') {
                if p.peek_month() {
                    p.month_day()?
                } else {
                    (d0 != 0).then_some((m0, p.num()?))?
                }
            } else {
                (m0, d0)
            };
            r.dates.push((m0 * 32 + if d0 == 0 { 1 } else { d0 }, m1 * 32 + if d1 == 0 { 31 } else { d1 }));
            let save = p.i;
            if !p.eat(b',') {
                break;
            }
            if !p.peek_month() {
                p.i = save;
                break;
            }
        }
        while p.peek_day() {
            let w = p.word()?;
            if w == "ph" || w == "sh" {
                *ph = true;
            } else {
                let d0 = DAYS.iter().position(|&x| x == w)?;
                let d1 = if p.eat(b'-') {
                    let w1 = p.word()?;
                    DAYS.iter().position(|&x| x == w1)?
                } else {
                    d0
                };
                let mut d = d0;
                loop {
                    r.wdays |= 1 << d;
                    if d == d1 {
                        break;
                    }
                    d = (d + 1) % 7;
                }
            }
            if !p.eat(b',') {
                break;
            }
            if !p.peek_day() {
                return None;
            }
        }
        if p.peek_time() {
            loop {
                let a = p.time()?;
                p.eat(b'-').then_some(())?;
                let mut b = p.time()?;
                if b <= a {
                    b += 1440;
                }
                r.times.push((a, b));
                let save = p.i;
                if !(p.eat(b',') && p.peek_time()) {
                    p.i = save;
                    break;
                }
            }
        } else if matches!(p.peek_word().as_deref(), Some("off" | "closed")) {
            p.word();
            r.off = true;
        }
        Some(r)
    }

    fn rules(s: &str, closing: bool) -> Option<Vec<Rule>> {
        let s = s.trim();
        if s.is_empty() || s.len() > 400 {
            return None;
        }
        let mut out = Vec::new();
        for part in s.split(';') {
            let trimmed = part.trim();
            if trimmed.is_empty() {
                continue;
            }
            if trimmed == "24/7" {
                out.push(Rule { times: vec![(0, 1440)], ..Rule::default() });
                continue;
            }
            let (mut p, mut additional) = (P { s: part.as_bytes(), i: 0 }, false);
            loop {
                let mut ph = false;
                let mut r = rule(&mut p, &mut ph)?;
                if (ph && (!r.off || closing)) || (r == Rule::default() && !ph) {
                    return None;
                }
                r.additional = additional;
                if !ph {
                    out.push(r);
                }
                if p.eof() {
                    break;
                }
                p.eat(b',').then_some(())?;
                additional = true;
            }
        }
        (!out.is_empty()).then_some(out)
    }

    pub fn parse_opening_hours(s: &str) -> Option<Hours> {
        if s.trim() == "24/7" {
            return Some(Hours { sets: vec![Vec::new()], closed_when: false });
        }
        Some(Hours { sets: vec![rules(s, false)?], closed_when: false })
    }

    pub fn parse_closing_condition(s: &str) -> Option<Hours> {
        let mut all = Vec::new();
        for part in split_conditions(s) {
            let (value, cond) = part.split_once('@')?;
            match value.trim() {
                "no" | "private" => {}
                "yes" | "permissive" | "designated" | "official" => return None,
                _ => continue,
            }
            all.push(rules(cond.trim().trim_start_matches('(').trim_end_matches(')'), true)?);
        }
        (!all.is_empty()).then_some(Hours { sets: all, closed_when: true })
    }

    fn split_conditions(s: &str) -> Vec<&str> {
        let (mut out, mut depth, mut start) = (Vec::new(), 0i32, 0usize);
        for (i, c) in s.char_indices() {
            match c {
                '(' => depth += 1,
                ')' => depth -= 1,
                ';' if depth == 0 => {
                    out.push(&s[start..i]);
                    start = i + 1;
                }
                _ => {}
            }
        }
        out.push(&s[start..]);
        out.into_iter().filter(|p| !p.trim().is_empty()).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geo::LatLon;

    #[test]
    fn dsu_sets() {
        let mut d = dsu::Dsu::new(6);
        assert!(d.union(4, 2) && d.union(2, 5) && !d.union(5, 4) && d.union(3, 1));
        assert_eq!(d.roots(), [0, 1, 2, 1, 2, 2]);
        assert_eq!(d.len(), 6);
    }

    #[test]
    fn pool_reuses_and_trims() {
        use std::time::Duration;
        static P: pool::Pool<Vec<u32>> = pool::Pool::new(|| vec![0; 4]);
        let a = P.with(|v| {
            v[0] = 7;
            v.as_ptr() as usize
        });
        assert_eq!(P.with(|v| (v.as_ptr() as usize, v[0])), (a, 7));
        let (x, y) = (P.take(), P.take());
        assert_ne!(x.as_ptr(), y.as_ptr());
        P.give(x);
        P.give(y);
        assert_eq!(pool::trim(Duration::from_secs(3600)), 0);
        assert_eq!(pool::trim(Duration::ZERO), 2);
        assert_eq!(P.with(|v| v[0]), 0);
    }

    #[test]
    fn swiss_csv_and_lv95() {
        let mut v = Vec::new();
        swiss::split_csv("a;\"Restaurationsbetrieb \"\"Tegia Bar\"\"\";;\"x;y\";z\r\n", b';', &mut v);
        assert_eq!(v, ["a", "Restaurationsbetrieb \"Tegia Bar\"", "", "x;y", "z"]);
        swiss::split_csv("", b';', &mut v);
        assert_eq!(v, [""]);
        swiss::split_csv("a;", b';', &mut v);
        assert_eq!(v, ["a", ""]);
        let p = swiss::lv95_to_wgs84(2_612_677.919, 1_266_615.227);
        assert!(p.dist_m(&LatLon::from_deg(47.550133, 7.607052)) < 0.5, "{p:?}");
    }

    #[test]
    fn text_norm() {
        use text::normalize;
        for (inp, want) in [
            ("Zürich, Bahnhofstrasse 3a", "zurich bahnhofstrasse 3a"),
            ("  Genève-Aéroport ", "geneve aeroport"),
            ("Bern, Bärenplatz", "bern barenplatz"),
            ("Zu\u{308}rich", "zurich"),
            ("Gene\u{300}ve-Ae\u{301}roport", "geneve aeroport"),
            ("\u{308}a", "a"),
            ("STRAẞE", "strasse"),
            ("Hýbner Žižkov Šibenik Łoka", "hybner zizkov sibenik loka"),
            ("Dvořák Čapek", "dvorak capek"),
            ("İstanbul Işık Đakovo", "istanbul isik dakovo"),
        ] {
            assert_eq!(normalize(inp), want, "{inp}");
        }
        assert_eq!(normalize("Dvořák Čapek Łódź"), normalize("Dvor\u{30c}a\u{301}k C\u{30c}apek Ło\u{301}dz\u{301}"));
    }

    #[test]
    fn time_roundtrip() {
        use time::*;
        let d = parse_date("20261121").unwrap();
        assert_eq!((fmt_date(d).as_str(), weekday(d)), ("2026-11-21", 5));
        let u = to_unix(d, 25 * 3600 + 15 * 60);
        assert_eq!(fmt_iso(u), "2026-11-22T01:15:00+01:00");
        assert_eq!(from_unix(u), (d + 1, 3600 + 15 * 60));
        assert_eq!(parse_hms("25:15:00"), Some(90900));
        assert_eq!((parse_iso("2026-11-22T01:15:00+01:00"), parse_iso("2026-11-22T01:15")), (Some(u), Some(u)));
    }

    #[test]
    fn hours_and_closing_conditions() {
        use hours::*;
        let at = |month, mday, wday, h: u16, m: u16| WalkTime { month, mday, wday, minute: h * 60 + m };
        let open_cases: &[(&str, &[(WalkTime, bool)])] = &[
            (
                "Mo-Fr 06:00-22:00; Sa 08:00-20:00",
                &[
                    (at(11, 24, 1, 12, 0), false),
                    (at(11, 24, 1, 23, 0), true),
                    (at(11, 24, 1, 5, 59), true),
                    (at(11, 28, 5, 19, 59), false),
                    (at(11, 28, 5, 20, 5), true),
                    (at(11, 29, 6, 12, 0), true),
                ],
            ),
            ("Mo-Su 05:00-01:30", &[(at(3, 3, 1, 0, 45), false), (at(3, 3, 1, 2, 0), true)]),
            ("24/7", &[(at(1, 1, 0, 3, 0), false)]),
            ("Mo-Fr 8:00-18:00", &[(at(5, 5, 1, 9, 0), false)]),
            ("06:00-22:00; Dec 25 off", &[(at(12, 25, 4, 12, 0), true), (at(12, 26, 5, 12, 0), false)]),
            ("Mo-Fr 08:00-12:00,13:30-18:00", &[(at(5, 5, 1, 12, 30), true), (at(5, 5, 1, 14, 0), false)]),
            ("Mo-Su 06:00-22:00; Su off", &[(at(6, 7, 6, 12, 0), true), (at(6, 6, 5, 12, 0), false)]),
            ("Mo-Fr 08:00-12:00, Sa 09:00-11:00", &[(at(6, 6, 5, 10, 0), false), (at(6, 7, 6, 10, 0), true)]),
            ("May-Oct", &[(at(7, 1, 2, 3, 0), false), (at(12, 1, 2, 12, 0), true)]),
            ("Apr-Oct 07:00-21:00; Nov-Mar 08:00-17:00", &[(at(1, 10, 2, 18, 0), true), (at(7, 10, 2, 18, 0), false)]),
            ("Dec 21-Mar 31 off; 06:00-22:00", &[(at(1, 5, 0, 12, 0), false)]),
            ("Mo-Fr 08:00-18:00; PH off", &[(at(12, 25, 4, 12, 0), false)]),
            ("24/7; Dec PH off", &[(at(12, 10, 3, 12, 0), false)]),
            ("Mo-Su 06:00-22:00; Jul-Aug PH off", &[(at(7, 15, 2, 12, 0), false)]),
            (
                "May-Sep, Mo-Fr 08:00-18:00",
                &[(at(7, 18, 5, 20, 0), false), (at(12, 2, 2, 12, 0), false), (at(12, 5, 5, 12, 0), true)],
            ),
        ];
        for &(spec, checks) in open_cases {
            let h = parse_opening_hours(spec).unwrap_or_else(|| panic!("parse {spec}"));
            for &(t, want) in checks {
                assert_eq!(h.closed_at(t), want, "{spec} @ {t:?}");
            }
        }
        for s in [
            "sunrise-sunset",
            "Mo-Fr 08:00-18:00; PH 10:00-12:00",
            "week 2-17",
            "\"on request\"",
            "Mo-Fr 08:00+",
            "winter",
            "",
        ] {
            assert!(parse_opening_hours(s).is_none(), "{s}");
        }
        let close_cases: &[(&str, &[(WalkTime, bool)])] = &[
            (
                "no @ (22:00-06:00)",
                &[(at(5, 5, 1, 23, 0), true), (at(5, 5, 1, 3, 0), true), (at(5, 5, 1, 12, 0), false)],
            ),
            ("no @ (Nov-May)", &[(at(1, 5, 1, 12, 0), true), (at(7, 5, 1, 12, 0), false)]),
            (
                "no @ (Dec 21-Mar 31); delivery @ (Mo-Fr 06:00-11:00)",
                &[(at(2, 1, 1, 12, 0), true), (at(4, 2, 1, 12, 0), false)],
            ),
            (
                "no @ (Mo-Fr 08:00-18:00; Fr 12:00-14:00)",
                &[(at(5, 8, 4, 9, 0), false), (at(5, 8, 4, 13, 0), true), (at(5, 7, 3, 9, 0), true)],
            ),
            (
                "no @ (Mo 08:00-10:00); no @ (Tu 08:00-10:00)",
                &[(at(5, 4, 0, 9, 0), true), (at(5, 5, 1, 9, 0), true), (at(5, 6, 2, 9, 0), false)],
            ),
        ];
        for &(spec, checks) in close_cases {
            let c = parse_closing_condition(spec).unwrap_or_else(|| panic!("parse {spec}"));
            for &(t, want) in checks {
                assert_eq!(c.closed_at(t), want, "{spec} @ {t:?}");
            }
        }
        for s in [
            "no @ (Mo-Fr 08:00-18:00; PH off)",
            "permissive @ (Sa,Su,PH 08:00-24:00)",
            "no @ (Nov-May); yes @ (Sa)",
            "no @ winter",
        ] {
            assert!(parse_closing_condition(s).is_none(), "{s}");
        }
    }
}
