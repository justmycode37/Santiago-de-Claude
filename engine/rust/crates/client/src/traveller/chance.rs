//! Days in which anything may happen, each by its number. What goes wrong is made as short as it can be, and is gone through again with `TRAVELLER`.
use super::*;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::sync::Mutex;

/// Of `n` things one, the same each time (splitmix64).
struct Chance(u64);
impl Chance {
    fn of(&mut self, n: usize) -> usize {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        ((z ^ (z >> 31)) % n as u64) as usize
    }
    fn next(&mut self, day: &Day) -> Event {
        // (what matters most happens while something is under way)
        if day.phone.owed && self.of(2) == 0 {
            return [Options, Clock(-30), Clock(30), Fail(true), Restart, Seen(false), Replan, End][self.of(8)];
        }
        if !day.show()["offer"]["id"].is_null() && self.of(2) == 0 {
            return [Accept, Accept, Accept, Slow(9000), Slow(40_000), Dismiss][self.of(6)];
        }
        // (and little can go wrong of what is not there)
        if self.of(4) == 0 {
            let w = &day.w;
            let bad =
                [(!w.online, Net(true)), (w.fails, Fail(false)), (!w.gps, Gps(true)), (w.late > 10_000, Slow(200))];
            if let Some((_, well)) = bad.into_iter().find(|b| b.0) {
                return well;
            }
        }
        if day.phone.offers && self.of(2) == 0 {
            return GoOn;
        }
        let Some(trip) = &day.phone.trip else {
            return [Go(1), Go(5), Go(60), Plan, Plan, Return][self.of(6)];
        };
        if day.w.me.hops && self.of(3) > 0 {
            return Go(60 + self.of(600) as i64);
        }
        if let Some(s) = day.w.waits(trip) {
            match self.of(6) {
                0 => return Go(s + self.of(60) as i64),
                1 => return Hop,
                _ => {}
            }
        }
        // (not often two of them at once: then nothing is known that could be wrong)
        let is_well = self.of(3) > 0;
        match self.of(40) {
            0..=14 => Go([3, 20, 60, 150, 300, 600][self.of(6)] + self.of(20) as i64),
            15 | 16 => Gps(is_well),
            17 => Net(is_well),
            18 | 19 => Slow([100, 2000, 9000, 40_000][self.of(4)]),
            20 => Fail(!is_well),
            21 | 22 => Delay(self.of(2), [1, 4, 12][self.of(3)]),
            23 => Cancel(self.of(2)),
            24 | 25 => Clock([-90, -30, -3, 3, 30, 90][self.of(6)]),
            26 => Heard,
            27 | 28 => Stray(self.of(8) as u16 * 45),
            29 => Return,
            30 | 31 => Hop,
            32 => Seen(is_well),
            33 | 34 => Restart,
            35 | 36 => Replan,
            37 => Options,
            38 => Anew(self.of(2) == 0),
            _ => [End, Plan][self.of(2)],
        }
    }
}

/// What went wrong in a day, and what had happened by then.
type Wrong = (String, Vec<Event>);

/// `next`: what happens, until it says no more.
fn live(mut next: impl FnMut(&Day) -> Option<Event>) -> Result<(), Wrong> {
    let mut events = vec![];
    let told = catch_unwind(AssertUnwindSafe(|| {
        let mut day = Day::new();
        while let Some(e) = next(&day) {
            events.push(e);
            day.does(e);
            if day.w.broken.is_some() {
                break;
            }
        }
        day.settles();
        day.w.broken.take()
    }));
    let said = |e: Box<dyn std::any::Any + Send>| {
        let s = e.downcast_ref::<String>().cloned();
        s.or_else(|| e.downcast_ref::<&str>().map(|s| s.to_string())).unwrap_or_default()
    };
    match told {
        Ok(None) => Ok(()),
        Ok(Some(why)) => Err((why, events)),
        Err(e) => Err((said(e), events)),
    }
}
fn again(events: &[Event]) -> Result<(), Wrong> {
    let mut left = events.iter();
    live(|_| left.next().copied())
}
/// The first of these for which it holds, whichever is done with first.
fn first<T: Sync, R: Send>(of: &[T], holds: impl Fn(&T) -> Option<R> + Sync) -> Option<R> {
    let (next, found) = (AtomicUsize::new(0), Mutex::new(None::<(usize, R)>));
    let work = || loop {
        // (those after one that was found need not be tried)
        let i = next.fetch_add(1, Relaxed);
        if i >= of.len() || found.lock().unwrap().is_some() {
            return;
        }
        if let Some(r) = holds(&of[i]) {
            let mut found = found.lock().unwrap();
            if found.as_ref().is_none_or(|f| i < f.0) {
                *found = Some((i, r));
            }
        }
    };
    std::thread::scope(|s| {
        for _ in 0..std::thread::available_parallelism().map_or(4, |n| n.get()).min(12) {
            s.spawn(work);
        }
    });
    found.into_inner().unwrap().map(|f| f.1)
}
/// The fewest and smallest of these events after which it is still wrong in the same way.
fn shortest((mut why, mut events): Wrong) -> Wrong {
    // (the numbers in what is said of it may be others)
    let kind = |why: &str| why.split(|c: char| c.is_ascii_digit()).next().unwrap().to_string();
    let same = kind(&why);
    loop {
        let (n, mut less) = (events.len(), vec![]);
        for many in std::iter::successors(Some(n / 2), |m| Some(m / 2)).take_while(|m| *m > 0) {
            less.extend((0..n).step_by(many).map(|at| [&events[..at], &events[(at + many).min(n)..]].concat()));
        }
        for (i, two) in events.windows(2).enumerate() {
            if let [Go(a), Go(b)] = *two {
                less.push([&events[..i], &[Go(a + b)], &events[i + 2..]].concat());
            }
        }
        for (i, e) in events.iter().enumerate() {
            let Go(s) = *e else { continue };
            less.extend([s / 2, s - s / 10 - 1].into_iter().filter(|t| (1..s).contains(t)).map(|t| {
                let mut less = events.clone();
                less[i] = Go(t);
                less
            }));
        }
        match first(&less, |e| again(e).err().filter(|w| kind(&w.0) == same)) {
            Some(w) => (why, events) = w,
            None => return (why, events),
        }
    }
}
fn day(number: u64) -> Result<(), Wrong> {
    let mut c = Chance(number);
    let mut left = 30 + c.of(30);
    live(|day| {
        left = left.checked_sub(1)?;
        Some(c.next(day))
    })
}

#[test]
fn whatever_happens_in_a_day() {
    if let Ok(events) = std::env::var("TRAVELLER") {
        let events: Vec<Event> = serde_json::from_str(&events).expect("what happens in the day");
        return again(&events).unwrap();
    }
    let days: u64 = std::env::var("TRAVELLER_DAYS").map_or(60, |n| n.parse().unwrap());
    let wrong = first(&(0..days).collect::<Vec<_>>(), |&n| Some((n, day(n).err()?)));
    if let Some((n, wrong)) = wrong {
        let (why, events) = shortest(wrong);
        let events = serde_json::to_string(&events).unwrap();
        panic!("day {n}: {why}\nTRAVELLER='{events}' cargo test -p kante-client whatever_happens");
    }
}

#[test]
fn a_day_goes_the_same_way_each_time() {
    let end = |n| {
        let (mut c, mut d) = (Chance(n), Day::new());
        for _ in 0..25 {
            let e = c.next(&d);
            d.does(e);
        }
        // (the number of an offer is one that nothing else in the process has)
        let mut show = d.show().clone();
        if show["offer"].is_object() {
            show["offer"]["id"] = json!(0);
        }
        json!([d.w.me.at, show, d.keys(), d.phone.ends]).to_string()
    };
    for n in 0..4 {
        assert_eq!(end(n), end(n), "day {n}");
    }
}
