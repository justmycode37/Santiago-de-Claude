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
                "place" => self.place,
                "aeroway" => self.aeroway,
                "tourism" => self.tourism,
                "amenity" => self.amenity,
                "leisure" => self.leisure,
                "shop" => self.shop,
                "healthcare" => self.healthcare,
                "historic" => self.historic,
                "mountain_pass" => self.mountain_pass,
                "natural" => self.natural,
                "waterway" => self.waterway,
                "office" => self.office,
                "craft" => self.craft,
                "man_made" => self.man_made,
                "highway" => self.highway,
                "landuse" => self.landuse,
                "building" => self.building,
                _ => "",
            }
        }
    }
    pub const CLASS_POI: u8 = 0;
    pub const CLASS_PLACE_MAJOR: u8 = 1;
    pub const CLASS_PLACE_MINOR: u8 = 2;
    pub const CLASS_NATURE: u8 = 3;
    pub struct Class {
        pub label: Cow<'static, str>,
        pub score: u8,
        pub class: u8,
        pub key: &'static str,
    }
    fn cls(label: &'static str, score: u8, class: u8) -> Option<Class> {
        Some(Class { label: Cow::Borrowed(label), score, class, key: "" })
    }
    fn c(label: &'static str, score: u8) -> Option<Class> {
        cls(label, score, CLASS_POI)
    }
    fn humanize(v: &str) -> String {
        let mut c = v.chars();
        c.next()
            .map(|h| h.to_uppercase().chain(c.map(|x| if x == '_' { ' ' } else { x })).collect())
            .unwrap_or_default()
    }
    fn lookup(spec: &'static str, v: &str, class: u8) -> Option<Class> {
        (!v.is_empty()).then(|| {
            spec.split(',').find_map(|item| {
                let (left, sc) = item.rsplit_once(':')?;
                let (keys, lbl) = left.split_once('=').unwrap_or((left, ""));
                keys.split('|').any(|k| k == v).then(|| {
                    let label = if lbl.is_empty() { Cow::Owned(humanize(v)) } else { Cow::Borrowed(lbl) };
                    sc.parse().ok().map(|score| Class { label, score, class, key: "" })
                })?
            })
        })?
    }
    fn map_lookup(spec: &'static str, key: &str) -> Option<&'static str> {
        spec.split(',').find_map(|i| i.split_once('=').and_then(|(k, v)| k.split('|').any(|x| x == key).then_some(v)))
    }
    const PLACES: &str = "city:70:1,town:60:1,village:52:2,suburb:46:2,quarter:44:2,neighbourhood:40:2,hamlet:40:2,\
        isolated_dwelling=Dwelling:26:2,farm:24:2,locality:26:2,square:40:0,island:36:3,islet=Island:26:3";
    const AEROWAY: &str = "aerodrome=Airport:52,terminal=Airport terminal:46,heliport:24";
    const TOURISM: &str = "museum:48,attraction:46,zoo:50,theme_park:48,aquarium:46,gallery:34,viewpoint:34,hotel:34,hostel:32,motel:28,guest_house:26,\
        apartment=Holiday apartment:18,chalet:16,alpine_hut=Mountain hut:38,wilderness_hut=Hut:26,camp_site=Campsite:32,\
        caravan_site:26,picnic_site:20,artwork:22";
    const AMENITY: &str = "restaurant:30,cafe=Café:30,bar:28,pub:28,fast_food:28,biergarten=Beer garden:28,ice_cream:26,food_court:30,hospital:50,clinic:40,\
        doctors=Doctor:28,dentist:26,pharmacy:32,veterinary=Vet:24,university:50,college:42,school:36,kindergarten:26,library:38,\
        music_school:26,language_school:24,driving_school:22,townhall=Town hall:42,courthouse:36,police:36,fire_station:30,post_office:36,\
        embassy:34,community_centre:32,social_facility:26,monastery:38,theatre:44,cinema:40,arts_centre:38,nightclub:30,casino:36,\
        conference_centre:40,exhibition_centre:44,events_venue=Event venue:36,bank:30,bureau_de_change=Currency exchange:26,\
        fuel=Petrol station:28,charging_station:20,car_rental:30,car_sharing:22,bicycle_rental=Bike rental:26,parking=Car park:24,\
        parking_entrance=Car park entrance:20,taxi=Taxi rank:24,marketplace=Market:36,fountain:24,public_bath:30,childcare:22,\
        nursing_home|retirement_home=Care home:28,prison:26,grave_yard=Cemetery:26,crematorium:24,shelter:20,studio:22,ski_school:26,\
        boat_rental:26,swimming_pool:32,dojo:22";
    const LEISURE: &str = "stadium:46,sports_centre:36,sports_hall:32,water_park:42,ice_rink:38,park:38,garden:28,nature_reserve:34,golf_course:34,marina:30,\
        fitness_centre=Gym:26,playground:20,pitch=Sports pitch:18,track=Sports track:18,miniature_golf=Minigolf:26,dog_park:20,\
        horse_riding=Riding centre:22,bowling_alley=Bowling:26,beach_resort=Lido:34,bathing_place:30,dance=Dance venue:22,\
        escape_game=Escape room:24,sauna:26,common:22,firepit=Fire pit:16";
    const SHOP: &str = "supermarket:34,mall=Shopping centre:44,department_store:40,convenience=Convenience store:26,bakery:26,kiosk:22,butcher:24,\
        chemist:26,clothes=Clothes shop:24,books=Bookshop:26,electronics=Electronics shop:26,bicycle=Bike shop:26,sports=Sports shop:26,\
        outdoor=Outdoor shop:26,hairdresser:20,beauty=Beauty salon:20,florist:22,optician:22,jewelry=Jeweller:22,travel_agency:24,\
        car=Car dealer:22,car_repair:22,furniture=Furniture shop:24,shoes=Shoe shop:24,laundry:22,dry_cleaning=Dry cleaner:20,\
        gift=Gift shop:22,toys=Toy shop:24,hardware|doityourself=DIY store:28,garden_centre:26,alcohol|wine=Wine shop:22,\
        beverages=Drinks shop:22,cheese=Cheese shop:24,chocolate=Chocolate shop:24,confectionery|pastry=Confectionery:24,\
        deli=Delicatessen:24,farm=Farm shop:22,greengrocer:22,mobile_phone=Phone shop:22,computer=Computer shop:22,\
        stationery=Stationery shop:22,newsagent:22,tobacco=Tobacconist:20,variety_store:24,second_hand|charity=Second-hand shop:22,\
        pet=Pet shop:22,ticket=Ticket office:30";
    const HEALTHCARE: &str = "hospital:48,clinic:38,doctor:28,dentist:26,pharmacy:30,physiotherapist:22,psychotherapist:20,optometrist:22,laboratory=Medical laboratory:22";
    const HISTORIC: &str = "castle:46,monument:36,memorial:24,ruins:32,archaeological_site:30,church:36,monastery:40,fort:36,city_gate:38,\
        tower=Historic tower:34,manor:34,building=Historic building:28,wayside_cross|wayside_shrine=Wayside shrine:14";
    const NATURAL: &str =
        "peak|volcano=Peak:36,saddle=Mountain pass:32,glacier:36,cave_entrance=Cave:28,beach:30,bay:26,\
        cape=Headland:24,valley:30,gorge:30,ridge:24,hot_spring:30,wood=Forest:22";
    const OFFICE: &str = "government|administrative=Government office:34,diplomatic=Embassy:34,company:20,insurance:20,lawyer|notary=Law office:20,\
        estate_agent:20,association|ngo|foundation=Organisation:22,educational_institution:26,employment_agency:22";
    const BUILDING: &str = "church|cathedral|chapel=Church:30,mosque:30,synagogue:30,university|college=University building:34,school:30,hospital:40,\
        public|civic|government=Public building:32,stadium|grandstand=Stadium:36,sports_hall|sports_centre=Sports hall:30,\
        museum:40,hotel:30,castle:40,commercial|retail|office=Building:20";
    const MAN_MADE: &str = "bridge:30,observatory:34,lighthouse:30,pier:22";
    const SKIP_AMENITY: &str = "bench waste_basket waste_disposal recycling vending_machine telephone post_box bicycle_parking motorcycle_parking parking_space drinking_water \
        toilets atm clock hunting_stand bbq grit_bin shower watering_place water_point feeding_place game_feeding letter_box table lounger compressed_air \
        bicycle_repair_station give_box public_bookcase loading_dock trolley_bay photo_booth bus_station ferry_terminal vacuum_cleaner sanitary_dump_station \
        smoking_area kneipp_water_cure weighbridge device_charging_station parcel_locker";
    fn has_word(list: &str, v: &str) -> bool {
        !v.is_empty() && list.split(' ').any(|w| w == v)
    }
    fn tab_or(v: &str, skip: &str, spec: &'static str, fb: &'static str, fbs: u8) -> Option<Class> {
        if v.is_empty() || has_word(skip, v) {
            None
        } else {
            lookup(spec, v, CLASS_POI).or_else(|| c(fb, fbs))
        }
    }
    fn generic(v: &str, score: u8) -> Option<Class> {
        (!v.is_empty() && v != "yes" && v != "no" && v.len() <= 30 && !v.contains(';')).then(|| Class {
            label: Cow::Owned(humanize(v)),
            score,
            class: CLASS_POI,
            key: "",
        })
    }
    fn tab_gen(v: &str, skip: &str, spec: &'static str, gs: u8) -> Option<Class> {
        if v.is_empty() || has_word(skip, v) {
            None
        } else {
            lookup(spec, v, CLASS_POI).or_else(|| generic(v, gs))
        }
    }
    fn place(t: &Tags) -> Option<Class> {
        let (left, cl) = (!t.place.is_empty()).then(|| {
            PLACES.split(',').find_map(|item| {
                let (rest, cl) = item.rsplit_once(':')?;
                let (k_lbl, _) = rest.rsplit_once(':')?;
                (k_lbl.split_once('=').map_or(k_lbl, |(k, _)| k) == t.place).then_some((rest, cl.parse::<u8>().ok()?))
            })
        })??;
        let mut c = lookup(left, t.place, cl)?;
        if matches!(t.place, "city" | "town" | "village") {
            if let Ok(pop) = t.population.trim().parse::<f32>() {
                let typ = match t.place {
                    "city" => 120_000.0,
                    "town" => 15_000.0,
                    _ => 1_500.0,
                };
                c.score = (c.score as f32 + (2.5 * (pop.max(1.0) / typ).log10()).clamp(-4.0, 4.0)).round() as u8;
            }
        }
        Some(c)
    }
    pub fn classify(t: &Tags) -> Option<Class> {
        if (!t.public_transport.is_empty()
            || matches!(t.railway, "station" | "halt" | "tram_stop" | "stop" | "platform"))
            && t.shop.is_empty()
            && t.tourism.is_empty()
            && !matches!(t.amenity, "restaurant" | "cafe" | "fast_food" | "bar")
        {
            return None;
        }
        let k = |key: &'static str, v: Option<Class>| v.map(|c| Class { key, ..c });
        let mut res = k("place", place(t))
            .or_else(|| k("aeroway", lookup(AEROWAY, t.aeroway, CLASS_POI)))
            .or_else(|| {
                k(
                    "tourism",
                    if t.tourism == "information" {
                        matches!(t.information, "office" | "visitor_centre")
                            .then(|| c("Tourist information", 36))
                            .flatten()
                    } else {
                        tab_gen(t.tourism, "yes", TOURISM, 22)
                    },
                )
            })
            .or_else(|| {
                k(
                    "amenity",
                    if t.amenity == "place_of_worship" {
                        match t.religion {
                            "christian" => c("Church", 34),
                            "muslim" => c("Mosque", 34),
                            "jewish" => c("Synagogue", 34),
                            "buddhist" | "hindu" => c("Temple", 34),
                            _ => c("Place of worship", 32),
                        }
                    } else {
                        tab_gen(t.amenity, SKIP_AMENITY, AMENITY, 22)
                    },
                )
            })
            .or_else(|| {
                k(
                    "leisure",
                    if t.leisure == "swimming_pool" {
                        (t.access != "private").then(|| c("Swimming pool", 32)).flatten()
                    } else {
                        tab_gen(t.leisure, "picnic_table slipway outdoor_seating bleachers hackerspace", LEISURE, 20)
                    },
                )
            })
            .or_else(|| k("shop", tab_or(t.shop, "vacant no", SHOP, "Shop", 22)))
            .or_else(|| k("healthcare", tab_or(t.healthcare, "", HEALTHCARE, "Health care", 22)))
            .or_else(|| k("historic", tab_or(t.historic, "no boundary_stone milestone", HISTORIC, "Historic site", 24)))
            .or_else(|| {
                k("mountain_pass", (t.mountain_pass == "yes").then(|| cls("Mountain pass", 40, CLASS_NATURE)).flatten())
            })
            .or_else(|| {
                k(
                    "natural",
                    if t.natural == "water" {
                        match t.water {
                            "river" | "canal" | "stream" | "ditch" | "drain" | "basin" | "wastewater" | "moat"
                            | "fountain" => None,
                            "pond" => cls("Pond", 22, CLASS_NATURE),
                            "reservoir" => cls("Reservoir", 36, CLASS_NATURE),
                            _ => cls("Lake", 40, CLASS_NATURE),
                        }
                    } else {
                        lookup(NATURAL, t.natural, CLASS_NATURE)
                    },
                )
            })
            .or_else(|| {
                k("waterway", (t.waterway == "waterfall").then(|| cls("Waterfall", 34, CLASS_NATURE)).flatten())
            })
            .or_else(|| k("office", tab_or(t.office, "no vacant", OFFICE, "Office", 20)))
            .or_else(|| {
                k(
                    "craft",
                    match t.craft {
                        "" | "no" => None,
                        "brewery" => c("Brewery", 28),
                        "winery" => c("Winery", 28),
                        v => generic(v, 18),
                    },
                )
            })
            .or_else(|| {
                k(
                    "man_made",
                    if t.man_made == "tower" {
                        match t.tower_type {
                            "observation" => c("Observation tower", 34),
                            "communication" | "" | "bell_tower" | "cooling" | "watchtower" => c("Tower", 24),
                            _ => None,
                        }
                    } else {
                        lookup(MAN_MADE, t.man_made, CLASS_POI)
                    },
                )
            })
            .or_else(|| {
                k(
                    "highway",
                    match t.highway {
                        "services" => c("Motorway services", 30),
                        "rest_area" => c("Rest area", 26),
                        _ => None,
                    },
                )
            })
            .or_else(|| {
                k(
                    "landuse",
                    match t.landuse {
                        "cemetery" => c("Cemetery", 28),
                        "winter_sports" => c("Ski area", 36),
                        _ => None,
                    },
                )
            })
            .or_else(|| {
                k(
                    "building",
                    match t.building {
                        "" | "no" | "train_station" | "transportation" => None,
                        v => lookup(BUILDING, v, CLASS_POI)
                            .or_else(|| (!t.wikidata.is_empty()).then(|| c("Building", 28)).flatten()),
                    },
                )
            })?;
        if res.class == CLASS_POI || res.class == CLASS_NATURE {
            res.score += if !t.wikidata.is_empty() {
                14
            } else if !t.wikipedia.is_empty() {
                12
            } else {
                0
            };
            if res.class == CLASS_POI {
                let (site, photo) = (
                    !t.website.is_empty() || !t.contact_website.is_empty(),
                    !t.image.is_empty() || !t.wikimedia_commons.is_empty(),
                );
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
                let ok = !v.is_empty()
                    && v.len() <= 40
                    && !matches!(v, "no" | "vacant")
                    && (v != "yes" || k == key)
                    && v.bytes().all(|b| b.is_ascii_graphic() && b != b':');
                if ok && n < 4 {
                    let _ = write!(out, "{}{k}:{v}", if out.is_empty() { "" } else { " " });
                    n += 1;
                }
            }
        }
        out
    }
    pub fn utility(t: &Tags) -> Option<Class> {
        if matches!(t.access, "private" | "no") {
            return None;
        }
        let label = match t.amenity {
            "atm" => "Cash machine",
            "toilets" if t.access != "customers" => "Toilets",
            "drinking_water" => "Drinking water",
            "fountain" => "Fountain",
            "parking" if !matches!(t.parking, "street_side" | "lane" | "on_kerb" | "half_on_kerb" | "shoulder") => {
                "Car park"
            }
            "charging_station" => "Charging station",
            "bicycle_rental" => "Bike rental",
            "fuel" => "Petrol station",
            _ => return None,
        };
        Some(Class { label: Cow::Borrowed(label), score: 0, class: CLASS_POI, key: "amenity" })
    }
    pub fn maybe_utility(amenity: &str) -> bool {
        matches!(
            amenity,
            "atm"
                | "toilets"
                | "drinking_water"
                | "fountain"
                | "parking"
                | "charging_station"
                | "bicycle_rental"
                | "fuel"
        )
    }
    pub fn prominence(info: &crate::PoiInfo, n_tags: u32) -> u8 {
        let stars = info.stars.trim().parse::<f32>().ok().filter(|s| s.is_finite()).unwrap_or(0.0).clamp(0.0, 7.0);
        let s = 3.0 * f32::from(!info.wikidata.is_empty())
            + 2.0 * f32::from(!info.image.is_empty())
            + 1.5 * f32::from(!info.website.is_empty())
            + f32::from(!info.opening_hours.is_empty())
            + 0.4 * stars
            + n_tags.min(25) as f32 / 10.0;
        (s * 10.0).round().clamp(0.0, 100.0) as u8
    }

    const KEYWORDS: &str = "Pharmacy=apotheke pharmacie farmacia pharmacy,Hospital=spital hôpital ospedale krankenhaus hospital,Clinic=klinik clinique clinica,\
        Doctor=arzt praxis médecin medico doctor,Dentist=zahnarzt dentiste dentista dentist,Post office=post poste posta,\
        Supermarket=supermarkt supermarché supermercato supermarket,Restaurant=restaurant ristorante essen beiz gasthaus,Café=cafe café kaffee caffè coffee,\
        Fast food=fast food imbiss takeaway fastfood,Hotel=hotel,Hostel=hostel jugendherberge,Bank=bank banque banca,\
        Police=polizei police polizia polizeiposten polizeiwache polizeistation gendarmerie commissariat,Museum=museum musée museo,\
        Car park=parking parkhaus parkplatz,Petrol station=tankstelle benzin essence benzina,School=schule école scuola school,\
        University=universität université università uni hochschule,Library=bibliothek bibliothèque biblioteca library,Cinema=kino cinéma cinema,\
        Theatre=theater théâtre teatro theatre,Bakery=bäckerei beck boulangerie panetteria bakery,Church=kirche église chiesa church,\
        Castle=schloss burg château castello castle,Lake=see lac lago,Peak=berg gipfel,Viewpoint=aussichtspunkt aussicht,\
        Swimming pool=schwimmbad hallenbad freibad badi piscine piscina,Lido=strandbad badi,Playground=spielplatz,Zoo=zoo tierpark,\
        Stadium=stadion stade stadio,Town hall=rathaus gemeindehaus mairie municipio,Bike rental=veloverleih velo bike,Car sharing=carsharing,\
        Car rental=autovermietung mietwagen,Taxi rank=taxi,Hairdresser=coiffeur friseur hairdresser barber,Charging station=ladestation,\
        Shopping centre=einkaufszentrum shopping,Mountain hut=hütte berghütte cabane capanna,Campsite=camping campingplatz,\
        Tourist information=tourismus tourist info,Airport=flughafen aéroport aeroporto airport,Fire station=feuerwehr,\
        Cemetery=friedhof cimetière cimitero,Gym=fitness fitnessstudio fitnesscenter,Ticket office=billett ticket,Embassy=botschaft ambassade,\
        Market=markt marché mercato,Ski area=skigebiet,Mountain pass=pass col passo,Glacier=gletscher,Waterfall=wasserfall cascade,\
        Bookshop=buchhandlung librairie,Florist=blumen fleuriste,Butcher=metzgerei metzger boucherie macelleria,Optician=optiker,Chemist=drogerie,\
        Kiosk=kiosk,Bar=bar,Pub=pub bar,Beer garden=biergarten bar,Ice cream=ice cream glace gelato glacé eis gelateria,\
        Confectionery=konditorei confiserie patisserie pâtisserie,Nightclub=nightclub disco,Park=park parc parco,Vet=tierarzt vétérinaire veterinario,\
        Laundry=wäscherei waschsalon laverie,Convenience store=laden dorfladen,Department store=warenhaus kaufhaus,\
        Clothes shop=kleider mode vêtements,Shoe shop=schuhe chaussures,Electronics shop=elektronik,Bike shop=velo velogeschäft,\
        Toy shop=spielwaren spielzeug,Jeweller=schmuck bijouterie,Car repair=garage autowerkstatt,DIY store=baumarkt,Garden centre=gartencenter,\
        Wine shop=wein weinhandlung vins,Pet shop=zoohandlung,Gallery=galerie,Guest house=pension gasthaus,Sports centre=sport sportzentrum,\
        Physiotherapist=physio physiotherapie,Attraction=sehenswürdigkeit";
    pub fn keywords(label: &str) -> &'static str {
        map_lookup(KEYWORDS, label).unwrap_or("")
    }
    fn first(v: &str) -> &str {
        v.split(';').next().unwrap_or("").trim()
    }
    fn capped(v: &str, max: usize) -> &str {
        if v.len() <= max {
            v
        } else {
            ""
        }
    }
    pub(crate) fn is_qid(v: &str) -> bool {
        v.len() >= 2
            && v.len() <= 12
            && v.starts_with('Q')
            && !v[1..].starts_with('0')
            && v[1..].bytes().all(|b| b.is_ascii_digit())
    }
    pub(crate) fn commons_file(name: &str) -> String {
        use std::fmt::Write;
        let (mut url, name) =
            (String::from("https://commons.wikimedia.org/wiki/Special:FilePath/"), name.trim().as_bytes());
        for (i, &b) in name.iter().enumerate() {
            let esc =
                b == b'%' && name.len() > i + 2 && name[i + 1].is_ascii_hexdigit() && name[i + 2].is_ascii_hexdigit();
            match b {
                b' ' => url.push('_'),
                b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' | b'(' | b')' | b',' => {
                    url.push(b as char)
                }
                b'%' if esc => url.push('%'),
                _ => {
                    let _ = write!(url, "%{b:02X}");
                }
            }
        }
        url.push_str("?width=400");
        url
    }
    fn photo(t: &Tags) -> String {
        let file_of = |v: &str| {
            let v = v.trim();
            let page = match v.find("/wiki/") {
                Some(i) if v[..i].contains("wikimedia.org") || v[..i].contains("wikipedia.org") => &v[i + 6..],
                Some(_) => return None,
                None => v,
            };
            let (ns, rest) = page.split_once(':')?;
            if !matches!(ns.to_ascii_lowercase().as_str(), "file" | "image" | "datei" | "fichier" | "bild") {
                return None;
            }
            let name = rest.split(['?', '#']).next().unwrap_or("").trim();
            (!name.is_empty() && name.len() <= 200).then(|| commons_file(name))
        };
        let image = first(t.image);
        if let Some(u) = file_of(image) {
            return u;
        }
        let lower = image.to_ascii_lowercase();
        let path = lower.split(['?', '#']).next().unwrap_or("");
        let host = path.strip_prefix("https://").and_then(|s| s.split('/').next()).unwrap_or("");
        if lower.starts_with("https://")
            && image.len() <= 300
            && !lower.contains("/wiki/")
            && !image.contains(|c: char| c.is_whitespace() || c.is_control())
            && [".jpg", ".jpeg", ".png", ".webp"].iter().any(|e| path.ends_with(e))
            && host != "openstreetcam.org"
            && !host.ends_with(".openstreetcam.org")
        {
            return image.into();
        }
        file_of(first(t.wikimedia_commons)).unwrap_or_default()
    }
    pub fn details(t: &Tags) -> (crate::PoiInfo, String) {
        let site = first(if t.website.trim().is_empty() { t.contact_website } else { t.website });
        let host = site.split('/').next().unwrap_or("");
        let website =
            if site.is_empty() || site.contains(|c: char| c.is_whitespace() || c.is_control()) || !site.contains('.') {
                String::new()
            } else if let Some(i) = site.find("://") {
                let sc = site[..i].to_ascii_lowercase();
                if sc == "http" || sc == "https" {
                    capped(&format!("{sc}{}", &site[i..]), 200).into()
                } else {
                    String::new()
                }
            } else if host.contains(':') && !host.rsplit(':').next().unwrap_or("").bytes().all(|b| b.is_ascii_digit()) {
                String::new()
            } else {
                capped(&format!("https://{site}"), 200).into()
            };
        let diet = match (t.diet_vegan, t.diet_vegetarian) {
            ("only", _) => "Vegan",
            ("yes", "only") => "Vegan options, Vegetarian",
            ("yes", "yes") => "Vegan options, Vegetarian options",
            ("yes", _) => "Vegan options",
            (_, "only") => "Vegetarian",
            (_, "yes") => "Vegetarian options",
            _ => "",
        };
        let stars = t.stars.trim();
        let cuisine = t
            .cuisine
            .split([';', ','])
            .map(str::trim)
            .filter(|c| !c.is_empty() && c.len() <= 30)
            .take(4)
            .map(|c| humanize(&c.to_lowercase()))
            .collect::<Vec<_>>()
            .join(", ");
        let info = crate::PoiInfo {
            cuisine,
            diet: diet.into(),
            opening_hours: capped(t.opening_hours.trim(), 255).into(),
            website,
            phone: capped(first(if t.phone.trim().is_empty() { t.contact_phone } else { t.phone }), 40).into(),
            image: photo(t),
            wikidata: if is_qid(t.wikidata.trim()) { t.wikidata.trim().into() } else { String::new() },
            brand_wikidata: if is_qid(first(t.brand_wikidata)) {
                first(t.brand_wikidata).into()
            } else {
                String::new()
            },
            stars: if stars.len() <= 4 && stars.bytes().all(|b| b.is_ascii_alphanumeric()) {
                stars.into()
            } else {
                String::new()
            },
            wheelchair: match t.wheelchair.trim() {
                "yes" | "designated" => "yes",
                "limited" => "limited",
                "no" => "no",
                _ => "",
            }
            .into(),
            logo: String::new(),
        };
        let mut kw = String::new();
        cuisine_keywords(t.cuisine, t.diet_vegan, t.diet_vegetarian, &mut kw);
        (info, kw)
    }

    const CUISINES: &str = "pizza=pizzeria,italian=italienisch italien italiano italienne pasta,burger=hamburger burgers,kebab=döner doner kebap,\
        sushi=japanese,japanese=japanisch japonais giapponese,chinese=chinesisch chinois cinese,thai=thailändisch thaï,\
        indian=indisch indien curry,vietnamese=vietnamesisch vietnamien pho,mexican=mexikanisch mexicain tacos,turkish=türkisch turc,\
        greek=griechisch grec,lebanese=libanesisch libanais,korean=koreanisch coréen,french=französisch français,\
        spanish=spanisch espagnol tapas,asian=asiatisch asiatique,fondue|raclette=fondue raclette,steak_house=steakhouse steak,\
        hot_dog=hotdog,bubble_tea=bubbletea,seafood|fish=fisch poisson seafood,coffee_shop=coffee kaffee,ice_cream=glace gelato eis,\
        chicken=poulet hähnchen,noodle|ramen=ramen noodles nudeln,crepe=crêpe crêperie crepes,breakfast|brunch=breakfast brunch frühstück,\
        sandwich=sandwiches,falafel|middle_eastern=falafel orientalisch,vegetarian=vegetarisch végétarien";
    pub fn cuisine_keywords(cuisine: &str, vegan: &str, vegetarian: &str, out: &mut String) {
        let push = |out: &mut String, words: &str| {
            for w in words.split(' ').filter(|w| !w.is_empty()) {
                if out.len() + w.len() + 1 > 150 {
                    return;
                }
                out.push_str(&format!("{w} "));
            }
        };
        if matches!(vegan, "yes" | "only") {
            push(out, "vegan");
        }
        if matches!(vegetarian, "yes" | "only") || vegan == "only" {
            push(out, "vegetarian vegetarisch végétarien");
        }
        let vals: Vec<String> = cuisine
            .split([';', ','])
            .map(str::trim)
            .filter(|v| !v.is_empty() && v.len() <= 30)
            .take(6)
            .map(|v| v.to_ascii_lowercase())
            .collect();
        const GENERIC: &[&str] =
            &["yes", "no", "other", "various", "local", "international", "regional", "swiss", "mixed", "european"];
        for v in &vals {
            if !v.contains(['_', ' ']) && !GENERIC.contains(&v.as_str()) {
                push(out, v);
            }
        }
        for v in &vals {
            if let Some(more) = map_lookup(CUISINES, v) {
                push(out, more);
            }
        }
    }

    const ICONS: &str = "Restaurant|Food court=restaurant,Café=cafe,Fast food=fast_food,Ice cream=ice_cream,\
        Bar|Pub|Beer garden|Nightclub|Brewery|Winery|Wine shop|Drinks shop=bar,\
        Bakery|Confectionery|Chocolate shop|Cheese shop|Delicatessen=bakery,\
        Supermarket|Convenience store|Greengrocer|Farm shop|Butcher|Kiosk|Newsagent=grocery,\
        Shopping centre|Department store|Market=mall,Pharmacy|Chemist=pharmacy,Hospital|Clinic=hospital,Dentist=dentist,\
        Doctor|Health care|Physiotherapist|Psychotherapist|Optometrist|Medical laboratory|Vet=doctor,\
        Hotel|Hostel|Motel|Guest house|Holiday apartment|Chalet=hotel,Mountain hut|Hut|Shelter=hut,Campsite|Caravan site=camping,\
        Museum|Gallery|Arts centre|Exhibit=museum,Theatre|Cinema|Event venue|Conference centre|Exhibition centre|Casino=theatre,\
        Zoo|Aquarium|Theme park=zoo,Viewpoint=viewpoint,\
        Castle|Fort|Manor|City gate|Historic tower|Ruins|Monastery|Historic building|Archaeological site|Historic site=castle,\
        Attraction|Monument|Memorial|Artwork|Fountain|Observation tower|Tower|Bridge|Observatory|Lighthouse|Square=sight,\
        Church|Mosque|Synagogue|Temple|Place of worship|Cemetery|Crematorium|Wayside shrine=worship,\
        University|University building|College|School|Kindergarten|Music school|Language school|Driving school|Ski school|Educational institution=school,\
        Library|Bookshop=library,Police|Fire station=police,Post office=post,\
        Town hall|Courthouse|Government office|Embassy|Public building|Community centre|Social facility=civic,\
        Bank|Currency exchange|Cash machine=bank,Toilets=toilets,Drinking water=drinking_water,Car park|Car park entrance=parking,\
        Bike rental|Bike shop=bike,Taxi rank=taxi,\
        Petrol station|Charging station|Car rental|Car sharing|Car dealer|Car repair|Motorway services|Rest area=car,\
        Airport|Airport terminal|Heliport=airport,Ticket office|Tourist information|Travel agency=info,\
        Stadium|Sports centre|Sports hall|Sports pitch|Sports track|Golf course|Minigolf|Ice rink|Riding centre|Bowling|Gym|Dojo|Escape room|Ski area=sport,\
        Swimming pool|Water park|Lido|Bathing place|Public bath|Sauna|Marina|Boat rental=swim,\
        Park|Garden|Nature reserve|Playground|Dog park|Common|Picnic site|Fire pit=park,\
        Peak|Mountain pass|Glacier|Ridge|Valley|Gorge|Cave=mountain,Lake|Pond|Reservoir|Waterfall|Beach|Bay|Hot spring=water,\
        Forest|Island|Headland=nature,Hairdresser|Beauty salon=hairdresser,\
        Office|Company|Insurance|Law office|Estate agent|Organisation|Employment agency|Building=office";
    pub fn icon(label: &str, class: u8) -> &'static str {
        if class == CLASS_PLACE_MAJOR {
            return "city";
        }
        if class == CLASS_PLACE_MINOR {
            return "village";
        }
        if let Some(ic) = map_lookup(ICONS, label) {
            return ic;
        }
        if class == CLASS_NATURE {
            "nature"
        } else if label == "Shop" || label.ends_with(" shop") || label.ends_with(" store") {
            "shop"
        } else {
            "place"
        }
    }
    pub fn is_street(highway: &str) -> bool {
        has_word(
            "primary secondary tertiary unclassified residential living_street pedestrian service footway path steps \
            cycleway track trunk road primary_link secondary_link tertiary_link bridleway",
            highway,
        )
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        #[test]
        fn photos_details_and_cuisine_words() {
            let photo_of =
                |image, commons| details(&Tags { image, wikimedia_commons: commons, ..Tags::default() }).0.image;
            let fp = "https://commons.wikimedia.org/wiki/Special:FilePath/";
            for (img, com, want) in [
                ("File:Zytglogge Bern.jpg", "", format!("{fp}Zytglogge_Bern.jpg?width=400")),
                ("", "File:Bärengraben (Bern).jpg", format!("{fp}B%C3%A4rengraben_(Bern).jpg?width=400")),
                (
                    "https://commons.wikimedia.org/wiki/File:Z%C3%BCrich.jpg",
                    "",
                    format!("{fp}Z%C3%BCrich.jpg?width=400"),
                ),
                ("https://example.com/a/b.JPG", "", "https://example.com/a/b.JPG".into()),
                ("https://www.flickr.com/photos/1", "", "".into()),
                ("https://storage11.openstreetcam.org/files/photo/2019/1/1/proc/1_a.jpg", "", "".into()),
                ("https://storage8.openstreetcam.org/x.jpg", "File:X.png", format!("{fp}X.png?width=400")),
                ("https://notopenstreetcam.org/x.jpg", "", "https://notopenstreetcam.org/x.jpg".into()),
                ("http://example.com/b.jpg", "File:X.png", format!("{fp}X.png?width=400")),
                ("", "Category:Bern", "".into()),
                ("File:a&b?.jpg", "", format!("{fp}a%26b?width=400")),
                ("https://de.wikipedia.org/wiki/Datei:Zytglogge.jpg", "", format!("{fp}Zytglogge.jpg?width=400")),
                ("https://commons.wikimedia.org/wiki/file:Bern.jpg", "", format!("{fp}Bern.jpg?width=400")),
                ("https://en.wikipedia.org/wiki/Bern.jpg", "", "".into()),
                ("", "File:100%_bio.jpg", format!("{fp}100%25_bio.jpg?width=400")),
            ] {
                assert_eq!(photo_of(img, com), want, "{img} | {com}");
            }
            let (info, kw) = details(&Tags {
                cuisine: "italian;pizza",
                diet_vegan: "yes",
                website: "www.example.ch;https://other.ch",
                contact_phone: "+41 31 000 00 00",
                opening_hours: "Mo-Fr 11:00-14:00",
                wikidata: "Q72",
                brand_wikidata: "not-an-id",
                stars: "3S",
                ..Tags::default()
            });
            assert_eq!(
                [
                    &info.cuisine,
                    &info.diet,
                    &info.website,
                    &info.phone,
                    &info.opening_hours,
                    &info.wikidata,
                    &info.brand_wikidata,
                    &info.stars
                ],
                [
                    "Italian, Pizza",
                    "Vegan options",
                    "https://www.example.ch",
                    "+41 31 000 00 00",
                    "Mo-Fr 11:00-14:00",
                    "Q72",
                    "",
                    "3S"
                ]
            );
            for w in ["italian", "italienisch", "pizza", "pizzeria", "vegan"] {
                assert!(kw.split(' ').any(|k| k == w));
            }
            for (w, b) in [("Q0", "Q042;Q7"), ("Q01", "q7"), ("Q 1", "Q")] {
                let (i, _) = details(&Tags { wikidata: w, brand_wikidata: b, ..Tags::default() });
                assert_eq!((i.wikidata.as_str(), i.brand_wikidata.as_str()), ("", ""));
            }
            let (i, _) = details(&Tags { wikidata: " Q10 ", brand_wikidata: "Q7;Q8", ..Tags::default() });
            assert_eq!(
                (i.wikidata.as_str(), i.brand_wikidata.as_str(), details(&Tags::default()).0.is_empty()),
                ("Q10", "Q7", true)
            );
            let site = |w: &'static str| {
                details(&Tags { website: w, contact_website: "https://fallback.ch", ..Tags::default() }).0.website
            };
            assert_eq!(
                ["HTTPS://x.ch", "mailto:info@x.ch", "x.ch:8080/menu", " "].map(site),
                ["https://x.ch", "", "https://x.ch:8080/menu", "https://fallback.ch"]
            );
            let vegan = details(&Tags {
                diet_vegan: "only",
                diet_vegetarian: "yes",
                cuisine: "regional;steak_house",
                ..Tags::default()
            });
            assert_eq!(vegan.0.diet, "Vegan");
            for w in ["regional", "swiss", "schweizer", "steak", "house"] {
                assert_eq!(vegan.1.split(' ').any(|k| k == w), w == "steak");
            }
            assert_eq!((crate::PoiInfo::decode(&info.encode()), crate::PoiInfo::decode("")), (Some(info), None));
            let mut kw = String::new();
            cuisine_keywords("italian;japanese;thai;vietnamese;chinese;indian", "yes", "", &mut kw);
            assert!(
                kw.len() <= 150
                    && ["vegan", "italian", "japanese", "thai", "vietnamese", "chinese", "indian"]
                        .iter()
                        .all(|&w| kw.split(' ').any(|k| k == w))
            );
            assert_eq!(
                [
                    ("Restaurant", CLASS_POI),
                    ("Town", CLASS_PLACE_MAJOR),
                    ("Shoe shop", CLASS_POI),
                    ("Bicycle repair", CLASS_POI),
                    ("Lake", CLASS_NATURE)
                ]
                .map(|(l, c)| icon(l, c)),
                ["restaurant", "city", "shop", "place", "water"]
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
    pub struct Span {
        pub off: u32,
        pub len: u32,
    }
    #[derive(Clone, Copy, Debug)]
    pub struct RawAddr {
        pub street: Span,
        pub hn: Span,
        pub city: Span,
        pub postcode: Span,
        pub pos: LatLon,
    }
    #[derive(Clone, Copy, Default, Debug)]
    pub struct RawPoi {
        pub name: Span,
        pub alt: Span,
        pub label: Span,
        pub city: Span,
        pub postcode: Span,
        pub street: Span,
        pub hn: Span,
        pub pos: LatLon,
        pub code: u64,
        pub score: u8,
        pub class: u8,
        pub wiki: bool,
        pub kw: Span,
        pub info: Span,
        pub tags: Span,
        pub n_tags: u8,
    }
    #[derive(Clone, Copy, Debug)]
    pub struct RawSeg {
        pub name: Span,
        pub start: u32,
        pub len: u32,
    }
    #[derive(Default)]
    pub struct RawData {
        pub text: String,
        pub addrs: Vec<RawAddr>,
        pub pois: Vec<RawPoi>,
        pub extra: Vec<RawPoi>,
        pub segs: Vec<RawSeg>,
        pub seg_pts: Vec<LatLon>,
    }
    pub(crate) fn put_verbatim_in(text: &mut String, s: &str) -> Span {
        if s.is_empty() || s.len() > 4096 || text.len() + s.len() > u32::MAX as usize - 1024 {
            return Span::default();
        }
        let off = text.len() as u32;
        text.push_str(s);
        Span { off, len: s.len() as u32 }
    }
    impl RawData {
        #[inline]
        pub fn s(&self, sp: Span) -> &str {
            &self.text[sp.off as usize..(sp.off + sp.len) as usize]
        }
        pub fn put(&mut self, s: &str) -> Span {
            let s = s.trim();
            if s.is_empty() || self.text.len() > u32::MAX as usize - 1024 {
                return Span::default();
            }
            let off = self.text.len() as u32;
            self.text.extend(s.chars().take(160).map(|c| if c.is_control() { ' ' } else { c }));
            Span { off, len: self.text.len() as u32 - off }
        }
        pub(crate) fn put_verbatim(&mut self, s: &str) -> Span {
            put_verbatim_in(&mut self.text, s)
        }
        pub fn add_addr(&mut self, street: &str, hn: &str, postcode: &str, city: &str, pos: LatLon) {
            let a = RawAddr {
                street: self.put(street),
                hn: self.put(hn),
                city: self.put(city),
                postcode: self.put(postcode),
                pos,
            };
            self.addrs.push(a);
        }
        #[allow(clippy::too_many_arguments)]
        pub fn add_poi(
            &mut self,
            name: &str,
            alt: &str,
            label: &str,
            score: u8,
            class: u8,
            postcode: &str,
            city: &str,
            pos: LatLon,
            code: u64,
        ) {
            let p = RawPoi {
                name: self.put(name),
                alt: self.put(alt),
                label: self.put(label),
                city: self.put(city),
                postcode: self.put(postcode),
                pos,
                code,
                score,
                class,
                ..Default::default()
            };
            self.pois.push(p);
        }
        pub fn add_poi_tags(&mut self, tags: &str, n_tags: u8) {
            let tags = self.put(tags);
            if let Some(p) = self.pois.last_mut() {
                (p.tags, p.n_tags) = (tags, n_tags);
            }
        }
        #[allow(clippy::too_many_arguments)]
        pub fn add_tag_only(
            &mut self,
            name: &str,
            operator: &str,
            label: &str,
            tags: &str,
            street: &str,
            hn: &str,
            pos: LatLon,
            code: u64,
            info: &crate::PoiInfo,
        ) {
            let p = RawPoi {
                name: self.put(name),
                alt: self.put(operator),
                label: self.put(label),
                street: self.put(street),
                hn: self.put(hn),
                pos,
                code,
                class: crate::CLASS_POI,
                info: self.put_verbatim(&info.encode()),
                tags: self.put(tags),
                ..Default::default()
            };
            self.extra.push(p);
        }
        pub fn add_poi_info(&mut self, info: &crate::PoiInfo, keywords: &str) {
            let (kw, info) = (self.put(keywords), self.put_verbatim(&info.encode()));
            if let Some(p) = self.pois.last_mut() {
                (p.kw, p.info) = (kw, info);
            }
        }
        pub fn add_street(&mut self, name: &str, pts: &[LatLon]) {
            let s = RawSeg { name: self.put(name), start: self.seg_pts.len() as u32, len: pts.len() as u32 };
            self.seg_pts.extend_from_slice(pts);
            self.segs.push(s);
        }
        fn shift(sp: Span, by: u32) -> Span {
            if sp.len == 0 {
                sp
            } else {
                Span { off: sp.off + by, len: sp.len }
            }
        }
        fn absorb(&mut self, o: RawData, bbox: Option<&BBox>) {
            if self.text.len() + o.text.len() >= u32::MAX as usize {
                return;
            }
            let by = self.text.len() as u32;
            self.text.push_str(&o.text);
            let inside = |p: &LatLon| !p.is_none() && bbox.is_none_or(|b| b.contains(p));
            for mut a in o.addrs.into_iter().filter(|a| inside(&a.pos)) {
                for sp in [&mut a.street, &mut a.hn, &mut a.city, &mut a.postcode] {
                    *sp = Self::shift(*sp, by);
                }
                self.addrs.push(a);
            }
            for (src, dst) in [(o.pois, &mut self.pois), (o.extra, &mut self.extra)] {
                for mut p in src.into_iter().filter(|p| inside(&p.pos)) {
                    for sp in [
                        &mut p.name,
                        &mut p.alt,
                        &mut p.label,
                        &mut p.city,
                        &mut p.postcode,
                        &mut p.street,
                        &mut p.hn,
                        &mut p.kw,
                        &mut p.info,
                        &mut p.tags,
                    ] {
                        *sp = Self::shift(*sp, by);
                    }
                    dst.push(p);
                }
            }
            for s in o.segs {
                let pts = &o.seg_pts[s.start as usize..(s.start + s.len) as usize];
                if !pts.is_empty() && pts.iter().any(inside) {
                    self.segs.push(RawSeg {
                        name: Self::shift(s.name, by),
                        start: self.seg_pts.len() as u32,
                        len: s.len,
                    });
                    self.seg_pts.extend_from_slice(pts);
                }
            }
        }
    }
    #[derive(Clone, Copy, PartialEq, Eq)]
    enum PKind {
        Addr,
        Poi,
        Seg,
        Extra,
    }
    struct Pend {
        kind: PKind,
        idx: u32,
        start: u32,
        len: u32,
    }
    #[derive(Default)]
    struct Chunk {
        data: RawData,
        refs: Vec<i64>,
        pend: Vec<Pend>,
        rel_ways: Vec<(i64, [i64; 8], u8)>,
        coords: Vec<(u32, i32, i32)>,
    }
    struct Found {
        addr: Option<u32>,
        poi: Option<u32>,
        extra: Option<u32>,
        street: bool,
    }
    impl Found {
        fn any_place(&self) -> bool {
            self.addr.is_some() || self.poi.is_some() || self.extra.is_some()
        }
        fn push_pend(&self, ch: &mut Chunk, start: u32, len: u32) {
            for (kind, idx) in [(PKind::Addr, self.addr), (PKind::Poi, self.poi), (PKind::Extra, self.extra)] {
                if let Some(idx) = idx {
                    ch.pend.push(Pend { kind, idx, start, len });
                }
            }
        }
    }
    fn wanted(t: &Tags) -> bool {
        !t.name.is_empty() || !t.hn.is_empty() || !t.brand.is_empty() || cats::maybe_utility(t.amenity)
    }
    fn handle(ch: &mut Chunk, t: &Tags, pos: LatLon, code: u64, is_way: bool) -> Found {
        let (d, mut found) = (&mut ch.data, Found { addr: None, poi: None, extra: None, street: false });
        let (street, hn) = (if !t.street.is_empty() { t.street } else { t.addr_place }, t.hn.trim());
        if !hn.is_empty() && hn.len() <= 12 && !street.trim().is_empty() {
            found.addr = Some(d.addrs.len() as u32);
            d.add_addr(street, hn, t.postcode, t.city, pos);
        }
        let name = if !t.name.trim().is_empty() { t.name } else { t.brand };
        let named = !name.trim().is_empty();
        let mk_poi = |d: &mut RawData,
                      c: &cats::Class,
                      nm: &str,
                      alt: &str,
                      city: &str,
                      pc: &str,
                      kw: &str,
                      info: &crate::PoiInfo,
                      wiki: bool| RawPoi {
            name: d.put(nm),
            alt: d.put(alt),
            label: d.put(&c.label),
            city: d.put(city),
            postcode: d.put(pc),
            street: d.put(t.street),
            hn: if t.street.is_empty() || hn.len() > 12 { Span::default() } else { d.put(hn) },
            pos,
            code,
            score: c.score,
            class: c.class,
            wiki,
            kw: d.put(kw),
            info: d.put_verbatim(&info.encode()),
            tags: d.put(&cats::kind_tags(t, c.key)),
            n_tags: t.n.min(255) as u8,
        };
        if let Some(c) = named.then(|| cats::classify(t)).flatten() {
            let mut alt = String::new();
            for a in [
                t.short_name,
                t.alt_name,
                t.official_name,
                t.loc_name,
                t.old_name,
                t.name_de,
                t.name_fr,
                t.name_it,
                t.name_en,
                t.name_rm,
                t.brand,
            ] {
                if !a.is_empty() && a != name && alt.len() < 300 {
                    alt.push_str(&format!("{a} "));
                }
            }
            let (info, kw) = cats::details(t);
            found.poi = Some(d.pois.len() as u32);
            let p = mk_poi(
                d,
                &c,
                name,
                &alt,
                t.city,
                t.postcode,
                &kw,
                &info,
                !t.wikidata.is_empty() || !t.wikipedia.is_empty(),
            );
            d.pois.push(p);
        } else if let Some(u) = cats::utility(t) {
            let (info, _) = cats::details(t);
            found.extra = Some(d.extra.len() as u32);
            let p = mk_poi(d, &u, if named { name } else { "" }, t.operator, "", "", "", &info, false);
            d.extra.push(p);
        }
        found.street = named && is_way && cats::is_street(t.highway) && !t.name.trim().is_empty();
        found
    }
    fn decode(b: &Blob) -> Option<PrimitiveBlock> {
        match b.decode() {
            Ok(BlobDecode::OsmData(blk)) => Some(blk),
            _ => None,
        }
    }
    fn block_kind(b: &Blob) -> u8 {
        decode(b).map_or(0, |blk| {
            blk.groups().fold(0, |k, g| {
                if g.relations().next().is_some() {
                    2
                } else if g.ways().next().is_some() {
                    k.max(1)
                } else {
                    k
                }
            })
        })
    }
    fn scan_blobs(blobs: &[Blob], f: impl Fn(&mut Chunk, &PrimitiveBlock) + Sync) -> Vec<Chunk> {
        blobs
            .par_iter()
            .filter_map(|b| {
                let mut ch = Chunk::default();
                f(&mut ch, &decode(b)?);
                Some(ch)
            })
            .collect()
    }
    fn resolve_chunk(ch: &mut Chunk, needed: &[i64], lat: &[i32], lon: &[i32]) {
        let at = |id: i64| {
            needed.binary_search(&id).ok().filter(|&i| lat[i] != i32::MIN).map(|i| LatLon { lat: lat[i], lon: lon[i] })
        };
        for p in &ch.pend {
            let refs = &ch.refs[p.start as usize..(p.start + p.len) as usize];
            if p.kind == PKind::Seg {
                let start = ch.data.seg_pts.len() as u32;
                ch.data.seg_pts.extend(refs.iter().filter_map(|&r| at(r)));
                let seg = &mut ch.data.segs[p.idx as usize];
                (seg.start, seg.len) = (start, ch.data.seg_pts.len() as u32 - start);
                continue;
            }
            let mut bb = BBox::empty();
            for q in refs.iter().filter_map(|&r| at(r)) {
                bb.extend(&q);
            }
            let pos = if bb.min.lat <= bb.max.lat {
                LatLon {
                    lat: ((bb.min.lat as i64 + bb.max.lat as i64) / 2) as i32,
                    lon: ((bb.min.lon as i64 + bb.max.lon as i64) / 2) as i32,
                }
            } else {
                LatLon::NONE
            };
            let i = p.idx as usize;
            *match p.kind {
                PKind::Addr => &mut ch.data.addrs[i].pos,
                PKind::Extra => &mut ch.data.extra[i].pos,
                _ => &mut ch.data.pois[i].pos,
            } = pos;
        }
    }
    #[allow(clippy::too_many_arguments)]
    fn on_node<'a>(
        ch: &mut Chunk,
        needed: &[i64],
        bbox: Option<&BBox>,
        ptr: &mut usize,
        prev: &mut i64,
        id: i64,
        lat: i32,
        lon: i32,
        mut tags: impl Iterator<Item = (&'a str, &'a str)>,
    ) {
        if id < *prev || (*ptr == 0 && *prev == i64::MIN) {
            *ptr = needed.partition_point(|&x| x < id);
        }
        *prev = id;
        while *ptr < needed.len() && needed[*ptr] < id {
            *ptr += 1;
        }
        if *ptr < needed.len() && needed[*ptr] == id {
            ch.coords.push((*ptr as u32, lat, lon));
        }
        let Some(first) = tags.next() else { return };
        let pos = LatLon { lat, lon };
        if bbox.is_some_and(|b| !b.contains(&pos)) {
            return;
        }
        let t = Tags::collect(std::iter::once(first).chain(tags));
        if wanted(&t) {
            handle(ch, &t, pos, (id as u64) << 2, false);
        }
    }
    pub fn read_pbf(paths: &[PathBuf], bbox: Option<BBox>, log: &mut dyn FnMut(String)) -> Result<RawData> {
        let (t0, mut node_blobs, mut way_blobs, mut rel_blobs) =
            (std::time::Instant::now(), Vec::new(), Vec::new(), Vec::new());
        for path in paths {
            let (mut sorted, mut blobs) = (false, Vec::new());
            for b in BlobReader::from_path(path).with_context(|| format!("open {}", path.display()))? {
                let b = b.with_context(|| format!("read {}", path.display()))?;
                match b.get_type() {
                    osmpbf::BlobType::OsmHeader => {
                        sorted = b
                            .to_headerblock()
                            .is_ok_and(|h| h.optional_features().iter().any(|f| f == "Sort.Type_then_ID"))
                    }
                    osmpbf::BlobType::OsmData => blobs.push(b),
                    _ => {}
                }
            }
            let n = blobs.len();
            let (fw, fr) = if sorted {
                let idx: Vec<usize> = (0..n).collect();
                (
                    idx.partition_point(|&i| block_kind(&blobs[i]) < 1),
                    idx.partition_point(|&i| block_kind(&blobs[i]) < 2),
                )
            } else {
                (0, 0)
            };
            let (nr, wr, rr) =
                if sorted { (0..(fw + 1).min(n), fw..(fr + 1).min(n), fr..n) } else { (0..n, 0..n, 0..n) };
            log(format!(
                "pbf: {} {n} blobs read in {:.1}s (sorted: {sorted}, ways from blob {fw}, relations from {fr})",
                path.display(),
                t0.elapsed().as_secs_f32()
            ));
            for (i, b) in blobs.into_iter().enumerate() {
                if nr.contains(&i) {
                    node_blobs.push(b.clone());
                }
                if wr.contains(&i) {
                    way_blobs.push(b.clone());
                }
                if rr.contains(&i) {
                    rel_blobs.push(b);
                }
            }
        }
        let mut rel_chunks = scan_blobs(&rel_blobs, |ch, blk| {
            for r in blk.groups().flat_map(|g| g.relations()) {
                let t = Tags::collect(r.tags());
                if t.typ != "multipolygon" || !wanted(&t) {
                    continue;
                }
                let f = handle(ch, &t, LatLon::NONE, ((r.id() as u64) << 2) | 2, false);
                if !f.any_place() {
                    continue;
                }
                let start = ch.refs.len() as u32;
                ch.refs.extend(
                    r.members()
                        .filter(|m| m.member_type == RelMemberType::Way && m.role().map_or(true, |r| r != "inner"))
                        .take(8)
                        .map(|m| m.member_id),
                );
                f.push_pend(ch, start, ch.refs.len() as u32 - start);
            }
        });
        drop(rel_blobs);
        let mut rel_ways: Vec<i64> = rel_chunks.iter().flat_map(|c| c.refs.iter().copied()).collect();
        rel_ways.par_sort_unstable();
        rel_ways.dedup();
        let mut way_chunks = scan_blobs(&way_blobs, |ch, blk| {
            for w in blk.groups().flat_map(|g| g.ways()) {
                let refs = w.raw_refs();
                if refs.is_empty() || refs.len() > 20_000 {
                    continue;
                }
                if !rel_ways.is_empty() && rel_ways.binary_search(&w.id()).is_ok() {
                    let ids: Vec<i64> = refs.iter().scan(0i64, |id, d| (*id += d, Some(*id)).1).collect();
                    let (mut sample, n) = ([0i64; 8], ids.len().min(8));
                    for (k, s) in sample.iter_mut().enumerate().take(n) {
                        *s = ids[k * ids.len() / n];
                    }
                    ch.rel_ways.push((w.id(), sample, n as u8));
                }
                let t = Tags::collect(w.tags());
                if !wanted(&t) {
                    continue;
                }
                let f = handle(ch, &t, LatLon::NONE, ((w.id() as u64) << 2) | 1, true);
                if !f.any_place() && !f.street {
                    continue;
                }
                let start = ch.refs.len() as u32;
                ch.refs.extend(w.refs());
                let len = ch.refs.len() as u32 - start;
                f.push_pend(ch, start, len);
                if f.street {
                    let (name, idx) = (ch.data.put(t.name), ch.data.segs.len() as u32);
                    ch.data.segs.push(RawSeg { name, start: 0, len: 0 });
                    ch.pend.push(Pend { kind: PKind::Seg, idx, start, len });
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
        let mut needed: Vec<i64> =
            way_chunks.iter().chain(rel_chunks.iter()).flat_map(|c| c.refs.iter().copied()).collect();
        needed.par_sort_unstable();
        needed.dedup();
        anyhow::ensure!(needed.len() < u32::MAX as usize, "extract too large: {} referenced nodes", needed.len());
        let mut node_chunks = scan_blobs(&node_blobs, |ch, blk| {
            let (mut ptr, mut prev) = (0usize, i64::MIN);
            for g in blk.groups() {
                for n in g.dense_nodes() {
                    on_node(
                        ch,
                        &needed,
                        bbox.as_ref(),
                        &mut ptr,
                        &mut prev,
                        n.id(),
                        n.decimicro_lat(),
                        n.decimicro_lon(),
                        n.tags(),
                    );
                }
                for n in g.nodes() {
                    on_node(
                        ch,
                        &needed,
                        bbox.as_ref(),
                        &mut ptr,
                        &mut prev,
                        n.id(),
                        n.decimicro_lat(),
                        n.decimicro_lon(),
                        n.tags(),
                    );
                }
            }
        });
        drop(node_blobs);
        let (mut lat, mut lon) = (vec![i32::MIN; needed.len()], vec![i32::MIN; needed.len()]);
        for ch in &mut node_chunks {
            for &(i, la, lo) in &ch.coords {
                (lat[i as usize], lon[i as usize]) = (la, lo);
            }
            ch.coords = Vec::new();
        }
        log(format!("pbf: nodes scanned at {:.1}s ({} referenced nodes)", t0.elapsed().as_secs_f32(), needed.len()));
        way_chunks
            .par_iter_mut()
            .chain(rel_chunks.par_iter_mut())
            .for_each(|ch| resolve_chunk(ch, &needed, &lat, &lon));
        drop((needed, lat, lon));
        let mut out = RawData::default();
        for ch in node_chunks.into_iter().chain(way_chunks).chain(rel_chunks) {
            out.absorb(ch.data, bbox.as_ref());
        }
        if paths.len() > 1 {
            let mut seen = rustc_hash::FxHashSet::default();
            out.pois.retain(|p| p.code == 0 || seen.insert(p.code));
        }
        log(format!(
            "pbf: {} address points, {} places ({} more found by kind only), {} street segments ({} points) in {:.1}s",
            out.addrs.len(),
            out.pois.len(),
            out.extra.len(),
            out.segs.len(),
            out.seg_pts.len(),
            t0.elapsed().as_secs_f32()
        ));
        Ok(out)
    }
}

pub(crate) mod official {
    use super::cats::{CLASS_NATURE as N, CLASS_PLACE_MAJOR, CLASS_PLACE_MINOR as M, CLASS_POI as P};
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
    crate::consts! { NS_NAMES: u64 = 1 << 58, NS_POSTCODE: u64 = 2 << 58, NS_LOCALITY: u64 = 3 << 58, CABLEWAY_STATION: &str = "Uebrige Bahnen", STOP_SAME_M: f32 = 150.0 }
    pub struct Official {
        pub(crate) strs: Vec<Box<str>>,
        ids: FxHashMap<Box<str>, u32>,
        pub(crate) addrs: Vec<OffAddr>,
        pub(crate) localities: Vec<OffLocality>,
        pub(crate) names: Vec<OffName>,
        pub(crate) sources: Vec<&'static str>,
    }
    impl Default for Official {
        fn default() -> Official {
            let mut o = Official {
                strs: Vec::new(),
                ids: FxHashMap::default(),
                addrs: Vec::new(),
                localities: Vec::new(),
                names: Vec::new(),
                sources: Vec::new(),
            };
            o.put("");
            o
        }
    }
    #[derive(Clone, Copy, Debug)]
    pub(crate) struct OffAddr {
        pub street: u32,
        pub hn: u32,
        pub pc: u32,
        pub loc: u32,
        pub com: u32,
        pub canton: u32,
        pub pos: LatLon,
    }
    #[derive(Clone, Copy, Debug)]
    pub(crate) struct OffLocality {
        pub name: u32,
        pub pc: u32,
        pub extra: u32,
        pub com: u32,
        pub canton: u32,
        pub pos: LatLon,
        pub share: f32,
    }
    #[derive(Clone, Copy, Debug)]
    pub(crate) struct OffName {
        pub name: u32,
        pub alt: u32,
        pub kind: u8,
        pub pop: u8,
        pub pos: LatLon,
        pub uuid: u64,
    }
    pub(crate) struct NameKind {
        pub objektart: &'static str,
        pub file: u8,
        pub label: &'static str,
        pub class: u8,
        pub score: f32,
        pub same_m: f32,
    }
    macro_rules! nk {
        ($($o:expr, $f:literal, $l:literal, $c:ident, $s:literal, $m:literal);* $(;)?) => {
            &[$(NameKind { objektart: $o, file: $f, label: $l, class: $c, score: $s as f32, same_m: $m as f32 }),*]
        };
    }
    pub(crate) const NAME_KINDS: &[NameKind] = nk![
        "Ort", b'P', "Hamlet", M, 24, 3000; "Ortsteil", b'P', "Hamlet", M, 22, 2000; "Quartier", b'P', "Quarter", M, 24, 2000;
        "Quartierteil", b'P', "Neighbourhood", M, 20, 1500; "Lokalname swisstopo", b'P', "Locality", M, 14, 1500; "Hauptgipfel", b'P', "Peak", N, 28, 1500;
        "Alpiner Gipfel", b'P', "Peak", N, 24, 1500; "Gipfel", b'P', "Peak", N, 20, 1500; "Haupthuegel", b'P', "Peak", N, 20, 1500;
        "Huegel", b'P', "Peak", N, 16, 1500; "Felskopf", b'P', "Peak", N, 14, 1000; "Pass", b'P', "Mountain pass", N, 22, 1500;
        "Strassenpass", b'P', "Mountain pass", N, 28, 2000; "Grotte, Hoehle", b'P', "Cave", N, 18, 1000; "Wasserfall", b'P', "Waterfall", N, 20, 1000;
        "Aussichtspunkt", b'P', "Viewpoint", P, 18, 1000; "Erratischer Block", b'P', "Boulder", N, 12, 500; "Denkmal", b'P', "Monument", P, 16, 500;
        "Kapelle", b'P', "Church", P, 14, 500; "Sakrales Gebaeude", b'P', "Church", P, 16, 500; "Turm", b'P', "Tower", P, 16, 500;
        "Gebaeude", b'P', "Building", P, 14, 500; "See", b'A', "Lake", N, 28, 5000; "Seeteil", b'A', "Bay", N, 16, 3000;
        "Seeinsel", b'A', "Island", N, 18, 2000; "Gletscher", b'A', "Glacier", N, 24, 5000; "Haupttal", b'A', "Valley", N, 26, 10000;
        "Tal", b'A', "Valley", N, 16, 5000; "Grat", b'A', "Ridge", N, 12, 3000; "Huegelzug", b'A', "Ridge", N, 14, 3000;
        "Massiv", b'A', "Massif", N, 22, 10000; "Gebiet", b'A', "Area", N, 14, 5000; "Landschaftsname", b'A', "Region", N, 24, 20000;
        "Grossregion", b'A', "Region", N, 26, 30000; "Schul- und Hochschulareal", b'A', "School", P, 14, 500; "Historisches Areal", b'A', "Historic site", P, 18, 1000;
        "Klosterareal", b'A', "Monastery", P, 18, 1000; "Oeffentliches Parkareal", b'A', "Park", P, 14, 1000; "Friedhof", b'A', "Cemetery", P, 12, 1000;
        "Schwimmbadareal", b'A', "Swimming pool", P, 14, 1000; "Campingplatzareal", b'A', "Campsite", P, 14, 1000; "Spitalareal", b'A', "Hospital", P, 18, 1000;
        "Golfplatzareal", b'A', "Golf course", P, 14, 1500; "Zooareal", b'A', "Zoo", P, 18, 1500; "Freizeitanlagenareal", b'A', "Sports centre", P, 12, 1000;
        "Sportplatzareal", b'A', "Sports pitch", P, 12, 1000; "Messeareal", b'A', "Exhibition centre", P, 16, 1000; "Flughafenareal", b'A', "Airport", P, 24, 3000;
        "Flugplatzareal", b'A', "Airport", P, 16, 3000; "Staumauer", b'A', "Dam", P, 18, 1500; "Staudamm", b'A', "Dam", P, 16, 1500;
        "Fliessgewaesser", b'L', "River", N, 20, 20000; "Rodelbahn", b'L', "Toboggan run", P, 12, 1000; "Skisprungschanze", b'L', "Ski jump", P, 12, 1000;
        CABLEWAY_STATION, b'P', "Cable car station", P, 18, 300
    ];
    const CANTONS: &str =
        "AG=Aargau Argovie Argovia,AI=Appenzell Innerrhoden,AR=Appenzell Ausserrhoden,BE=Bern Berne Berna,\
        BL=Basel-Landschaft Baselland Bâle-Campagne,BS=Basel-Stadt Bâle-Ville,FR=Freiburg Fribourg Friburgo,\
        GE=Genf Genève Ginevra,GL=Glarus Glaris Glarona,GR=Graubünden Grisons Grigioni Grischun,JU=Jura,\
        LU=Luzern Lucerne Lucerna,NE=Neuenburg Neuchâtel,NW=Nidwalden Nidwald,OW=Obwalden Obwald,\
        SG=St. Gallen Saint-Gall San Gallo,SH=Schaffhausen Schaffhouse Sciaffusa,SO=Solothurn Soleure Soletta,\
        SZ=Schwyz Schwytz Svitto,TG=Thurgau Thurgovie Turgovia,TI=Tessin Ticino,UR=Uri,VD=Waadt Vaud,\
        VS=Wallis Valais Vallese,ZG=Zug Zoug Zugo,ZH=Zürich Zurich Zurigo";
    pub(crate) fn canton_names(code: &str) -> &'static str {
        CANTONS
            .split(',')
            .find_map(|e| e.split_once('=').filter(|(k, _)| k.eq_ignore_ascii_case(code)).map(|(_, v)| v))
            .unwrap_or("")
    }
    fn official_code(ns: u64, payload: u64) -> u64 {
        ((ns | (payload & ((1 << 58) - 1))) << 2) | 3
    }
    fn hash64(s: &str) -> u64 {
        let mut h = FxHasher::default();
        s.hash(&mut h);
        h.finish()
    }
    fn parse_pos(ex: &str, ny: &str, allow_wgs: bool) -> Option<LatLon> {
        let (x, y) = (ex.trim().parse::<f64>().ok()?, ny.trim().parse::<f64>().ok()?);
        if allow_wgs && x <= 1000.0 {
            return Some(LatLon::from_deg(y, x));
        }
        (LV95_E.contains(&x) && LV95_N.contains(&y)).then(|| lv95_to_wgs84(x, y))
    }

    impl Official {
        fn put(&mut self, s: &str) -> u32 {
            let s = s.trim();
            if let Some(&i) = self.ids.get(s) {
                return i;
            }
            let i = self.strs.len() as u32;
            let b: Box<str> =
                s.chars().take(160).map(|c| if c.is_control() { ' ' } else { c }).collect::<String>().into();
            self.ids.insert(s.into(), i);
            self.strs.push(b);
            i
        }
        #[inline]
        pub(crate) fn s(&self, i: u32) -> &str {
            &self.strs[i as usize]
        }
        #[allow(clippy::too_many_arguments)]
        pub fn add_address(
            &mut self,
            street: &str,
            number: &str,
            postcode: &str,
            locality: &str,
            municipality: &str,
            canton: &str,
            pos: LatLon,
        ) {
            if street.trim().is_empty() || number.trim().is_empty() || pos.is_none() {
                return;
            }
            let a = OffAddr {
                street: self.put(street),
                hn: self.put(number),
                pc: self.put(postcode),
                loc: self.put(locality),
                com: self.put(municipality),
                canton: self.put(canton),
                pos,
            };
            self.addrs.push(a);
        }
        pub fn register_loaded(&mut self) {
            if !self.sources.contains(&"register") {
                self.sources.push("register");
            }
        }
        pub fn sources(&self) -> &[&'static str] {
            &self.sources
        }
        pub fn address_count(&self) -> usize {
            self.addrs.len()
        }
        pub fn read_localities(&mut self, zip_path: &Path) -> Result<usize> {
            let csv = read_zip_csvs(zip_path, |n| n.to_ascii_lowercase().ends_with(".csv"))?;
            let Some((_, body)) = csv.first() else { bail!("{}: no .csv in it", zip_path.display()) };
            let (head, lines) = split_header(body);
            let col = |c: &str| {
                head.iter()
                    .position(|x| x.trim() == c)
                    .with_context(|| format!("{}: no column {c}", zip_path.display()))
            };
            let (name, pc, extra, com, canton, share, e, n) = (
                col("Ortschaftsname")?,
                col("PLZ4")?,
                col("Zusatzziffer")?,
                col("Gemeindename")?,
                col("Kantonskürzel")?,
                col("Adressenanteil")?,
                col("E")?,
                col("N")?,
            );
            let (mut r, before) = (Vec::new(), self.localities.len());
            for line in lines {
                split_csv(line, b';', &mut r);
                if r.len() != head.len() {
                    continue;
                }
                let Some(pos) = parse_pos(&r[e], &r[n], true) else { continue };
                let pcs = r[pc].trim();
                if pcs.len() != 4 || !pcs.bytes().all(|b| b.is_ascii_digit()) || r[name].trim().is_empty() {
                    continue;
                }
                let share = r[share].trim().trim_end_matches('%').trim().parse::<f32>().unwrap_or(0.0);
                let l = OffLocality {
                    name: self.put(&r[name]),
                    pc: self.put(pcs),
                    extra: self.put(r[extra].trim()),
                    com: self.put(&r[com]),
                    canton: self.put(&r[canton]),
                    pos,
                    share,
                };
                self.localities.push(l);
            }
            let added = self.localities.len() - before;
            if added < MIN_LOCALITIES {
                self.localities.truncate(before);
                bail!("{}: only {added} localities; the file looks cut short or broken", zip_path.display());
            }
            self.sources.push("localities");
            Ok(added)
        }
        pub fn read_names(&mut self, zip_path: &Path, bbox: Option<&BBox>) -> Result<usize> {
            let files = read_zip_csvs(
                zip_path,
                |n| matches!(n.to_ascii_uppercase(), u if u.ends_with("_PKT.CSV") || u.ends_with("_LIN.CSV") || u.ends_with("_PLY.CSV")),
            )?;
            let kinds: FxHashMap<(&str, u8), u8> =
                NAME_KINDS.iter().enumerate().map(|(i, k)| ((k.objektart, k.file), i as u8)).collect();
            let (mut by_uuid, mut alts, mut taken, mut r): (
                FxHashMap<u64, usize>,
                Vec<Vec<String>>,
                usize,
                Vec<String>,
            ) = Default::default();
            for (fname, body) in &files {
                let file = match fname.to_ascii_uppercase() {
                    n if n.ends_with("_PKT.CSV") => b'P',
                    n if n.ends_with("_LIN.CSV") => b'L',
                    _ => b'A',
                };
                let (head, lines) = split_header(body);
                let col = |c: &str| {
                    head.iter()
                        .position(|x| x.trim() == c)
                        .with_context(|| format!("{}: {fname}: no column {c}", zip_path.display()))
                };
                let (uuid, name, art, e, n) = (col("UUID")?, col("NAME")?, col("OBJEKTART")?, col("E")?, col("N")?);
                let pop = head.iter().position(|x| x.trim() == "EINWOHNERKATEGORIE");
                for line in lines {
                    split_csv(line, b';', &mut r);
                    if r.len() != head.len() {
                        continue;
                    }
                    let Some(&kind) = kinds.get(&(r[art].as_str(), file)) else { continue };
                    let nm = r[name].trim();
                    if nm.is_empty()
                        || (NAME_KINDS[kind as usize].objektart == "Gebaeude" && nm.bytes().any(|b| b.is_ascii_digit()))
                    {
                        continue;
                    }
                    let Some(pos) = parse_pos(&r[e], &r[n], false).filter(|p| bbox.is_none_or(|b| b.contains(p)))
                    else {
                        continue;
                    };
                    taken += 1;
                    let id = hash64(&r[uuid]) ^ (kind as u64);
                    if let Some(&i) = by_uuid.get(&id) {
                        if !alts[i].iter().any(|a| a == nm) && self.s(self.names[i].name) != nm {
                            alts[i].push(nm.into());
                        }
                    } else {
                        let pop = pop.map_or(0, |c| match r[c].trim() {
                            "< 20" => 1,
                            "20 bis 49" => 2,
                            "50 bis 99" => 3,
                            "100 bis 999" => 4,
                            "1'000 bis 1'999" => 5,
                            "2'000 bis 9'999" => 6,
                            "10'000 bis 49'999" => 7,
                            "50'000 bis 100'000" | "> 100'000" => 8,
                            _ => 0,
                        });
                        by_uuid.insert(id, self.names.len());
                        alts.push(Vec::new());
                        let name = self.put(nm);
                        self.names.push(OffName { name, alt: 0, kind, pop, pos, uuid: id });
                    }
                }
            }
            if taken < MIN_NAMES {
                bail!(
                    "{}: only {taken} names of the kinds searched for; the file looks cut short or broken",
                    zip_path.display()
                );
            }
            for (i, a) in alts.iter().enumerate() {
                if !a.is_empty() {
                    self.names[i].alt = self.put(&a.join(" "));
                }
            }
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
            if e.is_dir() || !want(&name) {
                continue;
            }
            let mut s = String::with_capacity(e.size() as usize);
            BufReader::new(&mut e).read_to_string(&mut s).with_context(|| format!("{}: {name}", zip_path.display()))?;
            out.push((name, s));
        }
        Ok(out)
    }
    pub(crate) fn match_key(name: &str) -> String {
        let mut t = text::tokens(name);
        if t.len() >= 2 && t.last().is_some_and(|w| w.len() == 2 && !canton_names(w).is_empty()) {
            t.pop();
        }
        t.join(" ")
    }
    #[derive(Default, Debug)]
    pub struct PlaceStats {
        pub postcodes: usize,
        pub localities: usize,
        pub localities_known: usize,
        pub names: usize,
        pub names_known: usize,
    }
    fn dedup_best<K: Eq + Hash>(
        items: &[OffLocality],
        key: impl Fn(&OffLocality) -> Option<K>,
        better: impl Fn(&OffLocality, &OffLocality) -> bool,
    ) -> Vec<usize> {
        let mut best: FxHashMap<K, usize> = FxHashMap::default();
        for (i, l) in items.iter().enumerate() {
            let Some(k) = key(l) else { continue };
            let e = best.entry(k).or_insert(i);
            if better(l, &items[*e]) {
                *e = i;
            }
        }
        let mut out: Vec<usize> = best.into_values().collect();
        out.sort_unstable();
        out
    }
    pub(crate) fn add_places(raw: &mut RawData, off: &Official, stops: &[LatLon]) -> PlaceStats {
        let (mut st, mut wanted) = (PlaceStats::default(), FxHashMap::<String, Vec<(LatLon, u8)>>::default());
        for l in &off.localities {
            wanted.entry(match_key(off.s(l.name))).or_default();
        }
        for n in &off.names {
            wanted.entry(match_key(off.s(n.name))).or_default();
        }
        for p in raw.pois.iter().filter(|p| !p.pos.is_none() && p.name.len > 0) {
            if let Some(v) = wanted.get_mut(&match_key(raw.s(p.name))) {
                v.push((p.pos, p.class));
            }
        }
        let known = |key: &str, pos: LatLon, m: f32, places_only: bool| {
            wanted.get(key).is_some_and(|v| {
                v.iter().any(|(q, c)| (!places_only || *c == CLASS_PLACE_MAJOR || *c == M) && q.dist_m(&pos) < m)
            })
        };
        for i in dedup_best(
            &off.localities,
            |l| Some((l.pc, l.name)),
            |a, b| a.share > b.share || (a.share == b.share && off.s(a.extra) < off.s(b.extra)),
        ) {
            let l = &off.localities[i];
            let (pc, name) = (off.s(l.pc), off.s(l.name));
            let code = official_code(NS_POSTCODE, pc.parse::<u64>().unwrap_or(0) * 100_000 + (hash64(name) % 100_000));
            raw.add_poi(pc, "", "Postcode", 40, P, pc, name, l.pos, code);
            raw.add_poi_info(&crate::PoiInfo::default(), "plz postleitzahl npa cap postcode zip");
            st.postcodes += 1;
        }
        let mut added: FxHashMap<String, Vec<LatLon>> = FxHashMap::default();
        for i in dedup_best(
            &off.localities,
            |l| (!off.s(l.name).bytes().any(|b| b.is_ascii_digit())).then(|| (off.s(l.name), l.canton)),
            |a, b| a.share > b.share,
        ) {
            let l = &off.localities[i];
            let (name, key) = (off.s(l.name), match_key(off.s(l.name)));
            if known(&key, l.pos, 5000.0, true) {
                st.localities_known += 1;
            } else {
                raw.add_poi(
                    name,
                    "",
                    "Village",
                    38,
                    M,
                    off.s(l.pc),
                    name,
                    l.pos,
                    official_code(NS_LOCALITY, hash64(name) ^ l.canton as u64),
                );
                added.entry(key).or_default().push(l.pos);
                st.localities += 1;
            }
        }
        for n in &off.names {
            let (kind, name) = (&NAME_KINDS[n.kind as usize], off.s(n.name));
            let key = match_key(name);
            let a_stop = kind.objektart == CABLEWAY_STATION && stops.iter().any(|s| s.dist_m(&n.pos) < STOP_SAME_M);
            if a_stop
                || known(&key, n.pos, kind.same_m, false)
                || added.get(&key).is_some_and(|v| v.iter().any(|q| q.dist_m(&n.pos) < kind.same_m))
            {
                st.names_known += 1;
            } else {
                let score =
                    kind.score + if kind.objektart == "Ort" { 2.0 * n.pop.saturating_sub(1) as f32 } else { 0.0 };
                raw.add_poi(
                    name,
                    off.s(n.alt),
                    kind.label,
                    score.round() as u8,
                    kind.class,
                    "",
                    "",
                    n.pos,
                    official_code(NS_NAMES, n.uuid),
                );
                st.names += 1;
            }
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
            for (i, (name, pos)) in [
                ("Mörlialp (Talstation)", LatLon::from_deg(46.82545, 8.10920)),
                ("Monte Lema", LatLon::from_deg(46.0200, 8.8500)),
            ]
            .into_iter()
            .enumerate()
            {
                let name = off.put(name);
                off.names.push(OffName { name, alt: 0, kind, pop: 0, pos, uuid: i as u64 });
            }
            let mut raw = RawData::default();
            let st =
                add_places(&mut raw, &off, &[LatLon::from_deg(46.0203, 8.8502), LatLon::from_deg(46.8290, 8.1130)]);
            assert_eq!((st.names, st.names_known, raw.s(raw.pois[0].name)), (1, 1, "Mörlialp (Talstation)"));
            assert_eq!(
                ["Wil SG", "Brienz BE", "Biel/Bienne", "Bern"].map(match_key),
                ["wil", "brienz", "biel bienne", "bern"]
            );
        }
    }
}
