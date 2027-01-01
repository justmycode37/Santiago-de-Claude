use super::*;
use crate::camera::mercator;
use crate::flight::{How, Way};
use crate::touch::{Event, Tilt, Touch};

const FRAME: f64 = 1. / 60.;

/// Who decides what becomes of the camera when something comes over the map.
trait Logic {
    fn open(&mut self, t: &mut Touch, c: &mut Camera, to: Camera, now: f64);
    fn cover(&mut self, t: &mut Touch, c: &mut Camera, covered: [f64; 4], now: f64);
    /// Again and again, whether there are frames or not. - Returns: whether it waits for something
    fn waits(&mut self, _t: &mut Touch, _c: &mut Camera, _now: f64) -> bool {
        false
    }
}

struct Engine;
impl Logic for Engine {
    fn open(&mut self, t: &mut Touch, c: &mut Camera, to: Camera, _: f64) {
        t.travel(c, to, How::Suits);
        t.choose(c, Some(to.middle), true);
    }
    fn cover(&mut self, t: &mut Touch, c: &mut Camera, covered: [f64; 4], _: f64) {
        t.cover(c, covered);
    }
}

/// What the iPhone's map did by itself before (`MapHost.insetsChanged`, `keepInSight`, `settle`), when a robot met a pin
/// under its card: by the clock on the wall it knew when it was to be there, and for how long that counted.
#[derive(Default)]
struct Phone {
    /// As it was mended then: it asks the engine whether it is still on its way.
    asks: bool,
    covered: [f64; 4],
    chosen: DVec2,
    /// Where it goes, when it should be there, and whether it flies.
    going: Option<(Camera, f64, bool)>,
    last: Option<(Camera, f64)>,
    moved: f64,
    is_settled: bool,
}
impl Phone {
    fn perform(&mut self, t: &mut Touch, c: &mut Camera, to: Camera, now: f64) {
        let takes = match t.travel(c, Camera { covered: self.covered, ..to }, How::Suits) {
            Way::Stays | Way::AtOnce => 0.,
            Way::Glides(s) | Way::Flies(s) => s,
        };
        self.going = (takes > 0.).then_some((to, now + takes, takes > 0.35));
        (self.moved, self.is_settled) = (now, false);
    }
    fn keep_in_sight(&mut self, t: &mut Touch, c: &mut Camera, was: [DVec2; 2], now: f64) {
        let [low, high] = c.free(self.covered);
        let p = c.see(&c.clip(), self.chosen).unwrap().0;
        let is_seen = lies_in([low + DVec2::Y * 30., high - DVec2::Y * 30.], p);
        if self.going.is_some() || high.y - low.y <= 80. || is_seen || !lies_in(was, p) {
            return;
        }
        let middle = c.place(DVec2::new((low.x + high.x) / 2., p.y)).unwrap();
        self.perform(t, c, Camera { middle, ..*c }, now);
    }
}
impl Logic for Phone {
    fn open(&mut self, t: &mut Touch, c: &mut Camera, to: Camera, now: f64) {
        (self.covered, self.chosen) = (to.covered, to.middle);
        self.perform(t, c, to, now);
        self.last = Some((to, now + 1.2));
    }
    fn cover(&mut self, t: &mut Touch, c: &mut Camera, covered: [f64; 4], now: f64) {
        let was = c.free(self.covered);
        self.covered = covered;
        match (self.going, self.last) {
            (Some((_, end, true)), _) if end > now => {}
            (Some((to, end, _)), _) if self.asks || end > now + 0.05 => self.perform(t, c, to, now),
            (_, Some((to, until))) if until > now => self.perform(t, c, to, now),
            _ => {
                if c.pitch == 0. && !t.is_moving() {
                    *c = c.recentred(covered);
                }
                self.keep_in_sight(t, c, was, now);
            }
        }
        (self.moved, self.is_settled) = (now, false);
    }
    fn waits(&mut self, t: &mut Touch, c: &mut Camera, now: f64) -> bool {
        if self.asks && t.is_moving() {
            self.moved = now;
        }
        if self.is_settled || now - self.moved < 0.06 || self.going.is_some_and(|g| g.1 > now) {
            return !self.is_settled;
        }
        self.is_settled = true;
        if let Some((to, _, true)) = self.going.take() {
            if !alike(c.covered, self.covered) {
                self.perform(t, c, to, now);
            }
        }
        !self.is_settled
    }
}

#[derive(Clone, Copy, Debug)]
struct Case {
    size: [f64; 2],
    top: f64,
    /// Points the card is high, seconds until it comes and until it is up.
    card: f64,
    comes: f64,
    takes: f64,
    /// It grows by so much a second later, as what it says has come.
    grows: f64,
    /// From when on, and for how long, there is no frame; and else only each so-and-so-manieth one.
    late: (f64, f64, u32),
    /// Screens the place is away, and steps the map has to come nearer.
    far: f64,
    nearer: f64,
    pitch: f64,
    /// Reduce Motion: nothing glides.
    calm: bool,
}
impl Case {
    /// - Returns: where the pin stands in the end, and the camera
    fn run(&self, logic: &mut dyn Logic) -> (DVec2, Camera) {
        let size = DVec2::from(self.size);
        let edges = |bottom: f64| [0., self.top, 0., bottom];
        let place = mercator(8.3075, 47.0517);
        let mut t = Touch::default();
        t.set_calm(self.calm);
        t.set_tilt((self.pitch > 0.).then_some(Tilt { chosen: self.pitch, ..Tilt::default() }));
        let to = Camera { middle: place, zoom: 15.5, bearing: 0., pitch: self.pitch, size, covered: edges(140.) };
        let mut c = Camera { zoom: 15.5 - self.nearer, pitch: t.lies(15.5 - self.nearer), ..to };
        c.middle.x -= self.far * size.y / c.world();
        logic.open(&mut t, &mut c, to, 0.);
        let bottom = |now: f64| {
            let share = ((now - self.comes) / self.takes.max(1e-3)).clamp(0., 1.);
            let grown = if now > self.comes + self.takes + 1. { self.grows } else { 0. };
            140. + (self.card - 140.) * share + grown
        };
        let mut is = 140.;
        let mut n = 0;
        loop {
            n += 1;
            let now = f64::from(n) * FRAME;
            assert!(now < 20., "it never comes to rest: {self:?}");
            if bottom(now) != is {
                is = bottom(now);
                logic.cover(&mut t, &mut c, edges(is), now);
            }
            let waits = logic.waits(&mut t, &mut c, now);
            let (from, lasts, each) = self.late;
            let is_late = (from..from + lasts).contains(&now) || n % each != 0;
            if !is_late && !t.step(&mut c, now) && !waits && now > self.comes + self.takes + 1.1 && now > from + lasts {
                break;
            }
        }
        (c.see(&c.clip(), place).unwrap().0, c)
    }
    /// The pin is all there between the bar and the card, ten points above that (`OpenPlaceTests`, when a robot looked).
    fn is_well(&self, p: DVec2) -> bool {
        p.y - 48. >= self.top && p.y + 18. + 10. <= self.size[1] - self.card - self.grows
    }
}

/// Every way a card may come over a place that was just opened.
fn cases(calm: bool) -> Vec<Case> {
    let mut all = vec![];
    for size in [[320_f64, 568.], [375., 667.], [402., 874.], [440., 956.], [820., 1180.]] {
        for (share, grows) in [(0.35_f64, 0.), (0.35, 0.12), (0.5, 0.), (0.5, -0.1), (0.62, 0.)] {
            for (comes, takes) in [(0., 0.4), (0.2, 0.), (0.7, 0.4), (1.25, 0.), (1.7, 0.35), (2.8, 0.)] {
                for late in [(0., 0., 1), (0.1, 0.5, 1), (0.05, 1.5, 1), (1., 1., 1), (0., 0., 12)] {
                    for (far, nearer) in [(0., 0.), (0.15, 0.), (0.3, 1.), (1.5, 1.), (6., 3.)] {
                        for pitch in [0., 45.] {
                            let [card, grows] = [share, grows].map(|s| (s * size[1]).round());
                            let top = if size[1] > 700. { 62. } else { 50. };
                            all.push(Case { size, top, card, comes, takes, grows, late, far, nearer, pitch, calm });
                        }
                    }
                }
            }
        }
    }
    all
}

/// The pin of a place stood under the card that told of it: the map had forgotten where it was sent, for its frames came
/// late. A robot had met it now and then; here are all ways a card may come.
#[test]
fn what_is_opened_stands_above_its_card_however_late_that_comes() {
    let all = cases(false);
    let wrong = |all: &[Case], make: &dyn Fn() -> Box<dyn Logic>| -> Vec<(Case, DVec2)> {
        let runs = all.iter().map(|k| (*k, k.run(&mut *make()).0));
        runs.filter(|(k, p)| !k.is_well(*p)).collect()
    };
    let new = wrong(&all, &|| Box::new(Engine));
    assert!(new.is_empty(), "{} of {}: {:?}", new.len(), all.len(), &new[..new.len().min(5)]);
    let old = wrong(&all, &|| Box::<Phone>::default());
    assert!(old.len() > 20, "{} of {}: what went wrong then is among these", old.len(), all.len());
    let mended = wrong(&all, &|| Box::new(Phone { asks: true, ..Phone::default() }));
    assert!(mended.is_empty(), "the iPhone's own mend of it is no worse than this: {mended:?}");
}

/// With Reduce Motion the map was there at once, and a second later the iPhone had forgotten what for, frames or not: a
/// card that came or grew then left the place somewhere above it, and not in the middle.
#[test]
fn with_reduce_motion_it_comes_to_the_middle_too() {
    // (later than the map waits for a card, what is seen above it stays where it is, as without)
    let all: Vec<Case> = cases(true).into_iter().filter(|k| k.comes - k.late.1 < 1.2).collect();
    let off = |k: &Case, logic: &mut dyn Logic| {
        let (p, c) = k.run(logic);
        let [low, high] = c.free([0., k.top, 0., k.card + k.grows]);
        (p.y - (low.y + high.y) / 2.).abs()
    };
    let wrong = |make: &dyn Fn() -> Box<dyn Logic>| all.iter().filter(|k| off(k, &mut *make()) > 2.).count();
    let (new, old) = (wrong(&|| Box::new(Engine)), wrong(&|| Box::new(Phone { asks: true, ..Phone::default() })));
    assert!(old > all.len() / 4, "{old} of {}", all.len());
    assert_eq!(new, 0, "of {}", all.len());
}

/// A map in the hand of a test: what is told at once, and then frames.
struct Hand {
    t: Touch,
    c: Camera,
    now: f64,
}
const CARD: [f64; 4] = [0., 62., 0., 400.];
impl Hand {
    fn new() -> Self {
        let size = DVec2::new(400., 860.);
        let middle = mercator(8.3, 47.05);
        let c = Camera { middle, zoom: 14., bearing: 0., pitch: 0., size, covered: [0., 62., 0., 100.] };
        let mut h = Self { t: Touch::default(), c, now: 0. };
        h.t.step(&mut h.c, 0.);
        h
    }
    fn frames(&mut self, seconds: f64) -> &mut Self {
        let end = self.now + seconds;
        while self.now < end {
            self.now += FRAME;
            self.t.step(&mut self.c, self.now);
        }
        self
    }
    fn cover(&mut self, covered: [f64; 4]) -> &mut Self {
        self.t.cover(&mut self.c, covered);
        self
    }
    fn at(&self, p: DVec2) -> DVec2 {
        self.c.see(&self.c.clip(), p).unwrap().0
    }
    /// The place at a point of the screen.
    fn place(&self, x: f64, y: f64) -> DVec2 {
        self.c.place(DVec2::new(x, y)).unwrap()
    }
    fn is_at(&self, place: DVec2, x: f64, y: f64) -> bool {
        self.at(place).distance(DVec2::new(x, y)) < 0.5
    }
    fn go(&mut self, to: Camera, how: How) -> Way {
        self.t.travel(&mut self.c, to, how)
    }
    fn go_to(&mut self, middle: DVec2, how: How) -> Way {
        self.go(Camera { middle, ..self.c }, how)
    }
    fn tap_and_hold(&mut self, x: f64, y: f64) {
        self.t.down(&self.c, 1, DVec2::new(x, y), self.now, false);
    }
}

#[test]
fn the_picture_stays_under_a_sheet_that_is_dragged() {
    let mut h = Hand::new();
    let (place, near) = (h.place(200., 300.), h.place(100., 500.));
    for y in 100..400 {
        h.cover([0., 62., 0., f64::from(y)]).frames(FRAME);
    }
    assert!(h.is_at(place, 200., 300.) && h.is_at(near, 100., 500.) && h.c.covered[3] == 399.);
    // Tilted it stays too, and the camera knows what is free only when it goes somewhere.
    h.t.set_tilt(Some(Tilt::default()));
    h.go(Camera { zoom: 16., pitch: 45., ..h.c }, How::AtOnce);
    h.frames(9.);
    let place = h.place(200., 300.);
    h.cover([0., 62., 0., 100.]).frames(1.);
    assert!(h.is_at(place, 200., 300.));
    let to = h.t.to(&h.c, [f64::NAN, f64::NAN, 16.5, f64::NAN, f64::NAN], How::Glide(0.3));
    assert_eq!(to.covered[3], 100.);
}

#[test]
fn a_card_that_comes_a_little_later_belongs_to_where_the_map_was_sent() {
    let mut h = Hand::new();
    let place = h.place(300., 650.);
    h.go_to(place, How::Glide(0.3));
    h.frames(1.).cover(CARD).frames(1.);
    assert!(h.is_at(place, 200., 261.), "{}", h.at(place));
    // Then that is over, and the map rests without frames.
    h.frames(3.);
    assert_eq!(h.t.due(), None);
    h.cover([0., 62., 0., 100.]).frames(1.);
    assert!(h.is_at(place, 200., 261.), "{}", h.at(place));
}

#[test]
fn what_is_chosen_comes_out_from_under_the_sheet_up_and_down_only() {
    let mut h = Hand::new();
    let low = h.place(90., 700.);
    h.t.choose(&mut h.c, Some(low), false);
    h.frames(1.).cover(CARD).frames(1.);
    assert!(h.is_at(low, 90., 261.), "{}", h.at(low));
    assert!(h.frames(3.).cover([0., 62., 0., 300.]).frames(1.).is_at(low, 90., 261.), "it is well seen");
    // Moved away by a hand, it stays there.
    h.t.pan(&mut h.c, DVec2::Y * 400., 0.);
    h.frames(1.).cover(CARD).frames(1.);
    assert!(h.is_at(low, 90., 661.), "{}", h.at(low));
    // It is chosen anew, which brings it back.
    h.t.choose(&mut h.c, Some(low), true);
    assert!(h.frames(1.).is_at(low, 90., 261.), "{}", h.at(low));
    // The map was on its way here from somewhere else, and that is over now.
    let other = h.place(200., 300.);
    h.go_to(other, How::AtOnce);
    let low = h.place(90., 600.);
    h.t.choose(&mut h.c, Some(low), true);
    assert!(h.frames(0.1).cover([0., 62., 0., 200.]).frames(1.).is_at(low, 90., 361.), "{}", h.at(low));
    // None is, and none comes out.
    h.t.choose(&mut h.c, None, true);
    h.t.pan(&mut h.c, DVec2::Y * 100., 0.);
    assert!(h.frames(1.).cover([0., 62., 0., 600.]).frames(1.).is_at(low, 90., 461.), "{}", h.at(low));
}

#[test]
fn nobody_sees_the_map_so_it_is_there_at_once() {
    let mut h = Hand::new();
    let low = h.place(200., 700.);
    h.t.see(false);
    h.t.choose(&mut h.c, Some(low), false);
    h.cover(CARD);
    assert!(h.is_at(low, 200., 261.) && !h.t.is_moving());
    // (and no time passes for it)
    h.frames(5.).cover([0., 62., 0., 300.]);
    assert!(h.is_at(low, 200., 311.));
}

/// A way that is fitted: with another sheet over it, it has another zoom too.
#[test]
fn all_of_a_way_is_seen_over_the_sheet_that_comes_later() {
    let mut h = Hand::new();
    let places = vec![h.place(150., 200.), h.place(260., 640.)];
    let goal = Goal::Places { places: places.clone(), apart: [20.; 4], nearest: 17., bearing: f64::NAN };
    assert!(h.t.show(&mut h.c, goal.clone(), None, How::Suits).seconds() > 0.);
    let is_seen = |h: &Hand, bottom: f64| {
        places.iter().all(|p| lies_in([DVec2::new(19., 81.), DVec2::new(381., 860. - bottom - 19.)], h.at(*p)))
    };
    assert!(is_seen(h.frames(1.), 100.));
    let zoom = h.c.zoom;
    assert!(is_seen(h.cover(CARD).frames(1.), 400.) && h.c.zoom < zoom - 0.5);
    assert!(is_seen(h.cover([0., 62., 0., 100.]).frames(1.), 100.) && (h.c.zoom - zoom).abs() < 0.01);
    // Nothing to show: it stays, and what was shown last is still that.
    let none = Goal::Places { places: vec![], apart: [20.; 4], nearest: 17., bearing: 0. };
    assert_eq!(h.t.show(&mut h.c, none, None, How::Suits), Way::Stays);
    assert!(is_seen(h.cover(CARD).frames(1.), 400.));
    // A hand has taken the map.
    h.tap_and_hold(200., 300.);
    h.t.up(&mut h.c, 1, h.now);
    let zoom = h.c.zoom;
    h.cover([0., 62., 0., 100.]).frames(1.);
    assert!(h.c.zoom == zoom, "{}", h.c.zoom);
}

#[test]
fn a_flight_lands_and_goes_on_to_the_middle_of_what_is_free_then() {
    let mut h = Hand::new();
    let far = h.place(200., -4000.);
    let goes = h.go_to(far, How::Suits);
    assert!(matches!(goes, Way::Flies(_)), "{goes:?}");
    h.t.choose(&mut h.c, Some(far), true);
    h.frames(0.4);
    for y in 100..400 {
        h.cover([0., 62., 0., f64::from(y)]);
    }
    h.cover(CARD).frames(4.);
    assert!(h.is_at(far, 200., 261.), "{}", h.at(far));
    assert_eq!(h.t.events(), [Event::Starts, Event::Rests], "one movement");
}

#[test]
fn what_it_goes_along_with_stays_in_the_middle_of_what_is_free() {
    use crate::touch::Lead;
    let mut h = Hand::new();
    let place = h.place(300., 300.);
    let lead = Lead { place, zoom: None, bearing: None, covered: h.c.covered };
    h.t.follow(&mut h.c, Some(lead), 0.3);
    h.frames(3.).cover(CARD).frames(2.);
    assert!(h.at(place).distance(DVec2::new(200., 261.)) < 2., "{}", h.at(place));
}

#[test]
fn from_far_away_it_flies_to_what_it_goes_along_with() {
    use crate::touch::Lead;
    let mut h = Hand::new();
    let lead = |h: &Hand, y| Lead { place: h.place(200., y), zoom: Some(15.), bearing: None, covered: h.c.covered };
    let (from, to) = (lead(&h, -3000.), lead(&h, -3010.));
    h.t.follow(&mut h.c, Some(from), 0.5);
    h.frames(0.5);
    assert!(h.c.zoom < 13.95, "it rises to see where it goes: {}", h.c.zoom);
    // (it has gone on meanwhile)
    h.t.follow(&mut h.c, Some(to), 0.5);
    h.frames(4.);
    assert!(h.at(to.place).distance(h.c.centre()) < 2. && (h.c.zoom - 15.).abs() < 0.01);
    // Nobody sees it: it is there at once.
    h.t.see(false);
    h.t.follow(&mut h.c, Some(Lead { zoom: None, ..from }), 0.5);
    assert!(h.at(from.place).distance(h.c.centre()) < 0.1 && (h.c.zoom - 15.).abs() < 0.01);
}

/// The phone was turned.
#[test]
fn another_size_has_the_same_in_the_middle() {
    let mut h = Hand::new();
    let wide = DVec2::new(860., 400.);
    h.cover(CARD).frames(4.);
    let middle = h.place(200., 261.);
    h.t.resized(&mut h.c, wide);
    assert!(h.is_at(middle, 430., 31.), "under the card that is as high as this: {}", h.at(middle));
    h.cover([0., 0., 0., 200.]).frames(1.);
    assert!(h.is_at(middle, 430., 100.), "{}", h.at(middle));
    // What was fitted is fitted anew, also long after.
    let places = vec![h.place(100., 20.), h.place(300., 180.)];
    let goal = Goal::Places { places: places.clone(), apart: [20.; 4], nearest: 17., bearing: 0. };
    h.t.show(&mut h.c, goal, None, How::AtOnce);
    let zoom = h.c.zoom;
    h.frames(9.);
    h.t.resized(&mut h.c, DVec2::new(400., 860.));
    assert!(
        h.c.zoom > zoom + 0.5 && places.iter().all(|p| lies_in([DVec2::splat(19.), DVec2::new(381., 641.)], h.at(*p)))
    );
}

/// Where it will be is asked of it on its way.
#[test]
fn it_says_where_it_goes() {
    let mut h = Hand::new();
    assert_eq!(h.t.goal(&h.c), h.c);
    for (to, how) in [(h.place(250., 500.), How::Glide(0.5)), (h.place(200., -3000.), How::Suits)] {
        h.go_to(to, how);
        h.frames(0.1);
        h.cover(if h.c.covered[3] < 200. { CARD } else { [0., 62., 0., 100.] });
        let goal = h.t.goal(&h.c);
        let ends = h.frames(5.).c;
        assert!((goal.middle - ends.middle).length() * ends.world() < 0.5 && goal.covered == ends.covered);
    }
}

#[test]
fn what_steers_it_did_not_send_it_there() {
    let mut h = Hand::new();
    let place = h.place(300., 300.);
    h.go_to(place, How::Steers);
    assert!(h.cover(CARD).frames(1.).is_at(place, 200., 411.), "the picture stays");
}

/// Hardly anything is free: a way is still seen, and not turned inside out.
#[test]
fn there_is_little_room_for_a_way() {
    let h = Hand::new();
    let places = vec![h.place(150., 300.), h.place(250., 320.)];
    for bottom in [100., 560., 640., 700., 790., 1200.] {
        let covered = [0., 62., 0., bottom];
        let goal = Goal::Places { places: places.clone(), apart: [30., 40., 30., 48.], nearest: 17., bearing: 0. };
        let c = goal.with(&h.c, covered, |_| 0.).unwrap();
        let ys: Vec<f64> = places.iter().map(|p| c.see(&c.clip(), *p).unwrap().0.y).collect();
        let free = 860. - 62. - bottom;
        assert!(c.zoom > 13. && ys[1] - ys[0] > 15., "{bottom}: {ys:?}");
        assert!(free < 68. || ys.iter().all(|y| (62. ..=860. - bottom).contains(y)), "{bottom}: {ys:?}");
    }
}

#[test]
fn what_is_shown_already_or_soon_is_not_gone_to() {
    let mut h = Hand::new();
    let (near, low) = (h.place(250., 300.), h.place(200., 700.));
    let goes = h.go_to(near, How::Reveals);
    assert!(goes == Way::Stays && h.t.due().is_none());
    // Where the map was sent counts no more by it, and the picture stays.
    assert!(h.cover(CARD).frames(1.).is_at(near, 250., 300.));
    // On its way to where that will be seen it goes on.
    assert!(h.go_to(low, How::Reveals).seconds() > 0.);
    h.frames(0.1);
    assert_eq!(h.go_to(low, How::Reveals), Way::Stays);
    assert!(h.frames(2.).is_at(low, 200., 261.), "{}", h.at(low));
}
