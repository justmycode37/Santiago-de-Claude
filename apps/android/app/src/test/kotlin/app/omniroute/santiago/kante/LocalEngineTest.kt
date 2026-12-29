package app.omniroute.santiago.kante

import android.content.ComponentCallbacks2
import app.omniroute.santiago.LEFT_ALONE
import app.omniroute.santiago.NO_MEMORY
import app.omniroute.santiago.NO_STORAGE
import app.omniroute.santiago.SAVES_DATA
import app.omniroute.santiago.TIMETABLE_LATER
import app.omniroute.santiago.UPDATE_NEEDED
import app.omniroute.santiago.kante.LocalEngine.Answer
import app.omniroute.santiago.kante.LocalEngine.ClosedReason
import app.omniroute.santiago.kante.LocalEngine.State
import app.omniroute.santiago.readable
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.file.Files
import java.util.Collections
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.PlanRequest
import kante.v1.TripRequest
import kante.v1.Via
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test

/**
 * The engine in the app, with a made-up library and a made-up server (as
 * apps/ios/SantiagoTests/LocalEngineTests.swift). What is done when is tested where it is written:
 * engine/rust/crates/client/src/session_tests.rs and engine/rust/crates/rules/src/sides.rs.
 */
class LocalEngineTest {
    @get:Rule val rules = SharedRules.use()

    /** The server, what was asked of it and of the library, and the clock. */
    private class World {
        @Volatile var isOff = false
        @Volatile var hasLive = true
        @Volatile var t = 1_000_000L
        @Volatile var wants = listOf<String>()
        @Volatile var replies = mapOf<String, Answer>()
        @Volatile var slowMs = 0L
        @Volatile var workMs = 0L
        @Volatile var queueMs = 0L
        @Volatile var hasLibrary = true
        /** What it says before anything else. */
        val says: MutableList<EngineTask> = Collections.synchronizedList(mutableListOf())
        val asked: MutableList<String> = Collections.synchronizedList(mutableListOf())
        val loaded: MutableList<String> = Collections.synchronizedList(mutableListOf())
        val got: MutableList<String> = Collections.synchronizedList(mutableListOf())
        val calledOff = AtomicInteger()
        val agains = AtomicInteger()
        val freed = AtomicInteger()
        val shorts = AtomicInteger()
        @Volatile var savesData = false
        val looks = AtomicInteger()
        @Volatile var noted: String? = null
        val folder: File = Files.createTempDirectory("kante").toFile()
        val own = File(folder, "server")

        fun engine() =
            LocalEngine(
                LocalEngine.Parts(
                    folder = own,
                    session = { _, noted, _ ->
                        this.noted = noted?.let { String(it) }
                        if (hasLibrary) Session(this) else null
                    },
                    get = { path, _, _ -> answer(path) },
                    clockMs = { t },
                    savesData = { savesData },
                ),
            )

        private suspend fun answer(path: String): EngineFile {
            if (isOff) throw IOException("no connection")
            loaded += path
            if (slowMs > 0) delay(slowMs)
            return EngineFile(200, "file".toByteArray())
        }

        /** (it opens beside the caller) */
        suspend fun opened(): LocalEngine {
            val engine = engine()
            engine.isInFront(true)
            until { engine.isReady }
            return engine
        }
    }

    /** A session that answers "method files it has", once it has what it wants. */
    private class Session(val world: World) : EngineSession {
        private class Question(val id: Long, val method: String, val alone: Boolean) {
            var gets = 0
            var isWithout = false
        }

        private val says = ArrayDeque<EngineTask>()
        private val line = ArrayDeque<Question>()
        private val has = sortedSetOf<String>()
        private val coming = HashMap<Long, String>()
        private var at: Question? = null
        private var ids = 0L
        private var short = -LocalEngine.SHORT_MS

        override fun front(on: Boolean, now: Long) {
            says += EngineTask.Is(if (on) State.Open else State.Closed)
        }

        override fun again(online: Boolean, now: Long) {
            world.agains.incrementAndGet()
        }

        override fun memoryIsShort(now: Long) {
            if (now - short < LocalEngine.SHORT_MS) says += EngineTask.Is(State.Closed)
            short = now
            world.shorts.incrementAndGet()
        }

        override fun ask(id: Long, method: String, request: ByteArray, alone: Boolean, now: Long) {
            if (world.queueMs > 0) says += EngineTask.Wait(now + world.queueMs)
            line += Question(id, method, alone)
        }

        override fun prepare(request: ByteArray, wakes: Boolean, now: Long) {}

        override fun cancel(id: Long, now: Long) {
            world.calledOff.incrementAndGet()
            line.removeAll { it.id == id }
            if (at?.id == id) at = null
        }

        override fun room(memory: Boolean, storage: Boolean) {}

        override fun got(id: Long, file: EngineFile, came: Long, now: Long) {
            val name = coming.remove(id) ?: return
            world.got += "$name ${file.code} ${String(file.data)}"
            if (file.code == 200) has += name
            at?.let {
                it.gets--
                if (file.code != 200) it.isWithout = true
            }
        }

        override fun next(now: Long): EngineTask {
            world.looks.incrementAndGet()
            world.says.removeFirstOrNull()?.let {
                return it
            }
            says.removeFirstOrNull()?.let {
                return it
            }
            val q = at ?: line.removeFirstOrNull() ?: return EngineTask.Wait(-1)
            at = q
            if (q.gets > 0) return EngineTask.Wait(-1)
            world.asked += q.method
            if (world.workMs > 0) Thread.sleep(world.workMs)
            val isLive = world.hasLive && !world.isOff
            val missing = world.wants - has
            val answer =
                world.replies[q.method]
                    ?: when {
                        !isLive && !q.alone -> Answer.None
                        q.isWithout -> Answer.None
                        missing.isEmpty() ->
                            Answer.Done(
                                "${q.method} ${has.joinToString(",")}${if (isLive) " live" else ""}".toByteArray(),
                                isLive,
                            )
                        else -> null
                    }
            if (answer == null) {
                q.gets = missing.size
                for (name in missing) {
                    coming[++ids] = name
                    val path = if (name.startsWith("live/")) name else "client/$RELEASE/$name.bin"
                    says += EngineTask.Get(ids, path, "", 20_000, diskOnly = q.method.startsWith("Cached"))
                }
                return EngineTask.More
            }
            at = null
            says += EngineTask.Said(q.id, answer)
            return EngineTask.More
        }

        override fun free() {
            world.freed.incrementAndGet()
        }
    }

    private val worlds = mutableListOf<World>()

    private fun world() = World().also { worlds += it }

    @After
    fun clear() {
        for (w in worlds) w.folder.deleteRecursively()
    }

    private suspend fun LocalEngine.said(method: String, alone: Boolean = false) = text(ask(method, NONE, alone))

    /** Says this, as soon as it is asked what to do. */
    private fun LocalEngine.hears(w: World, vararg tasks: EngineTask) {
        w.says += tasks
        again()
    }

    @Test
    fun loadsWhatAQuestionWantsAndKeepsIt() = runBlocking {
        val w = world()
        val e = w.opened()
        w.wants = listOf("ground/1", "live/profiles", "near/2")
        assertEquals("Plan ground/1,live/profiles,near/2 live", e.said("Plan"))
        // Another start: only what changes with the day is asked for again.
        w.loaded.clear()
        assertEquals("Plan ground/1,live/profiles,near/2 live", w.opened().said("Plan"))
        assertEquals(listOf("live/profiles"), w.loaded.toList())
        // Without a connection it is told so.
        w.got.clear()
        w.wants = listOf("ground/1", "ground/3")
        w.isOff = true
        assertEquals("none", w.opened().said("Plan", alone = true))
        assertEquals(listOf("ground/1 200 file", "ground/3 0 "), w.got.sorted())
    }

    @Test
    fun privateLookupsUseFilesFromAnEarlierSessionAndReportMissesWithoutDownloads() = runBlocking {
        val w = world()
        w.wants = listOf("ground/1")
        assertEquals("Plan ground/1 live", w.opened().said("Plan"))
        w.loaded.clear()
        w.got.clear()

        val restarted = w.opened()
        assertEquals("CachedPlan ground/1 live", restarted.said("CachedPlan", alone = true))
        w.wants = listOf("ground/2", "live/now")
        assertEquals("none", restarted.said("CachedReverse", alone = true))
        assertEquals(listOf("ground/1 200 file", "ground/2 0 ", "live/now 0 "), w.got.sorted())
        assertTrue(w.loaded.isEmpty())

        w.wants = listOf("ground/2")
        assertEquals("Plan ground/1,ground/2 live", restarted.said("Plan"))
        assertEquals(listOf("client/$RELEASE/ground/2.bin"), w.loaded.toList())
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun privatePlanWaitsForTheOpeningAndThenAMinute() = runTest {
        val w = world()
        w.replies = mapOf("CachedPlan" to Answer.Done(NONE, false))
        val engine =
            LocalEngine(
                LocalEngine.Parts(
                    folder = w.own,
                    session = { _, _, _ -> Session(w) },
                    get = { _, _, _ -> error("unexpected download") },
                    clockMs = { testScheduler.currentTime },
                    worker = StandardTestDispatcher(testScheduler),
                ),
            )
        val client = KanteClient(sides = EngineSides(engine))
        launch {
            delay(20_000)
            engine.isInFront(true)
        }
        val direct = PlanRequest.getDefaultInstance()
        val via = Via.getDefaultInstance()
        val several = direct.toBuilder().addVia(via).addVia(via).build()
        w.queueMs = 14_000
        client.cachedPlan(direct)
        assertEquals(34_000L, testScheduler.currentTime)
        w.queueMs = 29_000
        client.cachedPlan(several)
        assertEquals(63_000L, testScheduler.currentTime)

        w.queueMs = 70_000
        assertEquals(14, refusal { client.cachedPlan(direct) }.code)
        assertEquals(123_000L, testScheduler.currentTime)
        assertEquals(14, refusal { client.cachedPlan(several) }.code)
        assertEquals(183_000L, testScheduler.currentTime)
        assertTrue(w.loaded.isEmpty())

        w.queueMs = 0
        w.replies = mapOf("CachedPlan" to Answer.Later)
        val later = refusal { client.cachedPlan(direct) }
        assertEquals(NOT_READY, later.code)
        assertEquals("The timetable is still loading on this device. Try again in a moment.", later.readable())
        // Only the footpaths without stairs are missing.
        for ((answer, said) in
            listOf(Answer.PathsLater to "are still loading", Answer.PathsHeld to "could not be loaded")) {
            w.replies = mapOf("CachedPlan" to answer)
            val e = refusal { client.cachedPlan(direct) }
            assertTrue(!e.refused && e.readable().startsWith("The paths with few or no stairs $said"))
        }
    }

    @Test
    fun aFileThatCannotBeKeptIsReportedAsSuch() = runBlocking {
        val w = world()
        val e = w.opened()
        // (a file is where its folder should be)
        File(w.own, RELEASE).apply { parentFile!!.mkdirs() }.writeText("")
        w.says += EngineTask.Paths(LocalEngine.Paths.Loading)
        w.wants = listOf("footpaths/few")
        e.said("Plan")
        assertEquals(listOf("footpaths/few 507 file"), w.got.toList())
        assertTrue(e.isReady)
    }

    @Test
    fun whatIsOnItsWayIsNotLoadedTwice() = runBlocking {
        val w = world()
        val e = w.opened()
        w.wants = listOf("ground/1")
        w.slowMs = 300
        val first = async { e.said("Plan") }
        until { w.loaded.isNotEmpty() }
        first.cancel()
        assertEquals("Plan ground/1 live", e.said("Plan"))
        assertEquals(listOf("client/$RELEASE/ground/1.bin"), w.loaded.toList())
    }

    @Test
    fun whatToKeepAndWhatNot() = runBlocking {
        val w = world()
        val e = w.opened()
        assertNull(w.noted)
        w.wants = listOf("ground/1", "ground/2")
        e.said("Plan")
        val own = File(w.own, RELEASE)
        val old = System.currentTimeMillis() - 3 * 86_400_000L
        for (f in
            listOf(
                "server/00000000000000bb/base.bin",
                "other/release.json",
                "server/$RELEASE/ground/3.bin.1.new",
            )) File(w.folder, f).run {
            parentFile!!.mkdirs()
            writeText("old")
            setLastModified(old)
        }
        e.keepMeta("meta".toByteArray())
        e.hears(w, EngineTask.Drop("client/$RELEASE/ground/1.bin"), EngineTask.Note("noted".toByteArray()))
        until { File(w.own, "release.json").exists() }
        e.hears(w, EngineTask.Tidy(RELEASE))
        until { !File(w.folder, "other").exists() && !File(own, "ground/3.bin.1.new").exists() }
        assertEquals(listOf("2.bin"), File(own, "ground").list()!!.toList())
        assertEquals(setOf(RELEASE, "release.json", "meta"), w.own.list()!!.toSet())
        w.opened()
        assertEquals("noted", w.noted)
        assertEquals("meta", String(e.meta!!))
    }

    @Test
    fun ofVeryManyFilesThoseNotUsedForLongGo() = runBlocking {
        val w = world()
        val e = w.opened()
        val now = System.currentTimeMillis()
        val ground = File(w.own, "$RELEASE/ground").apply { mkdirs() }
        for (n in 0..4_000) {
            File(ground, "$n.bin").apply { writeText("") }.setLastModified(now - (n + 2) * 86_400_000L)
        }
        // (the lines and footpaths are loaded once per release and kept until the next release)
        val line = File(w.own, "$RELEASE/shapes/0.bin").apply { parentFile!!.mkdirs() }
        line.apply { writeText("") }.setLastModified(now - 9_000 * 86_400_000L)
        val footpath = File(w.own, "$RELEASE/footpaths/step-free.bin").apply { parentFile!!.mkdirs() }
        footpath.apply { writeText("") }.setLastModified(now - 9_000 * 86_400_000L)
        // (the oldest is used now)
        w.wants = listOf("ground/4000")
        e.said("Plan")
        e.hears(w, EngineTask.Tidy(RELEASE))
        until { ground.list()!!.size == 3_500 }
        assertTrue(File(ground, "4000.bin").exists() && File(ground, "0.bin").exists())
        assertFalse(File(ground, "3999.bin").exists())
        assertTrue(line.exists())
        assertTrue(footpath.exists())
    }

    @Test
    fun withoutTheLibraryNothingIsAskedOfTheServer() = runBlocking {
        val w = world()
        w.hasLibrary = false
        val e = w.engine()
        e.isInFront(true)
        e.again(atOnce = true)
        assertEquals("none", e.said("Plan"))
        assertFalse(e.isReady)
        assertTrue(w.loaded.isEmpty())
    }

    @Test
    fun whoHasNoServerDoesNotWaitForThePageToBeDrawn() = runBlocking {
        val w = world()
        w.isOff = true
        for (opens in listOf(true, false)) {
            val e = w.engine()
            val app = async {
                e.notYet(60_000)
                e.isInFront(opens)
            }
            assertEquals("none", e.said("Plan"))
            assertFalse(app.isCompleted)
            assertEquals(if (opens) "Plan " else "none", e.said("Plan", alone = true))
            app.await()
        }
    }

    @Test
    fun whenItEndsNobodyWaitsForIt() = runBlocking {
        val w = world()
        val e = w.opened()
        w.wants = listOf("ground/1")
        w.slowMs = 500
        val asked = async { e.said("Plan") }
        until { w.loaded.isNotEmpty() }
        e.hears(w, EngineTask.Ended)
        assertEquals("none", asked.await())
        assertEquals("none", e.said("Plan"))
        assertTrue(!e.isReady && w.freed.get() == 1)
        // The app comes to the front again.
        w.wants = emptyList()
        e.isInFront(true)
        until { e.isReady }
        assertEquals("Plan  live", e.said("Plan"))
        // What the one before had asked for is not for this one.
        w.wants = listOf("near/2")
        w.slowMs = 1_500
        assertEquals("Plan near/2 live", e.said("Plan"))
        assertEquals(listOf("near/2 200 file"), w.got.toList())
        assertTrue(File(w.own, "$RELEASE/ground/1.bin").exists())
    }

    @Test
    fun itIsLookedAfterWhenItSaidSo() = runBlocking {
        val w = world()
        val e = w.opened()
        e.hears(w, EngineTask.Is(State.Asleep), EngineTask.Wait(w.t + 200))
        until { w.says.isEmpty() }
        assertTrue(e.isReady && e.state.value == State.Asleep)
        val looks = w.looks.get()
        delay(50)
        assertEquals(looks, w.looks.get())
        until { w.looks.get() > looks }
        // Awake again there is nothing new to get ready for; with another timetable there is.
        assertEquals(1, e.opened.value)
        e.hears(w, EngineTask.Is(State.Open))
        until { e.state.value == State.Open }
        assertEquals(1, e.opened.value)
        e.hears(w, EngineTask.Is(State.Open))
        until { e.opened.value == 2 }
    }

    @Test
    fun whereItIsNotOpenItIsToTryAgain() = runBlocking {
        val w = world()
        val e = w.opened()
        e.isInFront(false)
        until { !e.isReady }
        assertEquals("server", Server().answered(EngineSides(e) { w.t }, "Plan"))
        until { w.agains.get() == 1 }
    }

    /** The server beside it: its answer is "server", after [ms], or it is away. */
    private class Server {
        val asked = AtomicInteger()
        @Volatile var ms = 0L
        @Volatile var isOff = false
        @Volatile var code = 14

        private suspend fun there(): String {
            asked.incrementAndGet()
            delay(ms)
            if (isOff) throw KanteException(code, "down")
            return "server"
        }

        suspend fun answered(sides: EngineSides, method: String) =
            sides.answer(method, NONE, read = ::bufferText, there = ::there).value
    }

    private suspend fun refusal(body: suspend () -> Unit): KanteException {
        try {
            body()
        } catch (e: KanteException) {
            return e
        }
        throw AssertionError("answered")
    }

    @Test
    fun theServerGetsAHeadStartAndTheFirstAnswerCounts() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        val server = Server()
        server.ms = 60_000
        assertEquals("Plan  live", server.answered(sides, "Plan"))
        assertEquals(1, server.asked.get())
        assertFalse(sides.isAlone)
        // A quick server spares the app the work.
        w.asked.clear()
        server.ms = 50
        assertEquals("server", server.answered(sides, "Plan"))
        assertTrue(w.asked.isEmpty())
        // Once the app has started, the server's answer stops it.
        w.wants = listOf("ground/1")
        w.slowMs = 60_000
        server.ms = 700
        assertEquals("server", server.answered(sides, "Plan"))
        until { w.calledOff.get() == 1 }
        // What is the server's.
        w.wants = emptyList()
        w.asked.clear()
        server.ms = 0
        assertEquals("server", server.answered(sides, "Search"))
        assertEquals("server", server.answered(sides, "Vehicles"))
        assertTrue(w.asked.isEmpty())
    }

    @Test
    fun aLocalRefusalKeepsItsCodeWhenTheServerIsGone() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        val server = Server()
        server.isOff = true
        w.replies = mapOf("Reach" to Answer.Refused(5, "no"))
        repeat(2) { assertEquals(5, refusal { server.answered(sides, "Reach") }.code) }
        sides.wake()
        server.code = 3
        assertEquals(3, refusal { server.answered(sides, "Reach") }.code)
    }

    @Test
    fun anAnswerThatCannotBeReadIsNone() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        val read = CompletableDeferred<Unit>()
        val answer =
            sides.answer<String>(
                "Reach",
                NONE,
                read = {
                    read.complete(Unit)
                    throw IOException("not to be read")
                },
            ) {
                withTimeout(2_000) { read.await() }
                "server"
            }
        assertEquals("server", answer.value)
        assertEquals(listOf("Reach"), w.asked)
    }

    @Test
    fun losingTheRulesDuringARequestReportsAConnectionError() = runBlocking {
        val sides = EngineSides(world().opened())
        val ask = checkNotNull(Rules.forTests)
        Rules.forTests = { question -> ask(question).also { Rules.forTests = { null } } }
        assertEquals(14, refusal { Server().answered(sides, "Plan") }.code)
    }

    @Test
    fun whatIsAskedOfTheServerAloneTellsThatItIsThere() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        val server = Server()
        w.hasLive = false
        server.isOff = true
        assertEquals("Reverse ", server.answered(sides, "Reverse"))
        server.isOff = false
        assertEquals("server", server.answered(sides, "Vehicles"))
        assertEquals("server", server.answered(sides, "Reverse"))
    }

    @Test
    fun aQuestionNobodyWaitsForStops() = runBlocking {
        val w = world()
        val e = w.opened()
        val sides = EngineSides(e) { w.t }
        w.wants = listOf("ground/1")
        w.slowMs = 60_000
        val server = Server()
        server.ms = 100
        assertEquals("server", server.answered(sides, "Reverse"))
        w.wants = emptyList()
        assertEquals("Plan  live", e.said("Plan"))
        assertEquals(1, w.calledOff.get())
    }

    /** A call of the library cannot be broken off, so nobody waits for its end. */
    @Test
    fun theServersAnswerDoesNotWaitForTheLibrary() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        w.workMs = 5_000
        val server = Server()
        server.ms = 200
        val start = System.nanoTime()
        assertEquals("server", server.answered(sides, "Reverse"))
        assertEquals(listOf("Reverse"), w.asked)
        assertTrue(System.nanoTime() - start < 4_000_000_000)
        w.workMs = 0
    }

    @Test
    fun withoutTheServerTheAppAnswersAndSaysSo() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        val server = Server()
        w.isOff = true
        server.isOff = true
        assertEquals("Plan ", server.answered(sides, "Plan"))
        assertTrue(sides.isAlone)
        assertEquals(1, server.asked.get())
        sides.aloneBegan.first()
        // It is not asked for a while, but as soon as the phone is online again.
        assertEquals("Search ", server.answered(sides, "Search"))
        assertEquals(1, server.asked.get())
        w.isOff = false
        w.t += 20_000
        server.isOff = false
        sides.wake()
        assertEquals("server", server.answered(sides, "Search"))
        assertFalse(sides.isAlone)
        // Nobody can: what the server's silence was is told.
        w.replies = mapOf("Plan" to Answer.Servers)
        server.isOff = true
        val asked = w.asked.size
        assertEquals(14, refusal { server.answered(sides, "Plan") }.code)
        // (the app said at once that it is the server's: it is not asked again)
        assertEquals(asked + 1, w.asked.size)
    }

    @Test
    fun aServerThatIsAskedTooMuchIsNotAway() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        val server = Server()
        w.isOff = true
        server.isOff = true
        server.code = 8
        for (times in 1..2) {
            assertEquals("Plan ", server.answered(sides, "Plan"))
            assertEquals(times, server.asked.get())
        }
        server.isOff = false
        assertEquals("server", server.answered(sides, "Search"))
        assertFalse(sides.isAlone)
    }

    @Test
    fun openTripsAreNotRefreshedByTheTimetable() = runBlocking {
        val w = world()
        val off = OkHttpClient.Builder().addInterceptor { throw IOException("no connection") }.build()
        val client = KanteClient("https://example.invalid", off, EngineSides(w.opened()) { w.t })
        // The app's engine says by the timetable what it has no live data for, where it is allowed to.
        w.hasLive = false
        assertEquals(14, refusal { client.refresh(emptyList()) }.code)
        assertEquals(14, refusal { client.liveTrip(TripRequest.getDefaultInstance()) }.code)
        assertEquals(listOf("Refresh", "GetTrip"), w.asked.toList())
        // Not even when it does so unasked.
        w.replies = mapOf("Refresh" to Answer.Done(NONE, false), "GetTrip" to Answer.Done(NONE, false))
        assertEquals(14, refusal { client.refresh(emptyList()) }.code)
        assertEquals(14, refusal { client.liveTrip(TripRequest.getDefaultInstance()) }.code)
        // With live data the app may.
        w.replies = mapOf("Refresh" to Answer.Done(NONE, true))
        assertEquals(0, client.refresh(emptyList()).tripsCount)
    }

    @Test
    fun leftAloneAfterItEndedTwice() {
        var e = EngineEnds().started(1_000_000_000, 1) { true }
        assertTrue(!e.isTooOften && e.times == 0)
        // (somebody who ends it does not count)
        e = e.copy(isOpen = true).started(1_000_000_050, 1) { false }
        assertTrue(!e.isOpen && e.times == 0)
        repeat(2) { e = e.copy(isOpen = true).started(1_000_000_100, 1) { true } }
        assertTrue(e.isTooOften && !e.isOpen)
        assertEquals(e, EngineEnds.read(e.json()))
        val other = e.copy(isOpen = true).started(1_000_000_200, 2) { true }
        assertTrue(!other.isTooOften && other.times == 0)
        assertFalse(e.started(1_000_000_200 + EngineEnds.WEEK_MS, 1) { true }.isTooOften)
        assertEquals(EngineEnds(), EngineEnds.read(null))
    }

    @Test
    fun allSupportedPhonesCanOpenWithScaledLimits() {
        assertFalse(EngineRoom.isIn(isSmall = true, bytes = 0L))
        assertTrue(EngineRoom.isIn(isSmall = false, bytes = 2_000_000_000L))
        assertTrue(EngineRoom.isIn(isSmall = true, bytes = 2_000_000_000L))
        assertTrue(EngineRoom.isIn(isSmall = true, bytes = 4_000_000_000L))
        assertTrue(EngineRoom.isIn(isSmall = false, bytes = 3_700_000_000L))

        assertEquals(75_000, EngineRoom.ways(isSmall = false, bytes = 2_000_000_000L))
        assertEquals(75_000, EngineRoom.ways(isSmall = true, bytes = 4_000_000_000L))
        assertEquals(150_000, EngineRoom.ways(isSmall = false, bytes = 3_700_000_000L))
        assertEquals(0, EngineRoom.ways(isSmall = false, bytes = 7_500_000_000L))

        assertEquals(1, EngineRoom.threads(isSmall = true, bytes = 4_000_000_000L, cores = 8))
        assertEquals(1, EngineRoom.threads(isSmall = false, bytes = 2_000_000_000L, cores = 8))
        assertEquals(4, EngineRoom.threads(isSmall = false, bytes = 4_000_000_000L, cores = 8))
        assertEquals(2, EngineRoom.threads(isSmall = false, bytes = 4_000_000_000L, cores = 4))
    }

    @Suppress("DEPRECATION")
    @Test
    fun trimMemoryActionsMatchLevelsAndVisibility() {
        assertEquals(TrimAction.Ignore, trimAction(ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN, inFront = false))
        assertEquals(TrimAction.Ignore, trimAction(ComponentCallbacks2.TRIM_MEMORY_RUNNING_MODERATE, inFront = true))
        assertEquals(TrimAction.Rest, trimAction(ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW, inFront = true))
        assertEquals(
            TrimAction.CloseForeground,
            trimAction(ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL, inFront = true),
        )
        assertEquals(TrimAction.Ignore, trimAction(ComponentCallbacks2.TRIM_MEMORY_BACKGROUND, inFront = true))
        assertEquals(
            TrimAction.CloseBackground,
            trimAction(ComponentCallbacks2.TRIM_MEMORY_BACKGROUND, inFront = false),
        )
        assertEquals(
            TrimAction.CloseBackground,
            trimAction(ComponentCallbacks2.TRIM_MEMORY_MODERATE, inFront = false),
        )
        assertEquals(
            TrimAction.CloseBackgroundHard,
            trimAction(ComponentCallbacks2.TRIM_MEMORY_COMPLETE, inFront = false),
        )
        assertEquals(TrimAction.Ignore, trimAction(ComponentCallbacks2.TRIM_MEMORY_COMPLETE, inFront = true))
    }

    @Test
    fun directAnswerIsClosedAfterParsingAndWhenDropped() = runBlocking {
        val w = world()
        val e = w.opened()
        val closed = AtomicInteger()
        w.replies =
            mapOf(
                "CachedPlan" to
                    Answer.Done(ByteBuffer.allocateDirect(0), isLive = false, onClose = { closed.incrementAndGet() }),
            )
        val client = KanteClient(sides = EngineSides(e))
        client.cachedPlan(PlanRequest.getDefaultInstance())
        assertEquals(1, closed.get())

        val droppedClosed = AtomicInteger()
        val dropped =
            Answer.Done(ByteBuffer.allocateDirect(4), isLive = false, onClose = { droppedClosed.incrementAndGet() })
        e.hears(w, EngineTask.Said(999_999L, dropped))
        until { droppedClosed.get() == 1 }
        assertEquals(1, droppedClosed.get())
    }

    @Test
    fun anAnswerThatComesTooLateGivesItsMemoryBack() = runBlocking {
        val closed = AtomicInteger()
        fun answer() = Answer.Done(ByteBuffer.allocateDirect(4), isLive = false) { closed.incrementAndGet() }
        assertNull(
            askWithin(20) {
                withContext(NonCancellable) { delay(60) }
                answer()
            },
        )
        assertEquals(1, closed.get())
        val taken = askWithin(5_000) { answer() }
        assertEquals(1, closed.get())
        taken!!.close()
        taken.close()
        assertEquals(2, closed.get())
    }

    @Test
    fun theFirstUnpackingNeedsMoreMemory() {
        val folder = Files.createTempDirectory("kante").toFile()
        assertFalse(EngineRoom.isUnpacked(folder))
        val old = File(folder, "old").apply { mkdirs() }
        val kept = File(old, "base.kept").apply { writeText("half of i") }
        assertFalse("without its sum it is unpacked again", EngineRoom.isUnpacked(folder))
        val sum = File(old, "base.sum").apply { writeBytes(ByteArray(8)) }
        kept.setLastModified(2_000_000L)
        sum.setLastModified(1_000_000L)
        assertFalse("the sum of another one", EngineRoom.isUnpacked(folder))
        sum.setLastModified(3_000_000L)
        assertTrue(EngineRoom.isUnpacked(folder))
        // Another build of the app may lay it out in another way, until it has opened it.
        assertFalse(EngineRoom.isUnpacked(folder, updatedMs = 4_000_000L))
        EngineRoom.wasOpen(old)
        assertTrue(EngineRoom.isUnpacked(folder, updatedMs = 4_000_000L))
        kept.writeText("")
        assertFalse(EngineRoom.isUnpacked(folder))
        old.setLastModified(1_000_000L)
        File(folder, "new").mkdirs()
        assertFalse(EngineRoom.isUnpacked(folder))
        folder.deleteRecursively()
    }

    @Test
    fun closedReasonAndNotReadyAreReportedHonestly() = runBlocking {
        val w = world()
        val e = w.opened()
        val client = KanteClient(sides = EngineSides(e))

        e.hears(w, EngineTask.Log("Not open: too little storage is free"))
        until { e.closedReason.value == ClosedReason.NoStorage }
        w.replies = mapOf("CachedPlan" to Answer.None)
        val storageErr = refusal { client.cachedPlan(PlanRequest.getDefaultInstance()) }
        assertFalse(storageErr.notReady)
        assertEquals(NO_STORAGE, storageErr.readable())

        e.hears(w, EngineTask.Log("Not open: the server has files of format 3 (0: none)"))
        until { e.closedReason.value == ClosedReason.UpdateNeeded }
        val updateErr = refusal { client.cachedPlan(PlanRequest.getDefaultInstance()) }
        assertEquals(UPDATE_NEEDED, updateErr.readable())

        e.hears(w, EngineTask.Is(State.Open))
        until { e.closedReason.value == ClosedReason.None }
        assertNull(LocalEngine.parseClosedReason("Not open: the server has files of format 0 (0: none)"))

        w.replies = mapOf("CachedPlan" to Answer.Later)
        val waitErr = refusal { client.cachedPlan(PlanRequest.getDefaultInstance()) }
        assertTrue(waitErr.notReady)
        assertEquals(TIMETABLE_LATER, waitErr.readable())
    }

    @Test
    fun wakeSoonEndsInitialPauseEarly() = runBlocking {
        val w = world()
        val e = w.engine()
        val waiting = async { e.notYet(60_000) }
        delay(20)
        assertFalse(waiting.isCompleted)
        e.wakeSoon()
        withTimeout(1_000) { waiting.await() }
    }

    @Test
    fun closedForMemoryItSaysSoAndIsOpenedAgainOnceThereIsRoom() = runBlocking {
        val w = world()
        val e = w.opened()
        e.memoryIsShort()
        until { w.shorts.get() == 1 }
        w.t += LocalEngine.SHORT_MS + 1
        e.memoryIsShort()
        until { w.shorts.get() == 2 }
        assertTrue(e.isReady && e.closedReason.value == ClosedReason.None)
        w.t += 1_000
        e.memoryIsShort()
        until { !e.isReady && e.closedReason.value == ClosedReason.LowMemory }
        // (a network has nothing to do with it)
        e.again(atOnce = true)
        until { w.agains.get() == 1 }
        assertEquals(ClosedReason.LowMemory, e.closedReason.value)
        w.replies = mapOf("CachedPlan" to Answer.None)
        assertEquals(NO_MEMORY, refusal { KanteClient(sides = EngineSides(e)).cachedPlan(NO_PLAN) }.readable())

        var t = 0L
        val room = RoomAgain { t }
        assertFalse(room.isDue(true) { true })
        t += RoomAgain.PAUSE_MS - 1
        assertFalse(room.isDue(true) { true })
        t += 1
        assertFalse(room.isDue(true) { false })
        assertTrue(room.isDue(true) { true })
        assertFalse("not at once again", room.isDue(true) { true })
        assertFalse(room.isDue(false) { true })
        e.isInFront(true)
        until { e.isReady && e.closedReason.value == ClosedReason.None }
    }

    @Test
    fun leftAloneItSaysWhyUntilItIsOpenedAgain() = runBlocking {
        val w = world()
        val e = w.engine()
        e.leaveAlone()
        until { e.closedReason.value == ClosedReason.LeftAlone }
        e.again(atOnce = true)
        val said = refusal { KanteClient(sides = EngineSides(e)).cachedPlan(NO_PLAN) }
        assertFalse(said.notReady)
        assertEquals(LEFT_ALONE, said.readable())
        e.isInFront(true)
        until { e.isReady && e.closedReason.value == ClosedReason.None }
    }

    @Test
    fun dataSaverIsTheReasonOnlyWhereTheTimetableIsMissing() = runBlocking {
        val w = world()
        val e = w.engine()
        val unloaded = EngineTask.Log("Not open: the server does not answer")
        e.isInFront(true)
        until { e.isReady }
        e.hears(w, unloaded, EngineTask.Is(State.Closed))
        until { !e.isReady }
        assertEquals("without Data Saver it may come", ClosedReason.None, e.closedReason.value)
        w.savesData = true
        e.hears(w, unloaded)
        until { e.closedReason.value == ClosedReason.DataSaver }
        w.replies = mapOf("CachedPlan" to Answer.Later)
        val client = KanteClient(sides = EngineSides(e))
        val said = refusal { e.whenReady({ error("it waits") }) { client.cachedPlan(NO_PLAN) } }
        assertEquals(SAVES_DATA, said.readable())
        // It is off again: that is worth another try.
        w.savesData = false
        e.again(atOnce = true)
        until { e.closedReason.value == ClosedReason.None }
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun whoWaitsForTheTimetableWaitsAMinuteInAll() = runTest {
        val w = world()
        val engine =
            LocalEngine(
                LocalEngine.Parts(
                    folder = w.own,
                    session = { _, _, _ -> Session(w) },
                    get = { _, _, _ -> error("unexpected download") },
                    clockMs = { testScheduler.currentTime },
                    worker = StandardTestDispatcher(testScheduler),
                ),
            )
        var asked = 0
        var waits = 0
        suspend fun wait(answersAt: Int, code: Int) =
            engine.whenReady({ waits++ }) { if (++asked < answersAt) throw KanteException(code, "") else asked }

        // Closed: it is asked again when it opens, and not before.
        launch {
            delay(20_000)
            engine.isInFront(true)
        }
        assertEquals(2, wait(answersAt = 2, NOT_READY))
        assertEquals(20_000L, testScheduler.currentTime)
        assertEquals(1, waits)
        // Open, and the footpaths are on their way: now and then, for a minute.
        asked = 0
        val from = testScheduler.currentTime
        assertEquals(PATHS_NOT_READY, refusal { wait(answersAt = 1_000, PATHS_NOT_READY) }.code)
        assertEquals(LocalEngine.READY_MS, testScheduler.currentTime - from)
        assertEquals(24, asked)
        // Closed for good, as far as anybody knows: a minute too.
        engine.isInFront(false)
        val closed = testScheduler.currentTime
        assertEquals(NOT_READY, refusal { wait(answersAt = 2_000, NOT_READY) }.code)
        assertTrue(testScheduler.currentTime - closed <= LocalEngine.READY_MS)
    }

    private companion object {
        val NO_PLAN: PlanRequest = PlanRequest.getDefaultInstance()
        val NONE = ByteArray(0)
        const val RELEASE = "00000000000000aa"

        suspend fun until(what: () -> Boolean) {
            repeat(2_000) { if (what()) return else delay(5) }
            throw AssertionError("It did not come to that")
        }

        fun bufferText(buffer: ByteBuffer): String {
            val view = buffer.duplicate()
            return String(ByteArray(view.remaining()).also(view::get))
        }

        fun text(answer: Answer) =
            when (answer) {
                is Answer.Done ->
                    answer.use { done ->
                        bufferText(done.buffer).also { assertEquals(it.endsWith(" live"), done.isLive) }
                    }
                is Answer.Refused -> "refused ${answer.code} ${answer.said}"
                Answer.None -> "none"
                Answer.Later -> "later"
                Answer.PathsLater -> "paths later"
                Answer.PathsHeld -> "no paths"
                Answer.Servers -> "the server's"
            }
    }
}
