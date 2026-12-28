package app.omniroute.santiago.camera

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class VisionTest {
    @Test
    fun detectorPaddingDoesNotReusePixelsAndOrderIsBgr() {
        val source = Pixels(2, 1, intArrayOf(0xff112233.toInt(), 0xff446688.toInt()))
        val buffer = FloatArray(12) { -77f }
        source.prepare(ViewBox.Full, 2, 1, 2, 2, Prep.DETECT_VEHICLE, buffer)
        assertArrayEquals(
            floatArrayOf(
                51f,
                136f,
                114f,
                114f,
                34f,
                102f,
                114f,
                114f,
                17f,
                68f,
                114f,
                114f,
            ),
            buffer,
            .001f,
        )
        source.prepare(ViewBox.Full, 1, 1, 1, 1, Prep.DETECT_VEHICLE, buffer)
        assertArrayEquals(floatArrayOf(93.5f, 68f, 42.5f), buffer.take(3).toFloatArray(), .001f)
    }

    @Test
    fun detectorConnectsDotsButDiscardsLowConfidenceNoise() {
        val p = FloatArray(32 * 16)
        for (y in 3..7) {
            for (x in 2..12 step 2) p[y * 32 + x] = .9f
            for (x in 24..28) p[y * 32 + x] = .46f
        }
        val word = textRegions(p, 32, 16).single()
        assertTrue(word.left < 2f / 32 && word.right > 12f / 32)
        assertTrue(word.right < .7f)
        assertTrue(ViewBox.Full.contains(word))
        assertThrows(IllegalArgumentException::class.java) { textRegions(p, 1, 1) }
    }

    @Test
    fun latinCtcRemovesOnlyConsecutiveRepeatsWithNoBlank() {
        val symbols = "Rüüti00\u00000"
        val classes = latinChars.size
        assertEquals(838, classes)
        val data = FloatArray(symbols.length * classes)
        for ((step, symbol) in symbols.withIndex()) {
            val index = latinChars.indexOf(symbol.code)
            assertTrue("Missing character $symbol", index >= 0)
            data[step * classes + index] = .87f
        }
        val (value, score) = readCtc(data)
        assertEquals("Rüti00", value)
        assertEquals(.87f, score, .0001f)
        assertEquals("", readCtc(FloatArray(classes)).first)
    }

    @Test
    fun yoloxRetainsOnlyStrongBusOrTrainAndSuppressesOverlappingDuplicate() {
        val raw = FloatArray(3549 * 85)
        fun detection(index: Int, cls: Int, confidence: Float, x: Float = 0f) {
            val base = index * 85
            raw[base] = x
            raw[base + 2] = 2f
            raw[base + 3] = 2f
            raw[base + 4] = confidence
            raw[base + 5 + cls] = .95f
        }
        detection(52 * 9 + 5, 5, .92f)
        detection(52 * 9 + 6, 6, .8f, -1f)
        detection(52 * 15 + 33, 2, .99f) // car
        detection(52 * 15 + 25, 6, .2f)
        val result = vehicleBoxes(raw, 416f, 300f).single()
        assertEquals(.92f * .95f, result.score, .001f)
        assertEquals(40f / 416, result.box.x, .001f)
        assertEquals(72f / 300, result.box.y, .001f)
    }
}
