//! Search is per field. Hosts run the requested local operations and return the
//! captured ticket with each completion, including timers and cancelled work.
//! Coordinates at this boundary are [longitude, latitude], as in ranking.
use super::{category, fold, json, parse, split_open, words, Deserialize, Value};

type Point = [f64; 2];
type Bounds = [f64; 4];

pub(crate) fn inside([x, y]: Point, [w, s, e, n]: Bounds) -> bool {
    x >= w && x <= e && y >= s && y <= n
}

pub(crate) fn km([x, y]: Point, [u, v]: Point) -> f64 {
    crate::geo::dist_km([y, x].into(), [v, u].into())
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Event {
    Begin(Edit),
    Response(Response),
    Select(Selection),
    Shortcut { text: String, rows: Vec<Shortcut> },
    Origin { center: Point, view: Option<Bounds>, start: Option<Point>, gps: Option<Point>, destination: bool },
    Places(Places),
    Stations(Vec<bool>),
    Supplement { text: String, count: usize, station: bool, offline: bool },
    Around { text: String, names: Vec<String> },
    Bundle { label: String, words: Vec<String>, labels: Vec<String> },
    Features(Vec<Feature>),
    SkipKeys(bool),
    Tiles(Tiles),
    List { distances: Vec<Option<f64>>, open: Vec<Option<bool>>, filter: bool },
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Edit {
    text: String,
    kept: bool,
    available: bool,
    gap: f64,
    pause: Option<f64>,
    asks: usize,
    busy: bool,
    fitting: usize,
    category: bool,
    via: bool,
    // A full results pane holds its height from the first letter.
    pane: bool,
}

// The scope is opaque to Rust. It includes the field and any area, role,
// category or retry that would change the meaning of an otherwise equal edit.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Response {
    ticket: u64,
    current: u64,
    scope: String,
    active: Option<String>,
    #[serde(default)]
    progress: Option<Progress>,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Progress {
    engine: bool,
    places: bool,
    pending: usize,
    offline: bool,
    rows: usize,
    engine_rows: bool,
    first_place: bool,
    first_km: Option<f64>,
    kinds_known: bool,
    kind: bool,
    text: String,
    missing: Option<String>,
    opened: bool,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Selection {
    assigning: bool,
    field: String,
    line: bool,
    category: bool,
    saved: bool,
    recent: bool,
    waiting: bool,
    places: usize,
    first: bool,
    place: bool,
    tap: bool,
    direct: bool,
    labelled: bool,
    pane: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Places {
    text: String,
    public_map: bool,
    radius_km: f64,
    area: bool,
    named: Option<usize>,
    // An explicitly selected category. A synthetic list of branches is a name.
    label: Option<String>,
    #[serde(default)]
    by_name: bool,
}

/// The installed extensions determine which shortcuts can be opened. A localized label
/// is still the original row's job. Keep synthetic categories in history by their stable key.
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Shortcut {
    key: String,
    label: String,
    query: Option<String>,
    words: Vec<String>,
}

// Keep the aliases folded. Only shortcuts offered by this device are candidates.
impl Shortcut {
    fn aliases(&self) -> &'static [&'static str] {
        match self.key.as_str() {
            "language" => &[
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
            "hikes" => &[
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
            "skiday" => &[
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
            _ => &[],
        }
    }
}

fn shortcut(text: &str, rows: &[Shortcut]) -> Value {
    let query = super::near_phrase(text).0;
    let q = super::plain(&query);
    let length = q.encode_utf16().count();
    if length < 3 {
        return Value::Null;
    }
    for (index, row) in rows.iter().enumerate() {
        let aliases = row.aliases();
        let exact = fold(&row.label) == q || aliases.contains(&q.as_str()) || row.words.iter().any(|w| fold(w) == q);
        let prefix = length >= 5
            && (aliases.iter().any(|w| w.starts_with(&q)) || row.words.iter().any(|w| fold(w).starts_with(&q)));
        if exact || prefix {
            return json!({"index":index,"exact":exact});
        }
    }
    let Some(hit) = category(text, false) else { return Value::Null };
    if let Some(index) = rows
        .iter()
        .position(|r| r.query.as_deref().and_then(|q| category(q, false)).is_some_and(|c| c.label == hit.label))
    {
        return json!({"index":index,"exact":false});
    }
    json!({"label":hit.label,"query":query,"key":format!("q:{}",fold(&hit.label))})
}

impl Event {
    pub fn answer(self) -> Value {
        match self {
            Self::Begin(edit) => edit.begin(),
            Self::Response(reply) => reply.answer(),
            Self::Select(selection) => selection.decide(),
            Self::Shortcut { text, rows } => shortcut(&text, &rows),
            Self::Origin { center, view, start, gps, destination } => {
                let chosen = start.filter(|&p| destination && view.is_some_and(|b| inside(p, b)));
                let fix = gps.filter(|&p| view.map_or_else(|| km(p, center) < 5., |b| inside(p, b)));
                let radius =
                    view.map(|[_, _, e, n]| ((e - center[0]) * 76.).hypot((n - center[1]) * 111.).clamp(1., 10.));
                json!({"point":chosen.or(fix).unwrap_or(center), "radiusKm":radius})
            }
            Self::Places(request) => request.plan(),
            Self::Supplement { text, count, station, offline } => {
                let intent = parse(&text);
                let active = !intent.asks[0].trim().is_empty();
                json!({"stops":active && intent.house_number.is_none() && (offline || count < 8 || !station),
                       "bundle":active && offline, "limit":if category(&text, true).is_some() {20} else {12}})
            }
            Self::Around { text, names } => {
                let key = fold(&text);
                json!(names.iter().position(|n| fold(n) == key).or_else(|| (!names.is_empty()).then_some(0)))
            }
            Self::Bundle { label, mut words, labels } => {
                words.push(label);
                let names = words.iter().map(|w| super::stem_phrase(w)).collect::<Vec<_>>();
                let customers = names.iter().any(|n| n.contains("customer"));
                let indices = labels
                    .iter()
                    .enumerate()
                    .filter_map(|(i, label)| {
                        let mut depth = 0;
                        let text = label
                            .chars()
                            .filter(|&c| match c {
                                '(' => {
                                    depth += 1;
                                    false
                                }
                                ')' => {
                                    depth -= 1;
                                    false
                                }
                                _ => depth == 0,
                            })
                            .collect::<String>();
                        let word = super::stem_phrase(&text);
                        let public = word.strip_prefix("public ");
                        (!word.is_empty()
                            && (customers || !word.starts_with("customer "))
                            && names.iter().any(|n| n == &word || Some(n.as_str()) == public))
                        .then_some(i)
                    })
                    .collect::<Vec<_>>();
                json!(indices)
            }
            Self::Stations(flags) => json!(flags
                .iter()
                .enumerate()
                .filter_map(|(i, &station)| station.then_some(i))
                .take(2)
                .collect::<Vec<_>>()),
            Self::SkipKeys(include) => {
                if include {
                    json!(SKIP)
                } else {
                    json!([])
                }
            }
            Self::Features(rows) => Value::Array(rows.into_iter().map(Feature::describe).collect()),
            Self::Tiles(pool) => pool.matches(),
            Self::List { distances, open, filter } => {
                let near = |i: usize| distances[i].is_none_or(|m| m <= 30_000.);
                let many = (0..distances.len()).filter(|&i| near(i)).count() >= 5;
                let mut indices = (0..distances.len()).filter(|&i| !many || near(i)).collect::<Vec<_>>();
                if filter {
                    let state = |i: usize| open.get(i).copied().flatten();
                    indices.retain(|&i| state(i) != Some(false));
                    indices.sort_by_key(|&i| state(i).is_none());
                }
                json!(indices)
            }
        }
    }
}

impl Edit {
    fn begin(self) -> Value {
        let text = self.text.trim();
        let active = self.category || if self.pane { !text.is_empty() } else { text.encode_utf16().count() >= 2 };
        let delay = if self.category {
            0
        } else if self.kept {
            60
        } else {
            200
        };
        let pause = if self.gap > 0. && self.gap < 400. {
            (self.gap * 1.3).clamp(120., 160.)
        } else {
            self.pause.unwrap_or(120.)
        };
        let ahead =
            active && !self.category && !self.via && !self.kept && self.available && !self.busy && self.asks < 2;
        let ahead_ms = if self.fitting == 0 && self.asks == 0 { 0. } else { pause };
        let intent = parse(text);
        json!({"active":active, "delay":delay,"pause":pause,"ahead":ahead.then_some(ahead_ms),
               "preview":active && category(text,false).is_none(), "paint":250, "tiles":300,
               "intent":intent,"limit":10,"stationMs":1500,"placesMs":4000})
    }
}

impl Response {
    fn answer(self) -> Value {
        let owner = self.ticket == self.current;
        let accept = owner && self.active.as_ref() == Some(&self.scope);
        let Some(p) = self.progress.filter(|_| accept) else {
            return json!({"owner":owner,"accept":accept});
        };
        let done = p.pending == 0;
        let partial = done && !p.engine && p.rows > 0;
        let retry_online = done && p.offline && (p.rows == 0 || partial);
        let missing = !p.engine || !p.places;
        let certain = p.engine_rows
            && p.rows > 0
            && !p.first_place
            && p.first_km.is_none_or(|d| d <= 30.)
            && p.kinds_known
            && !p.kind
            && category(&p.text, false).is_none();
        let message = if !done {
            "searching"
        } else if p.offline && p.rows == 0 {
            "noConnection"
        } else if !p.engine && !p.places {
            "unavailable"
        } else {
            p.missing.as_deref().unwrap_or("noResults")
        };
        json!({"owner":owner,"accept":true,"done":done,"partial":partial,"message":message,
               "certain":certain,"retryOnline":retry_online,"missingEngine":missing,
               "retryEngine":done && p.opened && missing})
    }
}

impl Selection {
    fn decide(self) -> Value {
        let to = !self.assigning && !matches!(self.field.as_str(), "from" | "via");
        let map = self.field != "via" && !self.assigning && self.place && self.places >= 2;
        let action = if !self.tap && to && self.line {
            "line"
        } else if !self.tap && to && self.category {
            "category"
        } else if !self.tap && self.waiting {
            "wait"
        } else if !self.tap && self.saved {
            "saved"
        } else if !self.tap && self.recent {
            "recent"
        } else if !self.tap && map {
            "map"
        } else if !self.first {
            "none"
        } else if to && self.place && !self.direct {
            "card"
        } else {
            "choose"
        };
        json!({"action":action,"map":map && !(to && self.category),"collapsed":if self.pane || self.labelled { 5 } else { 3 }})
    }
}

impl Places {
    fn plan(self) -> Value {
        let (q, open) = split_open(self.text.trim());
        let cat = if self.by_name {
            None
        } else if let Some(ref label) = self.label {
            super::CATEGORIES.iter().find(|c| &c.label == label)
        } else {
            category(&q, false)
        };
        let mut request = Value::Null;
        if let Some(c) = cat {
            // A user's private origin may rank rows but must never choose a geographic download.
            if self.public_map && self.named.is_none_or(|n| n < 6 && !self.area && self.radius_km < 25.) {
                let radius = if self.named.is_some() { (self.radius_km * 4.).max(5.) } else { self.radius_km };
                request = json!({"q":"","tags":c.tags,"named":40,"limit":40,
                                 "radius":(!self.area).then_some((radius.clamp(0.,25.)*1000.).round() as u32)});
            }
        } else if self.label.is_none() && self.named.is_none() && q.encode_utf16().count() >= 2 {
            request = json!({"q":q,"limit":30});
        }
        json!({"request":request,"label":cat.map(|c|&c.label),"open":open,"timeout":2500,
               "displayLimit":if self.area {35} else {24}})
    }
}

#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Feature {
    name: String,
    detail: String,
    category: String,
    tag: String,
    icon: String,
    cuisine: String,
    diet: String,
    stars: String,
    id: String,
    origin: String,
    kind: String,
    #[serde(rename = "filterCategory")]
    filter_category: Option<String>,
}

const SKIP: &[&str] =
    &["highway", "information", "boundary", "place", "landuse", "natural", "waterway", "power", "barrier", "route"];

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
        _ => {
            let mut chars = tag.chars();
            let initial = chars.next().map(|c| c.to_uppercase().to_string()).unwrap_or_default();
            initial + &chars.as_str().replace('_', " ")
        }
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

static NAME_FILTERS: super::LazyLock<Vec<(&str, regex::Regex)>> = super::LazyLock::new(|| {
    super::CATEGORIES
        .iter()
        .filter_map(|c| {
            let pattern = c.names.as_deref()?;
            let matcher = regex::RegexBuilder::new(pattern).case_insensitive(true).build().expect("category names");
            Some((c.label.as_str(), matcher))
        })
        .collect()
});

impl Feature {
    fn describe(self) -> Value {
        let (key, value) = self.tag.split_once(':').unwrap_or((&self.tag, ""));
        let (what, address) = self.detail.split_once(" · ").unwrap_or((&self.detail, ""));
        let postcode = self.category.eq_ignore_ascii_case("Postcode") || what.starts_with("Postcode");
        let kind = if postcode {
            "postcode"
        } else if !self.kind.is_empty() {
            &self.kind
        } else {
            poi_kind(&self.icon, what)
        };
        let cuisine = self.cuisine.split(", ").next().unwrap_or_default();
        let dish = if cuisine.is_empty() && matches!(self.diet.as_str(), "Vegan" | "Vegetarian") {
            &self.diet
        } else {
            cuisine
        };
        let serves = if fold(dish) == fold(what) { "" } else { dish };
        let mut category = if !self.category.is_empty() {
            self.category.clone()
        } else if !what.is_empty() {
            what.into()
        } else {
            label(value)
        };
        let extra = if cuisine.is_empty() && !self.stars.is_empty() {
            format!("{}★ hotel", self.stars)
        } else {
            cuisine.into()
        };
        if !extra.is_empty() && !fold(&category).contains(&fold(&extra)) {
            if !category.is_empty() {
                category.push_str(", ");
            }
            category.push_str(&extra);
        }
        let building = key == "building";
        if building {
            category.clear();
        }
        let unnamed = !self.category.is_empty()
            && (self.name == self.category
                || self.name.strip_prefix(&self.category).is_some_and(|s| s.starts_with(" (")));
        let geographic = matches!(kind, "city" | "mountain" | "water" | "nature" | "postcode" | "address" | "station")
            || matches!(
                what,
                "City"
                    | "Town"
                    | "Village"
                    | "Hamlet"
                    | "Suburb"
                    | "Quarter"
                    | "Neighbourhood"
                    | "Locality"
                    | "Isolated dwelling"
                    | "Municipality"
            );
        let place = self.origin == "place"
            || match self.origin.as_str() {
                "poi" => {
                    self.id.starts_with("pl:")
                        || self.id.starts_with("ev:")
                        || (!geographic && !self.id.starts_with("swisstopo:"))
                }
                "kante" => self.id.starts_with("poi:") && !geographic,
                _ => false,
            };
        let searchable = if let Some(target) = &self.filter_category {
            self.tag == "amenity:townhall"
                || self.category == "Town hall"
                || NAME_FILTERS.iter().all(|(label, names)| target.as_str() != *label || names.is_match(&self.name))
        } else {
            !postcode && !SKIP.contains(&key)
        };
        let heading = if self.category.is_empty() { what } else { &self.category };
        let facility = self.origin == "poi"
            && (matches!(self.icon.as_str(), "toilet" | "toilets" | "wc")
                || heading.eq_ignore_ascii_case("wc")
                || heading.to_ascii_lowercase().contains("toilet"));
        json!({"facility":facility, "kind":kind,"what":what,"address":address,"serves":serves,"category":category,"place":place,
               "building":building,"unnamed":unnamed,"searchable":searchable,
               "tagKind":tag_kind(value).or_else(||tag_kind(&self.icon)).unwrap_or("other")})
    }
}

#[derive(Deserialize)]
pub struct Tiles {
    from: Point,
    view: Option<Bounds>,
    plain: Vec<String>,
    whole: bool,
    cats: Vec<usize>,
    kinds: Vec<(String, String)>,
    rows: Vec<Tile>,
}

#[derive(Deserialize)]
struct Tile {
    ll: Point,
    cat: usize,
    name: String, // pre-folded once by the tile index
    access: Option<String>,
    address: Option<String>,
}

impl Tiles {
    fn matches(mut self) -> Value {
        let mut kinds = Vec::new();
        let mut names = Vec::new();
        let matches = |r: &Tile| !r.name.is_empty() && self.plain.iter().all(|w| r.name.contains(w));
        if !self.whole
            && self.rows.iter().any(|r| matches(r) && self.plain.iter().all(|w| words(&r.name).any(|word| word == w)))
        {
            self.cats.clear();
        }
        let selected = |i: &usize| self.kinds.get(*i);
        let toilets = !self.cats.is_empty() && self.cats.iter().all(|i| selected(i).is_some_and(|k| k.0 == "toilets"));
        let customers = toilets && self.cats.iter().all(|i| selected(i).is_some_and(|k| k.1 == "Customer toilet"));
        let by_name = self.plain.iter().map(String::len).sum::<usize>() >= 3;
        for (i, r) in self.rows.iter().enumerate() {
            let Some((group, label)) = selected(&r.cat) else { continue };
            if self.view.is_some_and(|b| !inside(r.ll, b)) {
                continue;
            }
            let access = r.access.as_deref().unwrap_or_default();
            if group == "toilets" && !matches!(access, "" | "permissive") && !(customers && access == "customers") {
                continue;
            }
            if self.cats.contains(&r.cat) {
                let d = km(self.from, r.ll);
                if self.view.is_some() || d <= 10. {
                    kinds.push((i, d));
                }
            } else if by_name
                && matches(r)
                && group != "transit"
                && !matches!(
                    label.as_str(),
                    "Info stand / kiosk"
                        | "Mobile recycling point"
                        | "Recycling"
                        | "Bike pump"
                        | "Bike parking"
                        | "Disabled parking"
                        | "Taxi rank"
                        | "Car sharing"
                        | "EV parking"
                        | "Tactile paving"
                        | "Acoustic crossing signal"
                )
                && !r.address.as_ref().is_some_and(|a| fold(a).starts_with(&r.name))
            {
                names.push((i, km(self.from, r.ll), r.name.starts_with(&self.plain[0])));
            }
        }
        kinds.sort_by(|a, b| a.1.total_cmp(&b.1));
        names.sort_by(|a, b| b.2.cmp(&a.2).then(a.1.total_cmp(&b.1)));
        kinds.truncate(if self.view.is_some() { 40 } else { 6 });
        names.truncate(if self.view.is_some() { 40 } else { 5 });
        json!({"kinds":kinds, "names":names.into_iter().map(|(i,d,_)|(i,d)).collect::<Vec<_>>(), "toilets":toilets})
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn ask(flow: Value) -> Value {
        let input = json!({"search-intent":{"flow":flow}});
        let out: Value = serde_json::from_str(&crate::answer(&input.to_string())).unwrap();
        assert!(out.get("wrong").is_none(), "{out}");
        out["is"].clone()
    }

    #[test]
    fn ownership_covers_aba_cancel_and_field_change() {
        let reply = |ticket, current, active: Option<&str>| {
            ask(json!({"response":{
                "ticket":ticket,"current":current,"scope":"from:Bern","active":active,
                "progress":{"engine":false,"places":true,"rows":2,"offline":true,"opened":true}
            }}))
        };
        let old = reply(4, 6, Some("from:Bern"));
        assert_eq!(old, json!({"accept":false,"owner":false}));
        assert_eq!(reply(6, 6, None), json!({"accept":false,"owner":true}));
        assert_eq!(reply(6, 6, Some("to:Bern"))["accept"], false);
        let valid = reply(6, 6, Some("from:Bern"));
        for key in ["accept", "done", "partial", "retryOnline", "retryEngine"] {
            assert_eq!(valid[key], true);
        }
    }

    #[test]
    fn delays_and_safe_early_selection() {
        assert_eq!(ask(json!({"begin":{"text":" B "}}))["active"], false);
        assert_eq!(ask(json!({"begin":{"text":" B ","pane":true}}))["active"], true);
        assert_eq!(ask(json!({"begin":{"text":" ","pane":true}}))["active"], false);
        assert_eq!(ask(json!({"select":{"pane":true}}))["collapsed"], 5);
        assert_eq!(ask(json!({"select":{}}))["collapsed"], 3);
        let start = ask(json!({"begin":{"text":"Bern 7","available":true}}));
        assert_eq!(start["intent"]["asks"], json!(["Bern 7", "Bern"]));
        assert_eq!(start["ahead"], 0.);
        assert_eq!(ask(json!({"begin":{"text":"Bern","kept":true}}))["delay"], 60);
        assert!(ask(json!({"begin":{"text":"Bern","available":true,"asks":2}}))["ahead"].is_null());
        let publish = |km, kind| {
            ask(json!({"response":{"ticket":1,"current":1,"scope":"a","active":"a",
            "progress":{"text":"Kramgasse","engine":true,"rows":1,"engineRows":true,"firstKm":km,
                "kind":kind,"kindsKnown":true,"pending":1}}}))
        };
        assert_eq!(publish(2., false)["certain"], true);
        assert_eq!(publish(31., false)["certain"], false);
        assert_eq!(publish(1., true)["certain"], false);
        assert_eq!(publish(1., false)["message"], "searching");
        assert_eq!(ask(json!({"stations":[false,true,false,true,true]})), json!([1, 3]));
    }

    #[test]
    fn requests_do_not_disclose_a_private_center_or_widen_an_area() {
        let places = |text: &str, public, area, named: Option<usize>| {
            ask(json!({"places":{
            "text":text,"publicMap":public,"radiusKm":1.5,"area":area,"named":named}}))
        };
        let private = places("pharmacy open now", false, false, None);
        assert!(private["request"].is_null());
        assert_eq!(private["label"], "Pharmacies");
        assert_eq!(private["displayLimit"], 24);
        assert_eq!(places("apotheke", true, true, None)["displayLimit"], 35);
        assert_eq!(private["open"], true);
        assert_eq!(places("Kramgasse", false, true, None)["request"], json!({"q":"Kramgasse","limit":30}));
        assert_eq!(places("apotheke", true, false, None)["request"]["radius"], 1500);
        assert_eq!(places("apotheke", true, false, Some(5))["request"]["radius"], 6000);
        assert!(places("apotheke", true, false, Some(6))["request"].is_null());
        assert!(places("apotheke", true, true, Some(0))["request"].is_null());
        assert!(places("apotheke", true, true, None)["request"]["radius"].is_null());
        let origin = ask(json!({"origin":{"center":[7.,46.],"view":[6.,45.,8.,47.],
            "start":[7.1,46.1],"gps":[7.2,46.2],"destination":true}}));
        assert_eq!(origin["point"], json!([7.1, 46.1]));
    }

    #[test]
    fn enter_and_tap_respect_assignment_and_typed_shortcuts() {
        let action = |context: Value| ask(json!({"select":context}))["action"].clone();
        assert_eq!(action(json!({"line":true,"category":true,"waiting":true})), "line");
        assert_eq!(action(json!({"saved":true,"category":true,"waiting":true})), "category");
        assert_eq!(action(json!({"saved":true,"waiting":true})), "wait");
        assert_eq!(action(json!({"saved":true,"recent":true})), "saved");
        assert_eq!(action(json!({"recent":true,"places":3,"place":true})), "recent");
        let mut rows = json!({"places":3,"first":true,"place":true});
        assert_eq!(action(rows.clone()), "map");
        rows["tap"] = json!(true);
        assert_eq!(action(rows.clone()), "card");
        rows["assigning"] = json!(true);
        assert_eq!(action(rows), "choose");
        assert_eq!(action(json!({"field":"via","places":3,"first":true,"place":true})), "choose");
    }

    #[test]
    fn tile_candidates_obey_access_and_avoid_address_labels() {
        let mut pool = json!({"from":[7.,46.],"plain":["wc"],"whole":true,"cats":[0],
            "kinds":[["toilets","Public toilet"],["toilets","Customer toilet"],["food","Cafe"]],
            "rows":[{"cat":0,"name":"","ll":[7.,46.]},{"cat":0,"name":"","ll":[7.,46.],"access":"key"},
                {"cat":1,"name":"","ll":[7.,46.],"access":"customers"},{"cat":2,"name":"cafe","ll":[7.,46.],"address":"Café 2"}]});
        let response = ask(json!({"tiles":pool}));
        assert_eq!(response["kinds"], json!([[0, 0.]]));
        assert_eq!(response["toilets"], true);
        pool["cats"] = json!([1]);
        assert_eq!(ask(json!({"tiles":pool}))["kinds"], json!([[2, 0.]]));
        pool["plain"] = json!(["cafe"]);
        assert_eq!(ask(json!({"tiles":pool}))["names"], json!([]));
    }

    #[test]
    fn addon_words_are_local_to_the_enabled_shortcuts() {
        for (key, text) in [
            ("hikes", "Randonnées"),
            ("language", "Cours de français"),
            ("skiday", "Giornata sugli sci"),
            ("skiday", "Journée de ski"),
            ("skiday", "Skigebiete"),
        ] {
            let offered = json!([{"key":"other"},{"key":key}]);
            assert_eq!(ask(json!({"shortcut":{"text":text,"rows":offered}})), json!({"index":1,"exact":true}));
            assert!(ask(json!({"shortcut":{"text":text,"rows":[{"key":"other"}]}}))["index"].is_null());
        }
        let extra = json!([{"key":"custom","words":["Curaçao"]}]);
        assert_eq!(ask(json!({"shortcut":{"text":"Curacao","rows":extra}}))["exact"], true);
    }

    #[test]
    fn shortcuts_disambiguate_prefixes_and_filter_government_offices() {
        let select = |text: &str| {
            ask(json!({"shortcut":{"text":text,"rows":[
            {"key":"hikes","label":"Hikes"},{"label":"Pharmacies","query":"pharmacy"}]}}))
        };
        assert_eq!(select("wande"), json!({"index":0,"exact":false}));
        assert_eq!(select("wandern in der Nähe"), json!({"index":0,"exact":true}));
        assert_eq!(select("apotheke")["index"], 1);
        assert_eq!(select("dentist")["key"], "q:dentists");
        assert!(select("wa").is_null());
        let office = "Town halls & migration offices";
        let rows = ask(json!({"features":[
            {"filterCategory":office,"name":"Gemeinde Zürich"},
            {"filterCategory":office,"name":"Tax office"},
            {"filterCategory":office,"name":"Rathaus","tag":"amenity:townhall"}
        ]}));
        assert_eq!(rows[0]["searchable"], true);
        assert_eq!(rows[1]["searchable"], false);
        assert_eq!(rows[2]["searchable"], true);
    }

    #[test]
    fn row_classification_and_list_filtering() {
        let toilets = ask(json!({"features":[{"origin":"poi","category":"Public toilet"},{"icon":"wc"}]}));
        assert_eq!(toilets[0]["facility"], true);
        assert_eq!(toilets[1]["facility"], false);
        let facts = ask(json!({"features":[
            {"id":"poi:1","origin":"kante","detail":"Café · Bern","cuisine":"Italian, French","icon":"cafe"},
            {"id":"poi:2","origin":"kante","icon":"village"},
            {"name":"Pharmacy (Shop)","category":"Pharmacy","tag":"amenity:pharmacy"},
            {"tag":"highway:path"},{"id":"pl:1","origin":"poi","category":"Toilets"}]}));
        assert_eq!(facts[0]["place"], true);
        assert_eq!(facts[0]["address"], "Bern");
        assert_eq!(facts[0]["serves"], "Italian");
        assert_eq!(facts[1]["place"], false);
        assert_eq!(facts[2]["tagKind"], "health");
        assert_eq!(facts[2]["unnamed"], true);
        assert_eq!(facts[3]["searchable"], false);
        assert_eq!(facts[4]["place"], true);
        assert_eq!(
            ask(json!({"list":{"distances":[1,2,3,4,5,40000],"filter":true,"open":[null,false,true,null,true,true]}})),
            json!([2, 4, 0, 3])
        );
    }
}
