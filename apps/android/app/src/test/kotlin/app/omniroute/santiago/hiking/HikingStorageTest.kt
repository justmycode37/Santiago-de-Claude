package app.omniroute.santiago.hiking

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class HikingStorageTest {

    @get:Rule val tempFolder = TemporaryFolder()

    private fun sampleHike(id: String = "g:test1", name: String = "Gurten"): Hike =
        Hike(
            id = id,
            name = name,
            stretch = "Wabern – Gurten",
            points =
                listOf(
                    HikePoint(7.441, 46.919, 550.5),
                    HikePoint(7.445, 46.922, null),
                    HikePoint(7.449, 46.926, 858.0),
                ),
        )

    @Test
    fun serializeAndParseRoundTripPreservesSchemaAndPoints() {
        val h1 = sampleHike("g:a1", "Gurten").copy(gapKm = 0.125)
        val h2 = sampleHike("g:a2", "Uetliberg").copy(stretch = "")
        val json = serializeHikesJson(listOf(h1, h2))
        val restored = parseHikesJson(json)
        assertEquals(2, restored.size)
        assertEquals(h1, restored[0])
        assertEquals(h2, restored[1])
        assertNull(restored[0].points[1].ele)
    }

    @Test
    fun parseHikesJsonDropsMalformedEntriesWithoutLosingValidOnes() {
        val raw =
            """
            [
              {"id":"g:good1","name":"Valid","stretch":"A – B","points":[[7.4,46.9,500],[7.5,47.0]]},
              {"id":"s:2.09","name":"SignedNotAllowed","stretch":"","points":[[7.4,46.9],[7.5,47.0]]},
              {"id":"g:onept","name":"TooShort","stretch":"","points":[[7.4,46.9]]},
              {"id":"g:badcoord","name":"OutOfBounds","stretch":"","points":[[181.0,46.9],[7.5,47.0]]},
              {"id":"g:good1","name":"DuplicateId","stretch":"","points":[[7.4,46.9],[7.5,47.0]]},
              "not-an-object",
              {"id":"g:good2","name":"Also Valid","stretch":"","points":[[8.5,47.3],[8.6,47.4,610.2]]}
            ]
            """
                .trimIndent()
        val parsed = parseHikesJson(raw)
        assertEquals(2, parsed.size)
        assertEquals("g:good1", parsed[0].id)
        assertEquals("g:good2", parsed[1].id)
        assertEquals(610.2, parsed[1].points[1].ele!!, 1e-6)
    }

    @Test
    fun fileHikeStorePersistsUpdatesDeletesAndEnforcesQuota() {
        val storeFile = File(tempFolder.root, "hiking_hikes.json")
        val store = FileHikeStore(storeFile, maxChars = 600)

        assertTrue(store.load().isEmpty())

        val h1 = sampleHike("g:h1", "First")
        assertEquals(StorageWriteResult.Saved, store.saveAll(listOf(h1)))
        assertEquals(listOf(h1), store.load())

        val renamed = h1.copy(name = "First Renamed")
        assertEquals(StorageWriteResult.Saved, store.saveAll(listOf(renamed)))
        assertEquals("First Renamed", store.load().single().name)

        // Exceed small quota -> QuotaExceeded and previous data remains intact on disk
        val many = List(15) { i -> sampleHike("g:bulk$i", "Hike Number $i") }
        assertEquals(StorageWriteResult.QuotaExceeded, store.saveAll(many))
        assertEquals(listOf(renamed), store.load())

        // Delete all
        assertEquals(StorageWriteResult.Saved, store.saveAll(emptyList()))
        assertTrue(store.load().isEmpty())
    }

    @Test
    fun newImportedHikeIdUsesGPrefixAndRandomSuffix() {
        val a = newImportedHikeId(1_700_000_000_000L)
        val b = newImportedHikeId(1_700_000_000_000L)
        assertTrue(a.startsWith("g:"))
        assertTrue(b.startsWith("g:"))
        assertNotEquals(a, b)
    }
}
