//! OSM tag classification (`cats`), PBF extraction (`osm`), and official Swiss swisstopo inputs (`official`).

pub(crate) mod cats {
    use std::borrow::Cow;

    kante_core::osm_tags! {
        pub struct Tags<'a> with count {
            name: "name", brand: "brand", operator: "operator", short_name: "short_name", alt_name: "alt_name",
            official_name: "official_name", loc_name: "loc_name", old_name: "old_name",
            name_de: "name:de", name_fr: "name:fr", name_it: "name:it", name_en: "name:en", name_rm: "name:rm",
            hn: "addr:housenumber", street: "addr:street", addr_place: "addr:place", city: "addr:city", postcode: "addr:postcode",
            amenity: "amenity", shop: "shop", tourism: "tourism", leisure: "leisure", office: "office",
            healthcare: "healthcare", craft: "craft", historic: "historic", place: "place", natural: "natural",
            aeroway: "aeroway", man_made: "man_made", building: "building", highway: "highway", railway: "railway",
            public_transport: "public_transport", waterway: "waterway", landuse: "landuse", mountain_pass: "mountain_pass",
            information: "information", water: "water", religion: "religion", access: "access", tower_type: "tower:type",
            wikidata: "wikidata", wikipedia: "wikipedia", population: "population", typ: "type",
            cuisine: "cuisine", diet_vegan: "diet:vegan", diet_vegetarian: "diet:vegetarian", opening_hours: "opening_hours",
            website: "website", contact_website: "contact:website", phone: "phone", contact_phone: "contact:phone",
            image: "image", wikimedia_commons: "wikimedia_commons", brand_wikidata: "brand:wikidata",
            stars: "stars", wheelchair: "wheelchair", parking: "parking",
        }
    }

    impl<'a> Tags<'a> {
        pub fn value(&self, key: &str) -> &'a str {
            match key {
                "place" => self.place, "aeroway" => self.aeroway, "tourism" => self.tourism, "amenity" => self.amenity,
                "leisure" => self.leisure, "shop" => self.shop, "healthcare" => self.healthcare, "historic" => self.historic,
                "mountain_pass" => self.mountain_pass, "natural" => self.natural, "waterway" => self.waterway, "office" => self.office,
                "craft" => self.craft, "man_made" => self.man_made, "highway" => self.highway, "landuse" => self.landuse,
                "building" => self.building, _ => "",
            }
        }
    }

    pub const CLASS_POI: u8 = 0;
    pub const CLASS_PLACE_MAJOR: u8 = 1;
    pub const CLASS_PLACE_MINOR: u8 = 2;
    pub const CLASS_NATURE: u8 = 3;

    pub struct Class { pub label: Cow<'static, str>, pub score: u8, pub class: u8, pub key: &'static str }
    fn cls(label: &'static str, score: u8, class: u8) -> Option<Class> { Some(Class { label: Cow::Borrowed(label), score, class, key: "" }) }
    fn c(label: &'static str, score: u8) -> Option<Class> { cls(label, score, CLASS_POI) }
    fn lookup(tab: &[(&str, &'static str, u8)], v: &str, class: u8) -> Option<Class> {
        tab.iter().find(|&&(k, _, _)| k.split('|').any(|x| x == v)).and_then(|&(_, l, s)| cls(l, s, class))
    }
    fn tab_or(v: &str, skip: &[&str], tab: &[(&str, &'static str, u8)], fb: &'static str, fbs: u8) -> Option<Class> {
        if v.is_empty() || skip.contains(&v) { None } else { lookup(tab, v, CLASS_POI).or_else(|| c(fb, fbs)) }
    }
    fn humanize(v: &str) -> String {
        let mut s = String::with_capacity(v.len());
        for (i, ch) in v.chars().enumerate() {
            if i == 0 { s.extend(ch.to_uppercase()); } else if ch == '_' { s.push(' '); } else { s.push(ch); }
        }
        s
    }
    fn generic(v: &str, score: u8) -> Option<Class> {
        (!v.is_empty() && v != "yes" && v != "no" && v.len() <= 30 && !v.contains(';')).then(|| Class { label: Cow::Owned(humanize(v)), score, class: CLASS_POI, key: "" })
    }
    fn tab_gen(v: &str, skip: &[&str], tab: &[(&str, &'static str, u8)], gs: u8) -> Option<Class> {
        if v.is_empty() || skip.contains(&v) { None } else { lookup(tab, v, CLASS_POI).or_else(|| generic(v, gs)) }
    }
    const PLACES: &[(&str, &str, u8, u8)] = &[
        ("city", "City", 70, CLASS_PLACE_MAJOR), ("town", "Town", 60, CLASS_PLACE_MAJOR), ("village", "Village", 52, CLASS_PLACE_MINOR),
        ("suburb", "Suburb", 46, CLASS_PLACE_MINOR), ("quarter", "Quarter", 44, CLASS_PLACE_MINOR), ("neighbourhood", "Neighbourhood", 40, CLASS_PLACE_MINOR),
        ("hamlet", "Hamlet", 40, CLASS_PLACE_MINOR), ("isolated_dwelling", "Dwelling", 26, CLASS_PLACE_MINOR), ("farm", "Farm", 24, CLASS_PLACE_MINOR),
        ("locality", "Locality", 26, CLASS_PLACE_MINOR), ("square", "Square", 40, CLASS_POI), ("island", "Island", 36, CLASS_NATURE), ("islet", "Island", 26, CLASS_NATURE),
    ];
    const AEROWAY: &[(&str, &str, u8)] = &[("aerodrome", "Airport", 52), ("terminal", "Airport terminal", 46), ("heliport", "Heliport", 24)];
    const TOURISM: &[(&str, &str, u8)] = &[
        ("museum", "Museum", 48), ("attraction", "Attraction", 46), ("zoo", "Zoo", 50), ("theme_park", "Theme park", 48), ("aquarium", "Aquarium", 46),
        ("gallery", "Gallery", 34), ("viewpoint", "Viewpoint", 34), ("hotel", "Hotel", 34), ("hostel", "Hostel", 32), ("motel", "Motel", 28),
        ("guest_house", "Guest house", 26), ("apartment", "Holiday apartment", 18), ("chalet", "Chalet", 16), ("alpine_hut", "Mountain hut", 38),
        ("wilderness_hut", "Hut", 26), ("camp_site", "Campsite", 32), ("caravan_site", "Caravan site", 26), ("picnic_site", "Picnic site", 20), ("artwork", "Artwork", 22),
    ];
    const AMENITY: &[(&str, &str, u8)] = &[
        ("restaurant", "Restaurant", 30), ("cafe", "Café", 30), ("bar", "Bar", 28), ("pub", "Pub", 28), ("fast_food", "Fast food", 28), ("biergarten", "Beer garden", 28),
        ("ice_cream", "Ice cream", 26), ("food_court", "Food court", 30), ("hospital", "Hospital", 50), ("clinic", "Clinic", 40), ("doctors", "Doctor", 28),
        ("dentist", "Dentist", 26), ("pharmacy", "Pharmacy", 32), ("veterinary", "Vet", 24), ("university", "University", 50), ("college", "College", 42),
        ("school", "School", 36), ("kindergarten", "Kindergarten", 26), ("library", "Library", 38), ("music_school", "Music school", 26), ("language_school", "Language school", 24),
        ("driving_school", "Driving school", 22), ("townhall", "Town hall", 42), ("courthouse", "Courthouse", 36), ("police", "Police", 36), ("fire_station", "Fire station", 30),
        ("post_office", "Post office", 36), ("embassy", "Embassy", 34), ("community_centre", "Community centre", 32), ("social_facility", "Social facility", 26),
        ("monastery", "Monastery", 38), ("theatre", "Theatre", 44), ("cinema", "Cinema", 40), ("arts_centre", "Arts centre", 38), ("nightclub", "Nightclub", 30),
        ("casino", "Casino", 36), ("conference_centre", "Conference centre", 40), ("exhibition_centre", "Exhibition centre", 44), ("events_venue", "Event venue", 36),
        ("bank", "Bank", 30), ("bureau_de_change", "Currency exchange", 26), ("fuel", "Petrol station", 28), ("charging_station", "Charging station", 20),
        ("car_rental", "Car rental", 30), ("car_sharing", "Car sharing", 22), ("bicycle_rental", "Bike rental", 26), ("parking", "Car park", 24),
        ("parking_entrance", "Car park entrance", 20), ("taxi", "Taxi rank", 24), ("marketplace", "Market", 36), ("fountain", "Fountain", 24), ("public_bath", "Public bath", 30),
        ("childcare", "Childcare", 22), ("nursing_home|retirement_home", "Care home", 28), ("prison", "Prison", 26), ("grave_yard", "Cemetery", 26),
        ("crematorium", "Crematorium", 24), ("shelter", "Shelter", 20), ("studio", "Studio", 22), ("ski_school", "Ski school", 26), ("boat_rental", "Boat rental", 26),
        ("swimming_pool", "Swimming pool", 32), ("dojo", "Dojo", 22),
    ];
    const LEISURE: &[(&str, &str, u8)] = &[
        ("stadium", "Stadium", 46), ("sports_centre", "Sports centre", 36), ("sports_hall", "Sports hall", 32), ("water_park", "Water park", 42), ("ice_rink", "Ice rink", 38),
        ("park", "Park", 38), ("garden", "Garden", 28), ("nature_reserve", "Nature reserve", 34), ("golf_course", "Golf course", 34), ("marina", "Marina", 30),
        ("fitness_centre", "Gym", 26), ("playground", "Playground", 20), ("pitch", "Sports pitch", 18), ("track", "Sports track", 18), ("miniature_golf", "Minigolf", 26),
        ("dog_park", "Dog park", 20), ("horse_riding", "Riding centre", 22), ("bowling_alley", "Bowling", 26), ("beach_resort", "Lido", 34), ("bathing_place", "Bathing place", 30),
        ("dance", "Dance venue", 22), ("escape_game", "Escape room", 24), ("sauna", "Sauna", 26), ("common", "Common", 22), ("firepit", "Fire pit", 16),
    ];
    const SHOP: &[(&str, &str, u8)] = &[
        ("supermarket", "Supermarket", 34), ("mall", "Shopping centre", 44), ("department_store", "Department store", 40), ("convenience", "Convenience store", 26),
        ("bakery", "Bakery", 26), ("kiosk", "Kiosk", 22), ("butcher", "Butcher", 24), ("chemist", "Chemist", 26), ("clothes", "Clothes shop", 24), ("books", "Bookshop", 26),
        ("electronics", "Electronics shop", 26), ("bicycle", "Bike shop", 26), ("sports", "Sports shop", 26), ("outdoor", "Outdoor shop", 26), ("hairdresser", "Hairdresser", 20),
        ("beauty", "Beauty salon", 20), ("florist", "Florist", 22), ("optician", "Optician", 22), ("jewelry", "Jeweller", 22), ("travel_agency", "Travel agency", 24),
        ("car", "Car dealer", 22), ("car_repair", "Car repair", 22), ("furniture", "Furniture shop", 24), ("shoes", "Shoe shop", 24), ("laundry", "Laundry", 22),
        ("dry_cleaning", "Dry cleaner", 20), ("gift", "Gift shop", 22), ("toys", "Toy shop", 24), ("hardware|doityourself", "DIY store", 28),
        ("garden_centre", "Garden centre", 26), ("alcohol|wine", "Wine shop", 22), ("beverages", "Drinks shop", 22), ("cheese", "Cheese shop", 24),
        ("chocolate", "Chocolate shop", 24), ("confectionery|pastry", "Confectionery", 24), ("deli", "Delicatessen", 24), ("farm", "Farm shop", 22),
        ("greengrocer", "Greengrocer", 22), ("mobile_phone", "Phone shop", 22), ("computer", "Computer shop", 22), ("stationery", "Stationery shop", 22),
        ("newsagent", "Newsagent", 22), ("tobacco", "Tobacconist", 20), ("variety_store", "Variety store", 24), ("second_hand|charity", "Second-hand shop", 22),
        ("pet", "Pet shop", 22), ("ticket", "Ticket office", 30),
    ];
    const HEALTHCARE: &[(&str, &str, u8)] = &[
        ("hospital", "Hospital", 48), ("clinic", "Clinic", 38), ("doctor", "Doctor", 28), ("dentist", "Dentist", 26), ("pharmacy", "Pharmacy", 30),
        ("physiotherapist", "Physiotherapist", 22), ("psychotherapist", "Psychotherapist", 20), ("optometrist", "Optometrist", 22), ("laboratory", "Medical laboratory", 22),
    ];
    const HISTORIC: &[(&str, &str, u8)] = &[
        ("castle", "Castle", 46), ("monument", "Monument", 36), ("memorial", "Memorial", 24), ("ruins", "Ruins", 32), ("archaeological_site", "Archaeological site", 30),
        ("church", "Church", 36), ("monastery", "Monastery", 40), ("fort", "Fort", 36), ("city_gate", "City gate", 38), ("tower", "Historic tower", 34),
        ("manor", "Manor", 34), ("building", "Historic building", 28), ("wayside_cross|wayside_shrine", "Wayside shrine", 14),
    ];
    const NATURAL: &[(&str, &str, u8)] = &[
        ("peak|volcano", "Peak", 36), ("saddle", "Mountain pass", 32), ("glacier", "Glacier", 36), ("cave_entrance", "Cave", 28), ("beach", "Beach", 30),
        ("bay", "Bay", 26), ("cape", "Headland", 24), ("valley", "Valley", 30), ("gorge", "Gorge", 30), ("ridge", "Ridge", 24), ("hot_spring", "Hot spring", 30), ("wood", "Forest", 22),
    ];
    const OFFICE: &[(&str, &str, u8)] = &[
        ("government|administrative", "Government office", 34), ("diplomatic", "Embassy", 34), ("company", "Company", 20),
        ("insurance", "Insurance", 20), ("lawyer|notary", "Law office", 20), ("estate_agent", "Estate agent", 20),
        ("association|ngo|foundation", "Organisation", 22), ("educational_institution", "Educational institution", 26), ("employment_agency", "Employment agency", 22),
    ];
    const BUILDING: &[(&str, &str, u8)] = &[
        ("church|cathedral|chapel", "Church", 30), ("mosque", "Mosque", 30), ("synagogue", "Synagogue", 30),
        ("university|college", "University building", 34), ("school", "School", 30), ("hospital", "Hospital", 40),
        ("public|civic|government", "Public building", 32), ("stadium|grandstand", "Stadium", 36),
        ("sports_hall|sports_centre", "Sports hall", 30), ("museum", "Museum", 40), ("hotel", "Hotel", 30), ("castle", "Castle", 40),
        ("commercial|retail|office", "Building", 20),
    ];
    const MAN_MADE: &[(&str, &str, u8)] = &[("bridge", "Bridge", 30), ("observatory", "Observatory", 34), ("lighthouse", "Lighthouse", 30), ("pier", "Pier", 22)];
    const SKIP_AMENITY: &[&str] = &[
        "", "bench", "waste_basket", "waste_disposal", "recycling", "vending_machine", "telephone", "post_box", "bicycle_parking", "motorcycle_parking", "parking_space",
        "drinking_water", "toilets", "atm", "clock", "hunting_stand", "bbq", "grit_bin", "shower", "watering_place", "water_point", "feeding_place", "game_feeding",
        "letter_box", "table", "lounger", "compressed_air", "bicycle_repair_station", "give_box", "public_bookcase", "loading_dock", "trolley_bay", "photo_booth",
        "bus_station", "ferry_terminal", "vacuum_cleaner", "sanitary_dump_station", "smoking_area", "kneipp_water_cure", "weighbridge", "device_charging_station", "parcel_locker",
    ];
    fn place(t: &Tags) -> Option<Class> {
        let &(_, label, base, class) = PLACES.iter().find(|&&(k, _, _, _)| k == t.place)?;
        let mut score = base as f32;
        if matches!(t.place, "city" | "town" | "village") {
            if let Ok(pop) = t.population.trim().parse::<f32>() {
                let typical = match t.place { "city" => 120_000.0, "town" => 15_000.0, _ => 1_500.0 };
                score += (2.5 * (pop.max(1.0) / typical).log10()).clamp(-4.0, 4.0);
            }
        }
        cls(label, score.round() as u8, class)
    }

    pub fn classify(t: &Tags) -> Option<Class> {
        if (!t.public_transport.is_empty() || matches!(t.railway, "station" | "halt" | "tram_stop" | "stop" | "platform"))
            && t.shop.is_empty() && t.tourism.is_empty() && !matches!(t.amenity, "restaurant" | "cafe" | "fast_food" | "bar")
        {
            return None;
        }
        let keyed = |key: &'static str, v: Option<Class>| v.map(|c| Class { key, ..c });
        let mut res = keyed("place", place(t))
            .or_else(|| keyed("aeroway", lookup(AEROWAY, t.aeroway, CLASS_POI)))
            .or_else(|| keyed("tourism", match t.tourism {
                "information" => matches!(t.information, "office" | "visitor_centre").then(|| c("Tourist information", 36)).flatten(),
                v => tab_gen(v, &["yes"], TOURISM, 22),
            }))
            .or_else(|| keyed("amenity", if t.amenity == "place_of_worship" {
                match t.religion {
                    "christian" => c("Church", 34), "muslim" => c("Mosque", 34), "jewish" => c("Synagogue", 34),
                    "buddhist" | "hindu" => c("Temple", 34), _ => c("Place of worship", 32),
                }
            } else { tab_gen(t.amenity, SKIP_AMENITY, AMENITY, 22) }))
            .or_else(|| keyed("leisure", match t.leisure {
                "swimming_pool" => (t.access != "private").then(|| c("Swimming pool", 32)).flatten(),
                v => tab_gen(v, &["picnic_table", "slipway", "outdoor_seating", "bleachers", "hackerspace"], LEISURE, 20),
            }))
            .or_else(|| keyed("shop", tab_or(t.shop, &["vacant", "no"], SHOP, "Shop", 22)))
            .or_else(|| keyed("healthcare", tab_or(t.healthcare, &[], HEALTHCARE, "Health care", 22)))
            .or_else(|| keyed("historic", tab_or(t.historic, &["no", "boundary_stone", "milestone"], HISTORIC, "Historic site", 24)))
            .or_else(|| keyed("mountain_pass", (t.mountain_pass == "yes").then(|| cls("Mountain pass", 40, CLASS_NATURE)).flatten()))
            .or_else(|| keyed("natural", if t.natural == "water" {
                match t.water {
                    "river" | "canal" | "stream" | "ditch" | "drain" | "basin" | "wastewater" | "moat" | "fountain" => None,
                    "pond" => cls("Pond", 22, CLASS_NATURE), "reservoir" => cls("Reservoir", 36, CLASS_NATURE), _ => cls("Lake", 40, CLASS_NATURE),
                }
            } else { lookup(NATURAL, t.natural, CLASS_NATURE) }))
            .or_else(|| keyed("waterway", (t.waterway == "waterfall").then(|| cls("Waterfall", 34, CLASS_NATURE)).flatten()))
            .or_else(|| keyed("office", tab_or(t.office, &["no", "vacant"], OFFICE, "Office", 20)))
            .or_else(|| keyed("craft", match t.craft { "" | "no" => None, "brewery" => c("Brewery", 28), "winery" => c("Winery", 28), v => generic(v, 18) }))
            .or_else(|| keyed("man_made", if t.man_made == "tower" {
                match t.tower_type { "observation" => c("Observation tower", 34), "communication" | "" | "bell_tower" | "cooling" | "watchtower" => c("Tower", 24), _ => None }
            } else { lookup(MAN_MADE, t.man_made, CLASS_POI) }))
            .or_else(|| keyed("highway", match t.highway { "services" => c("Motorway services", 30), "rest_area" => c("Rest area", 26), _ => None }))
            .or_else(|| keyed("landuse", match t.landuse { "cemetery" => c("Cemetery", 28), "winter_sports" => c("Ski area", 36), _ => None }))
            .or_else(|| keyed("building", match t.building {
                "" | "no" | "train_station" | "transportation" => None,
                v => lookup(BUILDING, v, CLASS_POI).or_else(|| (!t.wikidata.is_empty()).then(|| c("Building", 28)).flatten()),
            }))?;
        if res.class == CLASS_POI || res.class == CLASS_NATURE {
            res.score += if !t.wikidata.is_empty() { 14 } else if !t.wikipedia.is_empty() { 12 } else { 0 };
            if res.class == CLASS_POI {
                let site = !t.website.is_empty() || !t.contact_website.is_empty();
                let photo = !t.image.is_empty() || !t.wikimedia_commons.is_empty();
                res.score += 2 * u8::from(site) + u8::from(!t.opening_hours.is_empty()) + 2 * u8::from(photo);
            }
            res.score = res.score.min(68);
        }
        Some(res)
    }

    pub fn kind_tags(t: &Tags, key: &str) -> String {
        use std::fmt::Write;
        const OTHER: [&str; 8] = ["amenity", "shop", "tourism", "leisure", "office", "healthcare", "craft", "historic"];
        let (mut out, mut n) = (String::new(), 0);
        for k in std::iter::once(key).chain(OTHER.into_iter().filter(|&k| k != key)) {
            for v in t.value(k).split(';').map(str::trim).take(3) {
                let ok = !v.is_empty() && v.len() <= 40 && !matches!(v, "no" | "vacant") && (v != "yes" || k == key) && v.bytes().all(|b| b.is_ascii_graphic() && b != b':');
                if ok && n < 4 {
                    let _ = write!(out, "{}{k}:{v}", if out.is_empty() { "" } else { " " });
                    n += 1;
                }
            }
        }
        out
    }

    pub fn utility(t: &Tags) -> Option<Class> {
        if matches!(t.access, "private" | "no") { return None; }
        let label = match t.amenity {
            "atm" => "Cash machine", "toilets" if t.access != "customers" => "Toilets",
            "drinking_water" => "Drinking water", "fountain" => "Fountain",
            "parking" if !matches!(t.parking, "street_side" | "lane" | "on_kerb" | "half_on_kerb" | "shoulder") => "Car park",
            "charging_station" => "Charging station", "bicycle_rental" => "Bike rental", "fuel" => "Petrol station",
            _ => return None,
        };
        Some(Class { label: Cow::Borrowed(label), score: 0, class: CLASS_POI, key: "amenity" })
    }

    pub fn maybe_utility(amenity: &str) -> bool {
        matches!(amenity, "atm" | "toilets" | "drinking_water" | "fountain" | "parking" | "charging_station" | "bicycle_rental" | "fuel")
    }

    pub fn prominence(info: &crate::PoiInfo, n_tags: u32) -> u8 {
        let stars = info.stars.trim().parse::<f32>().ok().filter(|s| s.is_finite()).unwrap_or(0.0).clamp(0.0, 7.0);
        let score = 3.0 * f32::from(!info.wikidata.is_empty()) + 2.0 * f32::from(!info.image.is_empty())
            + 1.5 * f32::from(!info.website.is_empty()) + f32::from(!info.opening_hours.is_empty())
            + 0.4 * stars + n_tags.min(25) as f32 / 10.0;
        (score * 10.0).round().clamp(0.0, 100.0) as u8
    }
    const KEYWORDS: &[(&str, &str)] = &[
        ("Pharmacy", "apotheke pharmacie farmacia pharmacy"), ("Hospital", "spital hôpital ospedale krankenhaus hospital"),
        ("Clinic", "klinik clinique clinica"), ("Doctor", "arzt praxis médecin medico doctor"), ("Dentist", "zahnarzt dentiste dentista dentist"),
        ("Post office", "post poste posta"), ("Supermarket", "supermarkt supermarché supermercato supermarket"),
        ("Restaurant", "restaurant ristorante essen beiz gasthaus"), ("Café", "cafe café kaffee caffè coffee"),
        ("Fast food", "fast food imbiss takeaway fastfood"), ("Hotel", "hotel"), ("Hostel", "hostel jugendherberge"),
        ("Bank", "bank banque banca"), ("Police", "polizei police polizia polizeiposten polizeiwache polizeistation gendarmerie commissariat"),
        ("Museum", "museum musée museo"), ("Car park", "parking parkhaus parkplatz"), ("Petrol station", "tankstelle benzin essence benzina"),
        ("School", "schule école scuola school"), ("University", "universität université università uni hochschule"),
        ("Library", "bibliothek bibliothèque biblioteca library"), ("Cinema", "kino cinéma cinema"), ("Theatre", "theater théâtre teatro theatre"),
        ("Bakery", "bäckerei beck boulangerie panetteria bakery"), ("Church", "kirche église chiesa church"),
        ("Castle", "schloss burg château castello castle"), ("Lake", "see lac lago"), ("Peak", "berg gipfel"), ("Viewpoint", "aussichtspunkt aussicht"),
        ("Swimming pool", "schwimmbad hallenbad freibad badi piscine piscina"), ("Lido", "strandbad badi"), ("Playground", "spielplatz"),
        ("Zoo", "zoo tierpark"), ("Stadium", "stadion stade stadio"), ("Town hall", "rathaus gemeindehaus mairie municipio"),
        ("Bike rental", "veloverleih velo bike"), ("Car sharing", "carsharing"), ("Car rental", "autovermietung mietwagen"), ("Taxi rank", "taxi"),
        ("Hairdresser", "coiffeur friseur hairdresser barber"), ("Charging station", "ladestation"), ("Shopping centre", "einkaufszentrum shopping"),
        ("Mountain hut", "hütte berghütte cabane capanna"), ("Campsite", "camping campingplatz"), ("Tourist information", "tourismus tourist info"),
        ("Airport", "flughafen aéroport aeroporto airport"), ("Fire station", "feuerwehr"), ("Cemetery", "friedhof cimetière cimitero"),
        ("Gym", "fitness fitnessstudio fitnesscenter"), ("Ticket office", "billett ticket"), ("Embassy", "botschaft ambassade"),
        ("Market", "markt marché mercato"), ("Ski area", "skigebiet"), ("Mountain pass", "pass col passo"), ("Glacier", "gletscher"),
        ("Waterfall", "wasserfall cascade"), ("Bookshop", "buchhandlung librairie"), ("Florist", "blumen fleuriste"),
        ("Butcher", "metzgerei metzger boucherie macelleria"), ("Optician", "optiker"), ("Chemist", "drogerie"), ("Kiosk", "kiosk"),
        ("Bar", "bar"), ("Pub", "pub bar"), ("Beer garden", "biergarten bar"), ("Ice cream", "ice cream glace gelato glacé eis gelateria"),
        ("Confectionery", "konditorei confiserie patisserie pâtisserie"), ("Nightclub", "nightclub disco"), ("Park", "park parc parco"),
        ("Vet", "tierarzt vétérinaire veterinario"), ("Laundry", "wäscherei waschsalon laverie"), ("Convenience store", "laden dorfladen"),
        ("Department store", "warenhaus kaufhaus"), ("Clothes shop", "kleider mode vêtements"), ("Shoe shop", "schuhe chaussures"),
        ("Electronics shop", "elektronik"), ("Bike shop", "velo velogeschäft"), ("Toy shop", "spielwaren spielzeug"),
        ("Jeweller", "schmuck bijouterie"), ("Car repair", "garage autowerkstatt"), ("DIY store", "baumarkt"), ("Garden centre", "gartencenter"),
        ("Wine shop", "wein weinhandlung vins"), ("Pet shop", "zoohandlung"), ("Gallery", "galerie"), ("Guest house", "pension gasthaus"),
        ("Sports centre", "sport sportzentrum"), ("Physiotherapist", "physio physiotherapie"), ("Attraction", "sehenswürdigkeit"),
    ];
    pub fn keywords(label: &str) -> &'static str { KEYWORDS.iter().find(|&&(k, _)| k == label).map_or("", |&(_, v)| v) }
    fn first(v: &str) -> &str { v.split(';').next().unwrap_or("").trim() }
    fn capped(v: &str, max: usize) -> &str { if v.len() <= max { v } else { "" } }
    pub(crate) fn is_qid(v: &str) -> bool { v.len() >= 2 && v.len() <= 12 && v.starts_with('Q') && !v[1..].starts_with('0') && v[1..].bytes().all(|b| b.is_ascii_digit()) }
    pub(crate) fn commons_file(name: &str) -> String {
        use std::fmt::Write;
        let mut url = String::from("https://commons.wikimedia.org/wiki/Special:FilePath/");
        let name = name.trim().as_bytes();
        for (i, &b) in name.iter().enumerate() {
            let esc = b == b'%' && name.len() > i + 2 && name[i + 1].is_ascii_hexdigit() && name[i + 2].is_ascii_hexdigit();
            match b {
                b' ' => url.push('_'),
                b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' | b'(' | b')' | b',' => url.push(b as char),
                b'%' if esc => url.push('%'),
                _ => { let _ = write!(url, "%{b:02X}"); }
            }
        }
        url.push_str("?width=400");
        url
    }
    fn photo(t: &Tags) -> String {
        let file_of = |v: &str| -> Option<String> {
            let v = v.trim();
            let page = match v.find("/wiki/") {
                Some(i) if v[..i].contains("wikimedia.org") || v[..i].contains("wikipedia.org") => &v[i + 6..],
                Some(_) => return None,
                None => v,
            };
            let (ns, rest) = page.split_once(':')?;
            if !matches!(ns.to_ascii_lowercase().as_str(), "file" | "image" | "datei" | "fichier" | "bild") { return None; }
            let name = rest.split(['?', '#']).next().unwrap_or("").trim();
            (!name.is_empty() && name.len() <= 200).then(|| commons_file(name))
        };
        let image = first(t.image);
        if let Some(u) = file_of(image) { return u; }
        let lower = image.to_ascii_lowercase();
        let path = lower.split(['?', '#']).next().unwrap_or("");
        let host = path.strip_prefix("https://").and_then(|s| s.split('/').next()).unwrap_or("");
        if lower.starts_with("https://") && image.len() <= 300 && !lower.contains("/wiki/")
            && !image.contains(|c: char| c.is_whitespace() || c.is_control())
            && [".jpg", ".jpeg", ".png", ".webp"].iter().any(|e| path.ends_with(e))
            && host != "openstreetcam.org" && !host.ends_with(".openstreetcam.org")
        {
            return image.to_string();
        }
        file_of(first(t.wikimedia_commons)).unwrap_or_default()
    }

    pub fn details(t: &Tags) -> (crate::PoiInfo, String) {
        let site = first(if t.website.trim().is_empty() { t.contact_website } else { t.website });
        let host = site.split('/').next().unwrap_or("");
        let website = if site.is_empty() || site.contains(|c: char| c.is_whitespace() || c.is_control()) || !site.contains('.') {
            String::new()
        } else if let Some(i) = site.find("://") {
            let scheme = site[..i].to_ascii_lowercase();
            if scheme == "http" || scheme == "https" { capped(&format!("{scheme}{}", &site[i..]), 200).to_string() } else { String::new() }
        } else if host.contains(':') && !host.rsplit(':').next().unwrap_or("").bytes().all(|b| b.is_ascii_digit()) {
            String::new()
        } else {
            capped(&format!("https://{site}"), 200).to_string()
        };
        let mut diet = Vec::new();
        match t.diet_vegan { "only" => diet.push("Vegan"), "yes" => diet.push("Vegan options"), _ => {} }
        if t.diet_vegan != "only" {
            match t.diet_vegetarian { "only" => diet.push("Vegetarian"), "yes" => diet.push("Vegetarian options"), _ => {} }
        }
        let stars = t.stars.trim();
        let cuisine = t.cuisine.split([';', ',']).map(str::trim).filter(|c| !c.is_empty() && c.len() <= 30).take(4).map(|c| humanize(&c.to_lowercase())).collect::<Vec<_>>().join(", ");
        let info = crate::PoiInfo {
            cuisine, diet: diet.join(", "), opening_hours: capped(t.opening_hours.trim(), 255).to_string(), website,
            phone: capped(first(if t.phone.trim().is_empty() { t.contact_phone } else { t.phone }), 40).to_string(),
            image: photo(t),
            wikidata: if is_qid(t.wikidata.trim()) { t.wikidata.trim().to_string() } else { String::new() },
            brand_wikidata: if is_qid(first(t.brand_wikidata)) { first(t.brand_wikidata).to_string() } else { String::new() },
            stars: if stars.len() <= 4 && stars.bytes().all(|b| b.is_ascii_alphanumeric()) { stars.to_string() } else { String::new() },
            wheelchair: match t.wheelchair.trim() { "yes" | "designated" => "yes", "limited" => "limited", "no" => "no", _ => "" }.to_string(),
            logo: String::new(),
        };
        let mut kw = String::new();
        cuisine_keywords(t.cuisine, t.diet_vegan, t.diet_vegetarian, &mut kw);
        (info, kw)
    }
    const CUISINES: &[(&str, &str)] = &[
        ("pizza", "pizzeria"), ("italian", "italienisch italien italiano italienne pasta"), ("burger", "hamburger burgers"),
        ("kebab", "döner doner kebap"), ("sushi", "japanese"), ("japanese", "japanisch japonais giapponese"),
        ("chinese", "chinesisch chinois cinese"), ("thai", "thailändisch thaï"), ("indian", "indisch indien curry"),
        ("vietnamese", "vietnamesisch vietnamien pho"), ("mexican", "mexikanisch mexicain tacos"), ("turkish", "türkisch turc"),
        ("greek", "griechisch grec"), ("lebanese", "libanesisch libanais"), ("korean", "koreanisch coréen"),
        ("french", "französisch français"), ("spanish", "spanisch espagnol tapas"), ("asian", "asiatisch asiatique"),
        ("fondue|raclette", "fondue raclette"), ("steak_house", "steakhouse steak"), ("hot_dog", "hotdog"), ("bubble_tea", "bubbletea"),
        ("seafood|fish", "fisch poisson seafood"), ("coffee_shop", "coffee kaffee"), ("ice_cream", "glace gelato eis"),
        ("chicken", "poulet hähnchen"), ("noodle|ramen", "ramen noodles nudeln"), ("crepe", "crêpe crêperie crepes"),
        ("breakfast|brunch", "breakfast brunch frühstück"), ("sandwich", "sandwiches"),
        ("falafel|middle_eastern", "falafel orientalisch"), ("vegetarian", "vegetarisch végétarien"),
    ];

    pub fn cuisine_keywords(cuisine: &str, vegan: &str, vegetarian: &str, out: &mut String) {
        let push = |out: &mut String, words: &str| {
            for w in words.split(' ').filter(|w| !w.is_empty()) {
                if out.len() + w.len() + 1 > 150 { return; }
                out.push_str(w);
                out.push(' ');
            }
        };
        if matches!(vegan, "yes" | "only") { push(out, "vegan"); }
        if matches!(vegetarian, "yes" | "only") || vegan == "only" { push(out, "vegetarian vegetarisch végétarien"); }
        let values: Vec<String> = cuisine.split([';', ',']).map(str::trim).filter(|v| !v.is_empty() && v.len() <= 30).take(6).map(|v| v.to_ascii_lowercase()).collect();
        for v in &values {
            if !v.contains(['_', ' ']) && !matches!(v.as_str(), "yes" | "no" | "other" | "various" | "local" | "international" | "regional" | "swiss" | "mixed" | "european") { push(out, v); }
        }
        for v in &values {
            if let Some(&(_, more)) = CUISINES.iter().find(|&&(k, _)| k.split('|').any(|x| x == v.as_str())) { push(out, more); }
        }
    }
    const ICONS: &[(&str, &[&str])] = &[
        ("restaurant", &["Restaurant", "Food court"]), ("cafe", &["Café"]), ("fast_food", &["Fast food"]), ("ice_cream", &["Ice cream"]),
        ("bar", &["Bar", "Pub", "Beer garden", "Nightclub", "Brewery", "Winery", "Wine shop", "Drinks shop"]),
        ("bakery", &["Bakery", "Confectionery", "Chocolate shop", "Cheese shop", "Delicatessen"]),
        ("grocery", &["Supermarket", "Convenience store", "Greengrocer", "Farm shop", "Butcher", "Kiosk", "Newsagent"]),
        ("mall", &["Shopping centre", "Department store", "Market"]), ("pharmacy", &["Pharmacy", "Chemist"]),
        ("hospital", &["Hospital", "Clinic"]), ("dentist", &["Dentist"]),
        ("doctor", &["Doctor", "Health care", "Physiotherapist", "Psychotherapist", "Optometrist", "Medical laboratory", "Vet"]),
        ("hotel", &["Hotel", "Hostel", "Motel", "Guest house", "Holiday apartment", "Chalet"]),
        ("hut", &["Mountain hut", "Hut", "Shelter"]), ("camping", &["Campsite", "Caravan site"]),
        ("museum", &["Museum", "Gallery", "Arts centre", "Exhibit"]),
        ("theatre", &["Theatre", "Cinema", "Event venue", "Conference centre", "Exhibition centre", "Casino"]),
        ("zoo", &["Zoo", "Aquarium", "Theme park"]), ("viewpoint", &["Viewpoint"]),
        ("castle", &["Castle", "Fort", "Manor", "City gate", "Historic tower", "Ruins", "Monastery", "Historic building", "Archaeological site", "Historic site"]),
        ("sight", &["Attraction", "Monument", "Memorial", "Artwork", "Fountain", "Observation tower", "Tower", "Bridge", "Observatory", "Lighthouse", "Square"]),
        ("worship", &["Church", "Mosque", "Synagogue", "Temple", "Place of worship", "Cemetery", "Crematorium", "Wayside shrine"]),
        ("school", &["University", "University building", "College", "School", "Kindergarten", "Music school", "Language school", "Driving school", "Ski school", "Educational institution"]),
        ("library", &["Library", "Bookshop"]), ("police", &["Police", "Fire station"]), ("post", &["Post office"]),
        ("civic", &["Town hall", "Courthouse", "Government office", "Embassy", "Public building", "Community centre", "Social facility"]),
        ("bank", &["Bank", "Currency exchange", "Cash machine"]), ("toilets", &["Toilets"]), ("drinking_water", &["Drinking water"]),
        ("parking", &["Car park", "Car park entrance"]), ("bike", &["Bike rental", "Bike shop"]), ("taxi", &["Taxi rank"]),
        ("car", &["Petrol station", "Charging station", "Car rental", "Car sharing", "Car dealer", "Car repair", "Motorway services", "Rest area"]),
        ("airport", &["Airport", "Airport terminal", "Heliport"]), ("info", &["Ticket office", "Tourist information", "Travel agency"]),
        ("sport", &[
            "Stadium", "Sports centre", "Sports hall", "Sports pitch", "Sports track", "Golf course",
            "Minigolf", "Ice rink", "Riding centre", "Bowling", "Gym", "Dojo", "Escape room", "Ski area",
        ]),
        ("swim", &["Swimming pool", "Water park", "Lido", "Bathing place", "Public bath", "Sauna", "Marina", "Boat rental"]),
        ("park", &["Park", "Garden", "Nature reserve", "Playground", "Dog park", "Common", "Picnic site", "Fire pit"]),
        ("mountain", &["Peak", "Mountain pass", "Glacier", "Ridge", "Valley", "Gorge", "Cave"]),
        ("water", &["Lake", "Pond", "Reservoir", "Waterfall", "Beach", "Bay", "Hot spring"]),
        ("nature", &["Forest", "Island", "Headland"]), ("hairdresser", &["Hairdresser", "Beauty salon"]),
        ("office", &["Office", "Company", "Insurance", "Law office", "Estate agent", "Organisation", "Employment agency", "Building"]),
    ];

    pub fn icon(label: &str, class: u8) -> &'static str {
        if class == CLASS_PLACE_MAJOR { return "city"; }
        if class == CLASS_PLACE_MINOR { return "village"; }
        if let Some(&(ic, _)) = ICONS.iter().find(|&&(_, ls)| ls.contains(&label)) { return ic; }
        if class == CLASS_NATURE { "nature" } else if label == "Shop" || label.ends_with(" shop") || label.ends_with(" store") { "shop" } else { "place" }
    }

    pub fn is_street(highway: &str) -> bool {
        matches!(
            highway,
            "primary" | "secondary" | "tertiary" | "unclassified" | "residential" | "living_street" | "pedestrian" | "service" | "footway"
                | "path" | "steps" | "cycleway" | "track" | "trunk" | "road" | "primary_link" | "secondary_link" | "tertiary_link" | "bridleway"
        )
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn photos_details_and_cuisine_words() {
            let photo_of = |image, commons| details(&Tags { image, wikimedia_commons: commons, ..Tags::default() }).0.image;
            let fp = "https://commons.wikimedia.org/wiki/Special:FilePath/";
            for (img, com, want) in [
                ("File:Zytglogge Bern.jpg", "", format!("{fp}Zytglogge_Bern.jpg?width=400")),
                ("", "File:Bärengraben (Bern).jpg", format!("{fp}B%C3%A4rengraben_(Bern).jpg?width=400")),
                ("https://commons.wikimedia.org/wiki/File:Z%C3%BCrich.jpg", "", format!("{fp}Z%C3%BCrich.jpg?width=400")),
                ("https://example.com/a/b.JPG", "", "https://example.com/a/b.JPG".into()), ("https://www.flickr.com/photos/1", "", "".into()),
                ("https://storage11.openstreetcam.org/files/photo/2019/1/1/proc/1_a.jpg", "", "".into()),
                ("https://storage8.openstreetcam.org/x.jpg", "File:X.png", format!("{fp}X.png?width=400")),
                ("https://notopenstreetcam.org/x.jpg", "", "https://notopenstreetcam.org/x.jpg".into()),
                ("http://example.com/b.jpg", "File:X.png", format!("{fp}X.png?width=400")), ("", "Category:Bern", "".into()),
                ("File:a&b?.jpg", "", format!("{fp}a%26b?width=400")),
                ("https://de.wikipedia.org/wiki/Datei:Zytglogge.jpg", "", format!("{fp}Zytglogge.jpg?width=400")),
                ("https://commons.wikimedia.org/wiki/file:Bern.jpg", "", format!("{fp}Bern.jpg?width=400")),
                ("https://en.wikipedia.org/wiki/Bern.jpg", "", "".into()), ("", "File:100%_bio.jpg", format!("{fp}100%25_bio.jpg?width=400")),
            ] {
                assert_eq!(photo_of(img, com), want, "{img} | {com}");
            }
            let (info, kw) = details(&Tags {
                cuisine: "italian;pizza", diet_vegan: "yes", website: "www.example.ch;https://other.ch", contact_phone: "+41 31 000 00 00",
                opening_hours: "Mo-Fr 11:00-14:00", wikidata: "Q72", brand_wikidata: "not-an-id", stars: "3S", ..Tags::default()
            });
            assert_eq!(
                (
                    info.cuisine.as_str(), info.diet.as_str(), info.website.as_str(), info.phone.as_str(),
                    info.opening_hours.as_str(), info.wikidata.as_str(), info.brand_wikidata.as_str(), info.stars.as_str()
                ),
                ("Italian, Pizza", "Vegan options", "https://www.example.ch", "+41 31 000 00 00", "Mo-Fr 11:00-14:00", "Q72", "", "3S")
            );
            for w in ["italian", "italienisch", "pizza", "pizzeria", "vegan"] { assert!(kw.split(' ').any(|k| k == w)); }
            for (w, b) in [("Q0", "Q042;Q7"), ("Q01", "q7"), ("Q 1", "Q")] {
                let (i, _) = details(&Tags { wikidata: w, brand_wikidata: b, ..Tags::default() });
                assert_eq!((i.wikidata.as_str(), i.brand_wikidata.as_str()), ("", ""));
            }
            let (i, _) = details(&Tags { wikidata: " Q10 ", brand_wikidata: "Q7;Q8", ..Tags::default() });
            assert_eq!((i.wikidata.as_str(), i.brand_wikidata.as_str()), ("Q10", "Q7"));
            assert!(details(&Tags::default()).0.is_empty());
            let site = |w: &'static str| details(&Tags { website: w, contact_website: "https://fallback.ch", ..Tags::default() }).0.website;
            assert_eq!(
                (site("HTTPS://x.ch").as_str(), site("mailto:info@x.ch").as_str(), site("x.ch:8080/menu").as_str(), site(" ").as_str()),
                ("https://x.ch", "", "https://x.ch:8080/menu", "https://fallback.ch")
            );
            let vegan = details(&Tags { diet_vegan: "only", diet_vegetarian: "yes", cuisine: "regional;steak_house", ..Tags::default() });
            assert_eq!(vegan.0.diet, "Vegan");
            for w in ["regional", "swiss", "schweizer", "steak", "house"] { assert_eq!(vegan.1.split(' ').any(|k| k == w), w == "steak"); }
            assert_eq!((crate::PoiInfo::decode(&info.encode()), crate::PoiInfo::decode("")), (Some(info), None));
            let mut kw = String::new();
            cuisine_keywords("italian;japanese;thai;vietnamese;chinese;indian", "yes", "", &mut kw);
            assert!(kw.len() <= 150 && ["vegan", "italian", "japanese", "thai", "vietnamese", "chinese", "indian"].iter().all(|&w| kw.split(' ').any(|k| k == w)));
            assert_eq!(
                (icon("Restaurant", CLASS_POI), icon("Town", CLASS_PLACE_MAJOR), icon("Shoe shop", CLASS_POI), icon("Bicycle repair", CLASS_POI), icon("Lake", CLASS_NATURE)),
                ("restaurant", "city", "shop", "place", "water")
            );
        }
    }
}
pub(crate) mod osm {
    use super::cats::{self, Tags};
    use anyhow::{Context, Result};
    use kante_core::{BBox, LatLon};
    use osmpbf::{Blob, BlobDecode, BlobReader, PrimitiveBlock, RelMemberType};
    use rayon::prelude::*;
    use std::path::PathBuf;

    #[derive(Clone, Copy, Default, Debug)]
    pub struct Span { pub off: u32, pub len: u32 }
    #[derive(Clone, Copy, Debug)]
    pub struct RawAddr { pub street: Span, pub hn: Span, pub city: Span, pub postcode: Span, pub pos: LatLon }
    #[derive(Clone, Copy, Debug)]
    pub struct RawPoi {
        pub name: Span, pub alt: Span, pub label: Span, pub city: Span, pub postcode: Span, pub street: Span, pub hn: Span,
        pub pos: LatLon, pub code: u64, pub score: u8, pub class: u8, pub wiki: bool,
        pub kw: Span, pub info: Span, pub tags: Span, pub n_tags: u8,
    }
    #[derive(Clone, Copy, Debug)]
    pub struct RawSeg { pub name: Span, pub start: u32, pub len: u32 }

    #[derive(Default)]
    pub struct RawData {
        pub text: String, pub addrs: Vec<RawAddr>, pub pois: Vec<RawPoi>,
        pub extra: Vec<RawPoi>, pub segs: Vec<RawSeg>, pub seg_pts: Vec<LatLon>,
    }
    pub(crate) fn put_verbatim_in(text: &mut String, s: &str) -> Span {
        if s.is_empty() || s.len() > 4096 || text.len() + s.len() > u32::MAX as usize - 1024 { return Span::default(); }
        let off = text.len() as u32;
        text.push_str(s);
        Span { off, len: s.len() as u32 }
    }

    impl RawData {
        #[inline]
        pub fn s(&self, sp: Span) -> &str { &self.text[sp.off as usize..(sp.off + sp.len) as usize] }
        pub fn put(&mut self, s: &str) -> Span {
            let s = s.trim();
            if s.is_empty() || self.text.len() > u32::MAX as usize - 1024 { return Span::default(); }
            let off = self.text.len() as u32;
            self.text.extend(s.chars().take(160).map(|c| if c.is_control() { ' ' } else { c }));
            Span { off, len: self.text.len() as u32 - off }
        }
        pub(crate) fn put_verbatim(&mut self, s: &str) -> Span { put_verbatim_in(&mut self.text, s) }
        pub fn add_addr(&mut self, street: &str, hn: &str, postcode: &str, city: &str, pos: LatLon) {
            let a = RawAddr { street: self.put(street), hn: self.put(hn), city: self.put(city), postcode: self.put(postcode), pos };
            self.addrs.push(a);
        }
        #[allow(clippy::too_many_arguments)]
        pub fn add_poi(&mut self, name: &str, alt: &str, label: &str, score: u8, class: u8, postcode: &str, city: &str, pos: LatLon, code: u64) {
            let p = RawPoi {
                name: self.put(name), alt: self.put(alt), label: self.put(label), city: self.put(city), postcode: self.put(postcode),
                street: Span::default(), hn: Span::default(), pos, code, score, class, wiki: false,
                kw: Span::default(), info: Span::default(), tags: Span::default(), n_tags: 0,
            };
            self.pois.push(p);
        }
        pub fn add_poi_tags(&mut self, tags: &str, n_tags: u8) {
            let tags = self.put(tags);
            if let Some(p) = self.pois.last_mut() { (p.tags, p.n_tags) = (tags, n_tags); }
        }
        #[allow(clippy::too_many_arguments)]
        pub fn add_tag_only(&mut self, name: &str, operator: &str, label: &str, tags: &str, street: &str, hn: &str, pos: LatLon, code: u64, info: &crate::PoiInfo) {
            let p = RawPoi {
                name: self.put(name), alt: self.put(operator), label: self.put(label), city: Span::default(), postcode: Span::default(),
                street: self.put(street), hn: self.put(hn), pos, code, score: 0, class: crate::CLASS_POI, wiki: false,
                kw: Span::default(), info: self.put_verbatim(&info.encode()), tags: self.put(tags), n_tags: 0,
            };
            self.extra.push(p);
        }
        pub fn add_poi_info(&mut self, info: &crate::PoiInfo, keywords: &str) {
            let (kw, info) = (self.put(keywords), self.put_verbatim(&info.encode()));
            if let Some(p) = self.pois.last_mut() { (p.kw, p.info) = (kw, info); }
        }
        pub fn add_street(&mut self, name: &str, pts: &[LatLon]) {
            let s = RawSeg { name: self.put(name), start: self.seg_pts.len() as u32, len: pts.len() as u32 };
            self.seg_pts.extend_from_slice(pts);
            self.segs.push(s);
        }
        fn shift(sp: Span, by: u32) -> Span { if sp.len == 0 { sp } else { Span { off: sp.off + by, len: sp.len } } }
        fn absorb(&mut self, o: RawData, bbox: Option<&BBox>) {
            if self.text.len() + o.text.len() >= u32::MAX as usize { return; }
            let by = self.text.len() as u32;
            self.text.push_str(&o.text);
            let inside = |p: &LatLon| !p.is_none() && bbox.is_none_or(|b| b.contains(p));
            for mut a in o.addrs.into_iter().filter(|a| inside(&a.pos)) {
                (a.street, a.hn, a.city, a.postcode) = (Self::shift(a.street, by), Self::shift(a.hn, by), Self::shift(a.city, by), Self::shift(a.postcode, by));
                self.addrs.push(a);
            }
            for (src, dst) in [(o.pois, &mut self.pois), (o.extra, &mut self.extra)] {
                for mut p in src.into_iter().filter(|p| inside(&p.pos)) {
                    for sp in [&mut p.name, &mut p.alt, &mut p.label, &mut p.city, &mut p.postcode, &mut p.street, &mut p.hn, &mut p.kw, &mut p.info, &mut p.tags] {
                        *sp = Self::shift(*sp, by);
                    }
                    dst.push(p);
                }
            }
            for s in o.segs {
                let pts = &o.seg_pts[s.start as usize..(s.start + s.len) as usize];
                if !pts.is_empty() && pts.iter().any(inside) {
                    self.segs.push(RawSeg { name: Self::shift(s.name, by), start: self.seg_pts.len() as u32, len: s.len });
                    self.seg_pts.extend_from_slice(pts);
                }
            }
        }
    }
    const P_ADDR: u8 = 0;
    const P_POI: u8 = 1;
    const P_SEG: u8 = 2;
    const P_EXTRA: u8 = 3;
    struct Pend { kind: u8, idx: u32, start: u32, len: u32 }

    #[derive(Default)]
    struct Chunk { data: RawData, refs: Vec<i64>, pend: Vec<Pend>, rel_ways: Vec<(i64, [i64; 8], u8)>, coords: Vec<(u32, i32, i32)> }
    struct Found { addr: Option<u32>, poi: Option<u32>, extra: Option<u32>, street: bool }
    impl Found {
        fn any_place(&self) -> bool { self.addr.is_some() || self.poi.is_some() || self.extra.is_some() }
        fn push_pend(&self, ch: &mut Chunk, start: u32, len: u32) {
            for (kind, idx) in [(P_ADDR, self.addr), (P_POI, self.poi), (P_EXTRA, self.extra)] {
                if let Some(idx) = idx { ch.pend.push(Pend { kind, idx, start, len }); }
            }
        }
    }
    fn wanted(t: &Tags) -> bool { !t.name.is_empty() || !t.hn.is_empty() || !t.brand.is_empty() || cats::maybe_utility(t.amenity) }
    fn handle(ch: &mut Chunk, t: &Tags, pos: LatLon, code: u64, is_way: bool) -> Found {
        let d = &mut ch.data;
        let mut found = Found { addr: None, poi: None, extra: None, street: false };
        let (street, hn) = (if !t.street.is_empty() { t.street } else { t.addr_place }, t.hn.trim());
        if !hn.is_empty() && hn.len() <= 12 && !street.trim().is_empty() {
            found.addr = Some(d.addrs.len() as u32);
            let a = RawAddr { street: d.put(street), hn: d.put(hn), city: d.put(t.city), postcode: d.put(t.postcode), pos };
            d.addrs.push(a);
        }
        let name = if !t.name.trim().is_empty() { t.name } else { t.brand };
        let named = !name.trim().is_empty();
        let mk_poi = |d: &mut RawData, c: &cats::Class, nm: &str, alt: &str, city: &str, pc: &str, kw: &str, info: &crate::PoiInfo, wiki: bool| RawPoi {
            name: d.put(nm), alt: d.put(alt), label: d.put(&c.label), city: d.put(city), postcode: d.put(pc), street: d.put(t.street),
            hn: if t.street.is_empty() || hn.len() > 12 { Span::default() } else { d.put(hn) },
            pos, code, score: c.score, class: c.class, wiki, kw: d.put(kw), info: d.put_verbatim(&info.encode()),
            tags: d.put(&cats::kind_tags(t, c.key)), n_tags: t.n.min(255) as u8,
        };
        if let Some(c) = named.then(|| cats::classify(t)).flatten() {
            let mut alt = String::new();
            for a in [t.short_name, t.alt_name, t.official_name, t.loc_name, t.old_name, t.name_de, t.name_fr, t.name_it, t.name_en, t.name_rm, t.brand] {
                if !a.is_empty() && a != name && alt.len() < 300 {
                    alt.push_str(a);
                    alt.push(' ');
                }
            }
            let (info, kw) = cats::details(t);
            found.poi = Some(d.pois.len() as u32);
            let p = mk_poi(d, &c, name, &alt, t.city, t.postcode, &kw, &info, !t.wikidata.is_empty() || !t.wikipedia.is_empty());
            d.pois.push(p);
        } else if let Some(u) = cats::utility(t) {
            let (info, _) = cats::details(t);
            found.extra = Some(d.extra.len() as u32);
            let p = mk_poi(d, &u, if named { name } else { "" }, t.operator, "", "", "", &info, false);
            d.extra.push(p);
        }
        if named && is_way && cats::is_street(t.highway) && !t.name.trim().is_empty() { found.street = true; }
        found
    }
    fn decode(b: &Blob) -> Option<PrimitiveBlock> { match b.decode() { Ok(BlobDecode::OsmData(blk)) => Some(blk), _ => None } }
    fn block_kind(b: &Blob) -> u8 {
        let Some(blk) = decode(b) else { return 0 };
        blk.groups().fold(0, |k, g| if g.relations().next().is_some() { 2 } else if g.ways().next().is_some() { k.max(1) } else { k })
    }
    fn scan_blobs(blobs: &[Blob], f: impl Fn(&mut Chunk, &PrimitiveBlock) + Sync) -> Vec<Chunk> {
        blobs.par_iter().filter_map(|b| {
            let blk = decode(b)?;
            let mut ch = Chunk::default();
            f(&mut ch, &blk);
            Some(ch)
        }).collect()
    }
    fn resolve_chunk(ch: &mut Chunk, needed: &[i64], lat: &[i32], lon: &[i32]) {
        let at = |id: i64| needed.binary_search(&id).ok().filter(|&i| lat[i] != i32::MIN).map(|i| LatLon { lat: lat[i], lon: lon[i] });
        for p in &ch.pend {
            let refs = &ch.refs[p.start as usize..(p.start + p.len) as usize];
            if p.kind == P_SEG {
                let start = ch.data.seg_pts.len() as u32;
                ch.data.seg_pts.extend(refs.iter().filter_map(|&r| at(r)));
                let seg = &mut ch.data.segs[p.idx as usize];
                (seg.start, seg.len) = (start, ch.data.seg_pts.len() as u32 - start);
                continue;
            }
            let (mut bb, mut any) = (BBox::empty(), false);
            for q in refs.iter().filter_map(|&r| at(r)) {
                bb.extend(&q);
                any = true;
            }
            let pos = if any { LatLon { lat: ((bb.min.lat as i64 + bb.max.lat as i64) / 2) as i32, lon: ((bb.min.lon as i64 + bb.max.lon as i64) / 2) as i32 } } else { LatLon::NONE };
            match p.kind {
                P_ADDR => ch.data.addrs[p.idx as usize].pos = pos,
                P_EXTRA => ch.data.extra[p.idx as usize].pos = pos,
                _ => ch.data.pois[p.idx as usize].pos = pos,
            }
        }
    }

    pub fn read_pbf(paths: &[PathBuf], bbox: Option<BBox>, log: &mut dyn FnMut(String)) -> Result<RawData> {
        let t0 = std::time::Instant::now();
        let (mut node_blobs, mut way_blobs, mut rel_blobs) = (Vec::new(), Vec::new(), Vec::new());
        for path in paths {
            let (mut sorted, mut blobs) = (false, Vec::new());
            for b in BlobReader::from_path(path).with_context(|| format!("open {}", path.display()))? {
                let b = b.with_context(|| format!("read {}", path.display()))?;
                match b.get_type() {
                    osmpbf::BlobType::OsmHeader => sorted = b.to_headerblock().is_ok_and(|h| h.optional_features().iter().any(|f| f == "Sort.Type_then_ID")),
                    osmpbf::BlobType::OsmData => blobs.push(b),
                    _ => {}
                }
            }
            let n = blobs.len();
            let (fw, fr) = if sorted {
                let idx: Vec<usize> = (0..n).collect();
                (idx.partition_point(|&i| block_kind(&blobs[i]) < 1), idx.partition_point(|&i| block_kind(&blobs[i]) < 2))
            } else { (0, 0) };
            let (nr, wr, rr) = if sorted { (0..(fw + 1).min(n), fw..(fr + 1).min(n), fr..n) } else { (0..n, 0..n, 0..n) };
            log(format!("pbf: {} {n} blobs read in {:.1}s (sorted: {sorted}, ways from blob {fw}, relations from {fr})", path.display(), t0.elapsed().as_secs_f32()));
            for (i, b) in blobs.into_iter().enumerate() {
                if nr.contains(&i) { node_blobs.push(b.clone()); }
                if wr.contains(&i) { way_blobs.push(b.clone()); }
                if rr.contains(&i) { rel_blobs.push(b); }
            }
        }
        let mut rel_chunks = scan_blobs(&rel_blobs, |ch, blk| {
            for g in blk.groups() {
                for r in g.relations() {
                    let t = Tags::collect(r.tags());
                    if t.typ != "multipolygon" || !wanted(&t) { continue; }
                    let f = handle(ch, &t, LatLon::NONE, ((r.id() as u64) << 2) | 2, false);
                    if !f.any_place() { continue; }
                    let start = ch.refs.len() as u32;
                    for m in r.members() {
                        if m.member_type == RelMemberType::Way && m.role().map_or(true, |r| r != "inner") {
                            ch.refs.push(m.member_id);
                            if ch.refs.len() as u32 - start >= 8 { break; }
                        }
                    }
                    let len = ch.refs.len() as u32 - start;
                    f.push_pend(ch, start, len);
                }
            }
        });
        drop(rel_blobs);
        let mut rel_ways: Vec<i64> = rel_chunks.iter().flat_map(|c| c.refs.iter().copied()).collect();
        rel_ways.par_sort_unstable();
        rel_ways.dedup();
        let mut way_chunks = scan_blobs(&way_blobs, |ch, blk| {
            for g in blk.groups() {
                for w in g.ways() {
                    let refs = w.raw_refs();
                    if refs.is_empty() || refs.len() > 20_000 { continue; }
                    if !rel_ways.is_empty() && rel_ways.binary_search(&w.id()).is_ok() {
                        let (mut sample, mut id) = ([0i64; 8], 0i64);
                        let ids: Vec<i64> = refs.iter().map(|d| { id += d; id }).collect();
                        let n = ids.len().min(8);
                        for (k, s) in sample.iter_mut().enumerate().take(n) { *s = ids[k * ids.len() / n]; }
                        ch.rel_ways.push((w.id(), sample, n as u8));
                    }
                    let t = Tags::collect(w.tags());
                    if !wanted(&t) { continue; }
                    let f = handle(ch, &t, LatLon::NONE, ((w.id() as u64) << 2) | 1, true);
                    if !f.any_place() && !f.street { continue; }
                    let start = ch.refs.len() as u32;
                    ch.refs.extend(w.refs());
                    let len = ch.refs.len() as u32 - start;
                    f.push_pend(ch, start, len);
                    if f.street {
                        let (name, idx) = (ch.data.put(t.name), ch.data.segs.len() as u32);
                        ch.data.segs.push(RawSeg { name, start: 0, len: 0 });
                        ch.pend.push(Pend { kind: P_SEG, idx, start, len });
                    }
                }
            }
        });
        drop(way_blobs);
        let mut sampled: Vec<_> = way_chunks.iter_mut().flat_map(|c| std::mem::take(&mut c.rel_ways)).collect();
        sampled.par_sort_unstable_by_key(|s| s.0);
        for ch in &mut rel_chunks {
            let way_ids = std::mem::take(&mut ch.refs);
            for p in &mut ch.pend {
                let start = ch.refs.len() as u32;
                for w in &way_ids[p.start as usize..(p.start + p.len) as usize] {
                    if let Ok(i) = sampled.binary_search_by_key(w, |s| s.0) {
                        ch.refs.extend_from_slice(&sampled[i].1[..sampled[i].2 as usize]);
                    }
                }
                (p.start, p.len) = (start, ch.refs.len() as u32 - start);
            }
        }
        drop(sampled);
        log(format!("pbf: relations + ways scanned at {:.1}s", t0.elapsed().as_secs_f32()));
        let mut needed: Vec<i64> = way_chunks.iter().chain(rel_chunks.iter()).flat_map(|c| c.refs.iter().copied()).collect();
        needed.par_sort_unstable();
        needed.dedup();
        anyhow::ensure!(needed.len() < u32::MAX as usize, "extract too large: {} referenced nodes", needed.len());
        let mut node_chunks = scan_blobs(&node_blobs, |ch, blk| {
            #[allow(clippy::too_many_arguments)]
            fn on_node<'a>(ch: &mut Chunk, needed: &[i64], bbox: Option<&BBox>, ptr: &mut usize, prev: &mut i64, id: i64, lat: i32, lon: i32, mut tags: impl Iterator<Item = (&'a str, &'a str)>) {
                if id < *prev || (*ptr == 0 && *prev == i64::MIN) { *ptr = needed.partition_point(|&x| x < id); }
                *prev = id;
                while *ptr < needed.len() && needed[*ptr] < id { *ptr += 1; }
                if *ptr < needed.len() && needed[*ptr] == id { ch.coords.push((*ptr as u32, lat, lon)); }
                let Some(first) = tags.next() else { return };
                let pos = LatLon { lat, lon };
                if bbox.is_some_and(|b| !b.contains(&pos)) { return; }
                let t = Tags::collect(std::iter::once(first).chain(tags));
                if wanted(&t) { handle(ch, &t, pos, (id as u64) << 2, false); }
            }
            let (mut ptr, mut prev) = (0usize, i64::MIN);
            for g in blk.groups() {
                for n in g.dense_nodes() { on_node(ch, &needed, bbox.as_ref(), &mut ptr, &mut prev, n.id(), n.decimicro_lat(), n.decimicro_lon(), n.tags()); }
                for n in g.nodes() { on_node(ch, &needed, bbox.as_ref(), &mut ptr, &mut prev, n.id(), n.decimicro_lat(), n.decimicro_lon(), n.tags()); }
            }
        });
        drop(node_blobs);
        let (mut lat, mut lon) = (vec![i32::MIN; needed.len()], vec![i32::MIN; needed.len()]);
        for ch in &mut node_chunks {
            for &(i, la, lo) in &ch.coords { (lat[i as usize], lon[i as usize]) = (la, lo); }
            ch.coords = Vec::new();
        }
        log(format!("pbf: nodes scanned at {:.1}s ({} referenced nodes)", t0.elapsed().as_secs_f32(), needed.len()));
        way_chunks.par_iter_mut().chain(rel_chunks.par_iter_mut()).for_each(|ch| resolve_chunk(ch, &needed, &lat, &lon));
        drop((needed, lat, lon));
        let mut out = RawData::default();
        for ch in node_chunks.into_iter().chain(way_chunks).chain(rel_chunks) { out.absorb(ch.data, bbox.as_ref()); }
        if paths.len() > 1 {
            let mut seen = rustc_hash::FxHashSet::default();
            out.pois.retain(|p| p.code == 0 || seen.insert(p.code));
        }
        log(format!(
            "pbf: {} address points, {} places ({} more found by kind only), {} street segments ({} points) in {:.1}s",
            out.addrs.len(), out.pois.len(), out.extra.len(), out.segs.len(), out.seg_pts.len(), t0.elapsed().as_secs_f32()
        ));
        Ok(out)
    }
}
pub(crate) mod official {
    use super::cats::{CLASS_NATURE, CLASS_PLACE_MAJOR, CLASS_PLACE_MINOR, CLASS_POI};
    use super::osm::RawData;
    use crate::text;
    use anyhow::{bail, Context, Result};
    use kante_core::swiss::{lv95_to_wgs84, split_csv, LV95_E, LV95_N};
    use kante_core::{BBox, LatLon};
    use rustc_hash::{FxHashMap, FxHasher};
    use std::hash::{Hash, Hasher};
    use std::io::{BufReader, Read};
    use std::path::Path;

    pub const MIN_LOCALITIES: usize = 3_000;
    pub const MIN_NAMES: usize = 50_000;
    const NS_NAMES: u64 = 1 << 58;
    const NS_POSTCODE: u64 = 2 << 58;
    const NS_LOCALITY: u64 = 3 << 58;
    const CABLEWAY_STATION: &str = "Uebrige Bahnen";
    const STOP_SAME_M: f32 = 150.0;

    pub struct Official {
        pub(crate) strs: Vec<Box<str>>, ids: FxHashMap<Box<str>, u32>,
        pub(crate) addrs: Vec<OffAddr>, pub(crate) localities: Vec<OffLocality>,
        pub(crate) names: Vec<OffName>, pub(crate) sources: Vec<&'static str>,
    }

    impl Default for Official {
        fn default() -> Official {
            let mut o = Official { strs: Vec::new(), ids: FxHashMap::default(), addrs: Vec::new(), localities: Vec::new(), names: Vec::new(), sources: Vec::new() };
            o.put("");
            o
        }
    }

    #[derive(Clone, Copy, Debug)]
    pub(crate) struct OffAddr { pub street: u32, pub hn: u32, pub pc: u32, pub loc: u32, pub com: u32, pub canton: u32, pub pos: LatLon }
    #[derive(Clone, Copy, Debug)]
    pub(crate) struct OffLocality { pub name: u32, pub pc: u32, pub extra: u32, pub com: u32, pub canton: u32, pub pos: LatLon, pub share: f32 }
    #[derive(Clone, Copy, Debug)]
    pub(crate) struct OffName { pub name: u32, pub alt: u32, pub kind: u8, pub pop: u8, pub pos: LatLon, pub uuid: u64 }
    pub(crate) struct NameKind { pub objektart: &'static str, pub file: u8, pub label: &'static str, pub class: u8, pub score: f32, pub same_m: f32 }
    const fn k(objektart: &'static str, file: u8, label: &'static str, class: u8, score: f32, same_m: f32) -> NameKind { NameKind { objektart, file, label, class, score, same_m } }
    pub(crate) const NAME_KINDS: &[NameKind] = &[
        k("Ort", b'P', "Hamlet", CLASS_PLACE_MINOR, 24.0, 3000.0), k("Ortsteil", b'P', "Hamlet", CLASS_PLACE_MINOR, 22.0, 2000.0),
        k("Quartier", b'P', "Quarter", CLASS_PLACE_MINOR, 24.0, 2000.0), k("Quartierteil", b'P', "Neighbourhood", CLASS_PLACE_MINOR, 20.0, 1500.0),
        k("Lokalname swisstopo", b'P', "Locality", CLASS_PLACE_MINOR, 14.0, 1500.0), k("Hauptgipfel", b'P', "Peak", CLASS_NATURE, 28.0, 1500.0),
        k("Alpiner Gipfel", b'P', "Peak", CLASS_NATURE, 24.0, 1500.0), k("Gipfel", b'P', "Peak", CLASS_NATURE, 20.0, 1500.0),
        k("Haupthuegel", b'P', "Peak", CLASS_NATURE, 20.0, 1500.0), k("Huegel", b'P', "Peak", CLASS_NATURE, 16.0, 1500.0),
        k("Felskopf", b'P', "Peak", CLASS_NATURE, 14.0, 1000.0), k("Pass", b'P', "Mountain pass", CLASS_NATURE, 22.0, 1500.0),
        k("Strassenpass", b'P', "Mountain pass", CLASS_NATURE, 28.0, 2000.0), k("Grotte, Hoehle", b'P', "Cave", CLASS_NATURE, 18.0, 1000.0),
        k("Wasserfall", b'P', "Waterfall", CLASS_NATURE, 20.0, 1000.0), k("Aussichtspunkt", b'P', "Viewpoint", CLASS_POI, 18.0, 1000.0),
        k("Erratischer Block", b'P', "Boulder", CLASS_NATURE, 12.0, 500.0), k("Denkmal", b'P', "Monument", CLASS_POI, 16.0, 500.0),
        k("Kapelle", b'P', "Church", CLASS_POI, 14.0, 500.0), k("Sakrales Gebaeude", b'P', "Church", CLASS_POI, 16.0, 500.0),
        k("Turm", b'P', "Tower", CLASS_POI, 16.0, 500.0), k("Gebaeude", b'P', "Building", CLASS_POI, 14.0, 500.0),
        k("See", b'A', "Lake", CLASS_NATURE, 28.0, 5000.0), k("Seeteil", b'A', "Bay", CLASS_NATURE, 16.0, 3000.0),
        k("Seeinsel", b'A', "Island", CLASS_NATURE, 18.0, 2000.0), k("Gletscher", b'A', "Glacier", CLASS_NATURE, 24.0, 5000.0),
        k("Haupttal", b'A', "Valley", CLASS_NATURE, 26.0, 10000.0), k("Tal", b'A', "Valley", CLASS_NATURE, 16.0, 5000.0),
        k("Grat", b'A', "Ridge", CLASS_NATURE, 12.0, 3000.0), k("Huegelzug", b'A', "Ridge", CLASS_NATURE, 14.0, 3000.0),
        k("Massiv", b'A', "Massif", CLASS_NATURE, 22.0, 10000.0), k("Gebiet", b'A', "Area", CLASS_NATURE, 14.0, 5000.0),
        k("Landschaftsname", b'A', "Region", CLASS_NATURE, 24.0, 20000.0), k("Grossregion", b'A', "Region", CLASS_NATURE, 26.0, 30000.0),
        k("Schul- und Hochschulareal", b'A', "School", CLASS_POI, 14.0, 500.0), k("Historisches Areal", b'A', "Historic site", CLASS_POI, 18.0, 1000.0),
        k("Klosterareal", b'A', "Monastery", CLASS_POI, 18.0, 1000.0), k("Oeffentliches Parkareal", b'A', "Park", CLASS_POI, 14.0, 1000.0),
        k("Friedhof", b'A', "Cemetery", CLASS_POI, 12.0, 1000.0), k("Schwimmbadareal", b'A', "Swimming pool", CLASS_POI, 14.0, 1000.0),
        k("Campingplatzareal", b'A', "Campsite", CLASS_POI, 14.0, 1000.0), k("Spitalareal", b'A', "Hospital", CLASS_POI, 18.0, 1000.0),
        k("Golfplatzareal", b'A', "Golf course", CLASS_POI, 14.0, 1500.0), k("Zooareal", b'A', "Zoo", CLASS_POI, 18.0, 1500.0),
        k("Freizeitanlagenareal", b'A', "Sports centre", CLASS_POI, 12.0, 1000.0), k("Sportplatzareal", b'A', "Sports pitch", CLASS_POI, 12.0, 1000.0),
        k("Messeareal", b'A', "Exhibition centre", CLASS_POI, 16.0, 1000.0), k("Flughafenareal", b'A', "Airport", CLASS_POI, 24.0, 3000.0),
        k("Flugplatzareal", b'A', "Airport", CLASS_POI, 16.0, 3000.0), k("Staumauer", b'A', "Dam", CLASS_POI, 18.0, 1500.0),
        k("Staudamm", b'A', "Dam", CLASS_POI, 16.0, 1500.0), k("Fliessgewaesser", b'L', "River", CLASS_NATURE, 20.0, 20000.0),
        k("Rodelbahn", b'L', "Toboggan run", CLASS_POI, 12.0, 1000.0), k("Skisprungschanze", b'L', "Ski jump", CLASS_POI, 12.0, 1000.0),
        k(CABLEWAY_STATION, b'P', "Cable car station", CLASS_POI, 18.0, 300.0),
    ];
    pub(crate) const CANTONS: &[(&str, &str)] = &[
        ("AG", "Aargau Argovie Argovia"), ("AI", "Appenzell Innerrhoden"), ("AR", "Appenzell Ausserrhoden"), ("BE", "Bern Berne Berna"),
        ("BL", "Basel-Landschaft Baselland Bâle-Campagne"), ("BS", "Basel-Stadt Bâle-Ville"), ("FR", "Freiburg Fribourg Friburgo"),
        ("GE", "Genf Genève Ginevra"), ("GL", "Glarus Glaris Glarona"), ("GR", "Graubünden Grisons Grigioni Grischun"), ("JU", "Jura"),
        ("LU", "Luzern Lucerne Lucerna"), ("NE", "Neuenburg Neuchâtel"), ("NW", "Nidwalden Nidwald"), ("OW", "Obwalden Obwald"),
        ("SG", "St. Gallen Saint-Gall San Gallo"), ("SH", "Schaffhausen Schaffhouse Sciaffusa"), ("SO", "Solothurn Soleure Soletta"),
        ("SZ", "Schwyz Schwytz Svitto"), ("TG", "Thurgau Thurgovie Turgovia"), ("TI", "Tessin Ticino"), ("UR", "Uri"),
        ("VD", "Waadt Vaud"), ("VS", "Wallis Valais Vallese"), ("ZG", "Zug Zoug Zugo"), ("ZH", "Zürich Zurich Zurigo"),
    ];
    pub(crate) fn canton_names(code: &str) -> &'static str { CANTONS.iter().find(|c| c.0.eq_ignore_ascii_case(code)).map_or("", |c| c.1) }
    fn official_code(ns: u64, payload: u64) -> u64 { ((ns | (payload & ((1 << 58) - 1))) << 2) | 3 }
    fn hash64(s: &str) -> u64 {
        let mut h = FxHasher::default();
        s.hash(&mut h);
        h.finish()
    }
    fn parse_pos(ex: &str, ny: &str, allow_wgs: bool) -> Option<LatLon> {
        let (x, y) = (ex.trim().parse::<f64>().ok()?, ny.trim().parse::<f64>().ok()?);
        if allow_wgs && x <= 1000.0 { return Some(LatLon::from_deg(y, x)); }
        (LV95_E.contains(&x) && LV95_N.contains(&y)).then(|| lv95_to_wgs84(x, y))
    }

    impl Official {
        fn put(&mut self, s: &str) -> u32 {
            let s = s.trim();
            if let Some(&i) = self.ids.get(s) { return i; }
            let i = self.strs.len() as u32;
            let b: Box<str> = s.chars().take(160).map(|c| if c.is_control() { ' ' } else { c }).collect::<String>().into();
            self.ids.insert(s.into(), i);
            self.strs.push(b);
            i
        }
        #[inline]
        pub(crate) fn s(&self, i: u32) -> &str { &self.strs[i as usize] }
        #[allow(clippy::too_many_arguments)]
        pub fn add_address(&mut self, street: &str, number: &str, postcode: &str, locality: &str, municipality: &str, canton: &str, pos: LatLon) {
            if street.trim().is_empty() || number.trim().is_empty() || pos.is_none() { return; }
            let a = OffAddr { street: self.put(street), hn: self.put(number), pc: self.put(postcode), loc: self.put(locality), com: self.put(municipality), canton: self.put(canton), pos };
            self.addrs.push(a);
        }
        pub fn register_loaded(&mut self) { if !self.sources.contains(&"register") { self.sources.push("register"); } }
        pub fn sources(&self) -> &[&'static str] { &self.sources }
        pub fn address_count(&self) -> usize { self.addrs.len() }

        pub fn read_localities(&mut self, zip_path: &Path) -> Result<usize> {
            let csv = read_zip_csvs(zip_path, |n| n.to_ascii_lowercase().ends_with(".csv"))?;
            let Some((_, body)) = csv.first() else { bail!("{}: no .csv in it", zip_path.display()) };
            let (head, lines) = split_header(body);
            let col = |c: &str| head.iter().position(|x| x.trim() == c).with_context(|| format!("{}: no column {c}", zip_path.display()));
            let (name, pc, extra, com) = (col("Ortschaftsname")?, col("PLZ4")?, col("Zusatzziffer")?, col("Gemeindename")?);
            let (canton, share, e, n) = (col("Kantonskürzel")?, col("Adressenanteil")?, col("E")?, col("N")?);
            let (mut r, mut rows) = (Vec::new(), Vec::new());
            for line in lines {
                split_csv(line, b';', &mut r);
                if r.len() != head.len() { continue; }
                let Some(pos) = parse_pos(&r[e], &r[n], true) else { continue };
                let pcs = r[pc].trim();
                if pcs.len() != 4 || !pcs.bytes().all(|b| b.is_ascii_digit()) || r[name].trim().is_empty() { continue; }
                let sh = r[share].trim().trim_end_matches('%').trim().parse::<f32>().unwrap_or(0.0);
                rows.push((r[name].clone(), pcs.to_string(), r[extra].trim().to_string(), r[com].clone(), r[canton].clone(), pos, sh));
            }
            if rows.len() < MIN_LOCALITIES { bail!("{}: only {} localities; the file looks cut short or broken", zip_path.display(), rows.len()); }
            for (name, pc, extra, com, canton, pos, share) in &rows {
                let l = OffLocality { name: self.put(name), pc: self.put(pc), extra: self.put(extra), com: self.put(com), canton: self.put(canton), pos: *pos, share: *share };
                self.localities.push(l);
            }
            self.sources.push("localities");
            Ok(rows.len())
        }

        pub fn read_names(&mut self, zip_path: &Path, bbox: Option<&BBox>) -> Result<usize> {
            let files = read_zip_csvs(zip_path, |n| {
                let u = n.to_ascii_uppercase();
                u.ends_with("_PKT.CSV") || u.ends_with("_LIN.CSV") || u.ends_with("_PLY.CSV")
            })?;
            let kinds: FxHashMap<(&str, u8), u8> = NAME_KINDS.iter().enumerate().map(|(i, k)| ((k.objektart, k.file), i as u8)).collect();
            let (mut by_uuid, mut alts, mut taken, mut r): (FxHashMap<u64, usize>, Vec<Vec<String>>, usize, Vec<String>) = Default::default();
            for (fname, body) in &files {
                let file = match fname.to_ascii_uppercase() { n if n.ends_with("_PKT.CSV") => b'P', n if n.ends_with("_LIN.CSV") => b'L', _ => b'A' };
                let (head, lines) = split_header(body);
                let col = |c: &str| head.iter().position(|x| x.trim() == c).with_context(|| format!("{}: {fname}: no column {c}", zip_path.display()));
                let (uuid, name, art, e, n) = (col("UUID")?, col("NAME")?, col("OBJEKTART")?, col("E")?, col("N")?);
                let pop = head.iter().position(|x| x.trim() == "EINWOHNERKATEGORIE");
                for line in lines {
                    split_csv(line, b';', &mut r);
                    if r.len() != head.len() { continue; }
                    let Some(&kind) = kinds.get(&(r[art].as_str(), file)) else { continue };
                    let nm = r[name].trim();
                    if nm.is_empty() || (NAME_KINDS[kind as usize].objektart == "Gebaeude" && nm.bytes().any(|b| b.is_ascii_digit())) { continue; }
                    let Some(pos) = parse_pos(&r[e], &r[n], false).filter(|p| bbox.is_none_or(|b| b.contains(p))) else { continue };
                    taken += 1;
                    let id = hash64(&r[uuid]) ^ (kind as u64);
                    if let Some(&i) = by_uuid.get(&id) {
                        if !alts[i].iter().any(|a| a == nm) && self.s(self.names[i].name) != nm { alts[i].push(nm.to_string()); }
                        continue;
                    }
                    let pop = pop.map_or(0, |c| match r[c].trim() {
                        "< 20" => 1, "20 bis 49" => 2, "50 bis 99" => 3, "100 bis 999" => 4, "1'000 bis 1'999" => 5,
                        "2'000 bis 9'999" => 6, "10'000 bis 49'999" => 7, "50'000 bis 100'000" | "> 100'000" => 8, _ => 0,
                    });
                    by_uuid.insert(id, self.names.len());
                    alts.push(Vec::new());
                    let name = self.put(nm);
                    self.names.push(OffName { name, alt: 0, kind, pop, pos, uuid: id });
                }
            }
            if taken < MIN_NAMES { bail!("{}: only {taken} names of the kinds searched for; the file looks cut short or broken", zip_path.display()); }
            for (i, a) in alts.iter().enumerate() { if !a.is_empty() { self.names[i].alt = self.put(&a.join(" ")); } }
            self.sources.push("names");
            Ok(self.names.len())
        }
    }
    fn split_header(body: &str) -> (Vec<&str>, std::str::Lines<'_>) {
        let mut lines = body.lines();
        (lines.next().unwrap_or("").trim_start_matches('\u{feff}').split(';').collect(), lines)
    }
    fn read_zip_csvs(zip_path: &Path, want: impl Fn(&str) -> bool) -> Result<Vec<(String, String)>> {
        let f = std::fs::File::open(zip_path).with_context(|| format!("open {}", zip_path.display()))?;
        let mut z = zip::ZipArchive::new(f).with_context(|| format!("{} is not a zip file", zip_path.display()))?;
        let mut out = Vec::new();
        for i in 0..z.len() {
            let mut e = z.by_index(i)?;
            let name = e.name().map(|s| s.into_owned()).unwrap_or_default();
            if e.is_dir() || !want(&name) { continue; }
            let mut s = String::with_capacity(e.size() as usize);
            BufReader::new(&mut e).read_to_string(&mut s).with_context(|| format!("{}: {name}", zip_path.display()))?;
            out.push((name, s));
        }
        Ok(out)
    }
    pub(crate) fn match_key(name: &str) -> String {
        let mut t = text::tokens(name);
        if t.len() >= 2 && t.last().is_some_and(|w| w.len() == 2 && !canton_names(w).is_empty()) { t.pop(); }
        t.join(" ")
    }

    #[derive(Default, Debug)]
    pub struct PlaceStats { pub postcodes: usize, pub localities: usize, pub localities_known: usize, pub names: usize, pub names_known: usize }
    fn dedup_best<K: Eq + Hash>(items: &[OffLocality], key: impl Fn(&OffLocality) -> Option<K>, better: impl Fn(&OffLocality, &OffLocality) -> bool) -> Vec<usize> {
        let mut best: FxHashMap<K, usize> = FxHashMap::default();
        for (i, l) in items.iter().enumerate() {
            let Some(k) = key(l) else { continue };
            let e = best.entry(k).or_insert(i);
            if better(l, &items[*e]) { *e = i; }
        }
        let mut out: Vec<usize> = best.into_values().collect();
        out.sort_unstable();
        out
    }
    pub(crate) fn add_places(raw: &mut RawData, off: &Official, stops: &[LatLon]) -> PlaceStats {
        let mut st = PlaceStats::default();
        let mut wanted: FxHashMap<String, Vec<(LatLon, u8)>> = FxHashMap::default();
        for l in &off.localities { wanted.entry(match_key(off.s(l.name))).or_default(); }
        for n in &off.names { wanted.entry(match_key(off.s(n.name))).or_default(); }
        for p in raw.pois.iter().filter(|p| !p.pos.is_none() && p.name.len > 0) {
            if let Some(v) = wanted.get_mut(&match_key(raw.s(p.name))) { v.push((p.pos, p.class)); }
        }
        let known = |key: &str, pos: LatLon, m: f32, places_only: bool| {
            wanted.get(key).is_some_and(|v| v.iter().any(|(q, c)| (!places_only || *c == CLASS_PLACE_MAJOR || *c == CLASS_PLACE_MINOR) && q.dist_m(&pos) < m))
        };
        for i in dedup_best(&off.localities, |l| Some((l.pc, l.name)), |a, b| a.share > b.share || (a.share == b.share && off.s(a.extra) < off.s(b.extra))) {
            let l = &off.localities[i];
            let (pc, name) = (off.s(l.pc), off.s(l.name));
            raw.add_poi(pc, "", "Postcode", 40, CLASS_POI, pc, name, l.pos, official_code(NS_POSTCODE, pc.parse::<u64>().unwrap_or(0) * 100_000 + (hash64(name) % 100_000)));
            raw.add_poi_info(&crate::PoiInfo::default(), "plz postleitzahl npa cap postcode zip");
            st.postcodes += 1;
        }
        let mut added: FxHashMap<String, Vec<LatLon>> = FxHashMap::default();
        for i in dedup_best(&off.localities, |l| (!off.s(l.name).bytes().any(|b| b.is_ascii_digit())).then(|| (off.s(l.name), l.canton)), |a, b| a.share > b.share) {
            let l = &off.localities[i];
            let (name, key) = (off.s(l.name), match_key(off.s(l.name)));
            if known(&key, l.pos, 5000.0, true) {
                st.localities_known += 1;
                continue;
            }
            raw.add_poi(name, "", "Village", 38, CLASS_PLACE_MINOR, off.s(l.pc), name, l.pos, official_code(NS_LOCALITY, hash64(name) ^ l.canton as u64));
            added.entry(key).or_default().push(l.pos);
            st.localities += 1;
        }
        for n in &off.names {
            let (kind, name) = (&NAME_KINDS[n.kind as usize], off.s(n.name));
            let key = match_key(name);
            let a_stop = kind.objektart == CABLEWAY_STATION && stops.iter().any(|s| s.dist_m(&n.pos) < STOP_SAME_M);
            if a_stop || known(&key, n.pos, kind.same_m, false) || added.get(&key).is_some_and(|v| v.iter().any(|q| q.dist_m(&n.pos) < kind.same_m)) {
                st.names_known += 1;
                continue;
            }
            let score = kind.score + if kind.objektart == "Ort" { 2.0 * n.pop.saturating_sub(1) as f32 } else { 0.0 };
            raw.add_poi(name, off.s(n.alt), kind.label, score.round() as u8, kind.class, "", "", n.pos, official_code(NS_NAMES, n.uuid));
            st.names += 1;
        }
        st
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn official_codes_cableways_and_keys() {
            let is_gaz = |code: u64| code & 3 == 3 && (code >> 2) & (3 << 58) == NS_NAMES;
            let c = official_code(NS_NAMES, 12345);
            assert!(c & 3 == 3 && is_gaz(c) && !is_gaz(official_code(NS_POSTCODE, 3011)) && !is_gaz(1234 * 4 + 1));
            let mut off = Official::default();
            let kind = NAME_KINDS.iter().position(|k| k.objektart == CABLEWAY_STATION).unwrap() as u8;
            for (i, (name, pos)) in [("Mörlialp (Talstation)", LatLon::from_deg(46.82545, 8.10920)), ("Monte Lema", LatLon::from_deg(46.0200, 8.8500))].into_iter().enumerate() {
                let name = off.put(name);
                off.names.push(OffName { name, alt: 0, kind, pop: 0, pos, uuid: i as u64 });
            }
            let mut raw = RawData::default();
            let st = add_places(&mut raw, &off, &[LatLon::from_deg(46.0203, 8.8502), LatLon::from_deg(46.8290, 8.1130)]);
            assert_eq!((st.names, st.names_known, raw.s(raw.pois[0].name)), (1, 1, "Mörlialp (Talstation)"));
            assert_eq!((match_key("Wil SG").as_str(), match_key("Brienz BE").as_str(), match_key("Biel/Bienne").as_str(), match_key("Bern").as_str()), ("wil", "brienz", "biel bienne", "bern"));
        }
    }
}
