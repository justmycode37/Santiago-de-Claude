package app.omniroute.santiago.places

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PlaceKindsTest {
    @Test
    fun frenchThunResults() {
        assertEquals("Musée · Thun", localizedPlaceDetail("Museum · Thun", "fr"))
        assertEquals("Localité", localizedPlaceDetail("Town", "fr"))
        assertEquals("Aéroport · Thun", localizedPlaceDetail("Airport · Thun", "fr"))
    }

    @Test
    fun swissGermanAndItalian() {
        assertEquals("Flugplatz · Thun", localizedPlaceDetail("Airport · Thun", "de-CH"))
        assertEquals("Spital · Bern", localizedPlaceDetail("Hospital · Bern", "de"))
        assertEquals("Museo · Lugano", localizedPlaceDetail("Museum · Lugano", "it"))
    }

    @Test
    fun stationSubtitlesFromClassicKeepTheirPlaceAndDistance() {
        assertEquals("Treno", localizedPlaceDetail("Train", "it"))
        assertEquals("Metropolitana, Bus · 78.5 km", localizedPlaceDetail("Metro, Bus · 78.5 km", "it-CH"))
        assertEquals("Zug, Schiff · Lausanne", localizedPlaceDetail("Train, Boat · Lausanne", "de"))
        assertEquals("Métro, Funiculaire", localizedPlaceDetail("Metro, Funicular", "fr"))
        assertEquals("Train, Lausanne", localizedPlaceDetail("Train, Lausanne", "it"))
        assertEquals("Train, Metro", localizedPlaceDetail("Train, Metro", "es"))
        assertEquals("Rue du Train, 4", localizedPlaceDetail("Rue du Train, 4", "de"))
    }

    @Test
    fun whatSwisstopoFinds() {
        assertEquals("Comune · Bern", localizedPlaceDetail("Municipality · Bern", "it"))
        assertEquals("Ort · Heimberg +6, Bern", localizedPlaceDetail("Place · Heimberg +6, Bern", "de"))
        assertEquals("NPA 3600", localizedPlaceDetail("Postcode 3600", "fr"))
        assertEquals("Postcode 3600", localizedPlaceDetail("Postcode 3600", "en"))
    }

    @Test
    fun restaurantIsNotADiningCar() {
        assertEquals(
            "Restaurant · Bahnhofstrasse 1, Bern",
            localizedPlaceDetail("Restaurant · Bahnhofstrasse 1, Bern", "de"),
        )
        assertEquals(
            "Ristorante · Bahnhofstrasse 1, Bern",
            localizedPlaceDetail("Restaurant · Bahnhofstrasse 1, Bern", "it"),
        )
    }

    @Test
    fun addressAndUnknownKept() {
        assertEquals("Bahnhofstrasse 1, 3600 Thun", localizedPlaceDetail("Bahnhofstrasse 1, 3600 Thun", "fr"))
        assertEquals("Migros · Thun", localizedPlaceDetail("Migros · Thun", "fr"))
        assertEquals("Thun · Museum", localizedPlaceDetail("Thun · Museum", "fr"))
        assertEquals("Something new", localizedPlaceKind("Something new", "fr"))
        assertEquals("", localizedPlaceDetail("", "fr"))
    }

    @Test
    fun englishAndOtherLanguagesUnchanged() {
        assertEquals("Museum · Thun", localizedPlaceDetail("Museum · Thun", "en"))
        assertEquals("Museum · Thun", localizedPlaceDetail("Museum · Thun", "es"))
        assertEquals("Town", localizedPlaceKind("Town", "zh-CN"))
    }

    @Test
    fun toiletAndMapPlaceKindsAndPopupUiWordsLocalizeOffline() {
        assertEquals("Öffentliche Toilette", localizedPlaceKind("Public toilet", "de-CH"))
        assertEquals("Toilettes publiques", localizedPlaceKind("Public toilet", "fr"))
        assertEquals("Bagno pubblico", localizedPlaceKind("Public toilet", "it"))
        assertEquals("Kundentoilette", localizedPlaceKind("Customer toilet", "de"))

        assertEquals("Gratis", localizedPlaceUi("Free", "de-CH"))
        assertEquals("Rollstuhl-WC", localizedPlaceUi("Wheelchair toilet", "de"))
        assertEquals("Wickeltisch", localizedPlaceUi("Baby changing", "de"))
        assertEquals("Tag und Nacht", localizedPlaceUi("Day and night", "de"))
        assertEquals("Jour et nuit", localizedPlaceUi("Day and night", "fr"))
        assertEquals("Giorno e notte", localizedPlaceUi("Day and night", "it"))
        assertNull(localizedPlaceUi("Free", "en"))
        assertNull(localizedPlaceUi("Bahnhofplatz 1", "de"))
    }

    @Test
    fun onlyGeneratedNotesChangeIncludingMixedSourceRows() {
        val note = "The toilet of this place, in or by the building."
        val mapped = "Beim Eingang 2 · $note"
        assertEquals(
            "Beim Eingang 2 · Les toilettes se trouvent dans le bâtiment ou juste à côté.",
            localizedPlaceNote("About", mapped, "fr_CH"),
        )
        assertEquals("Die Toilette befindet sich im oder beim Gebäude.", localizedPlaceNote("About", note, "de-CH"))
        assertEquals("CHF 1.50 per alcuni bagni", localizedPlaceNote("Fee", "CHF 1.50 for some of the toilets", "it"))
        assertEquals("Docce presso il campeggio.", localizedPlaceNote("About", "Showers of this campsite.", "it"))
        assertEquals("Eau potable à la source.", localizedPlaceNote("About", "Drinking water of this spring.", "fr"))
        assertEquals(mapped, localizedPlaceNote("About", mapped, "en"))
        assertEquals(mapped, localizedPlaceNote("Address", mapped, "fr"))
        assertEquals("See $note", localizedPlaceNote("About", "See $note", "fr"))
        assertEquals("Showers of this shop.", localizedPlaceNote("About", "Showers of this shop.", "fr"))
    }
}
