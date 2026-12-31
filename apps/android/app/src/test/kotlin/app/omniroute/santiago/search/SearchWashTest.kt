package app.omniroute.santiago.search

import androidx.compose.ui.graphics.Color
import org.junit.Assert.assertEquals
import org.junit.Test

/** The faint fills of Search. */
class SearchWashTest {
    @Test
    fun washesKeepTheirStrengthInBothThemes() {
        for (p in listOf(searchPalette(dark = false), searchPalette(dark = true))) {
            assertEquals(p.openGreen.copy(alpha = if (p.dark) 0.18f else 0.12f), p.openWash)
            assertEquals(p.alert.copy(alpha = if (p.dark) 0.16f else 0.08f), p.alertWash)
            assertEquals(p.alert.copy(alpha = 0.16f), p.alertDiscWash)
            assertEquals(p.hair.copy(alpha = 0.35f), p.skeletonGlint)
        }
        assertEquals(Color(0xFFF2F2F7), searchPalette(dark = false).pressed)
        assertEquals(Color(0xFF3A3A3C), searchPalette(dark = true).pressed)
    }
}
