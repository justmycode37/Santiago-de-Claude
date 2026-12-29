package app.omniroute.santiago

import android.content.ComponentCallbacks2
import app.omniroute.santiago.community.AssetSource
import app.omniroute.santiago.community.PlaceStore
import app.omniroute.santiago.community.SampleRow
import app.omniroute.santiago.community.indexJson
import app.omniroute.santiago.community.tileJson
import app.omniroute.santiago.i18n.TranslationAssets
import app.omniroute.santiago.map.BaseMap
import app.omniroute.santiago.map.StyleKey
import app.omniroute.santiago.terrain.TerrainStopIndexCache
import java.io.ByteArrayInputStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class MemoryTrimTest {
    @Test
    fun uiHiddenTrimsInactiveOfflineDictionariesWithoutBreakingReload() {
        val de = TranslationAssets.immediateOfflineDictionary("de")
        val fr = TranslationAssets.immediateOfflineDictionary("fr")
        assertTrue(de.isNotEmpty())
        assertTrue(fr.isNotEmpty())

        MemoryTrim.onUiHidden(StyleKey.of(BaseMap.NIGHT, dark = true))

        // Dictionaries reload seamlessly after trimming.
        assertEquals(de, TranslationAssets.immediateOfflineDictionary("de"))
        assertEquals(fr, TranslationAssets.immediateOfflineDictionary("fr"))
    }

    @Test
    fun placeStoreTrimCacheEvictsTilesAndReloadsCleanly() {
        var tileReads = 0
        val idx =
            indexJson(
                "v1",
                listOf(listOf("toilets", "wc", 2, "Public toilet")),
                listOf(listOf("t1", 7.375, 46.875, 7.5, 47.0, 1)),
            )
        val tile = tileJson("v1", listOf(SampleRow(7.439, 46.948, 0, "Bern WC")))
        val store =
            PlaceStore(
                AssetSource { path ->
                    val body =
                        when (path) {
                            "public/map-places/index.json" -> idx
                            "public/map-places/t1.c.json" -> {
                                tileReads++
                                tile
                            }
                            else -> error("Unexpected asset: $path")
                        }
                    ByteArrayInputStream(body.toByteArray(Charsets.UTF_8))
                },
            )

        assertEquals(1, store.tile("t1")?.size)
        assertEquals(1, store.tile("t1")?.size)
        assertEquals(1, tileReads)

        store.trimCache(0)
        assertEquals(1, store.tile("t1")?.size)
        assertEquals(2, tileReads)
    }

    @Test
    fun onTrimMemoryHandlesUiHiddenAndBackgroundCleanly() {
        TerrainStopIndexCache.overrideForTest(null)
        MemoryTrim.onTrimMemory(ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN, StyleKey.of(BaseMap.DAY, dark = false))
        MemoryTrim.onTrimMemory(ComponentCallbacks2.TRIM_MEMORY_BACKGROUND, StyleKey.of(BaseMap.DAY, dark = false))
        assertNull(TerrainStopIndexCache.peek())
    }
}
