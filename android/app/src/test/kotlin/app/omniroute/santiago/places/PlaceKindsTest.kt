package app.omniroute.santiago.places

import org.junit.Assert.assertEquals
import org.junit.Test

class PlaceKindsTest {
    @Test fun frenchThunResults() {
        assertEquals("Musée · Thun", localizedPlaceDetail("Museum · Thun", "fr"))
        assertEquals("Localité", localizedPlaceDetail("Town", "fr"))
        assertEquals("Aéroport · Thun", localizedPlaceDetail("Airport · Thun", "fr"))
    }

    @Test fun swissGermanAndItalian() {
        assertEquals("Flugplatz · Thun", localizedPlaceDetail("Airport · Thun", "de-CH"))
        assertEquals("Spital · Bern", localizedPlaceDetail("Hospital · Bern", "de"))
        assertEquals("Museo · Lugano", localizedPlaceDetail("Museum · Lugano", "it"))
    }

    @Test fun restaurantIsNotADiningCar() {
        assertEquals("Restaurant · Bahnhofstrasse 1, Bern", localizedPlaceDetail("Restaurant · Bahnhofstrasse 1, Bern", "de"))
        assertEquals("Ristorante · Bahnhofstrasse 1, Bern", localizedPlaceDetail("Restaurant · Bahnhofstrasse 1, Bern", "it"))
    }

    @Test fun addressAndUnknownKept() {
        assertEquals("Bahnhofstrasse 1, 3600 Thun", localizedPlaceDetail("Bahnhofstrasse 1, 3600 Thun", "fr"))
        assertEquals("Migros · Thun", localizedPlaceDetail("Migros · Thun", "fr"))
        assertEquals("Thun · Museum", localizedPlaceDetail("Thun · Museum", "fr"))
        assertEquals("Something new", localizedPlaceKind("Something new", "fr"))
        assertEquals("", localizedPlaceDetail("", "fr"))
    }

    @Test fun englishAndOtherLanguagesUnchanged() {
        assertEquals("Museum · Thun", localizedPlaceDetail("Museum · Thun", "en"))
        assertEquals("Museum · Thun", localizedPlaceDetail("Museum · Thun", "es"))
        assertEquals("Town", localizedPlaceKind("Town", "zh-CN"))
    }
}
