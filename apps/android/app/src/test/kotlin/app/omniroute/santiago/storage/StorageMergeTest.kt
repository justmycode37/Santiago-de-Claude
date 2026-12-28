package app.omniroute.santiago.storage

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class StorageMergeTest {
    private fun library(vararg ids: String) =
        JSONObject()
            .put("v", 1)
            .put(
                "items",
                JSONArray(ids.map { JSONObject().put("id", it).put("role", "home") }),
            )
            .toString()

    @Test
    fun retryAfterAnInterruptedUpgradeSavesBothHomes() {
        val older = library("original")
        val newer = library("new")
        val next = MergeInput(newer, older, pending = true).resolve("saved-places-v1")
        val items = JSONObject(next!!).getJSONArray("items")
        assertEquals(2, items.length())
        assertEquals("new", items.getJSONObject(0).getString("id"))
        assertEquals("home", items.getJSONObject(0).getString("role"))
        assertEquals("fav", items.getJSONObject(1).getString("role"))
        assertEquals("original", items.getJSONObject(1).getString("id"))
    }

    @Test
    fun retryKeepsUnknownKeysAndMobilityPreferencesWhenOnlyOneNativeSwitchChanged() {
        val web = """{"wheelchair":true,"extraChangeMin":4,"custom":"settings from the previous release"}"""
        val local = Preferences(liveVehicles = true).encode().toString()
        val merged = JSONObject(MergeInput(local, web).resolve("app-settings")!!)
        assertTrue(merged.getBoolean("wheelchair"))
        assertTrue(merged.getBoolean("liveVehicles"))
        assertEquals(4, merged.getInt("extraChangeMin"))
        assertEquals("settings from the previous release", merged.getString("custom"))
    }

    @Test
    fun deletedRecordsDoNotComeBackEvenWhenWebAndNativeRepresentationsDiffer() {
        val native = "[1.0]"
        val web = "[1]"
        val input = MergeInput(native, web, native.fingerprint(), web.fingerprint())
        assertEquals(native, input.resolve(HIKES_KEY))
        assertNull(input.copy(local = null).resolve(HIKES_KEY))
        assertNull(input.copy(web = null).resolve(HIKES_KEY))
        assertEquals("[]", input.copy(local = "[]").resolve(HIKES_KEY))
    }

    @Test
    fun previousLanguageAndExtensionsSurviveASecondRunOfOnboarding() {
        val merged =
            MergeInput(
                    """{"v":1,"on":{"ar":true}}""",
                    """{"v":1,"on":{"ski":true,"events":false}}""",
                )
                .resolve("app-extensions")
        val on = JSONObject(merged!!).getJSONObject("on")
        assertTrue(on.getBoolean("ski"))
        assertTrue(on.getBoolean("ar"))
        assertFalse(on.getBoolean("events"))
        assertEquals("it", MergeInput(null, "it", pending = true).resolve("app-language"))
    }

    @Test
    fun retriedHikesDeduplicateIdsAndLocalRenameWins() {
        val next =
            MergeInput(
                    """[{"id":"g:a","name":"Renamed"}]""",
                    """[{"id":"g:a","name":"Earlier"},{"id":"g:b","name":"Second"}]""",
                )
                .resolve(HIKES_KEY)
        val arr = JSONArray(next!!)
        assertEquals(2, arr.length())
        assertEquals("Renamed", arr.getJSONObject(0).getString("name"))
    }

    @Test
    fun selectingTheSameLibraryAndARegularClassicEditDoNotMergeStaleData() {
        val one = library("one")
        val two = library("two")
        val base = MergeInput(one, one, one.fingerprint(), one.fingerprint())
        assertEquals(two, base.copy(local = two).resolve("saved-places-v1"))
        assertEquals(two, base.copy(web = two).resolve("saved-places-v1"))
    }
}
