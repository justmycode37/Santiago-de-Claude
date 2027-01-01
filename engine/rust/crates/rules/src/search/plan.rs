//! What a text asks for.
use super::lines;
use super::wire::{Find, Offer};
use crate::geo::Place;
use crate::search_intent::{self as intent, category, fold, near_phrase, number_only, plain, split_open, Category};

#[derive(Clone, Default)]
pub struct Plan {
    /// As it was typed, and folded.
    pub text: String,
    pub folded: String,
    /// Without "near me" and "open now".
    pub q: String,
    pub open_now: bool,
    /// The name, then the name of the stop where the last word may be its platform.
    pub names: Vec<String>,
    pub platform: Option<String>,
    pub stops: bool,
    pub house: Option<String>,
    pub category: Option<&'static Category>,
    /// "Restaurants in Bern": the place.
    pub around: Option<String>,
    pub point: Option<(Place, String)>,
    pub line: Option<lines::Query>,
}

/// The street of an address that was put into the field, and its town: a number typed after it is one there.
#[derive(Clone)]
pub struct Filled {
    pub street: String,
    pub town: String,
}
impl Filled {
    fn rest(&self, text: &str) -> Option<String> {
        let (text, street) = (intent::norm(text).to_lowercase(), intent::norm(&self.street).to_lowercase());
        text.strip_prefix(&street).filter(|_| !street.is_empty()).map(str::to_owned)
    }
    pub fn begins(&self, text: &str) -> bool {
        self.rest(text).is_some()
    }
}

impl Plan {
    pub fn new(text: &str, filled: Option<&Filled>) -> Self {
        let text = intent::norm(text);
        let (open, open_now) = split_open(&text);
        let mut q = near_phrase(&open).0;
        if let Some(f) = filled.filter(|f| f.rest(&q).is_some_and(|rest| number_only(&rest))) {
            q = format!("{} {}", intent::norm(&q), f.town);
        }
        let asked = intent::parse(&q);
        let around = intent::around(&text);
        Self {
            folded: fold(&text),
            open_now,
            names: asked.asks,
            platform: asked.platform,
            stops: asked.stop_asked,
            house: asked.house_number,
            category: match &around {
                Some((label, _)) => intent::CATEGORIES.iter().find(|c| c.label == *label),
                None => category(&text, false),
            },
            around: around.map(|(_, place)| place),
            point: point(&text),
            line: lines::parse(&text),
            q,
            text,
        }
    }
    /// The whole text is a word for its kind of place, not the beginning of one.
    pub fn names_category(&self) -> bool {
        category(&self.text, true).is_some()
    }
}

pub fn names(q: &str) -> Find {
    Find { q: q.into(), limit: 10, ..Find::default() }
}
pub fn places(q: &str) -> Find {
    Find { q: q.into(), limit: 30, ..Find::default() }
}
pub fn of_kind(c: &Category, near: Place, km: f64) -> Find {
    Find {
        tags: c.tags.clone(),
        named: Some(40),
        limit: 40,
        near: Some(near),
        radius: Some((km.clamp(0., 25.) * 1000.).round() as u32),
        ..Find::default()
    }
}

/// "46.948, 7.439", or the Swiss grid: "2600000 1200000", "600000 200000".
fn point(text: &str) -> Option<(Place, String)> {
    let number = |c: char| c.is_ascii_digit() || matches!(c, '.' | '-' | '\'');
    let (a, b) = text.split_once(|c: char| !number(c))?;
    let b = b.trim_start_matches([',', ';', '/', ' ']);
    let at = |lat: f64, lon: f64| Place { lat, lon };
    let grid = |s: &str| s.replace('\'', "").parse::<f64>().ok();
    let (mut e, mut n) = (grid(a)?, grid(b)?);
    let ranges = |e: f64, n: f64| (480_000. ..=850_000.).contains(&e) && (60_000. ..=310_000.).contains(&n);
    if e >= 2_000_000. && n >= 1_000_000. {
        (e, n) = (e - 2_000_000., n - 1_000_000.);
    }
    if ranges(e, n) {
        // (swisstopo's formulas, good to a metre)
        let (y, x) = ((e - 600_000.) / 1_000_000., (n - 200_000.) / 1_000_000.);
        let lon = 2.6779094 + 4.728982 * y + 0.791484 * y * x + 0.1306 * y * x * x - 0.0436 * y.powi(3);
        let lat =
            16.9023892 + 3.238272 * x - 0.270978 * y * y - 0.002528 * x * x - 0.0447 * y * y * x - 0.0140 * x.powi(3);
        return Some((at(lat * 100. / 36., lon * 100. / 36.), format!("Swiss grid {e:.0} / {n:.0}")));
    }
    let (lat, lon) = (a.parse::<f64>().ok()?, b.parse::<f64>().ok()?);
    let is = a.contains('.') && b.contains('.') && lat.abs() <= 90. && lon.abs() <= 180.;
    is.then(|| (at(lat, lon), String::new()))
}

/// The kinds of place that the empty field offers: key, label, and what finds them.
const KINDS: [(&str, &str, &str); 12] = [
    ("offices", "Town halls & migration", "immigration office"),
    ("restaurants", "Restaurants", "restaurant"),
    ("cafes", "Cafés", "cafe"),
    ("supermarkets", "Supermarkets", "supermarket"),
    ("hotels", "Hotels", "hotel"),
    ("bars", "Bars", "bar"),
    ("bakeries", "Bakeries", "bakery"),
    ("pharmacies", "Pharmacies", "pharmacy"),
    ("museums", "Museums", "museum"),
    ("parks", "Parks", "park"),
    ("atms", "Cash machines", "atm"),
    ("gyms", "Gyms", "gym"),
];
/// The add-ons', and the words for them.
const ADDONS: [(&str, &str, &[&str]); 3] = [
    (
        "language",
        "Language courses",
        &[
            "language course",
            "language courses",
            "language cafe",
            "german course",
            "german courses",
            "learn german",
            "learn french",
            "deutschkurs",
            "deutschkurse",
            "sprachkurs",
            "sprachkurse",
            "cours de francais",
            "corso di italiano",
            "integration course",
        ],
    ),
    (
        "hikes",
        "Hikes",
        &[
            "hike",
            "hikes",
            "hiking",
            "wandern",
            "wanderung",
            "wanderungen",
            "wanderweg",
            "randonnee",
            "randonnees",
            "escursione",
            "escursioni",
            "trail",
            "gpx",
        ],
    ),
    (
        "skiday",
        "Ski day",
        &[
            "ski",
            "skiing",
            "ski day",
            "ski area",
            "ski areas",
            "ski resort",
            "snowboard",
            "skitag",
            "skigebiet",
            "skigebiete",
            "skifahren",
            "piste",
            "pistes",
            "journee de ski",
            "domaine skiable",
            "giornata sugli sci",
            "comprensorio sciistico",
            "sci",
            "sciare",
        ],
    ),
];

/// What finds the places of a key of an offer; any other text finds them by itself.
pub fn of_key(key: &str) -> &str {
    KINDS.iter().find(|k| k.0 == key).map_or(key.trim_start_matches("q:"), |k| k.2)
}

fn kind((key, label, _): (&str, &str, &str), newcomer: bool) -> Offer {
    Offer { key: key.into(), label: label.into(), addon: false, newcomer }
}
fn addon((key, label, _): &(&str, &str, &[&str])) -> Offer {
    Offer { key: (*key).into(), label: (*label).into(), addon: true, newcomer: *key == "language" }
}
/// Whether this key of the history can still be opened.
pub fn known(key: &str, on: &[String]) -> bool {
    ADDONS.iter().all(|a| a.0 != key) || on.iter().any(|o| o == key)
}

/// For an empty field: what is for newcomers, what the add-ons have, then what people look for at this hour.
/// `addons`: also those, not only places.
pub fn for_you(on: &[String], addons: bool, hour: i32) -> Vec<Offer> {
    let newcomer = on.iter().any(|o| o == "newcomer");
    let mut out: Vec<Offer> =
        ADDONS.iter().filter(|a| addons && known(a.0, on)).map(addon).filter(|o| newcomer || !o.newcomer).collect();
    if newcomer {
        let at = usize::from(out.first().is_some_and(|o| o.newcomer));
        out.insert(at, kind(KINDS[0], true));
    }
    let order = match hour {
        5..10 => ["cafes", "bakeries", "supermarkets", "restaurants", "pharmacies", "parks", "hotels", "museums"],
        10..15 => ["restaurants", "cafes", "supermarkets", "museums", "parks", "pharmacies", "hotels", "bars"],
        15..21 => ["restaurants", "supermarkets", "bars", "cafes", "hotels", "pharmacies", "gyms", "museums"],
        _ => ["bars", "restaurants", "hotels", "atms", "pharmacies", "supermarkets", "cafes", "parks"],
    };
    out.extend(order.iter().filter_map(|key| KINDS.iter().find(|k| k.0 == *key)).map(|&k| kind(k, false)));
    out
}

/// Up to two that the text names: what an add-on has of that name, then the kinds of place.
pub fn named(text: &str, on: &[String]) -> Vec<Offer> {
    let query = near_phrase(text).0;
    let q = plain(&query);
    let n = q.chars().count();
    let fits = |w: &str| w == q || n >= 5 && w.starts_with(&q);
    let addon =
        ADDONS.iter().find(|a| n >= 3 && known(a.0, on) && (fold(a.1) == q || a.2.iter().any(|w| fits(w)))).map(addon);
    let kinds = intent::matches(text, false).into_iter().filter(|_| n >= 3).map(|c| {
        let core = KINDS.iter().find(|k| category(k.2, false).is_some_and(|k| k.label == c.label));
        match core {
            Some(&k) => kind(k, k.0 == "offices"),
            None => Offer {
                key: format!("q:{}", fold(&c.label)),
                label: c.label.clone(),
                addon: false,
                newcomer: false,
            },
        }
    });
    addon.into_iter().chain(kinds).take(2).collect()
}
