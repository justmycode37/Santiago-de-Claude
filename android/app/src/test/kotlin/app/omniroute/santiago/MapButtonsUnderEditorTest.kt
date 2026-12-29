package app.omniroute.santiago

import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.appearanceSheetSide
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MapButtonsUnderEditorTest {
    @Test
    fun sideSheetNeverLeavesRoomForTheButtons() {
        assertFalse(mapButtonsClearOfEditor(840.dp, 640.dp, bottom = 0.dp))
        assertFalse(mapButtonsClearOfEditor(1280.dp, 800.dp, bottom = 218.dp))
    }

    @Test
    fun bottomSheetKeepsButtonsOnlyWellAboveIt() {
        assertTrue(mapButtonsClearOfEditor(412.dp, 892.dp, bottom = 218.dp))
        assertFalse(mapButtonsClearOfEditor(360.dp, 640.dp, bottom = 258.dp))
    }

    @Test
    fun plannerKeepsItsWidthBesideTheSideSheet() {
        for (width in listOf(560.dp, 700.dp, 840.dp, 1280.dp, 1920.dp)) {
            val planner = width - 12.dp - appearanceSheetSide(width, 400.dp, 0.dp)
            assertTrue("$width leaves $planner", planner >= 200.dp)
        }
    }
}
