//! "Already on board?": which of the vehicles around them they may be in, and where on its way that one is.
use super::pick::Search;
use super::*;

/// How it goes to them, by their own course or else by where they want to go.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Way {
    /// It moves as they do.
    WithThem,
    Same,
    Opposite,
    Toward,
    Away,
}
/// `last` and `next`: the stops behind and ahead of them, by their numbers in the trip.
#[derive(Debug, PartialEq)]
pub struct Found {
    pub index: usize,
    pub last: i32,
    pub next: Option<i32>,
    pub metres: Option<f64>,
    pub way: Option<Way>,
}

fn ready(fixes: &mut Vec<Fix>, now: f64) {
    fixes.retain(|f| f.t <= now + 5000.);
    fixes.sort_by(|a, b| a.t.total_cmp(&b.t));
}

/// Where to look for them, wider the faster they go: a train can be minutes from where its live times have it. None: nobody knows where they are now.
pub fn search(mut fixes: Vec<Fix>, now: f64, dest: Option<Point>) -> Option<(Search, f64)> {
    ready(&mut fixes, now);
    let here = fixes.last().filter(|z| now - z.t <= 30_000. && z.acc <= 100.)?.ll;
    let win = recent(&mut fixes, now);
    let half = motion(win, now).map_or(0., |speed| speed * 180.).clamp(1500., 4000.);
    Some((Search { here, heading: heading(win), dest, wide: Some(800.), limit: 12 }, half))
}

/// The likeliest first, and whether they rather walk.
pub fn rank(trips: Vec<Whole>, mut fixes: Vec<Fix>, now: f64, dest: Option<Point>) -> (Vec<Found>, bool) {
    ready(&mut fixes, now);
    // (one that is too coarse to say how they move still says where they are)
    let latest = fixes.last().map(|&z| (z, heading(&fixes)));
    let win = recent(&mut fixes, now);
    let moving = motion(win, now).is_some();
    let cands: Vec<Candidate> = trips.into_iter().map(Candidate::from).collect();
    let mut seen = HashSet::new();
    let mut ranked: Vec<_> = cands
        .iter()
        .enumerate()
        .filter(|(_, c)| seen.insert(&c.key))
        .filter_map(|(index, c)| {
            let (z, head) = latest.as_ref()?;
            let trip = Trip::new(c)?;
            let track = if moving { trip.track(win, now) } else { None };
            let near = trip.scan(z, *head, now, dest, true);
            let m = track.or_else(|| near.as_ref().map(|n| n.r#match))?;
            Some((track.is_none(), m.score, found(index, m, near, track.is_some())))
        })
        .collect();
    ranked.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.total_cmp(&b.1)));
    ranked.truncate(8);
    let all: Vec<_> = ranked.into_iter().map(|r| r.2).collect();
    let walks = match pace(win, now, moving) {
        _ if all.iter().any(|f| f.way == Some(Way::WithThem)) => false,
        "walk" => true,
        "still" => !all.iter().any(|f| f.metres.is_some_and(|d| d <= 150.)),
        _ => false,
    };
    (all, walks)
}

/// Where they are on this one. `last`: they said that they are in it, and then it had passed that stop.
pub fn place(trip: Whole, mut fixes: Vec<Fix>, now: f64, dest: Option<Point>, last: Option<i32>) -> Option<Found> {
    ready(&mut fixes, now);
    let c = Candidate::from(trip);
    let scan = |nearby| Trip::new(&c)?.scan(fixes.last()?, heading(&fixes), now, dest, nearby);
    let Some(last) = last else {
        let hit = scan(true)?;
        return Some(found(0, hit.r#match, Some(hit), false));
    };
    let m = scan(false).map(|h| h.r#match).filter(|m| m.last_seq >= last);
    let next = c.stops.iter().map(|s| s.seq).find(|&s| s > last);
    Some(Found {
        index: 0,
        last: m.map_or(last, |m| m.last_seq),
        next: m.map_or(next, |m| m.next_seq),
        metres: None,
        way: None,
    })
}

fn found(index: usize, m: Match, near: Option<trip::Hit>, with_them: bool) -> Found {
    let d = near.and_then(|n| n.details).unwrap_or_default();
    let way = match (d.turn, d.toward) {
        _ if with_them => Some(Way::WithThem),
        (Some(turn), _) if turn <= 45. => Some(Way::Same),
        (Some(turn), _) => (turn >= 135.).then_some(Way::Opposite),
        (None, toward) => toward.map(|is| if is { Way::Toward } else { Way::Away }),
    };
    Found { index, last: m.last_seq, next: m.next_seq, metres: d.dist_m, way }
}
