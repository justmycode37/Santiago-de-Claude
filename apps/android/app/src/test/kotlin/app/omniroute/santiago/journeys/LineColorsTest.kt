package app.omniroute.santiago.journeys

import kante.v1.Mode
import org.junit.Assert.*
import org.junit.Test

class LineColorsTest {
    @get:org.junit.Rule val lineRules = app.omniroute.santiago.kante.SharedRules.use()

    @Test
    fun lineLabelsAvoidDuplicatePrefixes() {
        assertEquals("4", lineLabel(testLine()))
        assertEquals("63", lineLabel(testLine(Mode.MODE_BUS, "B", "000063")))
        assertEquals("S1", lineLabel(testLine(Mode.MODE_RAIL, "S", "S1")))
        assertEquals("IC 61", lineLabel(testLine(Mode.MODE_RAIL, "IC", "IC61")))
        assertEquals("R 8", lineLabel(testLine(Mode.MODE_RAIL, "B", "8")))
        assertEquals("IC", lineLabel(testLine(Mode.MODE_RAIL, "IC", "–")))
    }

    @Test
    fun operatorColoursAreAvailableWithoutStartupLoading() {
        assertEquals("#D89D3E", lineColors(testLine(name = "6", operator = "Verkehrsbetriebe Zürich")).bg)
        assertEquals("#FDC300", lineColors(testLine(name = "9", operator = "Städtische Verkehrsbetriebe Bern")).bg)
    }

    @Test
    fun matchingNormalizesOperatorsAndNumbersAndRespectsDirection() {
        val table =
            mapOf(
                "städtische verkehrsbetriebe bern" to mapOf("9" to "FDC210"),
                "sbb" to mapOf("S3" to "012345@Wetzikon ZH;Bülach|FAC223@Laufen;Olten"),
                "postauto" to mapOf("*" to "FECA00"),
            )
        val bern = testLine(name = "009", operator = "  Städtische Verkehrsbetriebe BERN ")
        assertEquals("#FDC210", colorsFor(bern, "Wabern", table).bg)
        val line = testLine(Mode.MODE_RAIL, "S", "S3", "SBB")
        assertEquals("#012345", colorsFor(line, "Bülach", table).bg)
        assertEquals("#FAC223", colorsFor(line, "Somewhere | Laufen", table).bg)
        assertEquals("#5B6370", colorsFor(line, "Unknown", table).bg)
        val rural = testLine(Mode.MODE_BUS, "B", "99999", "PostAuto")
        assertEquals("#FECA00", colorsFor(rural, "", table).bg)
        assertEquals("#EB0000", colorsFor(testLine(Mode.MODE_RAIL, "IC", "3", "SBB"), "Olten", table).bg)
    }

    @Test
    fun badgesAndMapLinesRemainLegibleOnLightAndDarkSurfaces() {
        assertEquals(LineColors("#FFFFFF", "#14161A", "#14161A", "#FFFFFF", edge = "#959698"), colorsOf(0xFFFFFF))
        assertEquals(LineColors("#000000", "#FFFFFF", "#000000", "#FFFFFF", darkEdge = "#737373"), colorsOf(0x000000))
        assertEquals(LineColors("#FDC210", "#14161A", "#FDC210", "#FDC210"), colorsOf(0xFDC210))
        assertEquals("#370033", colorsOf(0xFFF9D1, 0x370033).fg)
        assertEquals("#14161A", colorsOf(0xFFF9D1, 0xFFFFFF).fg)
    }
}
