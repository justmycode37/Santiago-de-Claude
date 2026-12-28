package app.omniroute.santiago.storage

import app.omniroute.santiago.fares.TRIPS_STORAGE_KEY
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class StorageRecoveryTest {
    private val home = """{"v":1,"items":[{"id":"h","role":"home"}]}"""

    @Test
    fun corruptClassicLibraryKeepsNativeEditsInsteadOfFailingEveryImport() {
        val input = MergeInput(home, "{\"v\":1,\"items\":[{\"id\"", pending = true)
        assertEquals(home, input.resolve("saved-places-v1"))
    }

    @Test
    fun corruptNativeValueYieldsTheReadableClassicOne() {
        val web = """{"v":1,"on":{"ski":true}}"""
        assertEquals(web, MergeInput("{broken", web, pending = true).resolve("app-extensions"))
    }

    @Test
    fun nonObjectEntriesAreSkippedWhileBothSidesAreMerged() {
        val web = """{"v":1,"items":[null,7,{"id":"w","role":"work"}],"extra":"kept"}"""
        val merged = JSONObject(MergeInput(home, web, pending = true).resolve("saved-places-v1")!!)
        val ids =
            merged.getJSONArray("items").let { a -> (0 until a.length()).map { a.getJSONObject(it).getString("id") } }
        assertEquals(listOf("h", "w"), ids)
        assertEquals("kept", merged.getString("extra"))
        val trips = MergeInput("""[{"id":"a"}]""", """[{"id":"b"},"junk"]""", pending = true).resolve(TRIPS_STORAGE_KEY)
        assertEquals(2, JSONArray(trips!!).length())
    }

    @Test
    fun libraryWithoutVersionFromClassicIsStillMerged() {
        val merged =
            MergeInput(home, """{"items":[{"id":"f","role":"fav"}]}""", pending = true).resolve("saved-places-v1")
        assertEquals(2, JSONObject(merged!!).getJSONArray("items").length())
    }

    @Test
    fun firstMtbHistoryIsMigratedLikeClassic() {
        val raw =
            """{"2026-07-01":{"down2:-10":{"s":60,"m":300,"dz":-30,"top":25},"down2":{"s":10,"m":50,"dz":-5,"top":30},
            "bogus":{"s":1,"m":1,"dz":0,"top":0},"up1":{"s":0,"m":10,"dz":1,"top":1}},
            "2026-02-30":{"down1":{"s":5,"m":5,"dz":0,"top":0}}}"""
        val out = JSONObject(migrateMtbHistory(raw)!!)
        assertEquals(setOf("2026-07-01"), out.keys().asSequence().toSet())
        val day = out.getJSONObject("2026-07-01")
        assertEquals(setOf("down2:-10"), day.keys().asSequence().toSet())
        val sum = day.getJSONObject("down2:-10")
        assertEquals(70.0, sum.getDouble("s"), 1e-9)
        assertEquals(350.0, sum.getDouble("m"), 1e-9)
        assertEquals(-35.0, sum.getDouble("dz"), 1e-9)
        assertEquals(30.0, sum.getDouble("top"), 1e-9)
        assertNull(migrateMtbHistory("[]"))
        assertNull(migrateMtbHistory("not json"))
    }

    @Test
    fun classicViewPrefersTheCurrentMtbHistoryAndNeverExposesTheLegacyKey() {
        val legacy = """{"2026-07-01":{"flat0":{"s":5,"m":20,"dz":0,"top":4}}}"""
        val view = classicView(mapOf("ext:mtb:history2" to null, LEGACY_MTB_HISTORY to legacy))
        assertFalse(LEGACY_MTB_HISTORY in view)
        assertTrue(JSONObject(view["ext:mtb:history2"]!!).getJSONObject("2026-07-01").has("flat0:-0"))
        val current = """{"2026-07-02":{}}"""
        assertEquals(
            current,
            classicView(mapOf("ext:mtb:history2" to current, LEGACY_MTB_HISTORY to legacy))["ext:mtb:history2"],
        )
    }
}
