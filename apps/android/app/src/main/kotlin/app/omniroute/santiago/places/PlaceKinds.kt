package app.omniroute.santiago.places

import app.omniroute.santiago.isStation
import java.util.Locale
import kante.v1.Place
import kante.v1.PlaceKind

/**
 * Display-only names for the engine's English place kinds (kante `search/src/cats.rs`, `official.rs`), in de-CH, fr and
 * it. Only a known kind as the first " · " part of a detail line is replaced; names, addresses, towns, brands and
 * anything unknown stay as they came. Kept apart from the train dictionary so "Restaurant" never becomes "Speisewagen".
 * Nothing here is sent anywhere.
 */
private val KINDS: Map<String, Triple<String, String, String>> =
    mapOf(
        // places
        "City" to Triple("Stadt", "Ville", "Città"),
        "Town" to Triple("Ortschaft", "Localité", "Località"),
        "Village" to Triple("Dorf", "Village", "Villaggio"),
        "Hamlet" to Triple("Weiler", "Hameau", "Frazione"),
        "Suburb" to Triple("Stadtteil", "Quartier", "Quartiere"),
        "Quarter" to Triple("Quartier", "Quartier", "Quartiere"),
        "Neighbourhood" to Triple("Quartier", "Quartier", "Quartiere"),
        "Locality" to Triple("Flurname", "Lieu-dit", "Località"),
        "Farm" to Triple("Hof", "Ferme", "Fattoria"),
        "Dwelling" to Triple("Siedlung", "Habitation", "Abitato"),
        "Island" to Triple("Insel", "Île", "Isola"),
        "Square" to Triple("Platz", "Place", "Piazza"),
        // from swisstopo (SwisstopoSearch.kt); there with its number: "Postcode 3600"
        "Municipality" to Triple("Gemeinde", "Commune", "Comune"),
        "Place" to Triple("Ort", "Lieu", "Luogo"),
        "Postcode" to Triple("PLZ", "NPA", "NPA"),
        "Address" to Triple("Adresse", "Adresse", "Indirizzo"),
        "Street" to Triple("Strasse", "Rue", "Via"),
        // transport
        "Station" to Triple("Bahnhof", "Gare", "Stazione"),
        "Stop" to Triple("Haltestelle", "Arrêt", "Fermata"),
        "Bus stop" to Triple("Bushaltestelle", "Arrêt de bus", "Fermata del bus"),
        "Airport" to Triple("Flugplatz", "Aéroport", "Aeroporto"),
        "Airport terminal" to Triple("Flughafenterminal", "Terminal d'aéroport", "Terminal aeroportuale"),
        "Heliport" to Triple("Heliport", "Héliport", "Eliporto"),
        "Car park" to Triple("Parkplatz", "Parking", "Parcheggio"),
        "Car park entrance" to Triple("Parkhauseinfahrt", "Entrée de parking", "Ingresso parcheggio"),
        "Taxi rank" to Triple("Taxistand", "Station de taxis", "Posteggio taxi"),
        "Bike rental" to Triple("Veloverleih", "Location de vélos", "Noleggio bici"),
        "Car rental" to Triple("Autovermietung", "Location de voitures", "Autonoleggio"),
        "Car sharing" to Triple("Carsharing", "Autopartage", "Car sharing"),
        "Charging station" to Triple("Ladestation", "Borne de recharge", "Stazione di ricarica"),
        "Petrol station" to Triple("Tankstelle", "Station-service", "Distributore"),
        "Marina" to Triple("Hafen", "Port de plaisance", "Porto turistico"),
        "Pier" to Triple("Steg", "Embarcadère", "Pontile"),
        "Ticket office" to Triple("Billettschalter", "Guichet", "Biglietteria"),
        "Motorway services" to Triple("Autobahnraststätte", "Aire d'autoroute", "Area di servizio"),
        "Rest area" to Triple("Rastplatz", "Aire de repos", "Area di sosta"),
        "Mountain pass" to Triple("Pass", "Col", "Passo"),
        // food and drink
        "Restaurant" to Triple("Restaurant", "Restaurant", "Ristorante"),
        "Café" to Triple("Café", "Café", "Caffè"),
        "Bar" to Triple("Bar", "Bar", "Bar"),
        "Pub" to Triple("Pub", "Pub", "Pub"),
        "Fast food" to Triple("Schnellimbiss", "Restauration rapide", "Fast food"),
        "Bakery" to Triple("Bäckerei", "Boulangerie", "Panetteria"),
        "Ice cream" to Triple("Glace", "Glacier", "Gelateria"),
        "Beer garden" to Triple("Biergarten", "Brasserie en plein air", "Birreria all'aperto"),
        "Food court" to Triple("Food-Court", "Aire de restauration", "Area ristoro"),
        "Brewery" to Triple("Brauerei", "Brasserie", "Birrificio"),
        "Winery" to Triple("Weingut", "Domaine viticole", "Cantina"),
        // shops and services
        "Supermarket" to Triple("Supermarkt", "Supermarché", "Supermercato"),
        "Convenience store" to Triple("Lebensmittelladen", "Épicerie", "Negozio di alimentari"),
        "Shop" to Triple("Geschäft", "Magasin", "Negozio"),
        "Shopping centre" to Triple("Einkaufszentrum", "Centre commercial", "Centro commerciale"),
        "Department store" to Triple("Warenhaus", "Grand magasin", "Grande magazzino"),
        "Kiosk" to Triple("Kiosk", "Kiosque", "Chiosco"),
        "Market" to Triple("Markt", "Marché", "Mercato"),
        "Pharmacy" to Triple("Apotheke", "Pharmacie", "Farmacia"),
        "Chemist" to Triple("Drogerie", "Droguerie", "Drogheria"),
        "Bank" to Triple("Bank", "Banque", "Banca"),
        "Cash machine" to Triple("Bancomat", "Bancomat", "Bancomat"),
        "Post office" to Triple("Post", "Poste", "Posta"),
        "Hairdresser" to Triple("Coiffeur", "Coiffeur", "Parrucchiere"),
        "Bookshop" to Triple("Buchhandlung", "Librairie", "Libreria"),
        "Florist" to Triple("Blumenladen", "Fleuriste", "Fiorista"),
        "Butcher" to Triple("Metzgerei", "Boucherie", "Macelleria"),
        "Toilets" to Triple("Toiletten", "Toilettes", "Servizi igienici"),
        "Public toilet" to Triple("Öffentliche Toilette", "Toilettes publiques", "Bagno pubblico"),
        "Public toilet (Nette Toilette)" to
            Triple(
                "Öffentliche Toilette (Nette Toilette)",
                "Toilettes publiques (Nette Toilette)",
                "Bagno pubblico (Nette Toilette)",
            ),
        "Customer toilet" to Triple("Kundentoilette", "Toilettes clients", "Bagno per clienti"),
        "Drinking water" to Triple("Trinkwasser", "Eau potable", "Acqua potabile"),
        "Water point" to Triple("Wasserstelle", "Point d'eau", "Punto d'acqua"),
        "Shower" to Triple("Dusche", "Douche", "Doccia"),
        "Defibrillator (AED)" to Triple("Defibrillator (AED)", "Défibrillateur (DEA)", "Defibrillatore (DAE)"),
        "Emergency phone" to Triple("Notrufsäule", "Borne d'appel d'urgence", "Telefono d'emergenza"),
        "Blood donation" to Triple("Blutspende", "Don du sang", "Donazione di sangue"),
        "Free Wi-Fi" to Triple("Gratis-WLAN", "Wi-Fi gratuit", "Wi-Fi gratuito"),
        "Community centre" to Triple("Gemeinschaftszentrum", "Centre communautaire", "Centro comunitario"),
        "Social services" to Triple("Sozialdienst", "Services sociaux", "Servizi sociali"),
        "Social centre" to Triple("Sozialzentrum", "Centre social", "Centro sociale"),
        "Job centre" to
            Triple("RAV / Arbeitsvermittlung", "Office régional de placement", "Ufficio regionale di collocamento"),
        "Post box" to Triple("Briefkasten", "Boîte aux lettres", "Buca delle lettere"),
        "Public bookcase" to Triple("Bücherschrank", "Boîte à livres", "Libreria pubblica"),
        "Phone charging" to Triple("Handyladestation", "Recharge de téléphone", "Ricarica telefono"),
        "Public phone" to Triple("Telefonkabine", "Cabine téléphonique", "Telefono pubblico"),
        "Lockers" to Triple("Schliessfächer", "Casiers", "Armadietti"),
        "Food sharing" to Triple("Foodsharing", "Partage alimentaire", "Condivisione alimentare"),
        "Bench" to Triple("Sitzbank", "Banc", "Panchina"),
        "Shelter" to Triple("Unterstand", "Abri", "Riparo"),
        "Waiting room" to Triple("Warteraum", "Salle d'attente", "Sala d'attesa"),
        "Cash machine (ATM)" to Triple("Bancomat", "Bancomat", "Bancomat"),
        "Currency exchange" to Triple("Wechselstube", "Bureau de change", "Cambio valuta"),
        "Money transfer" to Triple("Geldtransfer", "Transfert d'argent", "Trasferimento di denaro"),
        "Grocery" to Triple("Lebensmittelladen", "Épicerie", "Alimentari"),
        "Baby changing" to Triple("Wickeltisch", "Table à langer", "Fasciatoio"),
        "Daycare" to Triple("Kita", "Crèche", "Asilo nido"),
        "Bike parking" to Triple("Veloparkplatz", "Parking vélos", "Parcheggio bici"),
        "Bike share (Velospot)" to
            Triple("Veloverleih (Velospot)", "Vélos en libre-service (Velospot)", "Bike sharing (Velospot)"),
        "Bike station" to Triple("Velostation", "Vélostation", "Velostazione"),
        "Bike repair station" to
            Triple("Veloreparaturstation", "Station de réparation vélos", "Stazione riparazione bici"),
        "Bike pump" to Triple("Velopumpe", "Pompe à vélo", "Pompa per bici"),
        "Parking" to Triple("Parkplatz", "Parking", "Parcheggio"),
        "EV charging" to Triple("E-Ladestation", "Borne de recharge", "Ricarica elettrica"),
        "Ticket machine" to Triple("Billettautomat", "Distributeur de billets", "Distributore biglietti"),
        "Ticket validator" to Triple("Entwerter", "Composteur", "Obliteratrice"),
        "Bus or tram stop" to Triple("Bus- oder Tramhaltestelle", "Arrêt de bus ou de tram", "Fermata bus o tram"),
        "Railway station" to Triple("Bahnhof", "Gare", "Stazione ferroviaria"),
        "Recycling" to Triple("Recycling", "Recyclage", "Riciclaggio"),
        "Recycling centre" to Triple("Entsorgungshof", "Déchèterie", "Centro di raccolta"),
        "Disabled parking" to Triple("Behindertenparkplatz", "Place handicapé", "Parcheggio disabili"),
        "Disability services" to Triple("Behindertenberatung", "Services handicap", "Servizi disabilità"),
        "Tactile paving" to Triple("Taktile Leitlinien", "Bandes podotactiles", "Percorso tattile"),
        "Acoustic crossing signal" to Triple("Akustisches Lichtsignal", "Signal sonore", "Segnale acustico"),
        "Sports facility" to Triple("Sportanlage", "Installation sportive", "Impianto sportivo"),
        "Public art" to Triple("Kunst im öffentlichen Raum", "Art public", "Arte pubblica"),
        "Sight" to Triple("Sehenswürdigkeit", "Site d'intérêt", "Attrazione"),
        "Coworking space" to Triple("Coworking", "Espace de coworking", "Coworking"),
        "Police" to Triple("Polizei", "Police", "Polizia"),
        "Fire station" to Triple("Feuerwehr", "Caserne de pompiers", "Caserma dei pompieri"),
        "Town hall" to Triple("Gemeindehaus", "Hôtel de ville", "Municipio"),
        "Government office" to Triple("Amt", "Administration", "Ufficio pubblico"),
        "Embassy" to Triple("Botschaft", "Ambassade", "Ambasciata"),
        "Library" to Triple("Bibliothek", "Bibliothèque", "Biblioteca"),
        "Tourist information" to Triple("Tourismusinformation", "Office du tourisme", "Ufficio turistico"),
        "Office" to Triple("Büro", "Bureau", "Ufficio"),
        "Company" to Triple("Firma", "Entreprise", "Azienda"),
        // health and education
        "Hospital" to Triple("Spital", "Hôpital", "Ospedale"),
        "Clinic" to Triple("Klinik", "Clinique", "Clinica"),
        "Doctor" to Triple("Arztpraxis", "Médecin", "Medico"),
        "Dentist" to Triple("Zahnarzt", "Dentiste", "Dentista"),
        "Vet" to Triple("Tierarzt", "Vétérinaire", "Veterinario"),
        "Care home" to Triple("Pflegeheim", "EMS", "Casa di cura"),
        "School" to Triple("Schule", "École", "Scuola"),
        "Kindergarten" to Triple("Kindergarten", "École enfantine", "Scuola dell'infanzia"),
        "University" to Triple("Universität", "Université", "Università"),
        "University building" to Triple("Universitätsgebäude", "Bâtiment universitaire", "Edificio universitario"),
        "College" to Triple("Hochschule", "Haute école", "Scuola universitaria"),
        // lodging
        "Hotel" to Triple("Hotel", "Hôtel", "Albergo"),
        "Hostel" to Triple("Jugendherberge", "Auberge de jeunesse", "Ostello"),
        "Guest house" to Triple("Pension", "Maison d'hôtes", "Pensione"),
        "Motel" to Triple("Motel", "Motel", "Motel"),
        "Campsite" to Triple("Campingplatz", "Camping", "Campeggio"),
        "Holiday apartment" to Triple("Ferienwohnung", "Appartement de vacances", "Appartamento di vacanza"),
        "Mountain hut" to Triple("Berghütte", "Cabane", "Capanna"),
        "Hut" to Triple("Hütte", "Cabane", "Capanna"),
        "Chalet" to Triple("Chalet", "Chalet", "Chalet"),
        // culture, sport, nature
        "Museum" to Triple("Museum", "Musée", "Museo"),
        "Gallery" to Triple("Galerie", "Galerie", "Galleria"),
        "Theatre" to Triple("Theater", "Théâtre", "Teatro"),
        "Cinema" to Triple("Kino", "Cinéma", "Cinema"),
        "Zoo" to Triple("Zoo", "Zoo", "Zoo"),
        "Attraction" to Triple("Sehenswürdigkeit", "Attraction", "Attrazione"),
        "Castle" to Triple("Schloss", "Château", "Castello"),
        "Church" to Triple("Kirche", "Église", "Chiesa"),
        "Place of worship" to Triple("Gotteshaus", "Lieu de culte", "Luogo di culto"),
        "Monument" to Triple("Denkmal", "Monument", "Monumento"),
        "Memorial" to Triple("Gedenkstätte", "Mémorial", "Memoriale"),
        "Viewpoint" to Triple("Aussichtspunkt", "Point de vue", "Punto panoramico"),
        "Park" to Triple("Park", "Parc", "Parco"),
        "Garden" to Triple("Garten", "Jardin", "Giardino"),
        "Playground" to Triple("Spielplatz", "Place de jeux", "Parco giochi"),
        "Lake" to Triple("See", "Lac", "Lago"),
        "Peak" to Triple("Gipfel", "Sommet", "Vetta"),
        "Waterfall" to Triple("Wasserfall", "Cascade", "Cascata"),
        "Glacier" to Triple("Gletscher", "Glacier", "Ghiacciaio"),
        "Cave" to Triple("Höhle", "Grotte", "Grotta"),
        "Nature reserve" to Triple("Naturschutzgebiet", "Réserve naturelle", "Riserva naturale"),
        "Swimming pool" to Triple("Schwimmbad", "Piscine", "Piscina"),
        "Lido" to Triple("Strandbad", "Plage", "Lido"),
        "Sports centre" to Triple("Sportzentrum", "Centre sportif", "Centro sportivo"),
        "Stadium" to Triple("Stadion", "Stade", "Stadio"),
        "Gym" to Triple("Fitnesscenter", "Salle de fitness", "Palestra"),
        "Ski area" to Triple("Skigebiet", "Domaine skiable", "Comprensorio sciistico"),
        "Ice rink" to Triple("Eisbahn", "Patinoire", "Pista di pattinaggio"),
        "Golf course" to Triple("Golfplatz", "Golf", "Campo da golf"),
        "Building" to Triple("Gebäude", "Bâtiment", "Edificio"),
        "Bridge" to Triple("Brücke", "Pont", "Ponte"),
        "Tower" to Triple("Turm", "Tour", "Torre"),
        "Cemetery" to Triple("Friedhof", "Cimetière", "Cimitero"),
    )

// Classic saved station subtitles as a comma-separated list of MODE_WORD values.
private val STATION_MODES =
    mapOf(
        "Train" to Triple("Zug", "Train", "Treno"),
        "Metro" to Triple("Metro", "Métro", "Metropolitana"),
        "Tram" to Triple("Tram", "Tram", "Tram"),
        "Bus" to Triple("Bus", "Bus", "Bus"),
        "Boat" to Triple("Schiff", "Bateau", "Battello"),
        "Funicular" to Triple("Standseilbahn", "Funiculaire", "Funicolare"),
        "Cable car" to Triple("Seilbahn", "Téléphérique", "Funivia"),
        "Rack railway" to Triple("Zahnradbahn", "Train à crémaillère", "Ferrovia a cremagliera"),
        "Lift" to Triple("Lift", "Ascenseur", "Ascensore"),
        "Ferry" to Triple("Fähre", "Bac", "Traghetto"),
    )

// Web map-place / toilet popup tags and row labels (apps/web/src/app/map-places.ts openPlace), in de-CH, fr and it.
private val PLACE_UI_WORDS =
    mapOf(
        "Free" to Triple("Gratis", "Gratuit", "Gratuito"),
        "Fee" to Triple("Gebühr", "Payant", "A pagamento"),
        "Partly free" to Triple("Teilweise gratis", "Partiellement gratuit", "In parte gratuito"),
        "Wheelchair accessible" to
            Triple("Rollstuhlgängig", "Accessible en fauteuil roulant", "Accessibile in sedia a rotelle"),
        "Partly wheelchair accessible" to
            Triple(
                "Teilweise rollstuhlgängig",
                "Partiellement accessible en fauteuil roulant",
                "Parzialmente accessibile in sedia a rotelle",
            ),
        "Not wheelchair accessible" to
            Triple("Nicht rollstuhlgängig", "Non accessible en fauteuil roulant", "Non accessibile in sedia a rotelle"),
        "Wheelchair toilet" to Triple("Rollstuhl-WC", "Toilettes accessibles", "Bagno accessibile"),
        "No wheelchair toilet" to
            Triple("Kein Rollstuhl-WC", "Pas de toilettes accessibles", "Nessun bagno accessibile"),
        "Eurokey" to Triple("Eurokey", "Eurokey", "Eurokey"),
        "Baby changing" to Triple("Wickeltisch", "Table à langer", "Fasciatoio"),
        "Customers only" to Triple("Nur für Gäste", "Réservé aux clients", "Solo per clienti"),
        "Private" to Triple("Privat", "Privé", "Privato"),
        "Permit needed" to Triple("Bewilligung nötig", "Autorisation requise", "Permesso necessario"),
        "Key needed" to Triple("Schlüssel nötig", "Clé nécessaire", "Chiave necessaria"),
        "Open to the public" to Triple("Öffentlich zugänglich", "Ouvert au public", "Aperto al pubblico"),
        "Wheelchair users only" to
            Triple(
                "Nur für Rollstuhlfahrende",
                "Réservé aux fauteuils roulants",
                "Solo per persone in sedia a rotelle",
            ),
        "May be closed or locked" to Triple("Kann geschlossen sein", "Peut être fermé à clé", "Può essere chiuso"),
        "Address" to Triple("Adresse", "Adresse", "Indirizzo"),
        "Open" to Triple("Geöffnet", "Ouvert", "Aperto"),
        "Day and night" to Triple("Tag und Nacht", "Jour et nuit", "Giorno e notte"),
        "Opening hours" to Triple("Öffnungszeiten", "Horaires d’ouverture", "Orari di apertura"),
        "Floor" to Triple("Stockwerk", "Étage", "Piano"),
        "About" to Triple("Info", "À propos", "Informazioni"),
        "Run by" to Triple("Betreiber", "Géré par", "Gestito da"),
        "Phone" to Triple("Telefon", "Téléphone", "Telefono"),
        "Website" to Triple("Website", "Site web", "Sito web"),
        "Source" to Triple("Quelle", "Source", "Fonte"),
        "for some of the toilets" to Triple("für einige Toiletten", "pour certaines toilettes", "per alcuni bagni"),
    )

/** Localizes a known map-place popup label/tag in de, fr, it; returns null for English or unknown text. */
internal fun localizedPlaceUi(text: String, language: String): String? {
    val lang = language.lowercase(Locale.ROOT).substringBefore('-').substringBefore('_')
    if (lang != "de" && lang != "fr" && lang != "it") return null
    val entry = PLACE_UI_WORDS[text] ?: return null
    return when (lang) {
        "de" -> entry.first
        "fr" -> entry.second
        else -> entry.third
    }
}

/**
 * [kind] in [language] ("de", "fr", "it"; region suffixes allowed), or [kind] itself for English and anything unknown.
 */
internal fun localizedPlaceKind(kind: String, language: String): String {
    val lang = language.lowercase(Locale.ROOT).substringBefore('-').substringBefore('_')
    if (lang != "de" && lang != "fr" && lang != "it") return kind
    fun Triple<String, String, String>.word() =
        when (lang) {
            "de" -> first
            "fr" -> second
            else -> third
        }
    val k = kind.trim()
    KINDS[k]?.let {
        return it.word()
    }
    STATION_MODES[k]?.let {
        return it.word()
    }
    if (k.startsWith("Postcode ")) return KINDS.getValue("Postcode").word() + k.removePrefix("Postcode")
    if (',' !in k) return kind
    // A street address may also contain commas. Only translate a complete list of modes.
    val modes = k.split(", ")
    if (modes.any { it !in STATION_MODES }) return kind
    return modes.joinToString(", ") { STATION_MODES.getValue(it).word() }
}

/** A detail line ("Museum · Thun", "Town") with only a known kind at its start localized; the rest kept as it is. */
internal fun localizedPlaceDetail(detail: String, language: String): String {
    if (detail.isBlank()) return detail
    val sep = " · "
    val head = detail.substringBefore(sep)
    val local = localizedPlaceKind(head, language)
    if (local == head) return detail
    return if (detail.contains(sep)) local + sep + detail.substringAfter(sep) else local
}

/**
 * Localized display title for a place without mutating [Place.name]:
 * - Stations, addresses, coordinates and any place with its own proper name stay verbatim.
 * - Unnamed POIs whose title is blank or mirrors their English kind ("Toilets", "Public toilet", "Toilets (Stadt
 *   Zürich)", "Cash machine (UBS)") localize only the kind portion into [language].
 */
internal fun localizedPlaceTitle(place: Place, language: String, kindHint: String = ""): String {
    val rawName = place.name.trim()
    if (place.isStation || place.kind == PlaceKind.PLACE_KIND_ADDRESS || place.kind == PlaceKind.PLACE_KIND_COORD) {
        return rawName
    }
    val candidates =
        buildList(3) {
            place.category.trim().takeIf { it.isNotEmpty() }?.let(::add)
            kindHint.trim().takeIf { it.isNotEmpty() && it !in this }?.let(::add)
            place.detail.substringBefore(" · ").trim().takeIf { it.isNotEmpty() && it !in this }?.let(::add)
        }
    if (rawName.isEmpty()) {
        val fallbackKind = candidates.firstOrNull().orEmpty()
        return if (fallbackKind.isNotEmpty()) localizedPlaceKind(fallbackKind, language) else ""
    }
    for (kind in candidates) {
        if (rawName.equals(kind, ignoreCase = true)) {
            return localizedPlaceKind(kind, language)
        }
        val prefix = "$kind ("
        if (rawName.startsWith(prefix, ignoreCase = true) && rawName.endsWith(")")) {
            val exact = localizedPlaceKind(rawName, language)
            if (exact != rawName) return exact
            val localKind = localizedPlaceKind(kind, language)
            return localKind + rawName.substring(kind.length)
        }
    }
    return rawName
}
