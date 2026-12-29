package app.omniroute.santiago

import android.Manifest
import android.app.Application
import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.os.Looper
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.lifecycle.ViewModelProvider
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.map.NO_MAP_RUNTIME
import app.omniroute.santiago.storage.WebStorage
import app.omniroute.santiago.storage.sharedKeys
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.*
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
 * Cold and warm starts through the manifest Activity. The prior origin's data is seeded at the WebView read boundary.
 * The host JVM has no Android MapLibre shared object, so this exercises the real missing-renderer fallback instead of
 * changing the app or substituting a map.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class LauncherTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<MainActivity>
    private val app: Application
        get() = ApplicationProvider.getApplicationContext()

    private val model
        get() = ViewModelProvider(host.get())[Planner::class.java]

    @Before
    fun setup() {
        // Robolectric may reuse the app data directory across activity tests.
        assertTrue(app.getSharedPreferences("santiago.shared", 0).edit().clear().commit())
        shadowOf(app)
            .denyPermissions(
                Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.ACCESS_COARSE_LOCATION,
                Manifest.permission.POST_NOTIFICATIONS,
            )
    }

    @After
    fun stop() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun launch(saved: Map<String, String>, intent: Intent? = null) {
        val storage = WebStorage(app)
        val snapshot = sharedKeys.associateWith { saved[it] }
        runBlocking { assertTrue(storage.reconcile(snapshot, false) { error("Unexpected web write") }) }
        assertFalse(storage.needsImport)
        assertEquals(saved["app-settings"], storage["app-settings"])
        val launcher = app.packageManager.getLaunchIntentForPackage(app.packageName)
        assertEquals(ComponentName(app, MainActivity::class.java), launcher?.component)
        host = Robolectric.buildActivity(MainActivity::class.java, intent ?: launcher!!).setup()
        await { model.ready }
        assertSame(app, host.get().application)
        assertSame(app, model.getApplication<Application>())
        assertEquals(storage["app-settings"], model.storage["app-settings"])
    }

    private fun await(done: () -> Boolean) {
        ui.waitUntil(12_000) {
            shadowOf(Looper.getMainLooper()).idle()
            done()
        }
        ui.waitForIdle()
    }

    private fun state() =
        "Seen=${model.settings.onboarded}, import=${model.storage.needsImport}, " +
            listOf("app-settings", "app-language", "lastLocation", "theme", "event-preferences", "onboarding")
                .associateWith { model.storage[it] }
                .toString()

    private fun link(hash: String) =
        Intent(Intent.ACTION_VIEW, Uri.parse("$SITE#$hash")).setClass(app, MainActivity::class.java)

    @Test
    fun startupDoesNotRegisterTheOnnxTelemetryProvider() {
        val authority = "${app.packageName}.onnxruntime_telemetry_initializer"
        assertNull(app.packageManager.resolveContentProvider(authority, 0))
    }

    @Test
    fun startupRemovesEmojiCompatInitializerButKeepsProfileInstaller() {
        val authority = "${app.packageName}.androidx-startup"
        val info =
            app.packageManager.resolveContentProvider(
                authority,
                android.content.pm.PackageManager.GET_META_DATA,
            )
        assertNotNull(info)
        val meta = info?.metaData
        assertNotNull(meta)
        assertFalse(meta!!.containsKey("androidx.emoji2.text.EmojiCompatInitializer"))
        assertTrue(meta.containsKey("androidx.profileinstaller.ProfileInstallerInitializer"))
    }

    @Test
    fun coldLaunchBecomesReadyDuringOnCreateWithoutSpinnerFrame() {
        val storage = WebStorage(app)
        val snapshot = sharedKeys.associateWith { if (it == "onboarding") "done" else null }
        runBlocking { assertTrue(storage.reconcile(snapshot, false) { error("Unexpected web write") }) }
        val launcher = app.packageManager.getLaunchIntentForPackage(app.packageName)!!
        host = Robolectric.buildActivity(MainActivity::class.java, launcher).create()
        assertTrue("Cold start should finish initialization synchronously before the first frame", model.ready)
        assertNull(model.panel)
    }

    @Test
    fun upgradeKeepsPreferencesAndNoMapRuntimeDoesNotBlockSearchOrTimetables() {
        launch(mapOf("app-settings" to """{"walkKmh":4.7,"wheelchair":true}""", "theme" to "dark"))
        await { model.mapError == NO_MAP_RUNTIME }
        assertTrue(model.settings.prefs.wheelchair)
        assertEquals("dark", model.settings.theme)
        assertNull(model.panel)
        ui.onNodeWithText("Search places").assertIsDisplayed()
        ui.onNodeWithText(NO_MAP_RUNTIME).assertIsDisplayed()
        // With no location permission and no stops in the lake, the action leaves the list open.
        ui.runOnIdle { model.center = coord(46.445, 6.57) }
        ui.onNodeWithText("Departures").assertIsDisplayed().performClick()
        await { model.panel == Panel.Nearby && !model.findingBoard }
        ui.runOnIdle { model.back() }
        ui.onNodeWithText("Search places").performClick()
        ui.onNodeWithText("Saved").performScrollTo().performClick()
        ui.runOnIdle { assertEquals(Panel.Saved, model.panel) }
        host.newIntent(link("go=home"))
        await { (model.panel as? Panel.Search)?.role == "home" }
        // No permission and a map centre in the lake. Leave the stop list available.
        ui.runOnIdle { model.center = coord(46.445, 6.57) }
        host.newIntent(link("go=departures"))
        await { model.panel == Panel.Nearby && !model.findingBoard }
    }

    @Test
    fun coldSettingLinksAreHandledOnceAndUnsupportedHostsAreIgnored() {
        launch(emptyMap(), link("settings/addons"))
        assertEquals(Panel.Addons, model.panel)
        assertEquals(state(), "started", model.storage["onboarding"])
        ui.runOnIdle { model.back() }
        host.recreate()
        await { model.ready }
        assertNull(model.panel)
        host.newIntent(Intent(Intent.ACTION_VIEW, Uri.parse("https://example.invalid/#settings")))
        ui.runOnIdle { assertNull(model.panel) }
        host.newIntent(link("settings"))
        await { model.panel == Panel.Settings }
        ui.onNodeWithTag("settings-list").performScrollToNode(hasText("Show the introduction again"))
        ui.onNodeWithText("Show the introduction again").performScrollTo().performClick()
        ui.onNodeWithText("Skip demo").assertIsDisplayed()
    }

    @Test
    fun firstRunCanAnswerBothQuestionsOfflineAndReopenAfterRotation() {
        launch(emptyMap())
        assertEquals(state(), Panel.Intro, model.panel)
        ui.onNodeWithText("Skip demo").performClick()
        ui.onNodeWithText("Adjust to how I walk").performScrollTo().performClick()
        ui.runOnIdle { assertTrue(model.settings.prefs.autoSpeed) }
        host.recreate()
        await { model.ready }
        ui.onNodeWithText("Next").performClick()
        ui.onNodeWithText("I use a wheelchair").performScrollTo().performClick()
        ui.onNodeWithText("Open the map").performClick()
        await { model.panel == null }
        assertTrue(model.settings.prefs.wheelchair)
        assertTrue(model.settings.prefs.autoSpeed)
        assertEquals("done", model.storage["onboarding"])
    }
}
