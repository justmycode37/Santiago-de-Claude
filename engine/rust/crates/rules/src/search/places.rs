//! What a place of the engine is, in the words its row shows.
use super::wire::Row;
use crate::geo::Place;
use crate::hours;
use crate::search_intent::{fold, CATEGORIES};
use serde::Deserialize;
use std::sync::LazyLock;

/// A place as the engine has it, without what no rule reads.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub struct Found {
    pub id: String,
    pub name: String,
    pub kind: Is,
    pub at: Option<Place>,
    pub detail: String,
    pub category: String,
    pub icon: String,
    pub tag: String,
    pub cuisine: String,
    pub diet: String,
    pub stars: String,
    pub hours: String,
    pub prominence: Option<f64>,
    pub modes: Vec<u32>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum Is {
    Station,
    Address,
    #[default]
    Place,
}

/// A row that may be shown, made ready once.
#[derive(Clone, Debug, Default)]
pub struct Hit {
    pub found: Found,
    /// Which answer or file of the map it is of, and where in it.
    pub ask: Option<u64>,
    pub file: Option<u32>,
    pub i: usize,
    pub title: String,
    pub kind: &'static str,
    tag_kind: &'static str,
    what: String,
    serves: String,
    pub address: String,
    category: String,
    /// It has a card of its own.
    pub place: bool,
    pub building: bool,
    pub unnamed: bool,
    /// A search by its name or kind may find it.
    searchable: bool,
}

const SKIP: &[&str] =
    &["highway", "information", "boundary", "place", "landuse", "natural", "waterway", "power", "barrier", "route"];
const SETTLEMENTS: &[&str] = &[
    "City",
    "Town",
    "Village",
    "Hamlet",
    "Suburb",
    "Quarter",
    "Neighbourhood",
    "Locality",
    "Isolated dwelling",
    "Municipality",
];

/// Kinds of row that are no place to go into.
pub fn geographic(kind: &str) -> bool {
    matches!(kind, "city" | "mountain" | "water" | "nature" | "postcode" | "address" | "station")
}

fn tag_kind(tag: &str) -> Option<&'static str> {
    Some(match tag {
        "restaurant" | "fast_food" | "food_court" | "meal_takeaway" | "meal_delivery" => "food",
        "cafe" | "coffee_shop" | "ice_cream" | "bakery" | "ice_cream_shop" | "confectionery" | "pastry"
        | "tea_house" => "cafe",
        "bar" | "pub" | "biergarten" | "nightclub" | "night_club" | "wine_bar" => "bar",
        "supermarket" | "convenience" | "kiosk" | "mall" | "department_store" | "clothes" | "shoes"
        | "grocery_store" | "shopping_mall" | "clothing_store" | "store" | "newsagent" => "shop",
        "chemist" | "pharmacy" | "hospital" | "doctors" | "doctor" | "clinic" | "dentist" | "drugstore" => "health",
        "atm" | "bank" | "bureau_de_change" => "money",
        "toilets" => "toilet",
        "drinking_water" | "fountain" => "drink",
        "public_bath" | "fitness_centre" | "sports_centre" | "swimming_pool" | "water_park" | "gym" | "stadium"
        | "pitch" => "sport",
        "hotel" | "hostel" | "guest_house" | "motel" | "lodging" | "apartment" | "camp_site" => "bed",
        "museum" | "gallery" | "art_gallery" | "theatre" | "cinema" | "movie_theater" | "arts_centre" | "library"
        | "place_of_worship" | "church" | "university" | "school" | "college" | "attraction" | "tourist_attraction"
        | "townhall" | "city_hall" | "post_office" | "police" => "building",
        "viewpoint" => "mountain",
        "park" | "garden" | "playground" | "nature_reserve" => "nature",
        "station" | "halt" | "train_station" | "transit_station" | "bus_station" | "subway_station" => "station",
        _ => return None,
    })
}
fn label(tag: &str) -> String {
    match tag {
        "fast_food" => "Fast food".into(),
        "cafe" => "Café".into(),
        "toilets" => "Toilets".into(),
        "doctors" => "Doctor".into(),
        "atm" => "Cash machine".into(),
        "chemist" => "Drugstore".into(),
        "place_of_worship" => "Place of worship".into(),
        "fitness_centre" => "Gym".into(),
        "sports_centre" => "Sports centre".into(),
        "drinking_water" => "Drinking water".into(),
        "convenience" => "Convenience store".into(),
        "kiosk" => "Kiosk".into(),
        "department_store" => "Department store".into(),
        "mall" => "Shopping centre".into(),
        "clothes" => "Clothes shop".into(),
        "hairdresser" => "Hairdresser".into(),
        "townhall" => "Town hall".into(),
        "government" => "Public office".into(),
        "yes" => "".into(),
        _ => upper(&tag.replace('_', " ")),
    }
}

fn poi_kind(icon: &str, detail: &str) -> &'static str {
    match icon {
        "city" | "village" => "city",
        "water" => "water",
        "mountain" => "mountain",
        "nature" => "nature",
        "grocery" | "hairdresser" | "shop" => "shop",
        "hut" | "camping" => "bed",
        "castle" | "sight" | "worship" | "civic" | "post" | "airport" | "office" => "building",
        "sport" | "swim" => "sport",
        "zoo" | "viewpoint" | "parking" | "car" | "bike" | "taxi" | "info" | "park" => "other",
        _ => {
            if let Some(k) = tag_kind(icon) {
                return k;
            }
            let detail = fold(detail);
            for (kind, parts) in [
                ("health", "pharm|hospital|doctor|clinic|dentist"),
                ("food", "restaurant|fast food|food"),
                ("cafe", "cafe|bakery|ice cream"),
                ("bar", "bar|pub"),
                ("shop", "shop|supermarket|store|market|kiosk"),
                ("bed", "hotel|hostel|guest"),
                ("money", "atm|cash|bank"),
                ("toilet", "toilet"),
                ("mountain", "peak|summit|mountain|viewpoint"),
                ("nature", "park|forest|lake|nature"),
            ] {
                if parts.split('|').any(|part| detail.contains(part)) {
                    return kind;
                }
            }
            "other"
        }
    }
}

static NAME_FILTERS: LazyLock<Vec<(&str, regex::Regex)>> = LazyLock::new(|| {
    CATEGORIES
        .iter()
        .filter_map(|c| {
            let pattern = c.names.as_deref()?;
            let matcher = regex::RegexBuilder::new(pattern).case_insensitive(true).build().expect("category names");
            Some((c.label.as_str(), matcher))
        })
        .collect()
});

fn upper(s: &str) -> String {
    let mut chars = s.chars();
    chars.next().map(|c| c.to_uppercase().chain(chars).collect()).unwrap_or_default()
}
fn joined<'a>(parts: impl IntoIterator<Item = &'a str>, by: &str) -> String {
    parts.into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join(by)
}

fn words_of(modes: &[u32]) -> String {
    let mut words = Vec::new();
    for mode in modes {
        let word = match mode {
            1 => "Train",
            2 => "Tram",
            3 => "Bus",
            4 => "Metro",
            5 => "Boat",
            6 => "Funicular",
            7 => "Cable car",
            8 => "Rack railway",
            9 => "Lift",
            _ => continue,
        };
        if !words.contains(&word) {
            words.push(word);
        }
    }
    words.join(", ")
}

impl Hit {
    pub fn new(found: Found, ask: u64, i: usize) -> Self {
        let mut hit = Self { title: fold(&found.name), ask: Some(ask), i, found, ..Self::default() };
        match hit.found.kind {
            Is::Station => {
                hit.kind = "station";
                let modes = words_of(&hit.found.modes);
                hit.what = if !modes.is_empty() {
                    modes
                } else if !hit.found.category.is_empty() {
                    hit.found.category.clone()
                } else {
                    "Stop".into()
                };
            }
            Is::Address => {
                hit.kind = "address";
                hit.address = hit.found.detail.clone();
            }
            Is::Place => hit.describe(),
        }
        hit
    }

    fn describe(&mut self) {
        let f = &self.found;
        let (key, value) = f.tag.split_once(':').unwrap_or((&f.tag, ""));
        let (what, address) = f.detail.split_once(" · ").unwrap_or((&f.detail, ""));
        let postcode = f.category.eq_ignore_ascii_case("Postcode") || what.starts_with("Postcode");
        self.kind = if postcode { "postcode" } else { poi_kind(&f.icon, what) };
        self.tag_kind = tag_kind(value).or_else(|| tag_kind(&f.icon)).unwrap_or("other");
        let cuisine = f.cuisine.split(", ").next().unwrap_or_default();
        let dish =
            if cuisine.is_empty() && matches!(f.diet.as_str(), "Vegan" | "Vegetarian") { &f.diet } else { cuisine };
        self.serves = if fold(dish) == fold(what) { String::new() } else { dish.into() };
        self.category = if !f.category.is_empty() {
            f.category.clone()
        } else if !what.is_empty() {
            what.into()
        } else {
            label(value)
        };
        let extra =
            if cuisine.is_empty() && !f.stars.is_empty() { format!("{}★ hotel", f.stars) } else { cuisine.into() };
        if !fold(&self.category).contains(&fold(&extra)) {
            self.category = joined([&*self.category, &*extra], ", ");
        }
        self.building = key == "building";
        if self.building {
            self.category.clear();
        }
        self.unnamed = !f.category.is_empty()
            && (f.name == f.category || f.name.strip_prefix(&f.category).is_some_and(|s| s.starts_with(" (")));
        self.place = f.id.starts_with("ev:")
            || f.id.starts_with("poi:") && !geographic(self.kind) && !SETTLEMENTS.contains(&what);
        self.searchable = !f.name.is_empty() && !postcode && !SKIP.contains(&key);
        (self.what, self.address) = (what.into(), address.into());
    }

    /// Whether a list of this kind of place, or of a name, has it.
    pub fn fits(&self, category: Option<&str>) -> bool {
        let Some(wanted) = category else { return self.found.kind == Is::Place && self.searchable };
        let f = &self.found;
        f.kind == Is::Place
            && !f.name.is_empty()
            && (f.tag == "amenity:townhall"
                || f.category == "Town hall"
                || NAME_FILTERS.iter().all(|(label, names)| wanted != *label || names.is_match(&f.name)))
    }

    pub fn is_settlement(&self) -> bool {
        self.what != "Municipality" && SETTLEMENTS.contains(&&*self.what)
    }
    pub fn from(&self, origin: Place) -> f64 {
        self.found.at.map_or(f64::INFINITY, |at| crate::geo::dist_m(origin, at))
    }
    pub fn open(&self, now: f64) -> Option<(Option<bool>, String)> {
        hours::open_at(&self.found.hours, now)
    }

    /// `listed`: as the places of a kind are written.
    pub fn row(&self, origin: Place, now: f64, listed: bool) -> Row {
        let metres = self.from(origin);
        let (open, hours) = self.open(now).unwrap_or_default();
        let far = distance(metres);
        let category = if listed || self.file.is_some() {
            self.category.clone()
        } else {
            joined([&*self.what, &*self.serves], ", ")
        };
        let subtitle = match self.kind {
            "address" => self.address.clone(),
            "postcode" => joined([&*format!("Postcode {}", self.found.name), &*self.address], " · "),
            _ if self.file.is_some() => {
                let street = self.address.split(',').next().filter(|s| s.contains(|c: char| c.is_ascii_digit()));
                let what = if self.unnamed { "" } else { &*self.category };
                joined([what, &*far, street.unwrap_or_default()], " · ")
            }
            _ if listed => {
                let state = hours.split(" · ").next().unwrap_or_default();
                joined([&*self.category, &*far, state, &*self.address], " · ")
            }
            _ => joined([&*self.what, &*self.serves, &*far, &*self.address], " · "),
        };
        Row {
            ask: self.ask,
            file: self.file,
            i: self.i,
            title: self.found.name.clone(),
            subtitle,
            kind: if listed { self.tag_kind } else { self.kind }.into(),
            place: self.place,
            at: self.found.at,
            metres,
            category: if matches!(self.kind, "station" | "address") { String::new() } else { category },
            address: if self.kind == "station" { String::new() } else { self.address.clone() },
            open,
            hours,
        }
    }

    /// A point that was typed.
    pub fn point(at: Place, detail: &str) -> Self {
        let name = format!("{:.5}, {:.5}", at.lat, at.lon);
        let found = Found { name: name.clone(), at: Some(at), ..Found::default() };
        Self { kind: "other", title: name, what: detail.into(), found, ..Self::default() }
    }

    /// A place of the map's own files.
    pub fn of_map(file: u32, i: usize, found: Found, title: String) -> Self {
        Self {
            kind: if found.icon == "toilets" { "toilet" } else { "other" },
            tag_kind: "other",
            category: found.category.clone(),
            address: found.detail.clone(),
            unnamed: found.name == found.category,
            title,
            place: true,
            file: Some(file),
            i,
            found,
            ..Self::default()
        }
    }
}

/// 'Restaurant, italian' → 'Italian': the kind of food says more than the kind of place.
pub fn cuisine_or(category: &str) -> String {
    match category.split_once(", ") {
        Some((_, extra)) => upper(extra.split(", ").next().unwrap_or_default()),
        None => category.into(),
    }
}

/// "850 m", "1.2 km".
pub fn distance(metres: f64) -> String {
    let tens = (metres / 10.).round() * 10.;
    if tens >= 1000. {
        format!("{:.1} km", (metres / 100.).round() / 10.)
    } else if tens.is_finite() {
        format!("{} m", tens.max(10.))
    } else {
        String::new()
    }
}
