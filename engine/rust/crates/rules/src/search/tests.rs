use super::places::{Found, Is};
use super::tiles::{Kind, Map, Spot};
use super::wire::*;
use super::*;

const HERE: Place = Place { lat: 46.948, lon: 7.4474 };

fn at(lon: f64) -> Option<Place> {
    Some(Place { lat: 46.948, lon })
}
fn stop(id: &str, name: &str, lon: f64) -> Found {
    Found { id: id.into(), name: name.into(), kind: Is::Station, at: at(lon), modes: vec![3], ..Found::default() }
}
fn address(name: &str, town: &str) -> Found {
    Found { name: name.into(), kind: Is::Address, at: at(7.449), detail: town.into(), ..Found::default() }
}
fn poi(id: &str, name: &str, detail: &str, lon: f64) -> Found {
    Found { id: id.into(), name: name.into(), at: at(lon), detail: detail.into(), ..Found::default() }
}
fn bar(id: &str, name: &str, lon: f64) -> Found {
    Found { tag: "amenity:bar".into(), ..poi(id, name, "Bar", lon) }
}
fn kept(title: &str, lon: f64) -> Kept {
    Kept {
        title: title.into(),
        at: at(lon),
        origin: "kante".into(),
        kind: "station".into(),
        t: 1.,
        s: 1.,
        ..Kept::default()
    }
}

type Engine = dyn Fn(&Find) -> Option<Vec<Found>>;
/// An app with one field and an engine that answers what the test says, at once or when it is told to.
struct App {
    book: Book,
    now: Now,
    clock: f64,
    engine: Box<Engine>,
    waiting: Vec<Ask>,
    asked: Vec<String>,
    show: Show,
    wake: Option<f64>,
    go: Option<Go>,
    /// The engine answers only what this lets through.
    held: fn(&Ask) -> bool,
}

impl App {
    fn new(engine: impl Fn(&Find) -> Option<Vec<Found>> + 'static) -> Self {
        let view = Some(vec![HERE.lon - 0.02, HERE.lat - 0.01, HERE.lon + 0.02, HERE.lat + 0.01]);
        // (noon on a Tuesday in winter)
        Self {
            book: Book::default(),
            now: Now { id: 1, center: Some(HERE), view, online: true, engine: true, ..Now::default() },
            clock: 1_799_146_800_000.,
            engine: Box::new(engine),
            waiting: vec![],
            asked: vec![],
            show: Show::default(),
            wake: None,
            go: None,
            held: |_| false,
        }
    }
    fn kramgasse() -> Self {
        Self::new(|f| {
            Some(if f.q.to_lowercase().starts_with("kram") {
                vec![stop("st:1", "Kramgasse", 7.449), poi("poi:3", "Kramgasse Bar", "Bar · Kramgasse 4, Bern", 7.449)]
            } else {
                vec![]
            })
        })
    }

    fn step(&mut self, did: Did) -> Option<String> {
        let Now { id, field, center, gps, start, online, engine, lines, .. } = self.now;
        let (view, offers) = (self.now.view.clone(), self.now.offers.clone());
        let library = self.now.library.take();
        let now = self.clock;
        let q = Now { id, now, field, center, view, gps, start, online, engine, lines, offers, library, did };
        let r = self.book.step(q);
        for ask in r.asks {
            if let Some(f) = &ask.find {
                self.asked.push(if f.tags.is_empty() { format!("{} {}", f.q, f.limit) } else { f.tags.join(",") });
            }
            self.waiting.push(ask);
        }
        self.wake = r.wake.map(|ms| self.clock + ms);
        self.show = r.show.unwrap_or_else(|| self.show.clone());
        if r.go.is_some() {
            self.go = r.go;
        }
        r.text
    }
    /// The engine and the map answer what is not held back.
    fn answer(&mut self) {
        while let Some(i) = self.waiting.iter().position(|a| !(self.held)(a)) {
            let ask = self.waiting.remove(i);
            let rows = ask.find.as_ref().map_or(Some(vec![]), |f| (self.engine)(f));
            let failed = rows.is_none();
            let answer = Answer { id: ask.id, rows: rows.unwrap_or_default(), failed, ..Answer::default() };
            self.step(Did { answers: vec![answer], ..Did::default() });
        }
    }
    /// So much time goes by, with all that is due in it.
    fn pass(&mut self, ms: f64) {
        let end = self.clock + ms;
        self.answer();
        while let Some(due) = self.wake.filter(|&w| w <= end) {
            self.clock = due.max(self.clock + 1.);
            self.step(Did::default());
            self.answer();
        }
        self.clock = end;
    }
    fn types(&mut self, text: &str) {
        self.step(Did { typed: Some(text.into()), ..Did::default() });
    }
    fn search(&mut self, text: &str) {
        self.types(text);
        self.pass(5000.);
    }
    fn enter(&mut self) {
        self.go = None;
        self.step(Did { enter: true, ..Did::default() });
    }
    fn list(&mut self, text: &str, here: bool) {
        self.step(Did { list: Some(List { text: text.into(), here }), ..Did::default() });
        self.pass(5000.);
    }
    fn library(&mut self, saved: Vec<Kept>, recent: Vec<Kept>) {
        self.now.library = Some(Library { saved, recent });
    }
    fn map(&mut self, file: u32, kinds: &[(&str, &str, u32)], rows: Vec<Spot>) {
        let kind = |&(group, label, rank): &(&str, &str, u32)| Kind {
            label: label.into(),
            group: group.into(),
            group_label: group.into(),
            rank,
        };
        let kinds = (!kinds.is_empty()).then(|| kinds.iter().map(kind).collect());
        self.book.act(Action::Map(Map { kinds, file, rows }));
    }
    fn titles(&self) -> Vec<&str> {
        self.show.rows.iter().map(|r| &*r.title).collect()
    }
}

fn spot(kind: usize, name: &str, lat: f64) -> Spot {
    Spot {
        at: Place { lat, lon: HERE.lon },
        kind,
        name: name.into(),
        access: String::new(),
        address: String::new(),
        hours: String::new(),
    }
}

#[test]
fn the_rows_of_all_sources() {
    let mut app = App::kramgasse();
    app.types("kramgasse");
    assert!(app.show.busy && app.show.say.is_none());
    app.pass(5000.);
    assert_eq!(app.titles(), ["Kramgasse", "Kramgasse Bar"]);
    assert_eq!((app.show.busy, app.show.say, app.show.pins), (false, None, 0));
    let row = &app.show.rows[1];
    assert_eq!((&*row.subtitle, &*row.kind, row.place), ("Bar · 120 m · Kramgasse 4, Bern", "bar", true));
    assert!(app.wake.is_none(), "nothing more to come");
    app.types("");
    assert!(app.titles().is_empty() && !app.show.busy);
    app.search("qwertz");
    assert_eq!(app.show.say, Some(Say::NoResults));
}

#[test]
fn a_slow_answer_never_replaces_the_rows_of_a_later_text() {
    let mut app = App::new(|f| {
        let name = if f.q == "ber" { "Berneck" } else { "Bern" };
        Some(vec![stop(&format!("st:{name}"), name, 7.44)])
    });
    app.held = |a| a.find.as_ref().is_some_and(|f| f.q == "ber");
    app.types("ber");
    app.pass(300.);
    app.types("bern");
    app.held = |_| false;
    app.answer();
    assert!(!app.titles().contains(&"Berneck"));
    app.pass(5000.);
    assert_eq!(app.titles(), ["Bern"]);
    // (it is kept: once more typed, it is there at once)
    let asked = app.asked.len();
    app.search("ber");
    assert_eq!((app.titles(), app.asked.len()), (vec!["Berneck"], asked));
}

#[test]
fn asked_ahead_while_typing_and_the_rows_that_fit_stay() {
    let mut app = App::kramgasse();
    app.types("kram");
    app.answer();
    assert_eq!(app.titles(), ["Kramgasse", "Kramgasse Bar"], "before the pause is over");
    assert_eq!(app.asked, ["kram 10"]);
    app.pass(5000.);
    app.held = |_| true;
    app.types("kramgasse ba");
    assert_eq!(app.titles(), ["Kramgasse Bar"]);
    assert_eq!(app.asked.len(), 2, "what fits is enough until the pause");
    // not for a stop on the way, and no more than twice between two searches
    let mut app = App::kramgasse();
    for text in ["kr", "kra", "kram", "kramg", "kramga"] {
        app.types(text);
        app.pass(180.);
    }
    assert_eq!(app.asked, ["kr 10", "kra 10"]);
    app.now.field = Field::Via;
    app.types("kramgass");
    app.pass(190.);
    assert_eq!(app.asked.len(), 2);
    app.pass(5000.);
    assert_eq!(app.titles().len(), 2);
}

#[test]
fn enter_does_not_wait_for_what_cannot_change_the_first_row() {
    let held = |a: &Ask| a.find.as_ref().is_some_and(|f| f.limit == 30);
    let mut app = App::kramgasse();
    app.held = held;
    app.types("kramgasse");
    app.enter();
    assert_eq!(app.go, None);
    app.pass(260.);
    assert_eq!(app.go, Some(Go { of: Of::Row, i: 0, card: false }));
    // a place on top: more of them may come, and are shown together on the map
    let mut app = App::new(|f| {
        let bars = [bar("poi:3", "Kramgasse Bar", 7.449), bar("poi:4", "Kramgasse Bar 2", 7.46)];
        Some(if f.limit == 30 { bars.to_vec() } else { bars[..1].to_vec() })
    });
    app.held = held;
    app.types("kramgasse b");
    app.enter();
    app.pass(1000.);
    assert_eq!((app.go, app.titles()), (None, vec!["Kramgasse Bar"]));
    app.held = |_| false;
    app.pass(10.);
    assert_eq!(app.go, Some(Go { of: Of::Pins, i: 0, card: false }));
}

#[test]
fn enter_waits_where_a_nearer_row_could_come_first() {
    let mut app = App::new(|f| {
        let geneva = Found { at: Some(Place { lat: 46.2, lon: 6.14 }), ..stop("st:1", "Kramgasse", 0.) };
        Some(vec![if f.limit == 30 { bar("poi:4", "Kramgasse", 7.449) } else { geneva }])
    });
    app.now.gps = Some(HERE);
    app.held = |a| a.find.as_ref().is_some_and(|f| f.limit == 30);
    app.types("kramgasse");
    app.enter();
    app.pass(1000.);
    assert_eq!((app.go, app.titles()), (None, vec!["Kramgasse"]));
    app.held = |_| false;
    app.pass(10.);
    assert_eq!(app.go.map(|g| (g.i, g.card)), Some((0, true)));
    assert_eq!(app.show.rows[0].kind, "bar");
}

#[test]
fn no_engine_and_no_connection() {
    let mut app = App::kramgasse();
    (app.now.engine, app.now.online) = (false, false);
    app.search("kramgasse");
    assert_eq!((app.show.say, app.asked.len()), (Some(Say::NoConnection), 0));
    app.now.online = true;
    app.step(Did::default());
    assert_eq!(app.show.say, Some(Say::Unavailable));
    app.now.engine = true;
    app.step(Did::default());
    app.pass(5000.);
    assert_eq!((app.titles().len(), app.show.say), (2, None));
    // left: the engine that comes back starts nothing
    let mut app = App::kramgasse();
    app.now.engine = false;
    app.search("kramg");
    app.step(Did { leave: true, ..Did::default() });
    app.now.engine = true;
    app.step(Did::default());
    app.pass(5000.);
    assert!(app.asked.is_empty());
    app.search("kramg");
    assert_eq!(app.titles().len(), 2, "until they come back to it");
}

#[test]
fn an_engine_that_fails_is_asked_again_when_they_say_so() {
    thread_local!(static DOWN: std::cell::Cell<bool> = const { std::cell::Cell::new(true) });
    let mut app = App::new(|_| (!DOWN.get()).then(|| vec![stop("st:1", "Kramgasse", 7.449)]));
    app.search("kramgasse");
    assert_eq!(app.show.say, Some(Say::Unavailable));
    DOWN.set(false);
    app.enter();
    assert_eq!(app.go.map(|g| g.of), Some(Of::Nothing));
    app.types("kramgasse");
    app.pass(5000.);
    assert_eq!(app.titles(), ["Kramgasse"]);
    DOWN.set(true);
    app.search("kramgass");
    assert_eq!(app.show.say, Some(Say::Unavailable));
    DOWN.set(false);
    app.step(Did { again: true, ..Did::default() });
    assert!(app.show.busy);
    app.pass(5000.);
    assert_eq!(app.titles(), ["Kramgasse"]);
}

#[test]
fn an_engine_that_says_nothing_is_not_waited_for_but_still_heard() {
    let mut app = App::kramgasse();
    app.held = |_| true;
    app.search("kramgasse");
    assert!(app.show.busy, "the map may take longer");
    app.pass(8000.);
    assert_eq!((app.show.busy, app.show.say), (false, Some(Say::Unavailable)));
    app.held = |_| false;
    app.answer();
    assert_eq!((app.titles().len(), app.show.say), (2, None));
}

#[test]
fn only_the_places_of_the_map() {
    let mut app = App::new(|_| None);
    app.map(1, &[("water", "Drinking water", 2)], vec![spot(0, "Kramgassbrunnen", 46.948)]);
    app.search("kramgassb");
    assert_eq!((app.titles(), app.show.say), (vec!["Kramgassbrunnen"], Some(Say::Partial)));
    assert_eq!((app.show.rows[0].file, app.show.rows[0].ask), (Some(1), None));
    // places that are still to come, and then are there
    let mut app = App::new(|_| Some(vec![]));
    app.held = |a| a.map.is_some();
    app.types("kramgassb");
    app.pass(300.);
    let id = app.waiting[0].id;
    let missing = |missing| Did { answers: vec![Answer { id, missing, ..Answer::default() }], ..Did::default() };
    app.step(missing(Some(Say::PlacesComing)));
    assert_eq!(app.show.say, Some(Say::PlacesComing));
    app.map(1, &[("water", "Drinking water", 2)], vec![spot(0, "Kramgassbrunnen", 46.948)]);
    app.step(missing(None));
    assert_eq!((app.titles(), app.show.say), (vec!["Kramgassbrunnen"], None));
}

#[test]
fn kinds_and_names_of_the_map() {
    let kinds = [
        ("toilets", "Toilet", 0),
        ("toilets", "Customer toilet", 1),
        ("water", "Drinking water", 2),
        ("info", "Recycling", 3),
    ];
    let mut app = App::new(|_| Some(vec![]));
    let mut closed = spot(0, "", 46.9481);
    closed.access = "private".into();
    let rows = vec![
        spot(0, "", 46.955),
        spot(0, "", 46.95),
        closed,
        spot(2, "Zytgloggebrunnen", 46.9482),
        spot(3, "Zytgloggesammlung", 46.9482),
        spot(0, "", 47.5),
    ];
    app.map(1, &kinds, rows);
    app.search("toilets");
    assert_eq!(
        app.show.rows.iter().map(|r| r.i).collect::<Vec<_>>(),
        [1, 0],
        "the nearest first, none that is private"
    );
    assert_eq!((&*app.show.rows[0].title, &*app.show.rows[0].subtitle), ("Toilet", "220 m"));
    app.search("WC in der Nähe");
    assert_eq!(app.titles().len(), 2);
    app.search("zytglogge");
    assert_eq!(app.titles(), ["Zytgloggebrunnen"]);
    // a file that was read again takes the place of the old one
    app.map(1, &[], vec![spot(0, "Zytgloggeklo", 46.95)]);
    app.search("zytglogg");
    assert_eq!(app.titles(), ["Zytgloggeklo"]);
}

#[test]
fn a_big_town_is_searched_quickly() {
    let mut app = App::new(|_| Some(vec![]));
    let rows = (0..60_000).map(|i| spot(i % 2, &format!("Brunnen {i}"), 46.9 + f64::from(i as u32) * 1e-6)).collect();
    app.map(1, &[("water", "Drinking water", 2), ("toilets", "Toilet", 0)], rows);
    let start = std::time::Instant::now();
    app.search("brunnen 59999");
    assert_eq!(app.titles(), ["Brunnen 59999"]);
    assert!(start.elapsed().as_millis() < 500, "{:?}", start.elapsed());
}

#[test]
fn a_category_near_the_middle_and_further_out() {
    let mut app = App::new(|f| {
        let far = f.radius.is_some_and(|r| r > 4000);
        Some(if f.tags.is_empty() {
            vec![]
        } else if far {
            vec![bar("poi:1", "Bar A", 7.449), bar("poi:2", "Bar B", 7.48)]
        } else {
            vec![bar("poi:1", "Bar A", 7.449)]
        })
    });
    app.search("bars near me");
    assert_eq!((app.titles(), app.show.category.as_deref()), (vec!["Bar A", "Bar B"], Some("Bars")));
    assert_eq!(app.show.offers[0].key, "bars");
    assert_eq!(app.show.pins, 0, "the category is there for that");
    app.enter();
    assert_eq!(app.go.map(|g| g.of), Some(Of::Offer));
    // from the start: there is no category to open, but places to choose among
    app.now.field = Field::From;
    app.search("bars");
    assert_eq!((app.show.offers.len(), app.show.pins), (0, 2));
}

#[test]
fn the_beginning_of_a_word_may_be_a_name() {
    let mut app = App::new(|f| {
        Some(if f.tags.is_empty() {
            vec![stop("st:1", "Restau", 7.449)]
        } else {
            vec![poi("poi:1", "Krone", "Restaurant", 7.45)]
        })
    });
    app.search("Restau");
    assert_eq!((app.titles(), app.show.category.clone()), (vec!["Restau", "Krone"], None));
    app.search("restaurant");
    assert_eq!((app.titles(), app.show.category.as_deref()), (vec!["Krone", "Restau"], Some("Restaurants")));
}

#[test]
fn places_in_a_town() {
    let mut app = App::new(|f| {
        Some(match (&*f.q, f.radius) {
            ("Zürich", _) => vec![stop("st:2", "Zürich HB", 8.54), poi("poi:9", "Zürich", "City", 8.55)],
            (_, Some(2500)) => vec![poi("poi:1", "Krone", "Restaurant", 8.551)],
            _ => vec![],
        })
    });
    app.search("Restaurants in Zürich");
    assert_eq!((app.titles(), app.show.category.as_deref()), (vec!["Krone"], Some("Restaurants")));
    assert_eq!(app.show.rows[0].metres.round(), 76., "from the town, not from here");
}

#[test]
fn open_ones_first_where_that_was_asked_for() {
    let mut app = App::new(|f| {
        let with =
            |id: &str, name: &str, hours: &str| Found { hours: hours.into(), ..poi(id, name, "Pharmacy", 7.449) };
        Some(if f.tags.is_empty() {
            vec![]
        } else {
            vec![
                with("poi:1", "A", "Mo-Su 20:00-21:00"),
                with("poi:2", "B", ""),
                with("poi:3", "C", "Mo-Su 08:00-20:00"),
            ]
        })
    });
    app.search("pharmacy open now");
    assert_eq!((app.titles(), app.show.open_now), (vec!["C", "B", "A"], true));
    assert_eq!(app.show.rows.iter().map(|r| r.open).collect::<Vec<_>>(), [Some(true), None, Some(false)]);
}

#[test]
fn a_list_of_the_best_places() {
    let engine = |f: &Find| {
        let near = bar("poi:3", "Bar A", 7.449);
        let famous = Found { prominence: Some(90.), ..bar("poi:5", "Bar C", 7.451) };
        let outside = bar("poi:4", "Bar B", 7.6);
        Some(match (f.tags.is_empty(), &f.within) {
            (true, _) => vec![],
            (_, Some(_)) => vec![near],
            _ => vec![near, famous, outside],
        })
    };
    let mut app = App::new(engine);
    app.list("bar", false);
    assert_eq!(app.titles(), ["Bar A", "Bar C", "Bar B"]);
    assert_eq!(app.show.category.as_deref(), Some("Bars"));
    app.list("bar", true);
    assert_eq!(app.titles(), ["Bar A"], "only what is in view");
    app.step(Did { tap: Some(Pick { of: Of::Row, i: 0 }), ..Did::default() });
    assert_eq!(app.go, Some(Go { of: Of::Row, i: 0, card: true }));
    app.show = Show::default();
    app.list("bars", true);
    assert_eq!(app.titles(), ["Bar A"], "the same again is shown again, and a key is as good as a word");
    // a map that moves on asks for nothing
    let asked = app.asked.len();
    (app.now.center, app.now.view) = (at(8.), None);
    app.step(Did::default());
    assert_eq!(app.asked.len(), asked);
}

#[test]
fn a_list_leaves_out_what_is_far_or_closed() {
    let engine = |f: &Find| {
        let bar = |(i, open): (usize, &&str)| {
            let lon = if i == 5 { 8. } else { 7.448 + i as f64 * 0.001 };
            Found { hours: (*open).into(), ..bar(&format!("poi:{i}"), &format!("Bar {i}"), lon) }
        };
        let hours = ["24/7", "", "Mo-Su 20:00-23:00", "24/7", "24/7", "24/7", "24/7"];
        Some(if f.tags.is_empty() { vec![] } else { hours.iter().enumerate().map(bar).collect() })
    };
    let mut app = App::new(engine);
    app.list("bar", false);
    assert_eq!(app.titles(), ["Bar 0", "Bar 1", "Bar 2", "Bar 3", "Bar 4", "Bar 6"]);
    app.list("bar open now", false);
    assert_eq!(app.titles(), ["Bar 0", "Bar 3", "Bar 4", "Bar 6", "Bar 1"]);
}

#[test]
fn a_category_without_an_answer_is_that_of_the_map() {
    let mut app = App::new(|_| None);
    app.map(1, &[("toilets", "Toilet", 1)], vec![spot(0, "Far", 46.9515), spot(0, "Near", 46.9485)]);
    app.list("toilets", false);
    assert_eq!(app.titles(), ["Near", "Far"]);
    app.map(1, &[], vec![]);
    app.list("toilets", false);
    assert_eq!(app.show.say, Some(Say::NoResults));
    app.now.online = false;
    app.list("toilets", false);
    assert_eq!(app.show.say, Some(Say::NoConnection));
}

#[test]
fn a_platform_goes_first() {
    let engine = |f: &Find| Some(if f.q == "Bern" { vec![stop("st:7000", "Bern", 7.4391)] } else { vec![] });
    for (text, asked) in [("Bern Gleis 7", "Bern 10"), ("Bern 7", "Bern 7 10")] {
        let mut app = App::new(engine);
        app.held = |a| a.platform.is_some();
        app.types(text);
        app.pass(300.);
        assert_eq!(app.asked[0], asked);
        let ask = app.waiting.pop().unwrap();
        let platform = ask.platform.unwrap();
        assert_eq!((platform.stations, &*platform.sign), (vec!["st:7000".to_owned()], "7"));
        let found = Found { id: String::new(), ..stop("", "Bern, platform 7", 7.44) };
        app.step(Did {
            answers: vec![Answer { id: ask.id, rows: vec![found], ..Answer::default() }],
            ..Did::default()
        });
        assert_eq!(app.titles()[0], "Bern, platform 7");
        // one that is not there leaves the station
        let mut app = App::new(engine);
        app.search(text);
        assert_eq!(app.titles(), if asked == "Bern 10" { vec!["Bern"] } else { vec![] });
    }
}

#[test]
fn a_street_that_was_filled_in_is_looked_for_in_its_town() {
    let mut app = App::new(|f| Some(if f.q == "kramg" { vec![address("Kramgasse 12", "3011 Bern")] } else { vec![] }));
    app.search("kramg");
    assert_eq!(app.show.rows[0].subtitle, "3011 Bern");
    let fill = Fill { title: "Kramgasse 12".into(), address: Some("3011 Bern".into()) };
    let text = app.step(Did { fill: Some(fill), ..Did::default() });
    assert_eq!(text.as_deref(), Some("Kramgasse "));
    app.search("Kramgasse 3");
    assert!(app.asked.contains(&"Kramgasse 3 3011 Bern 10".into()), "{:?}", app.asked);
    app.search("Marktgasse");
    app.search("Kramgasse 3");
    assert!(app.asked.contains(&"Kramgasse 3 10".into()));
}

#[test]
fn nothing_but_the_text_goes_in_with_a_name() {
    let mut app = App::kramgasse();
    app.now.gps = Some(HERE);
    app.types("kramgasse 1");
    app.pass(300.);
    app.held = |_| true;
    app.types("kramgasse 12");
    app.pass(300.);
    for f in app.waiting.iter().filter_map(|a| a.find.as_ref()) {
        assert!(f.near.is_none() && f.within.is_none() && f.radius.is_none());
    }
}

#[test]
fn a_point_on_the_map() {
    let mut app = App::kramgasse();
    for text in ["46.948, 7.439", "46.948 7.439", "46.948;7.439"] {
        app.search(text);
        assert_eq!(app.titles(), ["46.94800, 7.43900"]);
    }
    app.search("2'600'000 1'200'000");
    let bern = app.show.rows[0].at.unwrap();
    assert!((bern.lat - 46.95108).abs() < 1e-4 && (bern.lon - 7.43863).abs() < 1e-4, "{bern:?}");
    assert!(app.show.rows[0].subtitle.contains("Swiss grid 600000 / 200000"));
    app.enter();
    assert_eq!(app.go, Some(Go { of: Of::Row, i: 0, card: false }));
    assert!(app.asked.is_empty());
}

#[test]
fn lines_on_their_way() {
    use super::lines::Vehicle;
    let mut app = App::new(|_| Some(vec![]));
    app.now.lines = true;
    app.held = |a| a.vehicles.is_some();
    app.types("Bus 10");
    app.enter();
    app.pass(300.);
    let ask = app.waiting.remove(0);
    assert_eq!(ask.vehicles, Some(vec![7.39, 46.91, 7.51, 46.99]));
    assert_eq!(app.go, None, "a line may come");
    app.step(Did { answers: vec![Answer { id: ask.id, ..Answer::default() }], ..Did::default() });
    let ask = app.waiting.remove(0);
    assert_eq!(ask.vehicles, Some(vec![7.15, 46.75, 7.75, 47.15]), "further out");
    let bus =
        |sign: &str, lon| Vehicle { mode: 3, name: "10".into(), sign: sign.into(), at: at(lon), ..Vehicle::default() };
    let vehicles = vec![bus("Köniz", 7.5), bus("Ostermundigen", 7.45)];
    app.step(Did { answers: vec![Answer { id: ask.id, vehicles, ..Answer::default() }], ..Did::default() });
    assert_eq!(app.show.lines[0].vehicles, [1, 0]);
    assert_eq!(app.show.lines[0].signs, ["Ostermundigen", "Köniz"]);
    assert_eq!(app.go, Some(Go { of: Of::Line, i: 0, card: false }));
}

#[test]
fn what_an_empty_field_offers() {
    let mut app = App::kramgasse();
    let key = |key: &str| Kept { title: key.into(), key: Some(key.into()), t: 1., s: 1., ..Kept::default() };
    let trip = Kept { title: "A → B".into(), ..Kept::default() };
    let often = |title: &str, lon, s| Kept { t: 1_799_146_800_000., s, ..kept(title, lon) };
    let recent = vec![
        kept("Home", 7.44),
        key("hikes"),
        key("bars"),
        trip,
        kept("A", 7.1),
        kept("B", 7.2),
        often("C", 7.3, 1.),
        often("D", 7.4, 2.),
        often("E", 7.5, 3.),
    ];
    app.library(vec![kept("Home", 7.44)], recent);
    app.types("");
    assert_eq!((app.show.recent.clone(), app.show.frequent.clone()), (vec![2, 3, 4, 5], vec![8, 7]));
    let keys = |app: &App| app.show.offers.iter().map(|o| o.key.clone()).collect::<Vec<_>>();
    assert_eq!(keys(&app)[..3], ["restaurants", "cafes", "supermarkets"]);
    app.now.offers = ["language", "hikes", "newcomer"].map(str::to_owned).to_vec();
    app.step(Did::default());
    assert_eq!(keys(&app)[..4], ["language", "offices", "hikes", "restaurants"]);
    assert_eq!(app.show.recent, [1, 2, 3, 4]);
    app.now.field = Field::From;
    app.step(Did::default());
    assert_eq!(app.show.recent, [4, 5, 6, 7], "places only");
    app.now.field = Field::Saved;
    app.step(Did::default());
    assert!(app.show.offers.is_empty());
}

#[test]
fn what_of_the_library_goes_with_the_text() {
    let mut app = App::kramgasse();
    app.now.offers = vec!["hikes".into()];
    let role = |role: &str, k: Kept| Kept { role: Some(role.into()), ..k };
    let bars = Kept { title: "Bars".into(), key: Some("bars".into()), ..Kept::default() };
    app.library(
        vec![role("home", kept("Junkerngasse 3", 7.45)), kept("Kramgasse", 7.449)],
        vec![bars, kept("Barfüsserplatz", 7.5)],
    );
    app.search("kram");
    assert!(app.show.saved.is_empty(), "it is among the rows");
    app.search("zuhause");
    assert_eq!(app.show.saved, [0]);
    app.enter();
    assert_eq!(app.go, Some(Go { of: Of::Saved, i: 0, card: false }));
    // one letter: what is theirs, at once
    app.types("j");
    assert_eq!(app.show.saved, [0]);
    app.search("bar");
    assert_eq!(
        (app.show.recent.clone(), &*app.show.offers[0].key),
        (vec![1], "bars"),
        "the category is offered already"
    );
    app.search("wandern");
    assert_eq!((&*app.show.offers[0].key, app.show.offers[0].addon), ("hikes", true));
    for text in ["bern", "migros", "st"] {
        app.search(text);
        assert!(app.show.offers.is_empty(), "{text}");
    }
}

#[test]
fn answers_are_kept_and_the_app_told_which() {
    let mut app = App::kramgasse();
    app.search("kramgasse");
    let asked = app.asked.len();
    app.types("kram");
    app.pass(5000.);
    app.search("kramgasse");
    assert_eq!(app.asked.len(), asked + 2, "only what is new");
    app.types("");
    app.pass(700_000.);
    app.search("kramgasse");
    assert_eq!(app.asked.len(), asked + 4, "ten minutes later again");
    for i in 0..100 {
        app.search(&format!("kramgasse {i}"));
    }
    let r = app.book.step(Now { id: 2, now: app.clock, ..Now::default() });
    let shown = app.show.rows.iter().filter_map(|r| r.ask).min().unwrap();
    assert!(r.since > 50 && r.since <= shown, "{} {shown}", r.since);
}

#[test]
fn a_clock_that_is_put_back_stops_nothing() {
    let mut app = App::kramgasse();
    app.types("kramgasse");
    app.clock -= 3_600_000.;
    app.step(Did::default());
    app.pass(5000.);
    assert_eq!(app.titles().len(), 2);
}

#[test]
fn a_message_that_cannot_be_read_says_where_and_not_what() {
    let wrong = answer(r#"{"step":{"id":1,"did":{"typed":["Kramgasse 3"]}}}"#).unwrap_err();
    assert!(wrong.starts_with("cannot be read, column ") && !wrong.contains("Kramgasse"), "{wrong}");
    assert!(answer(r#"{"step":{"id":901,"now":1}}"#).is_ok());
    assert_eq!(answer(r#"{"stop":{"id":901}}"#).unwrap(), true);
}

#[test]
fn the_library_in_any_script() {
    let mut app = App::new(|_| Some(vec![]));
    let named = |title: &str, name: &str| Kept {
        name: Some(name.into()),
        role: Some("fav".into()),
        ..kept(title, 7.6)
    };
    let recent = ["Москва", "القاهرة", "東京駅", "नमस्ते दिल्ली", "กรุงเทพ", "ベルン"];
    let recent = recent.iter().enumerate().map(|(i, t)| kept(t, 8. + i as f64)).collect();
    app.library(vec![named("Café Fédéral", "Дом друзей"), named("Zürich HB", "Anna")], recent);
    for (text, saved, recent) in [
        ("моск", vec![], vec![0]),
        ("МОСКВА", vec![], vec![0]),
        ("القا", vec![], vec![1]),
        ("東京", vec![], vec![2]),
        ("दिल्", vec![], vec![3]),
        ("ते", vec![], vec![]), // (marks stay in their word)
        ("กรุง", vec![], vec![4]),
        ("ルン", vec![], vec![]),
        ("дом д", vec![0], vec![]),
        ("cafe fed", vec![0], vec![]),
        ("anna", vec![1], vec![]),
    ] {
        app.search(text);
        assert_eq!((&app.show.saved, &app.show.recent), (&saved, &recent), "{text}");
    }
}

#[test]
fn the_words_that_an_arrow_fills_in() {
    for (title, typed, text) in [
        ("Kramgasse 12", "kramg", "Kramgasse "),
        ("Kramgasse 12a", "kramg", "Kramgasse "),
        ("Route de Berne 12bis", "route de b", "Route de Berne "),
        ("Via Cantonale 3/5", "via cant", "Via Cantonale "),
        ("Bahnhofstrasse 7-9", "bahnhofs", "Bahnhofstrasse "),
        ("Bundesgasse 3.1", "bundesg", "Bundesgasse "),
        ("Avenue du 24-Janvier 3", "avenue du", "Avenue du 24-Janvier "),
        ("  Kramgasse   12 ", "k", "Kramgasse "),
        ("Dammweg 29,31", "dammw", "Dammweg "),
        ("Seestrasse 12a/b", "sees", "Seestrasse "),
        ("Rue de Lyon 12 bis", "rue de l", "Rue de Lyon "),
        ("D4 5", "d4", "D4 "),
        ("Rue du 31-Décembre 5", "rue du 31-décembre 3", "Rue du 31-Décembre 5 "),
        ("Kramgasse 12", "kramgasse 1", "Kramgasse 12 "),
        ("Kramgasse 12", "3011 kram", "Kramgasse 12 "),
        ("Rue du 1 Mai", "rue du", "Rue du 1 Mai "),
        ("Avenue du 1er", "avenue", "Avenue du 1er "),
        ("12", "", "12 "),
    ] {
        assert_eq!(intent::fill(title, true, typed), text);
    }
    assert_eq!(intent::fill("Migros Marktgasse 3", false, "migros"), "Migros Marktgasse 3 ");
    let mut app = App::new(|_| Some(vec![]));
    for (typed, asked) in [
        ("Bahnhofstrasse 10", "Bahnhofstrasse 10 8001 Zürich 10"),
        ("bahnhofstrasse 10a", "bahnhofstrasse 10a 8001 Zürich 10"),
        ("Bahnhofstrasse10 b", "Bahnhofstrasse10 b 8001 Zürich 10"),
        ("Bahnhofstrasse 10 Bern", "Bahnhofstrasse 10 Bern 10"),
        ("Bahnhofplatz 1", "Bahnhofplatz 1 10"),
        ("Bahnhofstrassen 1", "Bahnhofstrassen 1 10"),
    ] {
        app.types("bahnh");
        let fill = Fill { title: "Bahnhofstrasse 7-9".into(), address: Some("8001 Zürich".into()) };
        assert_eq!(app.step(Did { fill: Some(fill), ..Did::default() }).as_deref(), Some("Bahnhofstrasse "));
        app.asked.clear();
        app.search(typed);
        assert!(app.asked.iter().any(|a| a == asked), "{typed}: {:?}", app.asked);
    }
}
