const TOWN_RE =
  /migra|einwohner|bev[oö]lkerung|population|integration|gemeinde|stadtverwaltung|commune|ausl[aä]nder|zivilstand|etat civil|state secretariat|sem\b/i;
export const CATEGORIES: { label: string; words: string[]; tags: string[]; names?: RegExp }[] = (
  'Restaurants|restaurant,restaurants,ristorante,gaststatte,beiz,dinner,lunch|amenity:restaurant\n' +
  'Food|food,eat,essen,manger,mangiare,hungry|amenity:restaurant amenity:fast_food amenity:cafe amenity:food_court\n' +
  'Fast food|fast food,fastfood,takeaway,take away,imbiss,snack|amenity:fast_food\n' +
  'Cafés|cafe,cafes,coffee,kaffee,cafeteria,tea room,tearoom,breakfast,fruhstuck|amenity:cafe\n' +
  'Bars|bar,bars,pub,pubs,beer,bier,drinks,biergarten|amenity:bar amenity:pub amenity:biergarten\n' +
  'Bakeries|bakery,bakeries,backerei,beck,boulangerie,panetteria,bread,brot|shop:bakery\n' +
  'Ice cream|ice cream,gelato,glace,glacé,eis,gelateria|amenity:ice_cream shop:ice_cream\n' +
  'Supermarkets|supermarket,supermarkets,supermarkt,grocery,groceries,lebensmittel,einkaufen,epicerie,supermarche,supermercato|shop:supermarket shop:convenience\n' +
  'Kiosks|kiosk,kiosks,convenience,tabak|shop:kiosk shop:convenience shop:newsagent\n' +
  'Shopping|shopping,mall,shopping centre,shopping center,einkaufszentrum,department store,warenhaus|shop:mall shop:department_store\n' +
  'Clothes|clothes,clothing,kleider,fashion,vetements|shop:clothes shop:shoes\n' +
  'Pharmacies|pharmacy,pharmacies,apotheke,pharmacie,farmacia,drugstore,drogerie,chemist|amenity:pharmacy shop:chemist\n' +
  'Hospitals|hospital,hospitals,spital,krankenhaus,hopital,ospedale,emergency,notfall,urgences|amenity:hospital\n' +
  'Doctors|doctor,doctors,arzt,medecin,medico,clinic,klinik,praxis,gp|amenity:doctors amenity:clinic\n' +
  'Dentists|dentist,dentists,zahnarzt,dentiste,dentista|amenity:dentist\n' +
  'Toilets|toilet,toilets,wc,restroom,restrooms,bathroom,toilette,toiletten,gabinetto|amenity:toilets\n' +
  'Drinking water|drinking water,water fountain,fountain,brunnen,trinkwasser,fontaine|amenity:drinking_water amenity:fountain\n' +
  'Cash machines|atm,atms,cash,bancomat,geldautomat,cash machine,postomat|amenity:atm\n' +
  'Banks|bank,banks,banque,banca|amenity:bank\n' +
  'Post offices|post office,post,poste,posta,postfiliale|amenity:post_office\n' +
  'Town halls & migration offices|town hall,townhall,town halls,immigration office,migration office,immigration,migrationsamt,migrationsdienst,' +
  'einwohnerdienste,einwohnerkontrolle,gemeindeverwaltung,residence permit,permit,mairie,municipio,integration office|amenity:townhall office:government|1\n' +
  'Police|police,polizei,polizia,police station,polizeiposten,polizeiwache,polizeistation,poste de police,gendarmerie,commissariat|amenity:police\n' +
  'Hotels|hotel,hotels,hostel,hostels,accommodation,unterkunft,albergo,b&b,guest house|tourism:hotel tourism:hostel tourism:guest_house tourism:motel\n' +
  'Museums|museum,museums,musee,museo,gallery,galerie|tourism:museum tourism:gallery\n' +
  'Sights|sights,attraction,attractions,sightseeing,sehenswurdigkeit,viewpoint,aussicht|tourism:attraction tourism:viewpoint\n' +
  'Parks|park,parks,parc,parco,garden,garten|leisure:park leisure:garden\n' +
  'Playgrounds|playground,playgrounds,spielplatz,place de jeux|leisure:playground\n' +
  'Libraries|library,libraries,bibliothek,bibliotheque,biblioteca|amenity:library\n' +
  'Gyms|gym,gyms,fitness,fitnesscenter,sport centre,sports centre|leisure:fitness_centre leisure:sports_centre\n' +
  'Swimming|swimming,swimming pool,pool,schwimmbad,hallenbad,freibad,badi,piscine,piscina|leisure:swimming_pool leisure:water_park amenity:public_bath\n' +
  'Cinemas|cinema,cinemas,kino,movies,cinema|amenity:cinema\n' +
  'Theatres|theatre,theater,theatres,concert,konzert|amenity:theatre amenity:arts_centre\n' +
  'Schools|school,schools,schule,ecole,scuola|amenity:school\n' +
  'Universities|university,universities,uni,universitat,universite,college,hochschule|amenity:university amenity:college\n' +
  'Churches|church,churches,kirche,eglise,chiesa,mosque,moschee,synagogue,temple,place of worship|amenity:place_of_worship\n' +
  'Hairdressers|hairdresser,hairdressers,barber,coiffeur,friseur,haircut|shop:hairdresser\n' +
  'Laundry|laundry,laundrette,waschsalon,laverie|shop:laundry shop:dry_cleaning\n' +
  'Parking|parking,car park,parkhaus,parkplatz|amenity:parking\n' +
  'Charging stations|charging,ev charging,charging station,ladestation,e-tankstelle|amenity:charging_station\n' +
  'Petrol stations|petrol,gas station,fuel,tankstelle,station service|amenity:fuel\n' +
  'Bike rental|bike rental,bike sharing,publibike,velo,veloverleih,bicycle rental|amenity:bicycle_rental'
)
  .split('\n')
  .map((line) => {
    const [label, words, tags, hasNames] = line.split('|');
    return { label, words: words.split(','), tags: tags.split(' '), ...(hasNames ? { names: TOWN_RE } : {}) };
  });
