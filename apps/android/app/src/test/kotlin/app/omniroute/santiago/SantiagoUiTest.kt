package app.omniroute.santiago

import android.app.Application
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.api.IncomingLink
import app.omniroute.santiago.api.KanteException
import app.omniroute.santiago.api.LatLon
import app.omniroute.santiago.api.LineColorCatalog
import app.omniroute.santiago.api.ShareLink
import app.omniroute.santiago.api.SharedPlace
import app.omniroute.santiago.api.SharedTrip
import app.omniroute.santiago.data.AppStorage
import app.omniroute.santiago.data.I18n
import app.omniroute.santiago.live.FollowController
import app.omniroute.santiago.ui.AppViewModel
import app.omniroute.santiago.ui.SantiagoApp
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SantiagoUiTest {
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var app: Application
    private lateinit var api: FakeKanteApi
    private lateinit var vm: AppViewModel
    private var hostController: ActivityController<ComponentActivity>? = null
    private var mainController: ActivityController<MainActivity>? = null
    private var lastShared: Pair<String, String>? = null

    @Before
    fun setup() {
        app = ApplicationProvider.getApplicationContext()
        app.getSharedPreferences(AppStorage.PREFS_NAME, Context.MODE_PRIVATE).edit().clear().commit()
        FollowController.update(null)
        api = FakeKanteApi()
        lastShared = null
        vm =
            AppViewModel(
                application = app,
                api = api,
                storage = AppStorage(app),
                initialI18n = I18n.ENGLISH,
                initialLineColors = LineColorCatalog.loadFromAssets(app),
                nowEpochSec = { TestFixtures.BASE_EPOCH_SEC },
                searchDebounceMs = 0L,
            )
    }

    @After
    fun tearDown() {
        hostController?.pause()?.stop()?.destroy()
        mainController?.pause()?.stop()?.destroy()
        FollowController.update(null)
    }

    private fun launchAppContent() {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        hostController = controller
        controller.get().setContent {
            SantiagoApp(
                viewModel = vm,
                onShareText = { title, text -> lastShared = title to text },
                onRequestLocation = { cb -> cb(null) },
                onRequestNotificationPermission = {},
            )
        }
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()
    }

    @Test
    fun plannerSearchJourneyDetailFollowSaveAndShareFlow() {
        launchAppContent()

        // Search and pick From = Bern
        ui.onNodeWithTag("planner_from").performClick()
        ui.waitForIdle()
        ui.onNodeWithTag("search_input").performTextInput("Bern")
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()
        ui.onNodeWithTag("search_result_8507000").performClick()
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()

        // Search and pick Destination = Zürich HB -> triggers Plan
        ui.onNodeWithTag("planner_to").performClick()
        ui.waitForIdle()
        ui.onNodeWithTag("search_input").performTextInput("Zürich")
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()
        ui.onNodeWithTag("search_result_8503000").performClick()
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()

        // Journey card appears with IC8 badge and pagination controls
        ui.onNodeWithTag("journey_card_j-1").assertIsDisplayed()
        ui.onNodeWithTag("planner_earlier").assertIsDisplayed()

        // Open Journey Detail
        ui.onNodeWithTag("journey_card_j-1").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Romanshorn").assertIsDisplayed()

        // Follow shows top banner, Save persists, Share invokes callback
        ui.onNodeWithTag("detail_follow").performClick()
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()
        ui.onNodeWithTag("follow_banner").assertIsDisplayed()

        ui.onNodeWithTag("detail_save").performClick()
        ui.waitForIdle()
        assertEquals(1, vm.state.value.savedJourneys.size)

        ui.onNodeWithTag("detail_share").performClick()
        assertNotNull(lastShared)
        assertTrue(lastShared!!.second.contains("#trip="))

        // Stop following removes banner
        ui.onNodeWithTag("follow_stop").performClick()
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()
        ui.onNodeWithTag("follow_banner").assertDoesNotExist()
    }

    @Test
    fun stationBoardAndTripStopsFlow() {
        launchAppContent()

        ui.onNodeWithTag("top_board").performClick()
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()

        ui.onNodeWithTag("board_station_name").assertIsDisplayed()
        ui.onNodeWithText("Zürich HB").assertIsDisplayed()
        ui.onNodeWithText("Biel/Bienne").assertIsDisplayed()

        // Tap first departure to load GetTrip stops
        ui.onNodeWithText("Zürich HB").performClick()
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()
        ui.onNodeWithText("Olten").assertIsDisplayed()
        ui.onNodeWithText("Romanshorn").assertIsDisplayed()
    }

    @Test
    fun settingsLanguageSwitchAndSavedSheetFlow() {
        launchAppContent()

        ui.onNodeWithTag("top_settings").performClick()
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()

        ui.onNodeWithText("Settings").assertIsDisplayed()
        ui.onNodeWithTag("lang_de").performClick()
        ui.waitForIdle()

        // German i18n asset updates UI heading immediately
        ui.onNodeWithText("Einstellungen").assertIsDisplayed()
        ui.onNodeWithTag("settings_back").performClick()
        ui.waitForIdle()

        // Saved sheet opens cleanly with German label
        ui.onNodeWithTag("top_saved").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Gespeichert").assertIsDisplayed()
    }

    @Test
    fun mainActivityLaunchesAndParsesDeepLinkIntents() {
        val trip =
            SharedTrip(
                from = SharedPlace("8507000", "Bern", 46.9488, 7.4391),
                to = SharedPlace("8503000", "Zürich HB", 47.3779, 8.5402),
            )
        val viewIntent = Intent(Intent.ACTION_VIEW, Uri.parse(ShareLink.encodeUrl(trip)))
        val parsedView = MainActivity.parseIntent(viewIntent)
        assertTrue(parsedView is IncomingLink.Trip)
        assertEquals("Zürich HB", (parsedView as IncomingLink.Trip).sharedTrip.to.name)

        val sendIntent =
            Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, "Basel SBB")
            }
        assertEquals(IncomingLink.SearchQuery("Basel SBB"), MainActivity.parseIntent(sendIntent))

        // Cold launch of real MainActivity renders Santiago title without native MapLibre crash
        val controller = Robolectric.buildActivity(MainActivity::class.java, Intent(Intent.ACTION_MAIN)).setup()
        mainController = controller
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()
        ui.onNodeWithText("Santiago").assertIsDisplayed()
    }

    @Test
    fun optionsToggleErrorRecoveryDetailRefreshAndMapTapCardFlow() {
        launchAppContent()

        // Expand options and toggle step-free
        ui.onNodeWithTag("planner_options").performClick()
        ui.waitForIdle()
        ui.onNodeWithTag("option_step_free").assertIsDisplayed()
        ui.onNodeWithTag("option_step_free").performClick()
        ui.waitForIdle()
        assertTrue(vm.state.value.settings.stepFree)

        // Plan failure displays error card with Try again button
        api.planHandler = {
            throw KanteException(KanteException.STATUS_UNAVAILABLE, "Planner temporarily down")
        }
        vm.setFromPlace(TestFixtures.bern)
        vm.setToPlace(TestFixtures.zurich)
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()
        ui.onNodeWithText("Planner temporarily down").assertIsDisplayed()
        ui.onNodeWithText("Try again").assertIsDisplayed()

        // Map tap surfaces floating tapped-place card
        vm.onMapTap(LatLon(46.9488, 7.4391))
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()
        ui.onNodeWithTag("map_tapped_card").assertIsDisplayed()

        // Journey detail intermediate stops expand & refresh button invokes Refresh RPC
        vm.openJourney(TestFixtures.directJourney("j-1"))
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()
        ui.onNodeWithText("1 Stops").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Olten").assertIsDisplayed()

        ui.onNodeWithTag("detail_refresh").performClick()
        shadowOf(Looper.getMainLooper()).idle()
        ui.waitForIdle()
        assertEquals(1, api.refreshRequests.size)
    }
}
