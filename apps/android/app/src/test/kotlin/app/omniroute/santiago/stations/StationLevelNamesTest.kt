package app.omniroute.santiago.stations

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Offline de/fr/it wording of generic level and entrance names in the station models. */
class StationLevelNamesTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private fun lv(en: String, lang: String) = translateStationLevelName(en, lang)

    private fun en(en: String, lang: String) = translateStationEntranceName(en, lang)

    @Test
    fun englishOtherLanguagesAndEmptyKeepTheName() {
        assertNull(lv("Street level", "en"))
        assertNull(lv("Street level", "es"))
        assertNull(lv("", "fr"))
        assertNull(en("   ", "de"))
    }

    @Test
    fun bernLevels() {
        assertEquals("Terrasse de l'université", lv("University terrace", "fr"))
        assertEquals("Niveau de la rue", lv("Street level", "fr"))
        assertEquals("Niveau inférieur", lv("Lower level", "fr"))
        assertEquals("Universitätsterrasse", lv("University terrace", "de"))
        assertEquals("Strassenebene", lv("Street level", "de-CH"))
        assertEquals("Untere Ebene", lv("Lower level", "de"))
        assertEquals("Livello della strada", lv("Street level", "it"))
        assertEquals("Livello inferiore", lv("Lower level", "it_CH"))
        assertEquals("Terrazza dell'università", lv("University terrace", "it"))
    }

    @Test
    fun namedStationLevelsRetainOperatorNames() {
        assertEquals("Gare RBS", lv("RBS station", "fr"))
        assertEquals("RBS-Bahnhof", lv("RBS station", "de"))
        assertEquals("Stazione RBS", lv("RBS station", "it"))
        assertEquals("Gare PostAuto", lv("PostAuto station", "fr"))
    }

    @Test
    fun properNamesAndRawValuesStayAsTheyAre() {
        assertNull(lv("Grosse Schanze", "fr"))
        assertNull(lv("ShopVille", "it"))
        assertNull(lv("Rayon Vert", "de"))
        assertNull(en("Starbucks", "fr"))
        assertNull(en("Drinks of the World", "fr"))
        assertNull(en("Street One", "de"))
        assertNull(en("La Place Orientale", "it"))
        assertNull(en("Bahnhofplatz", "fr"))
        assertNull(en("Gilberte-de-Courgenay-Platz", "it"))
        // a real name with a known word inside is not parsed apart
        assertNull(lv("Hardbrücke", "fr"))
    }

    @Test
    fun levelNumbers() {
        assertEquals("Ebene 1", lv("Level 1", "de"))
        assertEquals("Niveau −1", lv("Level -1", "fr"))
        assertEquals("Livello −2", lv("Level −2", "it"))
        assertEquals("Ebene −3", lv("Level  -3", "de"))
        assertEquals("Niveau 0", lv("level 0", "fr"))
    }

    @Test
    fun joinedLevelNamesKeepTheNamesInside() {
        assertEquals("Perrons & Bahnhofplatz", lv("Platforms & Bahnhofplatz", "de"))
        assertEquals("Quais & Place de la Gare", lv("Platforms & Place de la Gare", "fr"))
        assertEquals("Marciapiedi, Piazza Stazione & bus", lv("Platforms, Piazza Stazione & Bus", "it"))
        assertEquals("Niveau de la rue & quais", lv("Street level & Platforms", "fr"))
        assertEquals("Unterführungen & Busterminal", lv("Underpasses & Bus terminal", "de"))
        assertEquals("Parkhaus, Oberdeck", lv("Car park, upper deck", "de"))
        assertEquals("Passage souterrain principal & Place de la Gare", lv("Main underpass & Place de la Gare", "fr"))
        assertEquals("Unterführung & Bus A/B", lv("Underpass & Bus A/B", "de"))
        assertEquals("Perrons (SBB & MGB) & Bus", lv("Platforms (SBB & MGB) & Bus", "de"))
    }

    @Test
    fun platformRefsAreKept() {
        assertEquals("Gleise 1/2", lv("Platforms 1/2", "de"))
        assertEquals("Voies 2–11", lv("Platforms 2–11", "fr"))
        assertEquals("SBB Gleise 1–3", lv("SBB platforms 1–3", "de"))
        assertEquals("S-Bahn binari 1 & 2", lv("S-Bahn Platforms 1 & 2", "it"))
        assertEquals("NStCM Perrons (21–22)", lv("NStCM platforms (21–22)", "de"))
        assertEquals("Gleis 3/4 & Bahnhofplatz", lv("Platform 3/4 & Bahnhofplatz", "de"))
    }

    @Test
    fun compassPointsOnKnownWords() {
        assertEquals("Unterführung West", lv("West underpass", "de"))
        assertEquals("Passage souterrain est", lv("East underpass", "fr"))
        assertEquals("Passerella sud", lv("South footbridge", "it"))
        assertEquals("Nordseite", lv("North side", "de"))
        assertEquals("Côté nord", lv("North side", "fr"))
        assertEquals("Lato nord", lv("North side", "it"))
        assertEquals("Perrons & Zugang Ost", lv("Platforms & East Approach", "de"))
    }

    @Test
    fun entranceNames() {
        assertEquals("Bahnhofplatz (Bahnhofgebäude)", en("Bahnhofplatz (station building)", "de"))
        assertEquals("Place de la Gare (bâtiment de la gare)", en("Place de la Gare (station building)", "fr"))
        assertEquals("Bahnhofplatz (hall principal)", en("Bahnhofplatz (main hall)", "fr"))
        assertEquals("Bahnhofstrasse (Unterführung Nord)", en("Bahnhofstrasse (north underpass)", "de"))
        assertEquals("Edificio della stazione", en("Station building", "it"))
        assertEquals("Terminal bus (corsie A–D)", en("Bus terminal (Bays A–D)", "it"))
        assertEquals("Busterminal (Kanten A & B)", en("Bus terminal (Bays A & B)", "de"))
        assertEquals("Gare routière (Bahnhof)", en("Bus station (Bahnhof)", "fr"))
        assertEquals("Südseite (Unterführung West)", en("South side (west underpass)", "de"))
        assertEquals("Bahnhofstrasse (Unterführung)", en("Bahnhofstrasse (underpass)", "de"))
        assertEquals("Bushaltestelle (Eglisau, Bahnhof)", en("Bus stop (Eglisau, Bahnhof)", "de"))
        assertEquals(
            "Bahnhofplatz (bâtiment de la gare & bus A/B)",
            en("Bahnhofplatz (station building & Bus A/B)", "fr"),
        )
        assertEquals("Bahnhofplatz (Lift & Treppe)", en("Bahnhofplatz (lift & stairs)", "de"))
    }

    @Test
    fun bernStopEdgesAndSceneSignsKeepProperNounsUntouched() {
        assertEquals("Generationenhaus (quai F)", en("Generationenhaus (edge F)", "fr"))
        assertEquals("Generationenhaus (Kante F)", en("Generationenhaus (edge F)", "de"))
        assertEquals("Generationenhaus (corsia F)", en("Generationenhaus (edge F)", "it"))
        assertEquals("Bollwerk (quais G et H)", en("Bollwerk (edges G and H)", "fr"))
        assertEquals("Bollwerk (Kanten G und H)", en("Bollwerk (edges G and H)", "de"))
        assertEquals("Bollwerk (corsie G e H)", en("Bollwerk (edges G and H)", "it"))
        assertEquals("Bollwerk 10 (passerelle de la galerie)", en("Bollwerk 10 (gallery footbridge)", "fr"))
        assertEquals("Passerelle vers les voies 49/50", lv("Footbridge to platforms 49/50", "fr"))
        assertEquals("Passerelle zu den Gleisen 49/50", lv("Footbridge to platforms 49/50", "de"))
        assertEquals("Passerella per i binari 49/50", lv("Footbridge to platforms 49/50", "it"))
        assertEquals("Niveau parking", lv("Parking deck", "fr"))
        assertEquals("Bahnhofplatz (ascenseur)", en("Bahnhofplatz lift", "fr"))
        assertEquals("AVA Bahnhof (voies 11/12)", en("AVA Bahnhof (tracks 11/12)", "fr"))
        assertEquals("Bahnhofstrasse (sud, 30 marches)", en("Bahnhofstrasse (south, 30 steps)", "fr"))
        assertEquals("Dorfmatt (ascenseur ouest & arrêt de bus)", en("Dorfmatt (west elevator & bus stop)", "fr"))
    }

    @Test
    fun properPrefixIsKeptAroundAGenericBracket() {
        assertEquals("Zipfelweg (Treppe West)", en("Zipfelweg (west stairs)", "de"))
        assertEquals("Bahnhof Süd (Unterführung Ost)", en("Bahnhof Süd (east underpass)", "de"))
        assertEquals("Via Bellinzona (atrio & sottopassaggio)", en("Via Bellinzona (atrium & underpass)", "it"))
    }

    @Test
    fun nameWithoutAnyKnownWordIsNotTouched() {
        assertNull(en("Neuengasse", "fr"))
        assertNull(en("Meret Oppenheim-Platz (Postpasserelle)", "it"))
        assertNull(en("Bahnhofstrasse (Rigibahn tower)", "de"))
    }

    @Test
    fun floorsAreCalledWhatTheSignsCallThem() {
        val model = StationScript.model(File("../../../data/stations3d/zurich.js").readText(), "zurich")
        // Platform 31 is on −4 of the signs, which the survey calls −5.
        val lowest = model.levels.single { it.name == "Löwenstrasse" }
        assertEquals("−4 · Löwenstrasse", formatFloorSlabLabel(lowest, "en"))
        assertEquals("−4 · Löwenstrasse", formatFloorChipLabel(lowest, "en"))
        assertEquals("−4", model.levels.tag(lowest.id))
        assertEquals("−1", model.levels.tag(-1.0))
        // (on the stairs between two floors the shared rules tell)
        val floors =
            listOf(Station3D.Level(-5.0, -16.0, "", number = -4.0), Station3D.Level(-4.0, -12.0, "", number = -3.5))
        assertEquals("−3.8", floors.tag(-4.6))
        fun stop(ref: String) = StationRouter.Endpoint.Stop(StationRouter.StopRef("8503000", ref))
        val day = StationRouter.Prefs(day = StationRouterTest.DAY)
        val route = requireNotNull(model.rules.route(stop("7"), stop("31"), day))
        assertEquals("−4", routeFloorChanges(route).last().toLevelTag)
        val rail = selectRailFloors(model.levels, route, focusLevel = null, indoorShown = null)
        assertEquals("−4", rail.last().tag)
        assertEquals("Level −4, Löwenstrasse", rail.last().displayName)
        val last = route.steps.indexOfLast { it.toLevel == lowest.id && it.level != lowest.id }
        assertEquals(-4.0, route.markers[last].toNumber, 0.0)
    }
}
