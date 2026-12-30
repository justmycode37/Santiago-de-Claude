package app.omniroute.santiago

import android.app.Application
import android.os.Looper
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.asRef
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.localClient
import app.omniroute.santiago.map.platformIndex
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kante.v1.BBox
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.SearchRequest
import kante.v1.SearchResponse
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** Overlapping searches: the test decides when each request's coroutine and reply get to run. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class SearchRequestOwnershipTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    private class Gate {
        val asked = CountDownLatch(1)
        val answer = CountDownLatch(1)
        lateinit var request: SearchRequest
        var rows: List<Place>? = null
        var fail = false
    }

    /** Holds a coroutine's resumptions until the test runs them. */
    private class Steps : CoroutineDispatcher() {
        private val tasks = LinkedBlockingQueue<Runnable>()

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            tasks.add(block)
        }

        fun runUntil(done: () -> Boolean) {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(20)
            while (!done()) {
                assertTrue("The search did not get there", System.nanoTime() < deadline)
                tasks.poll(10, TimeUnit.MILLISECONDS)?.run()
            }
        }
    }

    private inner class Request {
        private val steps = Steps()
        val job: Job = CoroutineScope(steps).launch { model.performSearch() }

        fun runUntilAsked(query: String) = steps.runUntil { gate(query).asked.count == 0L }

        fun finish() = steps.runUntil { job.isCompleted }
    }

    private companion object {
        const val NOWHERE = "Xqzzvq"
    }

    private val app: Application
        get() = ApplicationProvider.getApplicationContext()

    private val gates = ConcurrentHashMap<String, Gate>()
    private lateinit var model: Planner

    private fun gate(query: String) = gates.getOrPut(query) { Gate() }

    private fun gatedClient() = localClient { _, bytes ->
        val search = SearchRequest.parseFrom(bytes)
        val query = search.q
        val gate = gate(query)
        gate.request = search
        gate.asked.countDown()
        if (!gate.answer.await(20, TimeUnit.SECONDS)) throw IOException("Never answered")
        if (gate.fail) throw IOException("Search unavailable")
        // Eight stations, so the bundled stops are not added.
        val found = if (query == NOWHERE) IntRange.EMPTY else 1..8
        SearchResponse.newBuilder()
            .addAllResults(
                gate.rows
                    ?: found.map { n ->
                        Place.newBuilder()
                            .setName("$query stop $n")
                            .setId("$query-$n")
                            .setKind(PlaceKind.PLACE_KIND_STATION)
                            .setPos(coord(47.4 + n * .01, 8.5))
                            .build()
                    },
            )
            .build()
    }

    @Before
    fun setup() {
        assertTrue(app.getSharedPreferences("santiago.shared", 0).edit().clear().commit())
        model =
            Planner(app, gatedClient()).apply {
                ready = true
                settings.completeIntro()
                search(false, "Oe")
            }
        // Opening Search reads the categories, and a search waits for them. They are there before the first letter.
        val categories = model.ensureCategories()
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(20)
        while (!categories.isCompleted) {
            assertTrue("The categories were not read", System.nanoTime() < deadline)
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(5)
        }
        assertTrue(model.categories.isNotEmpty())
    }

    @After
    fun release() {
        gates.values.forEach { it.answer.countDown() }
    }

    private fun station(id: String) =
        Place.newBuilder()
            .setName("Bern")
            .setId(id)
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .setPos(coord(46.949, 7.439))
            .build()

    private fun ambiguous(text: String = "Bern 7"): Request {
        model.query = text
        return Request().apply {
            // Neither reply has been released yet. Both requests belong to this search.
            for (query in listOf(text, "Bern")) {
                runUntilAsked(query)
                assertEquals(SearchRequest.newBuilder().setQ(query).setLimit(10).build(), gate(query).request)
            }
        }
    }

    @Test
    fun barePlatformKeepsTheRankedPrimaryResultsAndAddsOnlyTheMatchingEdge() {
        val bern = station("st:Parentch:1:sloid:7000")
        val address =
            bern.toBuilder().setId("address:7").setName("Bern 7").setKind(PlaceKind.PLACE_KIND_ADDRESS).build()
        val other = address.toBuilder().setId("address:1").setName("Bern 1").build()
        val request = ambiguous()
        gate("Bern 7").rows = listOf(other, address, address)
        gate("Bern").rows = listOf(other, station("unknown"), bern)
        release()
        request.finish()

        val items = model.searchReply!!.items
        assertEquals(listOf("Bern, platform 7", "Bern 7", "Bern 1"), items.map { it.name })
        val platform = items.first()
        val index = runBlocking { requireNotNull(platformIndex(app)) }
        val edge = index.edges(bern.id).first { index.ref(it) == "7" }
        assertEquals(requireNotNull(index.at(edge)).pos, platform.asRef().pos)
        assertTrue(platform.asRef().id.isEmpty())
        assertEquals("Train", platform.detail)
        assertTrue(platform.hasDistM())
    }

    @Test
    fun explicitPlatformUsesTheStationQueryAlone() {
        model.query = "Bern Gleis 7"
        val request = Request()
        request.runUntilAsked("Bern")
        gate("Bern").rows = listOf(station("st:Parentch:1:sloid:7000"))
        release()
        request.finish()
        assertEquals(setOf("Bern"), gates.keys)
        assertEquals(listOf("Bern, platform 7", "Bern"), model.searchReply!!.items.take(2).map { it.name })
    }

    @Test
    fun anUnknownPlatformDoesNotFallBackToTheStationCentre() {
        val request = ambiguous("Bern 99")
        gate("Bern").rows = listOf(station("st:Parentch:1:sloid:7000"))
        release()
        request.finish()
        val names = model.searchReply!!.items.map { it.name }
        assertEquals(8, names.size)
        assertTrue(names.all { it.startsWith("Bern 99 stop ") })
    }

    @Test
    fun onlyTheFirstTwoStationResultsAreCandidates() {
        val request = ambiguous()
        gate("Bern").rows = listOf(station("unknown"), station("another"), station("st:Parentch:1:sloid:7000"))
        release()
        request.finish()
        val names = model.searchReply!!.items.map { it.name }
        assertEquals(8, names.size)
        assertTrue(names.all { it.startsWith("Bern 7 stop ") })
    }

    @Test
    fun platformMustBeInsideTheRequestedArea() {
        model.searchArea = BBox.newBuilder().setSouthWest(coord(47.3, 8.4)).setNorthEast(coord(47.6, 8.6)).build()
        val inArea = ambiguous()
        gate("Bern").rows = listOf(station("st:Parentch:1:sloid:7000"))
        release()
        inArea.finish()
        val names = model.searchReply!!.items.map { it.name }
        assertEquals(8, names.size)
        assertTrue(names.all { it.startsWith("Bern 7 stop ") })
    }

    @Test
    fun aFailedStationLookupLeavesThePrimaryReplyUsable() {
        val request = ambiguous()
        gate("Bern").fail = true
        release()
        request.finish()
        val reply = model.searchReply!!
        assertFalse(reply.offline)
        assertEquals(8, reply.items.size)
        assertTrue(reply.items.all { it.name.startsWith("Bern 7 stop ") })
    }

    @Test
    fun aLatePlatformCannotReplaceANewerReply() {
        val first = ambiguous()
        gate("Bern 7").answer.countDown()
        answer("Oer")
        val newer = model.searchReply!!
        gate("Bern").rows = listOf(station("st:Parentch:1:sloid:7000"))
        gate("Bern").answer.countDown()
        first.finish()
        assertEquals(newer, model.searchReply)
        assertEquals(newer.items, model.pins)
        assertFalse(model.searchBusy)
    }

    @Test
    fun cancellingABarePlatformSearchDoesNotWaitForEitherReply() {
        val request = ambiguous()
        model.back()
        request.job.cancel()
        request.finish()
        assertTrue(request.job.isCancelled)
        assertNull(model.searchReply)
        assertFalse(model.searchBusy)
    }

    @Test
    fun aReplacedRequestFinishingLateLeavesTheNewerOneBusy() {
        val first = Request()
        first.runUntilAsked("Oe")

        model.query = "Oer"
        first.job.cancel()
        val second = Request()
        second.runUntilAsked("Oer")
        first.finish()

        assertTrue("The newer search is still waiting for its reply", model.searchBusy)
        gate("Oer").answer.countDown()
        second.finish()
        assertFalse(model.searchBusy)
        val names = model.searchReply!!.items.map { it.name }
        assertEquals(8, names.size)
        assertTrue(names.all { it.startsWith("Oer ") })
    }

    @Test
    fun cancellingTheOnlyRequestStopsTheBusyState() {
        val only = Request()
        only.runUntilAsked("Oe")
        assertTrue(model.searchBusy)

        model.back()
        only.job.cancel()
        only.finish()

        assertFalse(model.searchBusy)
        assertNull(model.searchReply)
    }

    @Test
    fun clearingTheTextStopsTheBusyState() {
        val first = Request()
        first.runUntilAsked("Oe")

        model.query = ""
        first.job.cancel()
        Request().finish()
        assertFalse(model.searchBusy)
        first.finish()

        assertFalse(model.searchBusy)
        assertNull(model.searchReply)
    }

    /** Runs the search for [text] to its end. */
    private fun answer(text: String) {
        model.query = text
        val request = Request()
        request.runUntilAsked(text)
        gate(text).answer.countDown()
        request.finish()
    }

    @Test
    fun aNewLetterWaitsBeforeItsRequestHasStarted() {
        assertTrue("Opened with text, nothing asked yet", model.searchWaiting)
        assertNull(model.replyInSight())
        answer("Oe")
        assertFalse(model.searchWaiting)
        val reply = model.searchReply
        assertEquals(8, reply!!.items.size)
        assertEquals(reply, model.replyInSight())

        // The frame that shows the letter is drawn before performSearch runs.
        model.query = "Oer"
        assertFalse(model.searchBusy)
        assertTrue(model.searchWaiting)
        assertNull("Rows for the older text do not fit", model.replyInSight())
        model.query = "Oe sto"
        assertTrue(model.searchWaiting)
        assertEquals("These still do", 8, model.replyInSight()!!.items.size)
        model.query = "Oe"
        assertFalse("Back to the text that has its reply", model.searchWaiting)
        assertEquals(reply, model.replyInSight())
        model.query = " "
        assertFalse(model.searchWaiting)
    }

    @Test
    fun aReplyWithoutResultsEndsTheWait() {
        answer(NOWHERE)
        assertTrue(model.searchReply!!.items.isEmpty())
        assertFalse(model.searchBusy)
        assertFalse(model.searchWaiting)

        model.query = NOWHERE + "x"
        assertTrue(model.searchWaiting)
        assertNull("No word about the new text yet", model.replyInSight())
    }

    @Test
    fun theSameSearchOpenedAgainWaitsForItsOwnReply() {
        answer("Oe")
        model.back()
        assertFalse("No search, nothing to wait for", model.searchWaiting)
        model.search(false, "Oe")
        assertTrue(model.searchWaiting)
        assertNull(model.replyInSight())
    }

    @Test
    fun aReplyArrivingAfterDismissalButBeforeCancellationIsDropped() {
        val only = Request()
        only.runUntilAsked("Oe")

        model.back()
        gate("Oe").answer.countDown()
        only.finish()

        assertNull(model.searchReply)
        assertTrue(model.pins.isEmpty())
        assertFalse(model.searchBusy)
    }
}
