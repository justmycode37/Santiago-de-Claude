package app.omniroute.santiago.community

import java.io.File
import java.io.InputStream
import java.util.concurrent.atomic.AtomicInteger
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeNotNull
import org.junit.Test

class PlaceStoreTest {
    private class CountingAssets(private val inner: AssetSource) : AssetSource {
        val opens = AtomicInteger(0)

        override fun open(path: String): InputStream {
            opens.incrementAndGet()
            return inner.open(path)
        }
    }

    private val cats =
        listOf(
            listOf("rest", "bench", 5, "Bench"),
            listOf("toilets", "wc", 2, "Public toilet"),
            listOf("toilets", "wc", 4, "Customer toilet"),
            listOf("water", "drop", 3, "Drinking water"),
            listOf("water", "drop", 4, "Shower"),
            listOf("health", "cross", 2, "Clinic"),
            listOf("kids", "child", 4, "Kindergarten"),
            listOf("shops", "cart", 2, "Supermarket"),
        )

    private fun storeWithRows(rows: List<SampleRow>, keep: Int = 24): Pair<PlaceStore, CountingAssets> {
        val sorted = rows.sortedBy { it.category }
        val mem = MemoryAssets()
        mem["public/map-places/index.json"] =
            indexJson(
                "v1",
                cats,
                listOf(listOf("bern-test", 7.375, 46.875, 7.5, 47.0, sorted.size)),
                listOf("OpenStreetMap", "Stadt Bern"),
            )
        mem["public/map-places/bern-test.c.json"] = tileJson("v1", sorted)
        val counting = CountingAssets(mem)
        return PlaceStore(counting, keep = keep) to counting
    }

    @Test
    fun `placeAt and cachedPlaceAt support optional group and fail on wrong group`() {
        val (store, assets) =
            storeWithRows(
                listOf(
                    SampleRow(7.4390, 46.9480, 0, null), // rest / Bench
                    SampleRow(
                        7.4390,
                        46.9480,
                        1,
                        "Bahnhofplatz WC",
                        mapOf("f" to "yes", "pr" to "CHF 1.00"),
                    ), // toilets
                    SampleRow(7.4390, 46.9480, 5, "Medbase", mapOf("a" to "Bahnhofplatz 1")), // health
                ),
            )

        // Cold: cachedPlaceAt does zero I/O.
        assertNull(store.cachedPlaceAt(7.4390, 46.9480, group = "toilets"))
        assertEquals(0, assets.opens.get())

        // Warm load via placeAt(group = ...).
        val toilet = store.placeAt(7.4390, 46.9480, group = "toilets")
        assertNotNull(toilet)
        assertEquals("toilets", toilet!!.category.group)
        assertEquals("Bahnhofplatz WC", toilet.row.name)
        val opensAfterLoad = assets.opens.get()
        assertEquals(2, opensAfterLoad)

        // Warm lookups are zero-I/O and resolve each co-located group cleanly.
        val bench = store.cachedPlaceAt(7.4390, 46.9480, group = "rest")
        assertNotNull(bench)
        assertEquals("Bench", bench!!.category.label)

        val clinic = store.cachedPlaceAt(7.4390, 46.9480, group = "health", expectedName = "Medbase")
        assertNotNull(clinic)
        assertEquals("Clinic", clinic!!.category.label)

        // Wrong group MUST fail even when a row with the expected name exists in another group.
        assertNull(store.cachedPlaceAt(7.4390, 46.9480, group = "water", expectedName = "Bahnhofplatz WC"))
        assertNull(store.placeAt(7.4390, 46.9480, group = "water", expectedName = "Medbase"))

        // Backwards-compatible 2-arg calls still resolve without group or expectedName.
        assertNotNull(store.cachedPlaceAt(7.4390, 46.9480))
        assertNotNull(store.placeAt(7.4390, 46.9480))
        assertEquals(opensAfterLoad, assets.opens.get())
    }

    @Test
    fun `co-located rows in the same group disambiguate by name and fall back to group`() {
        val (store, _) =
            storeWithRows(
                listOf(
                    SampleRow(7.434042, 46.940137, 6, "Sulgenbach I", mapOf("a" to "Haus 1")),
                    SampleRow(7.434042, 46.940137, 6, "Sulgenbach II", mapOf("a" to "Haus 2")),
                    SampleRow(7.434042, 46.940137, 6, "Sulgenbach III", mapOf("a" to "Haus 3")),
                    SampleRow(7.441000, 46.950000, 1, "Bahnhofplatz WC", mapOf("a" to "Named")),
                    SampleRow(7.441000, 46.950000, 1, null, mapOf("a" to "Unnamed")),
                ),
            )

        val second = store.placeAt(7.434042, 46.940137, group = "kids", expectedName = "Sulgenbach II")
        assertEquals("Sulgenbach II", second!!.row.name)
        assertEquals("Haus 2", second.row.text("a"))

        val thirdCi = store.cachedPlaceAt(7.434042, 46.940137, group = "kids", expectedName = "sulgenbach iii")
        assertEquals("Sulgenbach III", thirdCi!!.row.name)

        // Localized / unmatched name still falls back to a row of the requested group at that point.
        val fallback = store.cachedPlaceAt(7.434042, 46.940137, group = "kids", expectedName = "Kindergarten Nord")
        assertNotNull(fallback)
        assertEquals("kids", fallback!!.category.group)

        // Unnamed vs named in the same group: category label matches the unnamed row.
        val unnamed = store.cachedPlaceAt(7.441000, 46.950000, group = "toilets", expectedName = "Public toilet")
        assertNull(unnamed!!.row.name)
        assertEquals("Unnamed", unnamed.row.text("a"))

        val named = store.cachedPlaceAt(7.441000, 46.950000, group = "toilets", expectedName = "Bahnhofplatz WC")
        assertEquals("Bahnhofplatz WC", named!!.row.name)
        assertEquals("Named", named.row.text("a"))
    }

    @Test
    fun `duplicate names across same coordinate, different groups, and different coordinates resolve cleanly`() {
        val (store, _) =
            storeWithRows(
                listOf(
                    // Same name, same group, same coordinate (e.g. Camping Eichholz drinking water + shower)
                    SampleRow(7.4560, 46.9290, 3, "Camping Eichholz", mapOf("a" to "Strandweg 49")),
                    SampleRow(7.4560, 46.9290, 4, "Camping Eichholz", mapOf("a" to "Strandweg 49 Shower")),
                    // Same name, DIFFERENT group, same coordinate (e.g. Medbase Clinic + Medbase Customer toilet)
                    SampleRow(7.438823, 46.946622, 5, "Medbase", mapOf("a" to "Clinic wing")),
                    SampleRow(7.438823, 46.946622, 2, "Medbase", mapOf("a" to "Toilet wing")),
                    // Duplicate names at DIFFERENT coordinates in the same tile
                    SampleRow(7.4400, 46.9480, 7, "Coop", mapOf("a" to "Marktgasse 24")),
                    SampleRow(7.4450, 46.9520, 7, "Coop", mapOf("a" to "Spitalgasse 3")),
                ),
            )

        val water = store.placeAt(7.4560, 46.9290, group = "water", expectedName = "Camping Eichholz")
        val waterCached = store.cachedPlaceAt(7.4560, 46.9290, group = "water", expectedName = "Camping Eichholz")
        assertNotNull(water)
        assertEquals(water!!.row.lon, waterCached!!.row.lon, 1e-9)
        assertEquals(water.category.label, waterCached.category.label)
        assertEquals("Drinking water", water.category.label)

        val clinic = store.cachedPlaceAt(7.438823, 46.946622, group = "health", expectedName = "Medbase")
        assertEquals("Clinic", clinic!!.category.label)
        assertEquals("Clinic wing", clinic.row.text("a"))

        val toilet = store.cachedPlaceAt(7.438823, 46.946622, group = "toilets", expectedName = "Medbase")
        assertEquals("Customer toilet", toilet!!.category.label)
        assertEquals("Toilet wing", toilet.row.text("a"))
        assertNull(store.cachedPlaceAt(7.438823, 46.946622, group = "shops", expectedName = "Medbase"))

        val coopA = store.cachedPlaceAt(7.4400, 46.9480, group = "shops", expectedName = "Coop")
        val coopB = store.cachedPlaceAt(7.4450, 46.9520, group = "shops", expectedName = "Coop")
        assertEquals("Marktgasse 24", coopA!!.row.text("a"))
        assertEquals("Spitalgasse 3", coopB!!.row.text("a"))
    }

    @Test
    fun `coordinate tolerance handles rounding boundaries and rejects non-finite coordinates`() {
        val (store, _) =
            storeWithRows(
                listOf(SampleRow(7.439000, 46.948000, 1, "Bahnhofplatz WC")),
            )
        assertNotNull(store.placeAt(7.439000, 46.948000, group = "toilets"))

        // Offset > 0.5µ° but < 6e-7 crosses Math.round boundary; index must still find it.
        assertNotNull(store.cachedPlaceAt(7.43900055, 46.94800055, group = "toilets"))
        assertNotNull(store.cachedPlaceAt(7.43899945, 46.94799945, group = "toilets"))

        // Offset >= 6e-7 must not match.
        assertNull(store.cachedPlaceAt(7.43900065, 46.948000, group = "toilets"))
        assertNull(store.cachedPlaceAt(7.439000, 46.94800065, group = "toilets"))

        // Non-finite coordinates fail cleanly.
        assertNull(store.cachedPlaceAt(Double.NaN, 46.948))
        assertNull(store.cachedPlaceAt(7.439, Double.POSITIVE_INFINITY))
        assertNull(store.placeAt(Double.NEGATIVE_INFINITY, 46.948))
    }

    @Test
    fun `evicting a tile evicts its coordinate index without leaving stale hits`() {
        val mem = MemoryAssets()
        mem["public/map-places/index.json"] =
            indexJson(
                "v1",
                cats,
                listOf(
                    listOf("tile-a", 7.375, 46.875, 7.5, 47.0, 1),
                    listOf("tile-b", 8.0, 47.0, 8.125, 47.125, 1),
                ),
            )
        mem["public/map-places/tile-a.c.json"] = tileJson("v1", listOf(SampleRow(7.439, 46.948, 1, "Bern WC")))
        mem["public/map-places/tile-b.c.json"] = tileJson("v1", listOf(SampleRow(8.05, 47.05, 1, "Zurich WC")))
        val counting = CountingAssets(mem)
        val store = PlaceStore(counting, keep = 1)

        assertEquals("Bern WC", store.placeAt(7.439, 46.948, group = "toilets")!!.row.name)
        val afterA = counting.opens.get()
        assertEquals("Bern WC", store.cachedPlaceAt(7.439, 46.948, group = "toilets")!!.row.name)
        assertEquals(afterA, counting.opens.get())

        // Loading tile-b evicts tile-a and its index.
        assertEquals("Zurich WC", store.placeAt(8.05, 47.05, group = "toilets")!!.row.name)
        assertNull(store.cachedTile("tile-a"))
        val afterB = counting.opens.get()
        assertNull(store.cachedPlaceAt(7.439, 46.948, group = "toilets"))
        assertEquals(afterB, counting.opens.get())

        // Reloading tile-a works cleanly again.
        assertEquals("Bern WC", store.placeAt(7.439, 46.948, group = "toilets")!!.row.name)
    }

    @Test
    fun `streaming tile parser handles escapes, key order, empty tiles, and rejects malformed inputs`() {
        // Reversed key order, pretty whitespace, escapes, unicode surrogate pair, unknown extra key, null detail value.
        val trickyJson =
            """
            {
              "extra": [true, {"nested": 1.5}],
              "d": {
                "a": [[0, 1], ["Line \"1\"\\2\nB\u00e4rn \uD83D\uDE00", null]],
                "e": [[1], [1]]
              },
              "n": ["Caf\u00e9 \"Zytglogge\"", 0],
              "c": [1, 2],
              "y": [46948000, -500],
              "x": [7439000, 1000],
              "v": "v1"
            }
            """
                .trimIndent()
        val parsed = PlaceFiles.rowsOfTile(trickyJson, "v1")
        assertNotNull(parsed)
        assertEquals(2, parsed!!.size)
        assertEquals(7.439, parsed[0].lon, 1e-9)
        assertEquals(46.948, parsed[0].lat, 1e-9)
        assertEquals("Café \"Zytglogge\"", parsed[0].name)
        assertEquals("Line \"1\"\\2\nBärn \uD83D\uDE00", parsed[0].text("a"))
        assertEquals(7.440, parsed[1].lon, 1e-9)
        assertEquals(46.9475, parsed[1].lat, 1e-9)
        assertNull(parsed[1].name)
        assertNull(parsed[1].text("a"))
        assertTrue(parsed[1].flag("e"))

        // Empty tile is valid.
        val emptyTile = PlaceFiles.rowsOfTile("""{"v":"v1","x":[],"y":[],"c":[],"n":[],"d":{}}""", "v1")
        assertNotNull(emptyTile)
        assertTrue(emptyTile!!.isEmpty())

        // Malformed / invalid tiles all return null cleanly.
        assertNull(PlaceFiles.rowsOfTile("", "v1"))
        assertNull(PlaceFiles.rowsOfTile("[]", "v1"))
        assertNull(PlaceFiles.rowsOfTile("""{"v":"v1","x":[1],"y":[1],"c":[0,1],"n":[0],"d":{}} trailing""", "v1"))
        assertNull(PlaceFiles.rowsOfTile("""{"v":"v1","x":[01],"y":[1],"c":[0,1],"n":[0],"d":{}}""", "v1"))
        assertNull(PlaceFiles.rowsOfTile("""{"v":"v1","x":[1],"y":[1],"c":[0,0],"n":[0],"d":{}}""", "v1"))
        assertNull(
            PlaceFiles.rowsOfTile(
                """{"v":"v1","x":[1,1],"y":[1,1],"c":[0,2],"n":[0,0],"d":{"a":[[0,0],["x","y"]]}}""",
                "v1",
            ),
        )
        assertNull(
            PlaceFiles.rowsOfTile(
                """{"v":"v1","x":[1],"y":[1],"c":[0,1],"n":[0],"d":{"a":[[0],["x","extra"]]}}""",
                "v1",
            ),
        )
        assertNull(PlaceFiles.rowsOfTile("""{"v":"v1","x":[1],"y":[1],"c":[0,1],"n":["unterminated],"d":{}}""", "v1"))
    }

    /** Independent reference decoder using org.json.JSONObject to verify the streaming parser bit-for-bit. */
    private fun referenceRowsOfTile(json: String, version: String): List<PlaceRow>? {
        val file = JSONObject(json)
        if (file.optString("v") != version) return null
        val x = file.optJSONArray("x") ?: return null
        val y = file.optJSONArray("y") ?: return null
        val c = file.optJSONArray("c") ?: return null
        val n = file.optJSONArray("n") ?: return null
        val d = file.optJSONObject("d") ?: return null
        val count = x.length()
        if (y.length() != count || n.length() != count || c.length() % 2 != 0) return null
        val lon = DoubleArray(count)
        val lat = DoubleArray(count)
        val cat = IntArray(count)
        var at = 0
        var px = 0L
        var py = 0L
        var r = 0
        while (r < c.length()) {
            val end = at + c.getInt(r + 1)
            if (end <= at || end > count) return null
            while (at < end) {
                px += x.getLong(at)
                py += y.getLong(at)
                lon[at] = px / 1e6
                lat[at] = py / 1e6
                cat[at] = c.getInt(r)
                at++
            }
            r += 2
        }
        if (at != count) return null
        val details = arrayOfNulls<MutableMap<String, Any>>(count)
        for (key in d.keys()) {
            val field = d.optJSONArray(key) ?: return null
            val steps = field.optJSONArray(0) ?: return null
            val values = field.optJSONArray(1) ?: return null
            if (steps.length() != values.length()) return null
            var i = 0
            for (j in 0 until steps.length()) {
                i += steps.getInt(j)
                if (i < 0 || i >= count || (j > 0 && steps.getInt(j) == 0)) return null
                val value = values.get(j)
                if (value != JSONObject.NULL)
                    (details[i] ?: LinkedHashMap<String, Any>().also { details[i] = it })[key] = value
            }
        }
        return List(count) { i ->
            PlaceRow(lon[i], lat[i], cat[i], (n.opt(i) as? String)?.takeIf { it.isNotEmpty() }, details[i])
        }
    }

    @Test
    fun `actual Bern dense tiles parse identically to org json and resolve co-located and duplicate names`() {
        val root = repoRoot()
        assumeNotNull(root)
        val assets = CountingAssets(RepoAssets(root!!))
        val store = PlaceStore(assets)
        val idx = store.index()!!

        // 5-237-1502 (Bern West/Inselspital, ~3.8k rows) and 6-476-3004 (Bern centre/Bahnhof, ~3.0k rows)
        val bernDenseKeys =
            listOf("5-237-1502", "6-476-3004").filter { key ->
                File(root, "data/map-places/$key.c.json").isFile
            }
        assertTrue("Expected real Bern dense tile files in checkout", bernDenseKeys.isNotEmpty())

        for (tileKey in bernDenseKeys) {
            val raw = File(root, "data/map-places/$tileKey.c.json").readText(Charsets.UTF_8)
            val expected = referenceRowsOfTile(raw, idx.version)!!
            val actual = store.tile(tileKey)!!
            assertEquals("Row count mismatch in $tileKey", expected.size, actual.size)
            assertTrue("Expected dense Bern tile $tileKey (>1000 rows), got ${actual.size}", actual.size > 1000)

            for (i in expected.indices) {
                val e = expected[i]
                val a = actual[i]
                assertEquals("lon[$i] in $tileKey", e.lon, a.lon, 0.0)
                assertEquals("lat[$i] in $tileKey", e.lat, a.lat, 0.0)
                assertEquals("cat[$i] in $tileKey", e.category, a.category)
                assertEquals("name[$i] in $tileKey", e.name, a.name)
                assertEquals("details[$i] in $tileKey", e.details.orEmpty(), a.details.orEmpty())
            }
        }

        val opensAfterWarm = assets.opens.get()

        // Verify co-located spots (different groups AND same-group different-names) and duplicate names in real Bern
        // tiles.
        var checkedDiffGroupSpots = 0
        var checkedSameGroupDiffNameSpots = 0
        var checkedDuplicateNamePairs = 0

        for (tileKey in bernDenseKeys) {
            val rows = store.cachedTile(tileKey)!!
            val byCoord = rows.groupBy { Math.round(it.lon * 1e6) to Math.round(it.lat * 1e6) }
            for ((_, groupRows) in byCoord) {
                if (groupRows.size < 2) continue
                val sample = groupRows[0]
                val presentGroups = groupRows.mapNotNull { idx.cats.getOrNull(it.category)?.group }.toSet()

                // Wrong group must always return null at this coordinate.
                assertNull(store.cachedPlaceAt(sample.lon, sample.lat, group = "nonexistent-group"))

                if (presentGroups.size > 1) {
                    checkedDiffGroupSpots++
                    for (r in groupRows) {
                        val cat = idx.cats[r.category]
                        val found =
                            store.cachedPlaceAt(r.lon, r.lat, group = cat.group, expectedName = r.name ?: cat.label)
                        assertNotNull("Expected match for ${cat.group} '${r.name}' in $tileKey", found)
                        assertEquals(cat.group, found!!.category.group)
                        if (r.name != null) assertEquals(r.name, found.row.name)
                    }
                }

                val byGroup = groupRows.groupBy { idx.cats[it.category].group }
                for ((grp, sameGroupRows) in byGroup) {
                    val distinctNames = sameGroupRows.mapNotNull { it.name }.distinct()
                    if (distinctNames.size > 1) {
                        checkedSameGroupDiffNameSpots++
                        for (wantName in distinctNames) {
                            val found =
                                store.cachedPlaceAt(sample.lon, sample.lat, group = grp, expectedName = wantName)
                            assertNotNull("Expected '$wantName' in group $grp ($tileKey)", found)
                            assertEquals(grp, found!!.category.group)
                            assertEquals(wantName, found.row.name)
                        }
                    }
                }
            }

            // Duplicate names at different coordinates within the same Bern dense tile.
            val byName = rows.filter { it.name != null }.groupBy { it.name!! }
            for ((dupName, namedRows) in byName) {
                val distinctCoords = namedRows.distinctBy { Math.round(it.lon * 1e6) to Math.round(it.lat * 1e6) }
                if (distinctCoords.size >= 2) {
                    checkedDuplicateNamePairs++
                    for (r in distinctCoords.take(3)) {
                        val cat = idx.cats[r.category]
                        val found = store.cachedPlaceAt(r.lon, r.lat, group = cat.group, expectedName = dupName)
                        assertNotNull("Expected duplicate name '$dupName' at (${r.lon}, ${r.lat})", found)
                        assertEquals(r.lon, found!!.row.lon, 1e-9)
                        assertEquals(r.lat, found.row.lat, 1e-9)
                        assertEquals(cat.group, found.category.group)
                    }
                    if (checkedDuplicateNamePairs >= 20) break
                }
            }
        }

        assertTrue("Expected real Bern co-located multi-group spots", checkedDiffGroupSpots > 0)
        assertTrue("Expected real Bern same-group multi-name co-located spots", checkedSameGroupDiffNameSpots > 0)
        assertTrue("Expected real Bern duplicate names across coordinates", checkedDuplicateNamePairs > 0)

        // All warm lookups above MUST have performed zero additional I/O.
        assertEquals("Warm lookups must perform zero I/O", opensAfterWarm, assets.opens.get())

        // Measure 500 warm cachedPlaceAt lookups across the densest Bern tile.
        val denseRows = store.cachedTile(bernDenseKeys.first())!!
        val sampleCount = minOf(500, denseRows.size)
        val step = maxOf(1, denseRows.size / sampleCount)
        repeat(50) { k ->
            val r = denseRows[(k * step) % denseRows.size]
            val cat = idx.cats[r.category]
            assertNotNull(store.cachedPlaceAt(r.lon, r.lat, group = cat.group, expectedName = r.name ?: cat.label))
        }
        // (the fastest one: a busy computer makes some of them slow, not all)
        var fastestNs = Long.MAX_VALUE
        var hits = 0
        for (k in 0 until sampleCount) {
            val r = denseRows[(k * step) % denseRows.size]
            val cat = idx.cats[r.category]
            val startNs = System.nanoTime()
            val found = store.cachedPlaceAt(r.lon, r.lat, group = cat.group, expectedName = r.name ?: cat.label)
            fastestNs = minOf(fastestNs, System.nanoTime() - startNs)
            if (found != null) hits++
        }
        val fastestMs = fastestNs / 1e6
        assertEquals(sampleCount, hits)
        assertEquals(opensAfterWarm, assets.opens.get())
        assertTrue("Warm indexed cachedPlaceAt in dense Bern tile too slow: ${fastestMs} ms", fastestMs < 1.0)
    }
}
