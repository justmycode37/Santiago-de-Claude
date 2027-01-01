package app.omniroute.santiago.map

import app.omniroute.santiago.kante.MapFilesWire
import app.omniroute.santiago.kante.MapFilesWire.Outcome
import app.omniroute.santiago.kante.MapFilesWire.Shelf
import app.omniroute.santiago.kante.SharedRules
import java.io.File
import java.io.FileFilter
import java.io.IOException
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Real calls through [MapFiles.client], with a network and a clock of the test's own. */
class MapFilesTest {
    @get:Rule val rules = SharedRules.use()
    @get:Rule val folder = TemporaryFolder()

    private val root
        get() = File(folder.root, "map-files")

    @Volatile private var located = true
    @Volatile private var isOnline = true
    @Volatile private var time = 1_800_000_000_000L
    @Volatile private var status = 200
    @Volatile private var hold: CountDownLatch? = null
    private val asked = Collections.synchronizedList(mutableListOf<Request>())

    private val network =
        OkHttpClient.Builder()
            .addInterceptor { chain ->
                asked += chain.request()
                hold?.await(5, TimeUnit.SECONDS)
                if (!isOnline) throw IOException("no connection")
                Response.Builder()
                    .request(chain.request())
                    .protocol(Protocol.HTTP_1_1)
                    .code(status)
                    .message("")
                    .body((if (status == 200) "tile ${asked.size}" else "").toResponseBody())
                    .build()
            }
            .build()
    private val files by lazy { open() }

    @Volatile private var othersForgot = 0

    private fun open() = MapFiles(root, { located }, network, { othersForgot++ }) { time }

    private fun get(address: String, from: MapFiles = files): Pair<Int, String> =
        from.client.newCall(Request.Builder().url(address).build()).execute().use { it.code to it.body!!.string() }

    private fun shelf(name: String) = File(root, name).list().orEmpty().toList()

    private fun until(check: () -> Boolean) {
        val end = System.nanoTime() + 5_000_000_000
        while (!check()) {
            assertTrue("in time", System.nanoTime() < end)
            Thread.sleep(5)
        }
    }

    @Test
    fun startupCleanupDoesNotDiscardATileBeingStored() {
        val scan = CountDownLatch(1)
        val publishing = CountDownLatch(1)
        val finish = CountDownLatch(1)
        val delayedRoot =
            object : File(folder.root, "map-files") {
                override fun listFiles(filter: FileFilter?): Array<File>? {
                    check(scan.await(10, TimeUnit.SECONDS))
                    return super.listFiles(filter)
                }
            }
        val abandoned = File(delayedRoot, "new-abandoned")
        delayedRoot.mkdirs()
        abandoned.writeText("partial")
        val cache =
            MapFiles(delayedRoot, { located }, network) {
                // The first file has been renamed but still holds the publication lock.
                publishing.countDown()
                check(finish.await(10, TimeUnit.SECONDS))
                time
            }
        val font = FutureTask { get(FONT, cache) }
        val tile = FutureTask { get(BERN, cache) }
        thread { font.run() }
        try {
            assertTrue(publishing.await(5, TimeUnit.SECONDS))
            val writer = thread { tile.run() }
            until {
                writer.state == Thread.State.BLOCKED &&
                    root.listFiles().orEmpty().any { it != abandoned && it.isFile && it.length() > 0 }
            }
            scan.countDown()
            cache.flushForTests()
            assertFalse(abandoned.exists())
        } finally {
            scan.countDown()
            finish.countDown()
        }
        assertEquals("tile 1", font.get(5, TimeUnit.SECONDS).second)
        assertEquals("tile 2", tile.get(5, TimeUnit.SECONDS).second)
        isOnline = false
        assertEquals("tile 2", get(BERN, open()).second)
        assertEquals(2, asked.size)
    }

    @Test
    fun whatWasSeenIsThereWithoutANetworkAlsoAfterARestart() {
        assertEquals(200 to "tile 1", get(BERN))
        assertEquals(200 to "tile 1", get(BERN))
        assertEquals("loaded once", 1, asked.size)
        isOnline = false
        time += TimeUnit.DAYS.toMillis(90)
        assertEquals(200 to "tile 1", get(BERN, open()))
        assertTrue(runCatching { get(ZURICH) }.exceptionOrNull() is IOException)
    }

    @Test
    fun whoAsksForTheSameAtOnceWaitsForOneLoad() {
        hold = CountDownLatch(1)
        val all = Executors.newFixedThreadPool(4)
        val answers = List(4) { all.submit<Pair<Int, String>> { get(BERN) } }
        until { asked.isNotEmpty() && files.client.dispatcher.runningCallsCount() == 4 }
        hold!!.countDown()
        assertEquals(List(4) { 200 to "tile 1" }, answers.map { it.get(5, TimeUnit.SECONDS) })
        assertEquals(1, asked.size)
        all.shutdown()
    }

    @Test
    fun aCancelledCallDoesNotTakeTheFileFromTheOthers() {
        hold = CountDownLatch(1)
        val first = thread { get(BERN) }
        until { asked.size == 1 }
        val waiting = files.client.newCall(Request.Builder().url(BERN).build())
        var failure: Throwable? = null
        val second = thread { failure = runCatching { waiting.execute() }.exceptionOrNull() }
        until { files.client.dispatcher.runningCallsCount() == 2 }
        waiting.cancel()
        second.join(5_000)
        assertTrue("given up while the first is still on its way", failure is IOException && first.isAlive)
        hold!!.countDown()
        first.join(5_000)
        assertEquals(200 to "tile 1", get(BERN))
    }

    @Test
    fun whatTellsOfThePositionGoesWithIt() {
        get(BERN)
        get(FONT)
        located = false
        get(ZURICH)
        assertEquals(1, shelf("located").size)
        files.forget()
        files.flushForTests()
        assertEquals(listOf("common", "seen"), root.list()!!.sorted())
        assertFalse(root.walk().any { it.isFile && it.name.contains("8530") })
        isOnline = false
        assertEquals("tile 3", get(ZURICH).second)
        assertEquals("tile 2", get(FONT).second)
        assertTrue(runCatching { get(BERN) }.isFailure)
    }

    @Test
    fun whatIsOnItsWayWhenItIsForgottenIsShownButNotKept() {
        hold = CountDownLatch(1)
        var answer: Pair<Int, String>? = null
        val load = thread { answer = get(BERN) }
        until { asked.size == 1 }
        located = false
        files.forget()
        files.flushForTests()
        hold!!.countDown()
        load.join(5_000)
        assertEquals(200 to "tile 1", answer)
        assertTrue(shelf("located").isEmpty() && root.walk().none { it.isFile })
    }

    @Test
    fun aDeletionThatWasCutShortIsFinishedAtTheNextStart() {
        File(root, "gone-1").mkdirs()
        File(root, "gone-1/a-tile").writeText("here")
        File(root, "new-1").writeText("half")
        open().flushForTests()
        assertEquals(emptyList<String>(), root.list()!!.toList())
    }

    @Test
    fun whatOthersKeepOfTheMapGoesWithThePositionAlone() {
        located = false
        repeat(2) { files.forget() }
        files.flushForTests()
        assertEquals("what is from before there were shelves", 1, othersForgot)
        get(BERN)
        files.forget()
        files.flushForTests()
        assertEquals(1, othersForgot)
        located = true
        get(ZURICH)
        files.forget()
        files.flushForTests()
        assertEquals(2, othersForgot)
    }

    private fun wanted(vararg addresses: String) = addresses.map {
        MapFilesWire.Wanted(it, MapFilesWire.file(MapFilesWire.File(it, true))!!.name)
    }

    /** The map reads the very files that were loaded ahead. */
    @Test
    fun theMapRoundThemIsThereWhereItWasNeverSeen() {
        val here = MapFilesWire.Place(at = MapFilesWire.Point(46.9488, 7.4391), now = 0.0)
        val round = MapFilesWire.place(here)!!.start.single().files!!
        assertEquals(Outcome.DONE, files.keep(round, Shelf.PLACE))
        assertEquals(round.size, asked.size)
        assertEquals(round.map { it.name }.sorted(), shelf("place").sorted())
        assertEquals(Outcome.DONE, files.keep(round, Shelf.PLACE, isDear = { true }))
        assertEquals("it is all there", round.size, asked.size)
        isOnline = false
        for (w in round) assertEquals(200, get(w.address).first)
        located = false
        files.forget()
        files.flushForTests()
        assertTrue(root.walk().none { it.isFile })
    }

    @Test
    fun aJourneyStaysWhenThePositionIsForgottenAndGivesWayToTheNext() {
        get(BERN)
        assertEquals(Outcome.DONE, files.keep(wanted(BERN), Shelf.JOURNEY))
        assertEquals("it was there already", 1, asked.size)
        files.forget()
        files.flushForTests()
        assertEquals("tile 1", get(BERN).second)
        assertEquals(Outcome.DONE, files.keep(wanted(ZURICH), Shelf.JOURNEY))
        assertEquals(wanted(ZURICH).map { it.name }, shelf("journey"))
        assertEquals(wanted(BERN).map { it.name }, shelf("located"))
        isOnline = false
        assertEquals("without a network the last one stays", Outcome.FAILED, files.keep(wanted(FONT), Shelf.JOURNEY))
        assertEquals(Outcome.DEAR, files.keep(wanted(FONT), Shelf.JOURNEY, isDear = { true }))
        assertEquals(
            "nor for one that is not wanted",
            Outcome.FAILED,
            files.keep(wanted(BERN), Shelf.JOURNEY) { false },
        )
        assertEquals(wanted(ZURICH).map { it.name }, shelf("journey"))
    }

    @Test
    fun aPlaceThatWasOnItsWayWhenItIsForgottenDoesNotCome() {
        hold = CountDownLatch(1)
        var isDone = true
        val load = thread { isDone = files.keep(wanted(BERN, ZURICH), Shelf.PLACE) == Outcome.DONE }
        until { asked.size == 1 }
        files.forget()
        files.flushForTests()
        hold!!.countDown()
        load.join(5_000)
        assertFalse(isDone)
        assertTrue(shelf("place").isEmpty())
    }

    @Test
    fun anOldFileIsTheAnswerAtOnceAndIsAskedForAgainOnce() {
        get(BERN)
        assertNull(asked[0].header("If-Modified-Since"))
        time += TimeUnit.DAYS.toMillis(8)
        status = 304
        assertEquals("tile 1", get(BERN).second)
        until { asked.size == 2 && files.client.dispatcher.runningCallsCount() == 0 }
        assertEquals("Fri, 15 Jan 2027 08:00:00 GMT", asked[1].header("If-Modified-Since"))
        assertEquals("tile 1", get(BERN, open()).second)
        assertEquals("it is as good as new", 2, asked.size)

        time += TimeUnit.DAYS.toMillis(8)
        status = 200
        val next = open()
        assertEquals("tile 1", get(BERN, next).second)
        until { asked.size == 3 && next.client.dispatcher.runningCallsCount() == 0 }
        assertEquals("tile 3", get(BERN, next).second)
    }

    @Test
    fun aTileThatDoesNotExistIsRememberedAndAFailureIsNot() {
        status = 404
        assertEquals(204, get(BERN).first)
        status = 503
        assertEquals(503, get(ZURICH).first)
        isOnline = false
        assertEquals("the tile beside it need not wait", 204, get(BERN).first)
        assertTrue(runCatching { get(ZURICH) }.isFailure)
    }

    @Test
    fun whatIsNotTheMapsPassesThrough() {
        repeat(2) { get("https://example.com/14/8530/5765.pbf") }
        assertEquals(2, asked.size)
        assertFalse(root.walk().any { it.isFile })
    }

    @Test
    fun bytesAreKeptAsTheyCame() {
        val all = ByteArray(256) { it.toByte() }
        val plain =
            OkHttpClient.Builder().addInterceptor {
                Response.Builder()
                    .request(it.request())
                    .protocol(Protocol.HTTP_1_1)
                    .code(200)
                    .message("")
                    .body(all.toResponseBody())
                    .build()
            }
        val from = MapFiles(root, { true }, plain.build())
        repeat(2) {
            val call = from.client.newCall(Request.Builder().url(BERN).build())
            assertArrayEquals(all, call.execute().use { r -> r.body!!.bytes() })
        }
    }

    private companion object {
        const val TILES = "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0"
        const val BERN = "$TILES/14/8530/5765.pbf"
        const val ZURICH = "$TILES/14/8580/5737.pbf"
        const val FONT = "https://vectortiles.geo.admin.ch/fonts/Frutiger%20Neue%20Bold/0-255.pbf"
    }

    @Test
    fun whatTheMapJustFailedToLoadIsNotLoadedForTheBuses() {
        isOnline = false
        assertThrows(IOException::class.java) { get("$TILES/14/8530/5766.pbf") }
        isOnline = true
        assertNull(MapRoads.load(files, "$TILES/14/8530/5766.pbf"))
        assertEquals(1, asked.size)
        assertNotNull("another one is", MapRoads.load(files, "$TILES/14/8531/5766.pbf"))
        time += 20_000
        assertNotNull(MapRoads.load(files, "$TILES/14/8530/5766.pbf"))
        assertNotNull("it is there now", MapRoads.load(files, "$TILES/14/8530/5766.pbf"))
        assertEquals(3, asked.size)
    }
}
