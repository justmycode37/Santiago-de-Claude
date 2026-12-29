package app.omniroute.santiago

import androidx.compose.ui.unit.IntOffset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PinPreviewTest {
    @Test
    fun aTapKeepsThePinVisibleAndTheCardBetweenSearchAndMapBar() {
        fun position(x: Int, y: Int) = popupOrigin(IntOffset(x, y), 320, 268, 412, 78, 748, 17)
        assertEquals(IntOffset(46, 162), position(206, 145))
        assertEquals(IntOffset(46, 365), position(206, 650))
        assertEquals(0, position(18, 145).x)
        assertEquals(92, position(398, 145).x)
        for (y in -80..900 step 4) {
            val pos = position(206, y)
            assertTrue(pos.y >= 78 && pos.y + 268 <= 748)
            assertTrue(y <= pos.y - 17 || y >= pos.y + 268 + 17)
        }
    }
}
