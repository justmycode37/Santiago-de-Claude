package app.omniroute.santiago.incoming

import android.Manifest
import android.app.Application
import android.content.Intent
import android.net.Uri
import android.os.Looper
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.lifecycleScope
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.Effect
import app.omniroute.santiago.MainActivity
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.SITE
import app.omniroute.santiago.community.CommunityEngine
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.tracking.Follow
import java.time.LocalDate
import kante.v1.Place
import kante.v1.PlaceKind
import kotlinx.coroutines.launch
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Baseline contracts for [MainActivity] incoming link routing (`handleLink`) and external URI dispatch (`Effect.Browse`
 * scheme allowlist).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MainActivityLinkContractTest {
    @get:Rule val ui = createEmptyComposeRule()
    private var host: ActivityController<MainActivity>? = null
    private val collectedEffects = mutableListOf<Effect>()
    private var previousFollowClient: KanteClient? = null

    private val app: Application
        get() = ApplicationProvider.getApplicationContext()

    private val model: Planner
        get() = ViewModelProvider(host!!.get())[Planner::class.java]

    private val messages: List<String>
        get() = collectedEffects.filterIsInstance<Effect.Message>().map { it.text }

    @Before
    fun setUp() {
        previousFollowClient = Follow.client
        collectedEffects.clear()
        assertTrue(app.getSharedPreferences("santiago.shared", 0).edit().clear().commit())
        assertTrue(app.getSharedPreferences("santiago.follow", 0).edit().clear().commit())
        NativeStorage(app)["onboarding"] = "done"
        shadowOf(app)
            .denyPermissions(
                Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.ACCESS_COARSE_LOCATION,
                Manifest.permission.POST_NOTIFICATIONS,
            )
    }

    @After
    fun tearDown() {
        try {
            host?.let { controller ->
                if (controller.get().lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) {
                    controller.pause().stop().destroy()
                } else {
                    controller.destroy()
                }
            }
        } finally {
            host = null
            Follow.client = previousFollowClient
            previousFollowClient = null
        }
    }

    private fun link(hash: String): Intent =
        Intent(Intent.ACTION_VIEW, Uri.parse("$SITE#$hash")).setClass(app, MainActivity::class.java)

    private fun sendText(text: String? = null, subject: String? = null): Intent =
        Intent(Intent.ACTION_SEND).setType("text/plain").setClass(app, MainActivity::class.java).apply {
            if (text != null) putExtra(Intent.EXTRA_TEXT, text)
            if (subject != null) putExtra(Intent.EXTRA_SUBJECT, subject)
        }

    /**
     * Creates [MainActivity] through `onCreate` (without mounting Compose effects that would hit the network) and
     * collects [Planner.effects] directly from the model.
     */
    private fun createActivity(intent: Intent? = null) {
        val launch = intent ?: app.packageManager.getLaunchIntentForPackage(app.packageName)!!
        val controller = Robolectric.buildActivity(MainActivity::class.java, launch).create()
        host = controller
        assertTrue("Expected synchronous cold initialization", model.ready)
        controller.get().lifecycleScope.launch { model.effects.collect { collectedEffects += it } }
        shadowOf(Looper.getMainLooper()).idle()
    }

    private fun awaitUntil(timeoutMs: Long = 5_000L, condition: () -> Boolean) {
        val deadline = System.nanoTime() + timeoutMs * 1_000_000L
        while (!condition()) {
            shadowOf(Looper.getMainLooper()).idle()
            if (condition()) return
            if (System.nanoTime() >= deadline) fail("Timed out waiting for condition")
            Thread.sleep(10)
        }
    }

    @Test
    fun actionSendPrefersEmbeddedJourneyLinkOverPlaceTextAndRoutesPlainSharesToPlaceHandling() {
        val seenShareLinks = mutableListOf<String>()
        val previousRules = Rules.forTests
        Rules.forTests = { question ->
            val root = JSONObject(question)
            root.optJSONObject("share")?.optJSONObject("read")?.optString("link")?.let { seenShareLinks += it }
            null
        }
        try {
            createActivity()

            // Embedded journey link in EXTRA_TEXT takes priority over an accompanying geo: pin
            host!!.newIntent(sendText(text = "Trip to Bern\ngeo:46.948,7.4474\n${SITE}#Jsru3aQDnx5."))
            awaitUntil { "This shared journey could not be read." in messages }
            assertEquals(listOf("Jsru3aQDnx5"), seenShareLinks)
            assertNull(model.destination)
            assertNull(model.panel)

            // Embedded journey link in EXTRA_SUBJECT when EXTRA_TEXT has no journey link
            collectedEffects.clear()
            host!!.newIntent(sendText(text = "See link in subject", subject = "${SITE}#r=Bern~Basel"))
            awaitUntil { "This shared journey could not be read." in messages }
            assertEquals(listOf("Jsru3aQDnx5", "r=Bern~Basel"), seenShareLinks)
            assertNull(model.destination)

            // Empty ACTION_SEND (neither subject nor text) is ignored
            collectedEffects.clear()
            host!!.newIntent(sendText())
            shadowOf(Looper.getMainLooper()).idle()
            assertTrue(collectedEffects.isEmpty())
            assertNull(model.panel)

            // Place address text opens destination Search pre-filled with the extracted address
            host!!.newIntent(sendText(text = "Kunsthaus Zürich\nHeimplatz 1\n8001 Zürich\nSchweiz"))
            awaitUntil { model.panel == Panel.Search(start = false) && model.query == "Heimplatz 1, 8001 Zürich" }

            // Named Swiss pin in ACTION_SEND sets destination directly
            host!!.newIntent(sendText(text = "Kunsthaus Zürich\ngeo:47.37,8.54"))
            awaitUntil { model.destination?.name == "Kunsthaus Zürich" }
            assertEquals(coord(47.37, 8.54), model.destination?.pos)
        } finally {
            Rules.forTests = previousRules
        }
    }

    @Test
    fun actionViewGeoRoutesSwissPinQueryCaseInsensitiveSchemeAndForeignPinRejection() {
        createActivity()

        // Named Swiss geo: pin chooses that destination
        host!!.newIntent(
            Intent(Intent.ACTION_VIEW, Uri.parse("geo:46.948,7.4474?q=46.948,7.4474(Bundesplatz)"))
                .setClass(app, MainActivity::class.java),
        )
        awaitUntil { model.destination?.name == "Bundesplatz" }
        assertEquals(coord(46.948, 7.4474), model.destination?.pos)

        // Uppercase GEO: scheme is accepted case-insensitively
        host!!.newIntent(
            Intent(Intent.ACTION_VIEW, Uri.parse("GEO:47.3769,8.5417?q=47.3769,8.5417(Z%C3%BCrich)"))
                .setClass(app, MainActivity::class.java),
        )
        awaitUntil { model.destination?.name == "Zürich" }
        assertEquals(coord(47.3769, 8.5417), model.destination?.pos)

        // geo:0,0?q=... address query opens destination Search
        host!!.newIntent(
            Intent(Intent.ACTION_VIEW, Uri.parse("geo:0,0?q=Spitalgasse+4%2C+3011+Bern"))
                .setClass(app, MainActivity::class.java),
        )
        awaitUntil { model.panel == Panel.Search(start = false) && model.query == "Spitalgasse 4, 3011 Bern" }

        // Foreign pin outside Switzerland is rejected with a message instead of replacing destination
        val beforeDest = model.destination
        collectedEffects.clear()
        host!!.newIntent(
            Intent(Intent.ACTION_VIEW, Uri.parse("geo:48.8566,2.3522?q=48.8566,2.3522(Paris)"))
                .setClass(app, MainActivity::class.java),
        )
        awaitUntil { "Pins can only be placed in Switzerland." in messages }
        assertEquals(beforeDest, model.destination)
    }

    @Test
    fun flagActivityLaunchedFromHistorySuppressesColdAndWarmLinks() {
        val fromHistory = link("settings").addFlags(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY)
        createActivity(fromHistory)
        assertNull("Cold link with FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY must be ignored", model.panel)

        host!!.newIntent(link("settings/addons").addFlags(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY))
        shadowOf(Looper.getMainLooper()).idle()
        assertNull("Warm link with FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY must be ignored", model.panel)

        // Control: identical link without the history flag opens normally
        host!!.newIntent(link("settings"))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(Panel.Settings, model.panel)
    }

    @Test
    fun panelLinksRouteHikeEventAndSkiDayWithDateAndReportMissingTargets() {
        val previousRules = Rules.forTests
        Rules.forTests = { question ->
            val root = JSONObject(question)
            if (root.has("ski-day")) """{"is":{"days":1,"hour":9}}""" else null
        }
        try {
            createActivity()
            model.settings.addon("hiking", null)
            model.settings.addon("events", null)
            model.settings.addon("ski", null)

            // hike/<id>: offered when addon disabled, pushed directly when enabled
            host!!.newIntent(link("hike/s%3A71852"))
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(Panel.Addon("hiking", hikeId = "s:71852"), model.offeredAddon)
            assertNull(model.panel)

            model.settings.addon("hiking", true)
            host!!.newIntent(link("hike/g:a_b"))
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(Panel.Addon("hiking", hikeId = "g:a_b"), model.panel)
            model.back()

            // event/<id>: resolves bundled community event and offers events addon
            val knownEventId = CommunityEngine.of(app).allEvents().first().id
            host!!.newIntent(link("event/$knownEventId"))
            awaitUntil { model.offeredAddon?.id == "events" }
            assertEquals("ev:$knownEventId", model.offeredAddon?.selected?.id)

            // Unknown event ID reports unavailable without offering addon
            collectedEffects.clear()
            host!!.newIntent(link("event/nonexistent-event-999999"))
            awaitUntil { "This event is no longer available" in messages }
            assertNull(model.offeredAddon)

            // skiday/<id>/<date>: resolves ski area and preserves parsed date on pendingDay
            host!!.newIntent(link("skiday/adelboden-lenk/2027-01-16"))
            awaitUntil { model.offeredAddon?.id == "ski" }
            val pending = requireNotNull(model.offeredAddon?.sportsMemory?.pendingDay)
            assertEquals("adelboden-lenk", pending.first.id)
            assertEquals(LocalDate.of(2027, 1, 16), pending.second.day)

            // Unknown ski area reports link unavailable
            collectedEffects.clear()
            host!!.newIntent(link("skiday/no-such-ski-area/2027-01-16"))
            awaitUntil { "This link is unavailable" in messages }
            assertNull(model.offeredAddon)
        } finally {
            Rules.forTests = previousRules
        }
    }

    @Test
    fun goShortcutsRouteWorkRecentBoardAndShareLinks() {
        createActivity()

        // go=work without a saved work place opens Search in work-assignment role
        host!!.newIntent(link("go=work"))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(Panel.Search(start = false, role = "work"), model.panel)

        // go=work with a saved work place selects it as destination
        val work =
            Place.newBuilder()
                .setId("st:Parentch:1:sloid:3000")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setName("Zürich HB")
                .setPos(coord(47.3779, 8.5402))
                .build()
        assertTrue(model.library.savePlace(work, "work"))
        host!!.newIntent(link("go=work"))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(work, model.destination)

        // go=recent with unknown id opens plain destination Search
        host!!.newIntent(link("go=recent&id=missing"))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(Panel.Search(start = false, role = null), model.panel)

        // go=recent with an existing recent id chooses that recent's destination
        val basel =
            Place.newBuilder()
                .setId("st:Parentch:1:sloid:10")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setName("Basel SBB")
                .setPos(coord(47.5474, 7.5896))
                .build()
        model.library.remember(basel)
        val recentId = model.library.recents.first { it.destination == basel }.id
        host!!.newIntent(link("go=recent&id=$recentId"))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(basel, model.destination)

        // go=board with known Swiss UIC resolves offline stop catalogue and opens Panel.Board
        host!!.newIntent(link("go=board&id=8507000"))
        awaitUntil { model.panel is Panel.Board }
        assertEquals("st:Parentch:1:sloid:7000", (model.panel as Panel.Board).station.id)
        model.back()

        // go=board with unknown UIC notifies user
        collectedEffects.clear()
        host!!.newIntent(link("go=board&id=9999999"))
        awaitUntil { "Stop not found" in messages }

        // go=share with a named Swiss geo link sets destination
        host!!.newIntent(link("go=share&text=geo%3A46.948%2C7.4474%3Fq%3D46.948%2C7.4474%28Bundesplatz%29"))
        awaitUntil { model.destination?.name == "Bundesplatz" }

        // go=share with no shareable place reports no place found
        collectedEffects.clear()
        host!!.newIntent(link("go=share"))
        awaitUntil { "No place found in what was shared." in messages }

        // Unrecognized non-empty fragment reports unavailable
        collectedEffects.clear()
        host!!.newIntent(link("not-a-valid-route"))
        awaitUntil { "This link is unavailable" in messages }
    }

    @Test
    fun browseEffectEnforcesSchemeAllowlistAndUsesActionDialForTel() {
        val launcher = app.packageManager.getLaunchIntentForPackage(app.packageName)!!
        val controller = Robolectric.buildActivity(MainActivity::class.java, launcher).setup()
        host = controller
        ui.waitUntil(12_000) {
            shadowOf(Looper.getMainLooper()).idle()
            model.ready
        }
        ui.waitForIdle()

        val activityShadow = shadowOf(controller.get())

        val allowed =
            listOf(
                "https://example.org/help" to Intent.ACTION_VIEW,
                "http://example.org/help" to Intent.ACTION_VIEW,
                "tel:+41310000000" to Intent.ACTION_DIAL,
                "mailto:info@example.org" to Intent.ACTION_VIEW,
                "geo:46.948,7.4474" to Intent.ACTION_VIEW,
            )
        for ((url, expectedAction) in allowed) {
            model.send(Effect.Browse(url))
            awaitUntil { activityShadow.peekNextStartedActivity() != null }
            val started = activityShadow.nextStartedActivity
            assertNotNull("Expected activity launch for $url", started)
            assertEquals(url, expectedAction, started.action)
            assertEquals(Uri.parse(url), started.data)
        }

        val rejected =
            listOf(
                "javascript:alert(1)",
                "file:///etc/passwd",
                "content://app.omniroute.santiago/secret",
                "intent://maps/#Intent;end",
                "data:text/html,hi",
                "",
            )
        for (url in rejected) {
            model.send(Effect.Browse(url))
        }
        // Send a final allowed URL to prove every preceding rejected effect passed through the channel and was dropped.
        val sentinel = "https://example.org/sentinel"
        model.send(Effect.Browse(sentinel))
        awaitUntil { activityShadow.peekNextStartedActivity() != null }
        val next = activityShadow.nextStartedActivity
        assertEquals(Intent.ACTION_VIEW, next.action)
        assertEquals(Uri.parse(sentinel), next.data)
        assertNull(activityShadow.nextStartedActivity)
    }
}
