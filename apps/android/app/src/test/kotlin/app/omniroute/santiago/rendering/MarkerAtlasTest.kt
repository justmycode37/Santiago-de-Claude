package app.omniroute.santiago.rendering

import android.graphics.Bitmap
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class MarkerAtlasTest {
    private fun bitmap(width: Int, height: Int) = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)

    @Test
    fun everySpriteGetsItsOwnPlaceOnceAndItsPixelsAreQueuedForTheRenderThread() {
        val atlas = MarkerAtlas(initialSize = 256, maxSize = 256)
        var made = 0
        val a =
            atlas.slot("a") {
                made++
                Triple(bitmap(100, 40), 50f, 20f)
            }
        val b =
            atlas.slot("b") {
                made++
                Triple(bitmap(100, 40), 50f, 20f)
            }
        assertEquals(0, a)
        assertEquals(1, b)
        // A sprite already placed is not made again.
        assertEquals(
            a,
            atlas.slot("a") {
                made++
                null
            },
        )
        assertEquals(2, made)
        assertEquals(-1, atlas.slot("none") { null })

        val table = atlas.table
        val first = MarkerSprite()
        val second = MarkerSprite()
        assertTrue(atlas.sprite(table, a, first))
        assertTrue(atlas.sprite(table, b, second))
        assertEquals(50f, first.width, 0f)
        assertEquals(20f, first.height, 0f)
        // Side by side with empty pixels between, inside the texture.
        assertEquals(MarkerAtlas.PAD / 256f, first.u0, 1e-6f)
        assertEquals((MarkerAtlas.PAD + 100) / 256f, first.u1, 1e-6f)
        assertTrue(second.u0 >= first.u1 + MarkerAtlas.PAD / 256f)
        assertTrue(second.u1 <= 1f && second.v1 <= 1f)
        assertFalse(atlas.sprite(table, -1, first))
        assertFalse(atlas.sprite(table, 7, first))
        assertSame(atlas.bitmap(a), atlas.bitmap(a))
        assertNull(atlas.bitmap(5))

        // The render thread gets the emptying of the texture first, then both sprites.
        val ops = ArrayList<MarkerAtlas.Op>()
        atlas.drain(atlas.generation, ops)
        assertEquals(3, ops.size)
        assertNull(ops[0].bitmap)
        assertEquals(256, ops[0].size)
        assertSame(atlas.bitmap(a), ops[1].bitmap)
        ops.clear()
        atlas.drain(atlas.generation, ops)
        assertTrue(ops.isEmpty())
    }

    @Test
    fun aFullAtlasGrowsIntoANewGenerationAndForgetsTheOldPlaces() {
        val atlas = MarkerAtlas(initialSize = 128, maxSize = 256)
        assertEquals(0, atlas.slot("a") { Triple(bitmap(100, 60), 50f, 30f) })
        assertEquals(1, atlas.slot("b") { Triple(bitmap(100, 60), 50f, 30f) })
        assertFalse(atlas.overflowed)
        // No third shelf in 128 pixels.
        assertEquals(-1, atlas.slot("c") { Triple(bitmap(100, 60), 50f, 30f) })
        assertTrue(atlas.overflowed)
        val old = atlas.table

        atlas.reset()
        assertFalse(atlas.overflowed)
        assertEquals(old.generation + 1, atlas.generation)
        assertEquals(256, atlas.table.size)
        // A scene of the generation before keeps reading its own table.
        assertEquals(128, old.size)
        for (key in listOf("a", "b", "c")) assertTrue(atlas.slot(key) { Triple(bitmap(100, 60), 50f, 30f) } >= 0)
        assertFalse(atlas.overflowed)

        // What was queued for the old texture is void: a scene of the old generation uploads nothing,
        // a scene of the new one starts from an empty texture of the new size.
        val ops = ArrayList<MarkerAtlas.Op>()
        atlas.drain(old.generation, ops)
        assertTrue(ops.isEmpty())
        atlas.drain(atlas.generation, ops)
        assertEquals(4, ops.size)
        assertNull(ops[0].bitmap)
        assertEquals(256, ops[0].size)

        // At its largest it is emptied without growing; a sprite larger than the texture never has a place.
        atlas.reset()
        assertEquals(256, atlas.table.size)
        assertEquals(-1, atlas.slot("huge") { Triple(bitmap(300, 10), 150f, 5f) })
        assertFalse(atlas.overflowed)
    }
}
