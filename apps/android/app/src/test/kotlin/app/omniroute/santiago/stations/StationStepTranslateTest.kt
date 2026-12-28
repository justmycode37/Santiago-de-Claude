package app.omniroute.santiago.stations

import app.omniroute.santiago.i18n.instructionTranslation
import app.omniroute.santiago.transfers.PLATFORM_CHANGED
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Offline de/fr/it wording of the station router's English steps, notices and labels. */
class StationStepTranslateTest {
    private fun t(en: String, lang: String) = translateStationStep(en, lang)

    @Test
    fun englishAndOtherLanguagesAreLeftToTr() {
        assertNull(t("Walk 40 m", "en"))
        assertNull(t("Walk 40 m", "es"))
        assertNull(t("Something the router never says", "de"))
        assertNull(t("", "fr"))
    }

    @Test
    fun walkingSteps() {
        assertEquals("40 m gehen", t("Walk 40 m", "de"))
        assertEquals(
            "Links abbiegen und 120 m durch die Unterführung gehen",
            t("Turn left and walk 120 m through the underpass", "de"),
        )
        assertEquals(
            "80 m über Gleis 7 bis Sektor B geradeaus weitergehen",
            t("Keep straight on for 80 m along platform 7 to sector B", "de"),
        )
        assertEquals("Marcher 1,2 km", t("Walk 1.2 km", "fr"))
        assertEquals(
            "Tourner à droite et marcher 30 m par le passage souterrain",
            t("Turn right and walk 30 m through the underpass", "fr"),
        )
        assertEquals(
            "Continuer tout droit sur 50 m le long de la voie 3 jusqu'au secteur C",
            t("Keep straight on for 50 m along platform 3 to sector C", "fr"),
        )
        assertEquals("Camminare per 60 m attraverso Shopville", t("Walk 60 m through Shopville", "it"))
        assertEquals(
            "Proseguire dritto per 20 m lungo il binario 41/42",
            t("Keep straight on for 20 m along platform 41/42", "it"),
        )
        assertEquals("70 m durch Ebene −3 gehen", t("Walk 70 m through level −3", "de-CH"))
        assertEquals(
            "Marcher 40 m à travers la terrasse de l'université",
            t("Walk 40 m across the University terrace", "fr"),
        )
    }

    /** "Gleis changed. Check the station signs …": the whole sentence is in the dictionary. */
    @Test
    fun aSentenceThatStartsWithPlatformIsNoPlatform() {
        for (lang in listOf("de", "fr", "it")) {
            assertNull(t(PLATFORM_CHANGED, lang))
            assertNull(instructionTranslation(PLATFORM_CHANGED, lang))
        }
    }

    @Test
    fun unknownGenericPlaceFallsBack() {
        assertNull(t("Walk 40 m through the Sihlpost hall", "de"))
    }

    @Test
    fun verticalSteps() {
        assertEquals(
            "Die Rolltreppe nach unten zur Unterführung nehmen",
            t("Take the escalator down to the underpass", "de"),
        )
        assertEquals(
            "Links abbiegen und den Lift nach oben zu Gleis 7 nehmen",
            t("Turn left and take the lift up to platform 7", "de"),
        )
        assertEquals("Prendre l'escalier pour monter jusqu'à la voie 7", t("Take the stairs up to platform 7", "fr"))
        assertEquals(
            "Prendre l'escalier pour monter jusqu'au niveau de la rue",
            t("Take the stairs up to street level", "fr"),
        )
        assertEquals(
            "Prendere la scala mobile per scendere fino al sottopassaggio",
            t("Take the escalator down to the underpass", "it"),
        )
        assertEquals("Prendere i gradini", t("Take the steps", "it"))
    }

    @Test
    fun arriveLabels() {
        assertEquals("Gleis 7, Sektor B", t("Platform 7, sector B", "de"))
        assertEquals("Voie 7, secteurs A–C", t("Platform 7, sectors A–C", "fr"))
        assertEquals("Auf Gleis 4 bleiben", t("Stay on platform 4", "de"))
        assertEquals("Vous êtes à destination", t("You are at the destination", "fr"))
        assertEquals(
            "Binario 3 è di fronte, sullo stesso marciapiede",
            t("Platform 3 is across the same platform", "it"),
        )
        assertEquals("Ankunft", t("Arrive", "de"))
    }

    @Test
    fun noticesClosuresAndAccessibility() {
        assertEquals(
            "Kein stufenloser Weg hierher: diese Route hat Treppen und eine Rolltreppe. Diese Route führt so nah wie möglich heran.",
            t(
                "No step-free way here: this route has stairs and an escalator. This route goes as close as it can.",
                "de",
            ),
        )
        assertEquals(
            "Der Lift ist gesperrt, wieder offen ab 3. März.",
            t("The lift is closed, reopens on 3 Mar.", "de"),
        )
        assertEquals("L'escalier sur le chemin est fermé.", t("The stairs on the way are closed.", "fr"))
        assertEquals("Le scale sono chiuse.", t("The stairs are closed.", "it"))
        assertEquals("Gleis 7 ist gesperrt.", t("Platform 7 is closed.", "de"))
        // a free note or area name is not a template
        assertNull(t("Shopville is closed.", "de"))
    }

    @Test
    fun stationConstructionAndWorksNoticesKeepProperNouns() {
        assertEquals(
            "Travaux dans le passage souterrain principal : suivez la signalétique sur place",
            t("Construction in the main underpass: follow the signs on site", "fr"),
        )
        assertEquals(
            "Bauarbeiten in der Hauptunterführung: Bitte der Signalisation vor Ort folgen",
            t("Construction in the main underpass: follow the signs on site", "de"),
        )
        assertEquals(
            "Lavori nel sottopassaggio principale: seguire la segnaletica sul posto",
            t("Construction in the main underpass: follow the signs on site", "it"),
        )
        assertEquals(
            "La voie 3/4 est fermée pour travaux jusqu'au 13 décembre 2026",
            t("Platform 3/4 is closed for works until 13 December 2026", "fr"),
        )
        assertEquals(
            "Gleis 1 ist wegen Bauarbeiten bis Anfang 2029 gesperrt",
            t("Track 1 is closed for works until early 2029", "de"),
        )
        assertEquals(
            "Voies 21/22 : l'escalier Sihl est fermé jusqu'au 22 décembre. Les deux escalators sont ouverts.",
            t("Tracks 21/22: the Sihl stairs are closed through 22 December. Both escalators are open.", "fr"),
        )
    }

    @Test
    fun assumedStart() {
        assertEquals("von der Treppe bei Sektor B", t("from the stairs at sector B", "de"))
        assertEquals("depuis le secteur A", t("from sector A", "fr"))
        assertEquals("dalle scale al settore B", t("from the stairs at sector B", "it"))
        assertEquals("fino all'ascensore", t("to the lift", "it"))
    }

    @Test
    fun contractions() {
        assertEquals("jusqu'au quai", contractFr("jusqu'à", "le quai"))
        assertEquals("le long des quais", contractFr("le long de", "les quais"))
        assertEquals("le long de Shopville", contractFr("le long de", "Shopville"))
        assertEquals("fino ai negozi", contractIt("fino a", "i negozi"))
        assertEquals("nel sottopassaggio principale", contractIt("in", "il sottopassaggio principale"))
    }
}
