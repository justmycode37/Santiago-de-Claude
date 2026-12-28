package app.omniroute.santiago.i18n

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Formats are the exact strings `engine/rust/crates/walk` produces. */
class WalkDirectionsTest {
    private fun de(s: String) = translateDirection(s, "de")

    private fun fr(s: String) = translateDirection(s, "fr")

    private fun it(s: String) = translateDirection(s, "it")

    @Test
    fun departVariants() {
        assertEquals("Richtung Süden gehen", de("Head south"))
        assertEquals("Partez en direction du sud", fr("Head south"))
        assertEquals("Dirigiti verso sud", it("Head south"))
        assertEquals("Partez en direction de l'ouest", fr("Head west"))
        assertEquals("Richtung Nordosten gehen", de("Head north-east"))
        assertEquals("Dirigiti verso sud-ovest", it("Head south-west"))
        assertEquals("Losgehen", de("Start"))
        assertEquals("Partez", fr("Start"))
        assertEquals("Parti", it("Start"))
        assertEquals("Auf Ebene −1 starten, Richtung Westen", de("Start on level −1, heading west"))
        assertEquals("Commencez au niveau 2", fr("Start on level 2"))
        assertEquals("Parti dal livello 0.5, in direzione est", it("Start on level 0.5, heading east"))
        assertEquals("Richtung Osten auf Gasse gehen", de("Head east on Gasse"))
    }

    @Test
    fun walkWithNamesKeepsNamesVerbatim() {
        assertEquals("45 m auf Theatergässchen gehen", de("Walk 45 m along Theatergässchen"))
        assertEquals("Marchez 45 m sur Rue de l'Hôpital", fr("Walk 45 m along Rue de l'Hôpital"))
        assertEquals("Cammina per 45 m lungo Via S. Gottardo", it("Walk 45 m along Via S. Gottardo"))
        assertEquals("120 m durch Shopville (HB) gehen", de("Walk 120 m through Shopville (HB)"))
        assertEquals("Marchez 30 m en traversant Place Saint-François", fr("Walk 30 m across Place Saint-François"))
        assertEquals(
            "200 m unter den Arkaden auf Marktgasse gehen",
            de("Walk 200 m under the arcades along Marktgasse"),
        )
        assertEquals(
            "Cammina per 200 m sotto i portici lungo Via Nassa",
            it("Walk 200 m under the arcades along Via Nassa"),
        )
        assertEquals("8 m gehen", de("Walk 8 m"))
    }

    @Test
    fun walkFixedPlacesAndLevels() {
        assertEquals("50 m durch die Unterführung gehen", de("Walk 50 m through the underpass"))
        assertEquals("50 m durch den Tunnel gehen", de("Walk 50 m through the tunnel"))
        assertEquals("Marchez 15 m par le passage", fr("Walk 15 m through the passage"))
        assertEquals("Cammina per 60 m sulla passerella", it("Walk 60 m across the footbridge"))
        assertEquals("60 m über die Fussgängerbrücke gehen", de("Walk 60 m across the footbridge"))
        assertEquals("Marchez 40 m à travers le hall", fr("Walk 40 m across the hall"))
        assertEquals("40 m über den Platz gehen", de("Walk 40 m across the square"))
        assertEquals("Cammina per 70 m lungo la strada", it("Walk 70 m along the road"))
        assertEquals("25 m unter den Arkaden gehen", de("Walk 25 m under the arcades"))
        assertEquals("Marchez 25 m au niveau −2", fr("Walk 25 m on level −2"))
        assertEquals("30 m auf Bahnhofplatz auf Ebene 1 gehen", de("Walk 30 m along Bahnhofplatz on level 1"))
        assertEquals("45 m dem Perron entlang gehen", de("Walk 45 m along the platform"))
        assertEquals("Marchez 45 m le long du quai", fr("Walk 45 m along the platform"))
        assertEquals("15 m weitergehen", de("Continue for 15 m"))
        assertEquals("Prosegui per 15 m", it("Continue for 15 m"))
    }

    @Test
    fun turnsCombineWithLowercasedBase() {
        assertEquals(
            "Links abbiegen und 45 m auf Theatergässchen gehen",
            de("Turn left and walk 45 m along Theatergässchen"),
        )
        assertEquals(
            "Tournez à droite et traversez Bahnhofstrasse aux feux",
            fr("Turn right and cross Bahnhofstrasse at the traffic lights"),
        )
        assertEquals(
            "Svolta decisamente a sinistra e prendi le scale per salire",
            it("Turn sharp left and take the stairs up"),
        )
        assertEquals(
            "Leicht rechts halten und durch den Eingang ins Gebäude gehen",
            de("Bear right and go through the entrance into the building"),
        )
        assertEquals("Scharf rechts abbiegen und Gebäude verlassen", de("Turn sharp right and exit the building"))
        assertEquals("Tieni la sinistra e prosegui per 20 m", it("Bear left and continue for 20 m"))
        assertEquals("Rechts abbiegen und Bahnhofstrasse überqueren", de("Turn right and cross Bahnhofstrasse"))
        assertEquals("Links abbiegen", de("Turn left"))
        assertEquals("Faites demi-tour", fr("Turn around"))
        assertEquals("Tournez franchement à gauche", fr("Turn sharp left"))
    }

    @Test
    fun crossings() {
        assertEquals("Strasse überqueren", de("Cross the street"))
        assertEquals("Traversez la rue au passage pour piétons", fr("Cross the street at the zebra crossing"))
        assertEquals("Attraversa Corso Elvezia al semaforo", it("Cross Corso Elvezia at the traffic lights"))
        assertEquals("Limmatquai auf dem Fussgängerstreifen überqueren", de("Cross Limmatquai at the zebra crossing"))
        assertEquals("rue du Rhône beim Lichtsignal überqueren", de("Cross rue du Rhône at the traffic lights"))
    }

    @Test
    fun stairsRampsEscalatorsLifts() {
        assertEquals("Treppe zu Ebene −1 hinuntergehen (24 Stufen)", de("Take the stairs down to level −1 (24 steps)"))
        assertEquals("Treppe nehmen (1 Stufe)", de("Take the stairs (1 step)"))
        assertEquals("Prenez l'escalier pour monter jusqu'au rez-de-chaussée", fr("Take the stairs up to ground level"))
        assertEquals("Prendi le scale per scendere (12 gradini)", it("Take the stairs down (12 steps)"))
        assertEquals(
            "Rampe neben der Treppe zum Erdgeschoss hinaufgehen (15 m)",
            de("Take the ramp beside the stairs up to ground level (15 m)"),
        )
        assertEquals("Prenez la rampe pour descendre", fr("Take the ramp down"))
        assertEquals("Rolltreppe zu Ebene 1 hinauffahren", de("Take the escalator up to level 1"))
        assertEquals(
            "Prendi la scala mobile per scendere fino al livello −2",
            it("Take the escalator down to level −2"),
        )
        assertEquals("Rollband nehmen (80 m)", de("Take the moving walkway (80 m)"))
        assertEquals("Lift zu Ebene 3 hinauffahren", de("Take the lift up to level 3"))
        assertEquals(
            "Prenez l'ascenseur pour descendre jusqu'au rez-de-chaussée",
            fr("Take the lift down to ground level"),
        )
        assertEquals("Lift Richtung Pfingstweidstrasse nehmen", de("Take the lift to Pfingstweidstrasse"))
        assertEquals("Prendi l'ascensore", it("Take the lift"))
    }

    @Test
    fun eventsJumpsAndArrival() {
        assertEquals("Unterführung betreten", de("Enter the underpass"))
        assertEquals("Entrez dans le bâtiment", fr("Enter the building"))
        assertEquals("Esci dal sottopassaggio", it("Leave the underpass"))
        assertEquals(
            "Zu Ebene 2 hinaufgehen (Treppe oder Lift nicht erfasst)",
            de("Go up to level 2 (stairs or lift not mapped)"),
        )
        assertEquals(
            "Descendez jusqu'au rez-de-chaussée (escalier ou ascenseur non cartographié)",
            fr("Go down to ground level (stairs or lift not mapped)"),
        )
        assertEquals(
            "Cambia piano qui (scale o ascensore non mappati)",
            it("Change floor here (stairs or lift not mapped)"),
        )
        assertEquals("Ankunft am Ziel", de("Arrive at your destination"))
        assertEquals("Arrivée à destination au niveau −1", fr("Arrive at your destination on level −1"))
        assertEquals("Arrivo a destinazione", it("Arrive at your destination"))
    }

    @Test
    fun regionTagsAccepted() {
        assertEquals("Richtung Süden gehen", translateDirection("Head south", "de-CH"))
        assertEquals("Partez", translateDirection("Start", "fr_CH"))
    }

    @Test
    fun unknownInputAndLanguagesReturnNull() {
        assertNull(translateDirection("Head south", "en"))
        assertNull(translateDirection("Head south", "es"))
        assertNull(de(""))
        assertNull(de("Head up"))
        assertNull(de("Walk 45 meters along X"))
        assertNull(de("Walk 45 m beside Theatergässchen"))
        assertNull(de("Walk 45 m along "))
        assertNull(de("Take the stairs sideways"))
        assertNull(de("Turn left and fly"))
        assertNull(de("Turn left and"))
        assertNull(de("Cross "))
        assertNull(de("Headsouth"))
        assertNull(de("Arrive at your destination soon"))
        assertNull(de("Take the escalator to Bahnhofstrasse"))
        assertNull(de("Some free text from a station sign"))
    }
}
