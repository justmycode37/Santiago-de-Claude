// Map-places layer groups, icon glyphs, and category classification.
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
import glyphs from '../../../shared/map-glyphs.json' with { type: 'json' };
const GLYPHS: Record<string, string> = glyphs;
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
export const MAP_LAYERS = { COLORS, GLYPHS, GROUPS, classify };
