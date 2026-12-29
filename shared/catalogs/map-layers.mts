// Map-places layer groups, icon glyphs, category classification, and search aliases.
export type MapColorName = 'navy' | 'rose' | 'sun' | 'tang';
export type MapGroupKey =
  | 'events'
  | 'toilets'
  | 'water'
  | 'health'
  | 'help'
  | 'food'
  | 'shops'
  | 'money'
  | 'rest'
  | 'access'
  | 'transit'
  | 'mobility'
  | 'kids'
  | 'learn'
  | 'sport'
  | 'culture'
  | 'stay'
  | 'faith'
  | 'recycling'
  | 'business';
interface MapGroup {
  key: MapGroupKey;
  label: string;
  color: MapColorName;
  glyph: string;
  note?: string;
}
export type PlaceRank = 1 | 2 | 3 | 4 | 5;
export type PlaceClass = [group: MapGroupKey, glyph: string, rank: PlaceRank, label: string];
const COLORS = {
  navy: { fill: '#344D77', ink: '#FFFFFF', css: 'var(--navy)' },
  rose: { fill: '#C55A82', ink: '#FFFFFF', css: 'var(--rose)' },
  sun: { fill: '#FFD34B', ink: '#344D77', css: 'var(--sun)' },
  tang: { fill: '#FF7241', ink: '#FFFFFF', css: 'var(--tang)' },
};
const GLYPHS: Record<string, string> = {
  calendar: 'M6.5 5h11a3 3 0 0 1 3 3v9.5a3 3 0 0 1-3 3h-11a3 3 0 0 1-3-3V8a3 3 0 0 1 3-3zM3.5 10h17M8 3v4M16 3v4',
  cross: 'M12 5v14M5 12h14',
  wc: 'M2.5 8l2.2 8 2.3-5.5 2.3 5.5 2.2-8M20.5 8.8A4 4 0 1 0 20.5 15.2',
  drop: 'M12 3.5s-6 6.6-6 11a6 6 0 0 0 12 0c0-4.4-6-11-6-11z',
  hospital: 'M7 5v14M17 5v14M7 12h10',
  sign: 'M12 3v18M6 5h11l2.5 2.5L17 10H6z',
  bolt: 'M13 3L5 13.5h6L10 21l8-10.5h-6z',
  aed: 'M12 20s-7.5-4.6-7.5-10.2A4.2 4.2 0 0 1 12 7.3a4.2 4.2 0 0 1 7.5 2.5C19.5 15.4 12 20 12 20zM12.8 9.5l-2.3 3.2h3l-2.3 3.3',
  tooth:
    'M7.5 4.5c-2.5 0-3.5 2.2-3 4.5.6 2.6 1.5 4 1.9 7 .3 2.3 1.1 3.5 2 3.5 1.4 0 1.3-4.5 3.6-4.5s2.2 4.5 3.6 4.5c.9 0 1.7-1.2 2-3.5.4-3 1.3-4.4 1.9-7 .5-2.3-.5-4.5-3-4.5-1.9 0-2.6 1.1-4.5 1.1S9.4 4.5 7.5 4.5z',
  phone:
    'M5 4h3.5l1.5 4.5-2.2 1.3a11 11 0 0 0 6.4 6.4l1.3-2.2L20 15.5V19a1.5 1.5 0 0 1-1.6 1.5A16 16 0 0 1 3.5 5.6 1.5 1.5 0 0 1 5 4z',
  shield: 'M12 3l7 3v5c0 4.5-3 8.2-7 10-4-1.8-7-5.5-7-10V6z',
  info: 'M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18zM12 11v5.5M12 7.5h.01',
  people:
    'M9 11a3.2 3.2 0 1 0 0-6.4 3.2 3.2 0 0 0 0 6.4zM3 20a6 6 0 0 1 12 0M16 11a3 3 0 1 0 0-6M18.5 20a6 6 0 0 0-3-5.2',
  heart: 'M12 20s-7.5-4.6-7.5-10.2A4.2 4.2 0 0 1 12 7.3a4.2 4.2 0 0 1 7.5 2.5C19.5 15.4 12 20 12 20z',
  mail: 'M3.5 6.5h17v11h-17zM3.5 7l8.5 6.5L20.5 7',
  building: 'M3 20h18M5 20V10M9.5 20V10M14.5 20V10M19 20V10M3 10h18L12 4z',
  briefcase: 'M4 8h16v11H4zM9 8V5.5h6V8M4 13h16',
  book: 'M3 6h6a3 3 0 0 1 3 3v11a2.5 2.5 0 0 0-2.5-2.5H3zM21 6h-6a3 3 0 0 0-3 3v11a2.5 2.5 0 0 1 2.5-2.5H21z',
  glass: 'M6 4h12l-6 8zM12 12v8M8 20h8',
  wifi: 'M4.5 9.5a10.5 10.5 0 0 1 15 0M7.5 12.6a6.3 6.3 0 0 1 9 0M10.4 15.6a2.3 2.3 0 0 1 3.2 0M12 19h.01',
  brush: 'M4 16l-1 5 5-1L20 8l-4-4zM13 7l4 4',
  plug: 'M9 3v5M15 3v5M6 8h12v3a6 6 0 0 1-12 0zM12 17v4',
  lock: 'M6 11h12v9H6zM8.5 11V8a3.5 3.5 0 0 1 7 0v3',
  fork: 'M7 3v7a2 2 0 0 0 4 0V3M9 10v11M16 21V3c-2 1.5-3 4-3 7h3',
  icecream: 'M7.5 10a4.5 4.5 0 0 1 9 0zM7.5 10L12 21l4.5-11',
  cup: 'M4 9h12v5a5 5 0 0 1-5 5H9a5 5 0 0 1-5-5zM16 10.5h1.5a2.5 2.5 0 0 1 0 5H16M8 3.5V6M12 3.5V6',
  bag: 'M5 8h14l-1 12.5H6zM9 8V6.5a3 3 0 0 1 6 0V8',
  cart: 'M3 4h2.5l2.2 10.5h10.6L20 7.5H6.5M9.5 19.5h.01M17 19.5h.01',
  bench: 'M4 9h16M3 13h18M6 13v6M18 13v6M6 9v4M18 9v4',
  stall: 'M3 9l2-5h14l2 5zM3 9a3 3 0 0 0 6 0 3 3 0 0 0 6 0 3 3 0 0 0 6 0M5 12v8h14v-8',
  shelter: 'M3 10l9-6 9 6M6 8V20M18 8V20M9 15h6',
  cash: 'M3 7h18v10H3zM9.5 12a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0M6.5 12h.01M17.5 12h.01',
  tree: 'M12 3l6 8h-3.5l4 5.5h-13l4-5.5H6zM12 16.5V21',
  wheelchair: 'M8.4 4.5a1.6 1.6 0 1 0 3.2 0a1.6 1.6 0 1 0-3.2 0M10 8v6h5.5l2.5 5M10 10.8h4.5M7.3 12.2a5 5 0 1 0 5.9 7',
  elevator: 'M5 3.5h14v17H5zM9 9l3-3 3 3M9 15l3 3 3-3',
  tactile: 'M4 4h16v16H4zM9 9h.01M15 9h.01M9 15h.01M15 15h.01',
  sound: 'M4 9.5h3.5L12 5.5v13l-4.5-4H4zM15.5 9a4 4 0 0 1 0 6M18 6.5a7.5 7.5 0 0 1 0 11',
  ticket: 'M4 7h16v3.2a1.8 1.8 0 0 0 0 3.6V17H4v-3.2a1.8 1.8 0 0 0 0-3.6zM14.5 7v10',
  bus: 'M6.5 4h11A2.5 2.5 0 0 1 20 6.5v9a2.5 2.5 0 0 1-2.5 2.5h-11A2.5 2.5 0 0 1 4 15.5v-9A2.5 2.5 0 0 1 6.5 4zM4 11h16M7.5 18v2.5M16.5 18v2.5',
  train: 'M8 3h8a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H8a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3zM5 10h14M8.5 21l2-4M15.5 21l-2-4',
  bike: 'M2 16.5a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M15 16.5a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M5.5 16.5L9 9h6.5l3 7.5M12 16.5L9 9M7.5 6h3M15.5 9l-1-3h2',
  wrench: 'M14.5 4a5 5 0 0 0-4.6 6.9L4 16.8 7.2 20l5.9-5.9A5 5 0 0 0 20 9.5l-3 3-3.5-1-1-3.5 3-3c-.3 0-.6-.1-1-.1z',
  car: 'M5 16v-4l2-5h10l2 5v4zM3.5 16h17M7.5 16v2.5M16.5 16v2.5M7.5 12.5h.01M16.5 12.5h.01',
  parking:
    'M5 3.5h14a1.5 1.5 0 0 1 1.5 1.5v14a1.5 1.5 0 0 1-1.5 1.5H5A1.5 1.5 0 0 1 3.5 19V5A1.5 1.5 0 0 1 5 3.5zM9.5 17V7h3.5a3 3 0 0 1 0 6H9.5',
  swing: 'M3 20L7 4h10l4 16M9.5 4v9M14.5 4v9M8 13h3M13 13h3',
  child: 'M9.5 6a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0M7 11l5-1.5 5 1.5M12 9.5V15M9 21l3-6 3 6',
  school: 'M2.5 9.5L12 5l9.5 4.5L12 14zM6.5 11.5V16c3 2.5 8 2.5 11 0v-4.5M21.5 9.5v5',
  ball: 'M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18zM12 8l3.8 2.8-1.5 4.5H9.7L8.2 10.8z',
  star: 'M12 3.5l2.6 5.3 5.9.9-4.3 4.1 1 5.8L12 16.9l-5.2 2.7 1-5.8L3.5 9.7l5.9-.9z',
  swim: 'M3 17c1.5 1.2 3 1.2 4.5 0s3-1.2 4.5 0 3 1.2 4.5 0 3-1.2 4.5 0M8 14V5.5a2 2 0 0 1 4 0M16 14V5.5a2 2 0 0 0-2-2M8 8.5h8M8 11.5h8',
  bed: 'M3 19V6M3 14h18v5M21 14v-1.5A2.5 2.5 0 0 0 18.5 10H11v4M5.2 11.5a1.8 1.8 0 1 0 3.6 0a1.8 1.8 0 1 0-3.6 0',
  worship: 'M12 3l5 5v13M12 3L7 8v13M4 21h16M10.5 21v-4a1.5 1.5 0 0 1 3 0v4M12 11h.01',
  bin: 'M5 7h14M9 7V4.5h6V7M6.5 7l1 13.5h9l1-13.5M10 11v6M14 11v6',
};
const GROUPS: MapGroup[] = (
  [
    ['events', 'Community events', 'rose', 'calendar', 'Filtered by “Events for you” below'],
    ['toilets', 'Toilets', 'navy', 'wc'],
    ['water', 'Drinking water', 'navy', 'drop', 'Fountains, taps and showers'],
    ['health', 'Health & emergency', 'tang', 'cross', 'Pharmacies, doctors, hospitals, defibrillators'],
    ['help', 'Help & public services', 'navy', 'info', 'Social services, libraries, Wi-Fi, post, offices'],
    ['food', 'Food & drink', 'tang', 'fork', 'Restaurants, cafés, food sharing'],
    ['shops', 'Shops & markets', 'rose', 'bag'],
    ['money', 'Money', 'sun', 'cash', 'Cash machines, banks, money transfer'],
    ['rest', 'Benches & shelter', 'sun', 'bench'],
    ['access', 'Accessibility', 'navy', 'wheelchair', 'Lifts, disabled parking, tactile paving, sound signals'],
    ['transit', 'Tickets & stops', 'navy', 'ticket'],
    ['mobility', 'Bikes, cars & taxis', 'rose', 'bike', 'Bike share, parking, repair, car sharing, charging'],
    ['kids', 'Kids & families', 'sun', 'swing', 'Playgrounds, daycare, kindergartens'],
    ['learn', 'Schools & learning', 'navy', 'school'],
    ['sport', 'Sport & parks', 'sun', 'ball'],
    ['culture', 'Sights & culture', 'rose', 'star', 'Museums, theatres, public art'],
    ['stay', 'Places to stay', 'rose', 'bed'],
    ['faith', 'Places of worship', 'navy', 'worship'],
    ['recycling', 'Recycling', 'tang', 'bin'],
    ['business', 'Other businesses', 'navy', 'briefcase'],
  ] as [MapGroupKey, string, MapColorName, string, string?][]
).map(([key, label, color, glyph, note]) => (note ? { key, label, color, glyph, note } : { key, label, color, glyph }));
const CATS: Record<string, PlaceClass> = Object.fromEntries(
  (
    [
      [
        'toilets',
        'wc',
        'toilets=2:Public toilet|toilets_nette=3:Public toilet (Nette Toilette)|toilets_customers=4:Customer toilet',
      ],
      ['water', 'drop', 'drinking_water=3:Drinking water|water_point=3:Water point|shower=4:Shower'],
      ['health', 'cross', 'pharmacy=2:Pharmacy|clinic=2:Clinic|doctors=3:Doctor|doctor=3:Doctor|veterinary=4:Vet'],
      ['health', 'hospital', 'hospital=1:Hospital'],
      ['health', 'tooth', 'dentist=4:Dentist'],
      ['health', 'aed', 'aed=4:Defibrillator (AED)'],
      ['health', 'phone', 'emergency_phone=4:Emergency phone'],
      ['health', 'heart', 'blood_donation=3:Blood donation'],
      ['help', 'shield', 'police=2:Police'],
      ['help', 'book', 'library=2:Library|public_bookcase=4:Public bookcase'],
      ['help', 'wifi', 'wifi=3:Free Wi-Fi|internet_cafe=3:Internet café'],
      [
        'help',
        'people',
        'community_centre=2:Community centre|social_facility=3:Social services|social_centre=3:Social centre|ngo=4:NGO|' +
          'child_protection=3:Child and family protection|youth_services=3:Youth services|elderly_care=4:Elderly care',
      ],
      ['help', 'info', 'tourist_info=1:Tourist information|tourist_information=1:Tourist information'],
      ['help', 'briefcase', 'employment_agency=3:Job centre'],
      ['help', 'heart', 'charity=4:Charity|give_box=4:Give box'],
      [
        'help',
        'building',
        'townhall=2:Town hall|embassy=4:Embassy|government=3:Government office|city_office=3:City office|' +
          'cantonal_office=4:Cantonal office|federal_office=4:Federal office|courthouse=4:Courthouse|polling_station=4:Polling station|fire_station=4:Fire station',
      ],
      ['help', 'mail', 'post_office=2:Post office|post_box=5:Post box'],
      ['help', 'plug', 'phone_charging=3:Phone charging'],
      ['help', 'phone', 'telephone=5:Public phone'],
      ['help', 'lock', 'lockers=4:Lockers'],
      ['food', 'heart', 'food_sharing=2:Food sharing'],
      ['rest', 'bench', 'bench=5:Bench'],
      ['rest', 'shelter', 'shelter=5:Shelter|waiting_room=4:Waiting room'],
      [
        'money',
        'cash',
        'atm=3:Cash machine (ATM)|bank=3:Bank|bureau_de_change=3:Currency exchange|money_transfer=3:Money transfer',
      ],
      ['shops', 'cart', 'supermarket=2:Supermarket|convenience=3:Convenience store|grocery=3:Grocery'],
      ['shops', 'stall', 'marketplace=3:Market|market=3:Market|info_stand_kiosk=5:Info stand / kiosk'],
      ['faith', 'worship', 'place_of_worship=3:Place of worship|cemetery=3:Cemetery|crematorium=4:Crematorium'],
      ['kids', 'swing', 'playground=3:Playground'],
      [
        'kids',
        'child',
        'baby_changing=4:Baby changing|kindergarten=4:Kindergarten|childcare=4:Daycare|children_services=3:Children’s services',
      ],
      [
        'learn',
        'school',
        'school=3:School|secondary_school=3:Secondary school|vocational_school=3:Vocational school|' +
          'university=2:University|college=3:College|language_school=3:Language school',
      ],
      [
        'mobility',
        'bike',
        'bicycle_parking=5:Bike parking|bicycle_rental=4:Bike rental|bike_share=4:Bike share (Velospot)|bicycle_station=3:Bike station',
      ],
      [
        'mobility',
        'wrench',
        'bicycle_repair_station=5:Bike repair station|bicycle_pump=5:Bike pump|bicycle_tube_vending=5:Bike tube vending machine',
      ],
      ['mobility', 'car', 'car_sharing=5:Car sharing|car_rental=4:Car rental|taxi=4:Taxi rank|fuel=4:Petrol station'],
      ['mobility', 'parking', 'parking=4:Parking|parking_garage=3:Car park'],
      ['mobility', 'bolt', 'ev_charging=5:EV charging|charging_station=5:EV charging|ev_parking=5:EV parking'],
      ['transit', 'bus', 'transit_stop=5:Bus or tram stop'],
      ['transit', 'ticket', 'ticket_machine=5:Ticket machine|ticket_validator=5:Ticket validator'],
      ['transit', 'train', 'railway_station=1:Railway station'],
      ['transit', 'sign', 'platform_sector_sign=5:Platform sector sign|station_inventory=5:Station facilities'],
      ['access', 'elevator', 'elevator=4:Lift'],
      [
        'recycling',
        'bin',
        'recycling=5:Recycling|recycling_mobile=5:Mobile recycling point|recycling_centre=3:Recycling centre',
      ],
      ['access', 'wheelchair', 'disabled_parking=5:Disabled parking|disability_services=3:Disability services'],
      ['access', 'tactile', 'tactile_paving=5:Tactile paving|tactile_safety_line=5:Tactile safety line'],
      [
        'access',
        'sound',
        'acoustic_crossing_signal=5:Acoustic crossing signal|acoustic_info_box=5:Talking information point',
      ],
      [
        'sport',
        'ball',
        'sports=3:Sports facility|sports_centre=3:Sports centre|ice_rink=2:Ice rink|pitch=5:Sports pitch',
      ],
      ['sport', 'swim', 'swimming_pool=2:Swimming pool|water_park=2:Water park'],
      ['culture', 'brush', 'public_art=5:Public art|artwork=5:Artwork'],
      ['sport', 'tree', 'park=3:Park|garden=4:Garden|nature_reserve=3:Nature reserve|allotments=5:Allotment gardens'],
      ['business', 'briefcase', 'coworking=4:Coworking space'],
      [
        'culture',
        'star',
        'memorial=5:Memorial|milestone=5:Milestone|attraction=2:Sight|exhibition_centre=3:Exhibition centre',
      ],
    ] as [MapGroupKey, string, string][]
  ).flatMap(([g, gl, s]) =>
    s.split('|').map((e) => {
      const [k, rest] = e.split('='),
        [r, l] = rest.split(':');
      return [k, [g, gl, +r as PlaceRank, l]];
    }),
  ),
);
const LABELS: Record<string, string> = {
  fast_food: 'Fast food',
  ice_cream: 'Ice cream',
  arts_centre: 'Arts centre',
  events_venue: 'Event venue',
  guest_house: 'Guest house',
  camp_site: 'Campsite',
  caravan_site: 'Caravan site',
  second_hand: 'Second-hand shop',
  doityourself: 'DIY store',
  department_store: 'Department store',
  dry_cleaning: 'Dry cleaner',
  it: 'IT services',
  fitness_centre: 'Gym',
  sports_hall: 'Sports hall',
  estate_agent: 'Estate agent',
  yes: 'Place',
};
const PLACE_GROUP: Record<string, [MapGroupKey, string, PlaceRank]> = {
  food_drink: ['food', 'fork', 4],
  shopping: ['shops', 'bag', 5],
  lodging: ['stay', 'bed', 3],
  attractions_culture: ['culture', 'star', 4],
  leisure_sport: ['sport', 'ball', 4],
  services: ['business', 'briefcase', 5],
  health: ['health', 'cross', 4],
  worship: ['faith', 'worship', 3],
};
const GROUP_RULES: Record<string, [RegExp, MapGroupKey, string, PlaceRank][]> = {
  food_drink: [
    [/^(cafe|coffee|tea)$/, 'food', 'cup', 4],
    [/^(bar|pub|nightclub|wine|alcohol|beverages|brewery)$/, 'food', 'glass', 4],
    [/^ice_cream$/, 'food', 'icecream', 4],
  ],
  shopping: [
    [/^(chemist|second_hand|charity|kiosk|bakery|department_store|mall|mobile_phone|newsagent)$/, 'shops', 'bag', 4],
  ],
  attractions_culture: [
    [
      /^(museum|theatre|cinema|castle|zoo|gallery|arts_centre|viewpoint|events_venue|conference_centre)$/,
      'culture',
      'star',
      3,
    ],
    [
      /^(building|monument|citywalls|bridge|tomb|locomotive|ruins|archaeological_site|city_gate|yes)$/,
      'culture',
      'star',
      5,
    ],
  ],
  leisure_sport: [[/pool|water|sauna/, 'sport', 'swim', 4]],
  services: [
    [/school|educational|university|college/, 'learn', 'school', 3],
    [/^(administrative|administration|quango|government)$/, 'help', 'building', 3],
    [/^(association|foundation|union|religion|cooperative|organization)$/, 'help', 'people', 5],
    [/^(financial|financial_services|financial_advisor)$/, 'money', 'cash', 5],
  ],
};
function classify(category: string, placeGroup?: string): PlaceClass {
  if (CATS[category]) return CATS[category];
  const s = String(category).split(/[;,]/)[0].replace(/_/g, ' ').trim(),
    label = LABELS[category] || s.charAt(0).toUpperCase() + s.slice(1);
  const hit = GROUP_RULES[placeGroup!]?.find(([re]) => re.test(category));
  return hit ? [hit[1], hit[2], hit[3], label] : [...(PLACE_GROUP[placeGroup!] || PLACE_GROUP.services), label];
}
const SEARCH_ALIASES: Record<string, string> = Object.fromEntries(
  (
    [
      ['wc loo bathroom restroom washroom lavatory toilette toiletten klo toilettes', 'toilet'],
      ['drogerie', 'chemist'],
      ['notfall', 'emergency'],
      ['apotheke pharmacie farmacia drugstore', 'pharmacy'],
      ['spital krankenhaus hopital ospedale', 'hospital'],
      ['arzt arztin doktor gp medecin', 'doctor'],
      ['zahnarzt', 'dentist'],
      ['defi defibrillator', 'defibrillator'],
      ['wasser', 'water'],
      ['brunnen trinkwasser fountain fontaine', 'drinking water'],
      ['dusche', 'shower'],
      ['bancomat geldautomat cashpoint', 'atm'],
      ['geld', 'money'],
      ['polizei', 'police'],
      ['bibliothek bibliotheque', 'library'],
      ['postamt', 'post office'],
      ['briefkasten', 'post box'],
      ['wlan wifi internet', 'wi fi'],
      ['supermarkt', 'supermarket'],
      ['lebensmittel', 'grocery'],
      ['einkaufen', 'shop'],
      ['kirche church mosque moschee synagogue synagoge temple tempel', 'worship'],
      ['spielplatz', 'playground'],
      ['kita krippe', 'daycare'],
      ['velo fahrrad bicycle cycle', 'bike'],
      ['parkplatz', 'parking'],
      ['parkhaus', 'car park'],
      ['ladestation charger', 'charging'],
      ['aufzug elevator', 'lift'],
      ['sitzbank', 'bench'],
      ['essen', 'food'],
      ['kaffee coffee', 'cafe'],
      ['beiz', 'restaurant'],
      ['foodsharing', 'food sharing'],
      ['unterkunft', 'stay'],
      ['billet billett fahrkarte', 'ticket'],
      ['entsorgung altglas', 'recycling'],
      ['hilfe', 'help'],
      ['beratung sozial', 'social'],
      ['schliessfach', 'lockers'],
    ] as [string, string][]
  ).flatMap(([ks, v]) => ks.split(' ').map((k) => [k, v])),
);
export const MAP_LAYERS = { COLORS, GLYPHS, GROUPS, SEARCH_ALIASES, classify };

export function placeLabels(): string[] {
  return [...Object.values(CATS).map((c) => c[3]), ...Object.values(LABELS)];
}
