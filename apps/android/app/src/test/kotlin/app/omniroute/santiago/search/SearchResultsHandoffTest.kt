package app.omniroute.santiago.search

import android.graphics.Bitmap
import android.net.ConnectivityManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.live.WatchNetworkReturns
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.SantiagoTheme
import app.omniroute.santiago.ui.glass.GlassHost
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import app.omniroute.santiago.ui.rememberSearchShell
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.SearchRequest
import kante.v1.SearchResponse
import kotlin.coroutines.CoroutineContext
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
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
import org.robolectric.shadows.ShadowNetwork

/**
 * The results' card from the first letter to the answer, frame by frame: the real Search with its real request, whose
 * reply the test lets through between two frames. One pixel is one dp.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SearchResultsHandoffTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private class Look(val name: String, val glass: Boolean, val light: Boolean)

    private val plain = Look("plain", glass = false, light = true)
    private val day = Look("day glass", glass = true, light = true)
    private val night = Look("night glass", glass = true, light = false)

    private class Gate {
        val asked = CountDownLatch(1)
        val answer = CountDownLatch(1)
    }

    /** Holds the request's coroutine until the test runs it, always on the main thread. */
    private class Steps : CoroutineDispatcher() {
        private val tasks = LinkedBlockingQueue<Runnable>()

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            tasks.add(block)
        }

        /** Everything up to the next wait. */
        fun run() {
            while (true) (tasks.poll() ?: return).run()
        }

        fun runUntil(done: () -> Boolean) {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(30)
            while (!done()) {
                assertTrue("The search did not get there", System.nanoTime() < deadline)
                tasks.poll(10, TimeUnit.MILLISECONDS)?.run()
            }
        }
    }

    private inner class Request {
        private val steps = Steps()
        private val text = model.query
        val job: Job = CoroutineScope(steps).launch { model.performSearch() }

        init {
            steps.run()
        }

        fun answer() {
            steps.runUntil { gate(text).asked.count == 0L }
            gate(text).answer.countDown()
            finish()
        }

        fun finish() = steps.runUntil { job.isCompleted }
    }

    private companion object {
        /** Eight stations each, so the bundled stops are not added. The first three of `Oe` also fit `Oer`. */
        val OER = listOf("Oerlikon Nord", "Oerlikon Ost", "Oerlikon Park")
        val OE = OER + listOf("Oensingen", "Oetwil", "Oekingen", "Oeschgen", "Oeschseite")
        val ANSWERS =
            mapOf(
                "Oe" to OE,
                "Oer" to OER + listOf("Oerlikon Markt", "Oerlikon Halle", "Oerlingen", "Oermatt", "Oerischwand"),
                "Xqzzvq" to listOf("Xqzzvq Dorf", "Xqzzvq Post"),
            )
        const val NOWHERE = "Vqxxzj"
        const val DOWN = "Oerl"
        const val FRAME_MS = 16L
        const val LETTER_MS = 210L
    }

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private lateinit var glass: GlassRegistry
    private val gates = ConcurrentHashMap<String, Gate>()
    private var running: Request? = null
    private var mounts by mutableIntStateOf(0)
    private var keyboard by mutableIntStateOf(0)

    private fun gate(query: String) = gates.getOrPut(query) { Gate() }

    private fun gatedClient() =
        KanteClient(
            http =
                OkHttpClient.Builder()
                    .addInterceptor { chain ->
                        val request = chain.request()
                        val raw = Buffer()
                        request.body!!.writeTo(raw)
                        raw.skip(5)
                        val query = SearchRequest.parseFrom(raw.readByteArray()).q
                        gate(query).asked.countDown()
                        if (!gate(query).answer.await(60, TimeUnit.SECONDS)) throw IOException("Never answered")
                        if (query == DOWN) throw IOException("No network")
                        val body =
                            SearchResponse.newBuilder()
                                .addAllResults(
                                    ANSWERS[query].orEmpty().mapIndexed { n, name ->
                                        Place.newBuilder()
                                            .setName(name)
                                            .setId("st:$name")
                                            .setKind(PlaceKind.PLACE_KIND_STATION)
                                            .setPos(coord(47.4 + n * .01, 8.5))
                                            .build()
                                    },
                                )
                                .build()
                        val frame = Buffer()
                        fun emit(flag: Int, data: ByteArray) {
                            frame.writeByte(flag).writeInt(data.size).write(data)
                        }
                        emit(0, body.toByteArray())
                        emit(128, "grpc-status: 0\r\n".toByteArray())
                        Response.Builder()
                            .request(request)
                            .protocol(Protocol.HTTP_2)
                            .code(200)
                            .message("OK")
                            .header("Content-Type", "application/grpc-web+proto")
                            .body(frame.readByteArray().toResponseBody())
                            .build()
                    }
                    .build(),
        )

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        model = Planner(activity.application, gatedClient())
        model.ready = true
        model.settings.completeIntro()
        // Their own scan of the device's map places would answer whenever it likes.
        model.settings.addon("events", false)
        model.settings.addon("places", false)
    }

    @After
    fun tearDown() {
        gates.values.forEach { it.answer.countDown() }
        ui.mainClock.autoAdvance = true
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    // --- The scene ------------------------------------------------------------------------------------------------

    /** A new Search that never showed anything before, with [text] in its field. */
    private fun open(look: Look = plain, text: String = "", reduced: Boolean = false) {
        ui.mainClock.autoAdvance = true
        drop()
        model.home()
        model.search(false, text)
        mounts++
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = !look.light) {
                    CompositionLocalProvider(
                        LocalLiquidGlassEnabled provides look.glass,
                        LocalGlassLight provides look.light,
                        LocalReducedMotion provides reduced,
                    ) {
                        GlassHost { key(mounts) { Scene() } }
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
    }

    @Composable
    private fun Scene() {
        glass = LocalGlassRegistry.current!!
        val search = model.panel as? Panel.Search
        WatchNetworkReturns { model.networkReturns++ }
        RetrySearchWhenBackOnline(model, inSight = search != null)
        val shell = rememberSearchShell(open = true)
        Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface).testTag("scene")) {
            if (search != null) {
                val room = Modifier.fillMaxSize().padding(bottom = keyboard.dp)
                SearchScreen(model, search, room, category = null, shell = shell, plated = true)
            }
        }
    }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
        // Lays the frame out.
        ui.onAllNodes(isRoot()).fetchSemanticsNodes()
    }

    private fun frames(ms: Long, each: () -> Unit = {}) =
        repeat((ms / FRAME_MS).toInt()) {
            frame()
            each()
        }

    private fun drop() {
        running?.job?.cancel()
        running?.finish()
        running = null
    }

    /** The next text in the field. As in the app its request only starts after the frame that shows it. */
    private fun ask(change: () -> Unit) {
        change()
        frame()
        ui.runOnUiThread {
            drop()
            running = Request()
        }
    }

    /** Types like a person: the next letter is there long before the answer to the last one. */
    private fun type(letters: String, each: () -> Unit = {}) {
        for (letter in letters) {
            ask { ui.onNode(hasSetTextAction()).performTextInput(letter.toString()) }
            each()
            frames(LETTER_MS, each)
        }
    }

    private fun answer() = ui.runOnUiThread {
        requireNotNull(running).answer()
        running = null
    }

    /** Lets the answer in and stops at the first frame without the skeleton. */
    private fun answerAndSwap(what: String) {
        assertEquals("$what: the skeleton waits", 1, skeletons())
        answer()
        var left = 4
        do {
            assertTrue("$what: the skeleton stays", left-- > 0)
            frame()
        } while (skeletons() > 0)
    }

    private fun skeletonNodes() =
        ui.onAllNodes(
                hasContentDescription("Searching…") and hasAnyAncestor(hasTestTag(SEARCH_RESULTS_SURFACE_TAG)),
                useUnmergedTree = true,
            )
            .fetchSemanticsNodes()

    private fun skeletons() = skeletonNodes().size

    private fun skeleton(): Rect = skeletonNodes().single().boundsInRoot

    private fun card(): Rect =
        ui.onNodeWithTag(SEARCH_RESULTS_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot

    private val height: Float
        get() = card().height

    private fun header(): Rect =
        ui.onNodeWithTag(SEARCH_HEADER_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot

    private fun shown(text: String) = ui.onAllNodesWithText(text, useUnmergedTree = true).fetchSemanticsNodes().size

    /** How tall the card is for the answer to [text] if nothing was in it before. */
    private fun natural(look: Look, text: String): Float {
        open(look, text, reduced = true)
        ui.runOnUiThread { running = Request() }
        answer()
        frames(400)
        return height
    }

    // --- Pictures -------------------------------------------------------------------------------------------------

    private fun shot(): Bitmap = ui.onNodeWithTag("scene").captureToImage().asAndroidBitmap()

    private fun place(text: String): Rect =
        ui.onNodeWithText(text, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot

    private fun Bitmap.greys(at: Rect): IntArray {
        val left = at.left.roundToInt().coerceIn(0, width - 1)
        val top = at.top.roundToInt().coerceIn(0, height - 1)
        val w = at.right.roundToInt().coerceIn(left + 1, width) - left
        val h = at.bottom.roundToInt().coerceIn(top + 1, height) - top
        val pixels = IntArray(w * h).also { getPixels(it, 0, w, left, top, w, h) }
        return IntArray(pixels.size) {
            ((pixels[it] shr 16 and 0xFF) + (pixels[it] shr 8 and 0xFF) + (pixels[it] and 0xFF)) / 3
        }
    }

    /**
     * From the darkest to the brightest pixel at [text]'s place: letters have a lot of that, an empty card has none.
     */
    private fun ink(text: String, picture: Bitmap = shot()): Int =
        picture.greys(place(text)).let { it.max() - it.min() }

    /** Laid out in the part of the card that is open: what the card's edge cuts off has a smaller place, or none. */
    private fun inside(text: String): Boolean =
        shown(text) > 0 && place(text).let { it.height > 0f && it.bottom < card().bottom - 4f }

    private fun assertReadable(what: String, text: String, picture: Bitmap = shot()) {
        assertTrue("$what: $text is outside of the card (${place(text)} in ${card()})", inside(text))
        assertTrue("$what: $text can not be read, contrast ${ink(text, picture)}", ink(text, picture) > 110)
    }

    // --- Tests ---------------------------------------------------------------------------------------------------

    @Test
    fun theFirstResultsAreReadableInTheFrameThatTakesTheSkeletonAway() {
        for (look in listOf(plain, day, night)) {
            open(look)
            type("Oer")
            answerAndSwap(look.name)
            val first = shot()
            val rows = ANSWERS.getValue("Oer").filter(::inside)
            assertTrue("${look.name}: only $rows in the first frame", rows.size >= 3)
            for (row in rows) assertReadable("${look.name}, first frame", row, first)
            val before = rows.associateWith { first.greys(place(it)) }

            frames(600)
            val settled = shot()
            for ((row, pixels) in before) {
                val now = settled.greys(place(row))
                assertEquals("${look.name}: $row changed its size", pixels.size, now.size)
                val off = pixels.indices.count { abs(pixels[it] - now[it]) > 6 }
                assertTrue(
                    "${look.name}: $row was not all there at once, $off of ${now.size} pixels",
                    off <= now.size / 50,
                )
            }
        }
    }

    @Test
    fun aSavedPlaceThatFitsIsReadableInTheFrameOfTheFirstLetter() {
        val name = "Oerlikon Nord"
        model.library.savePlace(
            Place.newBuilder()
                .setId("st:$name")
                .setName(name)
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setPos(coord(47.4, 8.5))
                .build(),
            "work",
            name,
        )
        open()
        // Twice: what was there before the text was cleared does not count.
        repeat(2) {
            ask { ui.onNode(hasSetTextAction()).performTextInput("O") }
            assertReadable("Round $it", name)
            frames(LETTER_MS)
            ask { model.query = "" }
            frames(600)
        }
    }

    @Test
    fun theCardKeepsItsHeightUntilTheAnswerAndThenTakesTheOneOfItsRows() {
        for (look in listOf(plain, day, night)) {
            val goal = natural(look, "Oer")
            open(look)
            val home = height
            val bar = header()
            assertTrue("${look.name}: the empty search is taller than a skeleton, was $home", home > 220f)
            assertTrue("${look.name}: and shorter than the answer, $home and $goal", home < goal - 40f)
            // The map goes on showing the card's glass for a few frames after the first letter took it away.
            val old = glass.registered.singleOrNull { it.kind == GlassKind.CARD }
            assertEquals("${look.name}: the empty search stands on glass", look.glass, old != null)
            old?.let { ui.runOnUiThread(it::hold) }

            var frames = 0
            type("Oer") {
                if (++frames == 4) old?.let { ui.runOnUiThread(it::release) }
                assertEquals("${look.name}: height in frame $frames", home, height, 0.5f)
                assertEquals("${look.name}: the header in frame $frames", bar, header())
            }
            assertTrue(
                "${look.name}: typed results stand on no glass",
                glass.registered.none { it.kind == GlassKind.CARD },
            )

            answerAndSwap(look.name)
            var last = home
            assertTrue("${look.name}: the first frame fell to $height", height >= home - 0.5f)
            frames(700) {
                assertTrue("${look.name}: the card went back from $last to $height", height >= last - 0.5f)
                last = height
                assertEquals("${look.name}: the header", bar, header())
            }
            assertEquals("${look.name}: the height of its rows", goal, height, 0.5f)
        }
    }

    @Test
    fun aShorterAnswerOrNoneLeavesNoHeightBehind() {
        val two = natural(plain, "Xqzzvq")
        val none = natural(plain, NOWHERE)
        for (reduced in listOf(false, true)) {
            val what = if (reduced) "reduced motion" else "motion"
            open(reduced = reduced)
            type("Oer")
            answer()
            frames(700)
            val tall = height
            assertTrue("$what: $tall against $two and $none", tall > two + 100f && tall > none + 100f)

            ask { model.query = "Xqzzvq" }
            frames(600) { assertEquals("$what: waiting for two rows", tall, height, 0.5f) }
            for (old in ANSWERS.getValue("Oer")) assertEquals("$what: $old does not fit", 0, shown(old))
            val spare = card().bottom - skeleton().bottom
            assertTrue("$what: $spare of the card are empty below the skeleton", spare in 0f..62f)
            answerAndSwap("$what, two rows")
            assertReadable("$what, two rows", "Xqzzvq Dorf")
            if (reduced) assertEquals("$what: at once", two, height, 0.5f)
            frames(700)
            assertEquals("$what: two rows", two, height, 0.5f)

            ask { model.query = NOWHERE }
            var last = height
            frames(600) {
                assertTrue("$what: waiting after two rows, from $last to $height", height >= last - 0.5f)
                last = height
            }
            answerAndSwap("$what, nothing")
            assertReadable("$what, nothing", "No results")
            if (reduced) assertEquals("$what: at once", none, height, 0.5f)
            frames(700)
            assertEquals("$what: nothing", none, height, 0.5f)
        }
    }

    @Test
    fun rowsThatStillFitStayReadableAndTheOthersGoWithTheLetter() {
        open()
        type("Oe")
        answer()
        frames(700)
        val tall = height
        val kept = OER.filter { shown(it) > 0 }
        assertEquals("All three are among the first results", OER, kept)

        ask { ui.onNode(hasSetTextAction()).performTextInput("r") }
        frames(480) {
            for (gone in OE - OER) assertEquals("$gone does not fit any more", 0, shown(gone))
            assertEquals("Waiting with three rows", tall, height, 0.5f)
            assertEquals("No skeleton next to rows", 0, skeletons())
        }
        for (row in kept) {
            assertReadable("Waiting", row)
            ui.onNodeWithText(row).assertHasClickAction()
        }

        answer()
        frames(240) {
            val picture = shot()
            for (row in kept) assertReadable("The answer coming in", row, picture)
        }
        frames(500)
        val own = height
        assertEquals("The answer's own height", natural(plain, "Oer"), own, 0.5f)
    }

    @Test
    fun anAnswerThatDoesNotComeHoldsNoEmptyCard() {
        open()
        type("Oe")
        answer()
        frames(700)
        val tall = height
        ask { ui.onNode(hasSetTextAction()).performTextInput("r") }
        frames(480)
        assertEquals(tall, height, 0.5f)
        frames(3_000)
        val patient = height
        assertTrue("Three rows in a card of $patient, it was $tall", patient < tall - 60f)
        assertTrue("The rows are still in it", OER.all(::inside))
        // A letter later there is nothing to go back to.
        ask { model.query = "Oerl" }
        frames(320) { assertEquals("The next letter", patient, height, 0.5f) }
    }

    @Test
    fun clearingClosingAndOpeningAgainStartFromTheEmptySearch() {
        open()
        val home = height
        type("Oer")
        answer()
        frames(700)
        val tall = height
        ask { model.query = "Oerx" }
        frames(320)
        assertEquals("Waiting", tall, height, 0.5f)

        ask { model.query = "" }
        ui.runOnUiThread { drop() }
        frames(700)
        assertEquals("Cleared", home, height, 0.5f)
        type("X")
        assertEquals("The first letter again", home, height, 0.5f)

        ui.runOnUiThread { model.back() }
        frames(100)
        ui.runOnUiThread { drop() }
        assertEquals(
            "Closed",
            0,
            ui.onAllNodes(hasTestTag(SEARCH_RESULTS_SURFACE_TAG), true).fetchSemanticsNodes().size,
        )
        ui.runOnUiThread { model.search(false) }
        frames(700)
        assertEquals("Opened again", home, height, 0.5f)

        // Opened with text there is no height to keep: the skeleton has its own.
        ui.runOnUiThread { model.back() }
        frames(100)
        ui.runOnUiThread { model.search(false, "Xqzz") }
        frames(700)
        assertEquals(1, skeletons())
        assertTrue("A new search waits in $height, not in the last one's $home", height < home - 20f)
    }

    @Test
    fun withoutANetworkTheNoticeIsInSightAndTheSearchStartsAgainWithIt() {
        val network = shadowOf(host.get().getSystemService(ConnectivityManager::class.java))
        network.setActiveNetworkInfo(null)
        val before = network.networkCallbacks.toSet()
        val name = "Oerlikon Nord"
        model.library.savePlace(
            Place.newBuilder()
                .setId("st:$name")
                .setName(name)
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setPos(coord(47.4, 8.5))
                .build(),
            "work",
            name,
        )
        open()
        ui.runOnUiThread { keyboard = 620 }
        frames(16)
        type("Oerl")
        assertTrue("One's own place is there at once", shown(name) > 0)
        answer()
        frames(600)
        val notice =
            ui.onNodeWithText("Search is unavailable. Showing only stops and map places saved on this device.")
                .fetchSemanticsNode()
        assertTrue("${notice.boundsInRoot} in ${card()}", notice.boundsInRoot.top >= card().top)
        assertEquals("cut off", notice.size.height.toFloat(), notice.boundsInRoot.height, 0.5f)

        val attempt = model.searchAttempt
        val again = model.searchAgain
        ui.runOnUiThread {
            (network.networkCallbacks - before).forEach { it.onAvailable(ShadowNetwork.newInstance(7)) }
        }
        frames(100)
        assertEquals("Asked again", again + 1, model.searchAgain)
        assertEquals("The list goes back to its top", attempt, model.searchAttempt)
        gates.remove(DOWN)
        ask {}
        val there = requireNotNull(model.searchReply)
        assertSame("What is there stays until the answer", there, model.replyInSight())
        assertFalse("and nothing says that it is searching", model.searchWaiting)
        answer()
        frames(600)
        assertEquals("Its own failure is not a new network", again + 1, model.searchAgain)
    }

    @Test
    fun aWaitingCardMakesRoomForTheKeyboardAndComesBack() {
        open()
        val home = height
        type("Oer")
        ui.runOnUiThread { keyboard = 620 }
        frames(16)
        val limit = 892f - 620f
        frames(500) { assertTrue("Over the keyboard: ${card()}", card().bottom <= limit + 0.5f) }
        ui.runOnUiThread { keyboard = 0 }
        frames(700)
        assertEquals("As before the keyboard", home, height, 0.5f)
    }
}
