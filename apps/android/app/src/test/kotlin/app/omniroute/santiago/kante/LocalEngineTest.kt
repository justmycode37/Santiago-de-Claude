package app.omniroute.santiago.kante

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.Collections
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

/**
 * The engine in the app, with a made-up library and a made-up server (as
 * apps/ios/SantiagoTests/LocalEngineTests.swift).
 */
class LocalEngineTest {
    /** The server, what was asked of it and of the library, and the clock. */
    private class World {
        @Volatile var isOff = false
        @Volatile var isPage = false
        @Volatile var release = "00000000000000aa"
        @Volatile var format = 2
        @Volatile var hasFiles = true
        @Volatile var hasLive = true
        @Volatile var liveOff = false
        @Volatile var etag = "a"
        @Volatile var t = 1_000_000L
        @Volatile var wants = listOf<String>()
        @Volatile var replies = mapOf<String, EngineReply>()
        @Volatile var bad = listOf<String>()
        @Volatile var slowMs = 0L
        @Volatile var profilesMs = 0L
        @Volatile var workMs = 0L
        @Volatile var hasRoom = true
        @Volatile var hasStorage = true
        @Volatile var library: Int? = 2
        @Volatile var isIll = false
        @Volatile var isDamaged = false
        val asked: MutableList<String> = Collections.synchronizedList(mutableListOf())
        val loaded: MutableList<String> = Collections.synchronizedList(mutableListOf())
        val opened = AtomicInteger()
        val fromKept = AtomicInteger()
        val freed = AtomicInteger()
        val givenUp = AtomicInteger()
        val misused = AtomicInteger()
        val rested = AtomicInteger()
        @Volatile var nowS = 0L
        val folder: File = Files.createTempDirectory("kante").toFile()

        fun times(path: String) = synchronized(loaded) { loaded.count { it == path } }

        fun engine(restMs: Long = 60_000) =
            LocalEngine(
                LocalEngine.Parts(
                    folder = File(folder, "server"),
                    format = { library },
                    open = { at, _, base -> open(at, base) },
                    get = { path, _, etag -> answer(path, etag) },
                    clockMs = { t },
                    hasRoom = { hasRoom },
                    hasStorage = { hasStorage },
                    restMs = restMs,
                ),
            )

        private fun open(at: File, base: ByteArray?): EngineCore? {
            val kept = File(at, "base.kept")
            if (base == null) {
                if (!kept.exists()) return null
                if (kept.readText() != "kept") throw EngineFailure("not to be read")
                fromKept.incrementAndGet()
            } else if (isDamaged) throw EngineFailure("not to be read") else kept.writeText("kept")
            opened.incrementAndGet()
            return Core(this)
        }

        private suspend fun answer(path: String, etag: String?): EngineFile {
            if (isOff || liveOff && path == "live/now") throw IOException("no connection")
            loaded += path
            if (slowMs > 0 && ("ground" in path || "/base" in path)) delay(slowMs)
            if (profilesMs > 0 && path == "live/profiles") delay(profilesMs)
            fun say(code: Int, text: String = "") = EngineFile(code, text.toByteArray(), this.etag, 1_798_419_600)
            return when {
                isPage -> say(200, "<html>")
                path == "client/release.json" ->
                    if (hasFiles) say(200, """{"format":$format,"release":"$release","trips":"1","more":1}""")
                    else say(404)
                path == "live/now" && isIll -> say(502)
                path == "live/now" -> if (!hasLive) say(404) else if (etag == this.etag) say(304) else say(200, "now")
                bad.any { it in path } -> say(200, "bad")
                path.startsWith("client/$release/") || path.startsWith("live/") -> say(200, "file")
                else -> say(404)
            }
        }

        /** (it opens beside the caller) */
        suspend fun opened(restMs: Long = 60_000): LocalEngine {
            val engine = engine(restMs)
            engine.isInFront(true)
            until { engine.isReady }
            return engine
        }
    }

    /** A library that answers "method files it has", once it has what it wants. */
    private class Core(val world: World) : EngineCore {
        private val has = sortedSetOf<String>()
        private var isLive = false
        private var isGone = false

        /** (what broke or was freed is not asked anything any more) */
        private fun used(reply: EngineReply): EngineReply {
            if (isGone) world.misused.incrementAndGet()
            if (reply == EngineReply.Broken) isGone = true
            return reply
        }

        override fun ask(method: String, request: ByteArray): EngineReply {
            world.asked += method
            if (world.workMs > 0) Thread.sleep(world.workMs)
            world.replies[method]?.let {
                return used(it)
            }
            val missing = world.wants - has
            if (missing.isNotEmpty()) return used(EngineReply.Wants(missing))
            return used(
                EngineReply.Done("$method ${has.joinToString(",")}${if (isLive) " live" else ""}".toByteArray()),
            )
        }

        override fun add(name: String, data: ByteArray?): EngineReply {
            if (data != null && String(data) == "bad") return used(EngineReply.Failed("bad"))
            has += name
            return used(EngineReply.Done(ByteArray(0)))
        }

        override fun live(data: ByteArray?, nowS: Long): EngineReply {
            world.replies["live"]?.let {
                return used(it)
            }
            if (data != null && String(data) != "now") return used(EngineReply.Failed("no live data"))
            isLive = data != null
            world.nowS = nowS
            return used(EngineReply.Done(ByteArray(0)))
        }

        override fun rest(): EngineReply {
            world.rested.incrementAndGet()
            return used(world.replies["rest"] ?: EngineReply.Done(ByteArray(0)))
        }

        override fun giveUp() {
            if (isGone) world.misused.incrementAndGet()
            world.givenUp.incrementAndGet()
        }

        override fun free() {
            isGone = true
            world.freed.incrementAndGet()
        }
    }

    private val worlds = mutableListOf<World>()

    private fun world() = World().also { worlds += it }

    @After
    fun nothingIsAskedOfWhatIsGone() {
        for (w in worlds) {
            assertEquals(0, w.misused.get())
            w.folder.deleteRecursively()
        }
    }

    private suspend fun LocalEngine.said(method: String, alone: Boolean = false) = text(ask(method, NONE, alone))

    @Test
    fun loadsWhatAQuestionWantsAndKeepsIt() = runBlocking {
        val w = world()
        val e = w.opened()
        w.wants = listOf("ground/1", "near/2")
        assertEquals("Plan ground/1,near/2 live", e.said("Plan"))
        assertEquals(1_798_419_600, w.nowS)
        val files = w.loaded.filter { it.endsWith(".bin") }.sorted()
        assertEquals(listOf("base", "ground/1", "near/2").map { "client/00000000000000aa/$it.bin" }, files)
        // Another start without the server: the same answer, by the timetable, out of what was unpacked.
        w.isOff = true
        val later = w.opened()
        assertEquals(1, w.fromKept.get())
        assertEquals("no live data", later.said("Plan"))
        assertEquals("Plan ground/1,near/2", later.said("Plan", alone = true))
        // What it does not have cannot be had now.
        w.wants += "ground/3"
        assertEquals("none", later.said("Plan", alone = true))
        assertEquals(1, w.givenUp.get())
    }

    @Test
    fun leavesTheServerWhatIsTheServers() = runBlocking {
        val w = world()
        val e = w.opened()
        w.replies =
            mapOf(
                "Search" to EngineReply.Wants(listOf("server")),
                "Reach" to EngineReply.Refused(3, "no"),
                "GetTrip" to EngineReply.Failed("?"),
            )
        assertEquals("the server's", e.said("Search"))
        assertEquals("refused 3 no", e.said("Reach"))
        assertEquals("none", e.said("GetTrip"))
        assertTrue(e.isReady)
        assertEquals(1, w.opened.get())
        assertEquals(2, w.givenUp.get())
    }

    @Test
    fun aServerWithoutFilesOrOfAnotherFormatIsLeftAlone() = runBlocking {
        for (other in listOf(true, false)) {
            val w = world()
            if (other) w.format = 3 else w.hasFiles = false
            val e = w.engine()
            val sides = EngineSides(e) { w.t }
            val server = Server()
            e.isInFront(true)
            until { w.loaded.isNotEmpty() }
            delay(30)
            assertFalse(e.isReady)
            // It is not asked for its files again with every question, nor each minute.
            repeat(5) {
                w.t += 61_000
                assertEquals("server", server.answered(sides, "Plan"))
                delay(10)
            }
            // Nor when the app comes to the front, or the phone is online again.
            e.isInFront(false)
            e.isInFront(true)
            sides.wake()
            delay(30)
            assertEquals(listOf("client/release.json"), w.loaded.toList())
            assertEquals(0, w.opened.get())
            w.t += 30 * 60_000
            server.answered(sides, "Plan")
            until { w.loaded.size == 2 }
            assertEquals(2, w.loaded.size)
        }
    }

    @Test
    fun liveDataIsAskedForAgainWhenItIsOld() = runBlocking {
        val w = world()
        val e = w.opened()
        e.said("Plan")
        w.t += 10_000
        e.said("Plan")
        assertEquals(1, w.times("live/now"))
        // (hardly older than it may be: asked for, but not waited for)
        w.t += 20_000
        assertEquals("Plan  live", e.said("Plan"))
        until { w.times("live/now") == 2 }
        delay(20)
        // Away for longer: without it, so the server is to answer.
        w.t += 100_000
        w.hasLive = false
        assertEquals("no live data", e.said("Plan"))
        assertEquals("Plan ", e.said("Plan", alone = true))
    }

    @Test
    fun aHiccupOfTheNetworkDoesNotTakeTheDelaysAway() = runBlocking {
        val w = world()
        val e = w.opened()
        e.said("Plan")
        w.t += 30_000
        w.liveOff = true
        assertEquals("Plan  live", e.said("Plan"))
        delay(30)
        assertEquals("Plan  live", e.said("Plan"))
        w.t += 40_000
        assertEquals("no live data", e.said("Plan"))
    }

    @Test
    fun aServerThatStartsAnewDoesNotTakeTheDelaysAway() = runBlocking {
        val w = world()
        val e = w.opened()
        e.said("Plan")
        w.t += 30_000
        w.isIll = true
        assertEquals("Plan  live", e.said("Plan"))
        until { w.times("live/now") == 2 }
        delay(30)
        assertEquals("Plan  live", e.said("Plan"))
    }

    @Test
    fun theTimetableIsNotLoadedEachMinuteForNothing() = runBlocking {
        for (isFull in listOf(true, false)) {
            val w = world()
            if (isFull) w.hasStorage = false else w.isDamaged = true
            val e = w.engine()
            e.isInFront(true)
            val loads = if (isFull) 0 else 1
            until { w.times("client/release.json") == 1 && w.times("client/00000000000000aa/base.bin") == loads }
            delay(50)
            repeat(3) {
                w.t += 61_000
                e.again()
                delay(20)
            }
            assertFalse(e.isReady)
            assertEquals(loads, w.times("client/00000000000000aa/base.bin"))
            w.hasStorage = true
            w.isDamaged = false
            w.t += 30 * 60_000
            e.again()
            until { e.isReady }
        }
    }

    @Test
    fun withoutTheLibraryNothingIsAskedOfTheServer() = runBlocking {
        val w = world()
        w.library = null
        val e = w.engine()
        e.isInFront(true)
        e.again(atOnce = true)
        delay(50)
        assertFalse(e.isReady)
        assertTrue(w.loaded.isEmpty())
    }

    @Test
    fun theServersClockCountsOnWhileTheLiveDataWaits() = runBlocking {
        val w = world()
        val e = w.opened()
        e.said("Plan")
        w.wants = listOf("ground/1")
        w.slowMs = 200
        w.t += 30_000
        w.etag = "b"
        val long = async { e.said("Plan") }
        until { w.times("live/now") == 2 }
        delay(50)
        w.t += 8_000
        long.await()
        until { w.nowS != 1_798_419_600L }
        assertEquals(1_798_419_608, w.nowS)
        // (and it is no fresher for having waited)
        w.t += 18_000
        e.said("Plan")
        until { w.times("live/now") == 3 }
    }

    @Test
    fun aNewReleaseIsNotOpenedWithoutRoomForIt() = runBlocking {
        val w = world()
        val e = w.opened()
        w.release = "00000000000000bb"
        w.hasRoom = false
        w.t += 3_600_000
        e.said("Plan")
        until { !e.isReady }
        delay(50)
        assertEquals(1, w.opened.get())
        assertEquals(1, w.freed.get())
        w.hasRoom = true
        w.t += 61_000
        e.again()
        until { e.isReady }
        assertEquals(2, w.opened.get())
    }

    @Test
    fun restsAfterAQuestionThatCameToNothingToo() = runBlocking {
        val w = world()
        val e = w.opened(restMs = 200)
        e.said("Plan")
        w.hasLive = false
        w.t += 100_000
        assertEquals("no live data", e.said("Plan"))
        until { w.rested.get() == 1 }
    }

    @Test
    fun whatWaitsWhenTheAppLeavesTheScreenIsNotBegun() = runBlocking {
        val w = world()
        val e = w.opened()
        w.wants = listOf("ground/1")
        w.slowMs = 30_000
        val first = async { e.said("Plan") }
        until { "Plan" in w.asked }
        val second = async { e.said("Departures") }
        delay(50)
        e.isInFront(false)
        assertEquals("none", first.await())
        assertEquals("none", second.await())
        assertFalse("Departures" in w.asked)
    }

    @Test
    fun takesTheNewReleaseAndDropsTheOldOne() = runBlocking {
        val w = world()
        val e = w.opened()
        val stranger = File(w.folder, "another-server/x").apply { mkdirs() }
        w.release = "00000000000000bb"
        w.t += 3_600_000
        e.said("Plan")
        val old = File(w.folder, "server/00000000000000aa")
        until { w.opened.get() == 2 && w.freed.get() == 1 && e.isReady && !old.exists() && !stranger.exists() }
        assertEquals(2, w.opened.get())
        assertEquals(1, w.freed.get())
        assertTrue(e.isReady && !old.exists() && !stranger.exists())
        assertTrue(File(w.folder, "server/00000000000000bb/base.bin").exists())
    }

    @Test
    fun aBrokenOneIsReplacedAndABadFileNotKept() = runBlocking {
        val w = world()
        val e = w.opened()
        w.wants = listOf("ground/1")
        w.bad = listOf("ground/1")
        assertEquals("none", e.said("Plan"))
        w.bad = emptyList()
        assertEquals("Plan ground/1 live", e.said("Plan"))
        w.replies = mapOf("Plan" to EngineReply.Broken)
        assertEquals("none", e.said("Plan"))
        w.replies = emptyMap()
        until { w.opened.get() == 2 && e.isReady }
        // (nor is what it had unpacked used again)
        assertEquals(0, w.fromKept.get())
        assertEquals("Plan ground/1 live", e.said("Plan"))
    }

    @Test
    fun whatItUnpackedIsMadeAgainWhenItIsNoGood() = runBlocking {
        val w = world()
        w.opened().isInFront(false)
        File(w.folder, "server/00000000000000aa/base.kept").writeText("damaged")
        w.opened()
        assertEquals(2, w.opened.get())
        assertEquals(0, w.fromKept.get())
    }

    @Test
    fun whatBreaksOverLiveDataIsNotUsedAgain() = runBlocking {
        val w = world()
        val e = w.opened()
        e.said("Plan")
        w.t += 100_000
        w.etag = "b"
        w.replies = mapOf("live" to EngineReply.Broken)
        e.said("Plan", alone = true) // (none, or from the new one that is open by then)
        w.replies = emptyMap()
        w.t += 20_000
        until { w.opened.get() >= 2 && e.isReady }
        assertEquals("Plan  live", e.said("Plan"))
    }

    @Test
    fun aQuestionInTheQueueDoesNotGoWithoutLiveDataNorWithOldOnes() = runBlocking {
        for (isGone in listOf(true, false)) {
            val w = world()
            val e = w.opened()
            e.said("Plan")
            // The first one takes long; meanwhile the live data goes or grows old.
            w.wants = listOf("ground/1")
            w.slowMs = 200
            if (isGone) {
                w.t += 30_000
                w.hasLive = false
            }
            val first = async { e.said("Plan") }
            until { w.asked.size == 2 }
            if (isGone) until { w.times("live/now") == 2 }
            delay(20)
            val second = async { e.said("Departures") }
            delay(20)
            if (!isGone) w.t += 100_000
            assertEquals("Plan ground/1 live", first.await())
            assertEquals("no live data", second.await())
        }
    }

    @Test
    fun openedLaterWhereItCouldNotBeAtTheStart() = runBlocking {
        val w = world()
        val e = w.engine()
        val sides = EngineSides(e) { w.t }
        val server = Server()
        w.isOff = true
        e.isInFront(true)
        delay(30)
        w.isOff = false
        assertEquals("server", server.answered(sides, "Plan"))
        delay(30)
        assertFalse(e.isReady) // (not with every question)
        w.t += 61_000
        server.answered(sides, "Plan")
        until { e.isReady }
        assertTrue(e.isReady)
    }

    @Test
    fun notOpenedWithoutRoomForIt() = runBlocking {
        val w = world()
        w.hasRoom = false
        val e = w.engine()
        e.isInFront(true)
        until { w.loaded.isNotEmpty() }
        delay(30)
        assertFalse(e.isReady)
        assertEquals(listOf("client/release.json"), w.loaded.toList())
        // Nor when it has gone while the timetable came.
        w.slowMs = 200
        w.hasRoom = true
        w.t += 61_000
        e.again()
        until { w.times("client/release.json") == 2 && w.loaded.size == 3 }
        w.hasRoom = false
        delay(400)
        assertFalse(e.isReady)
        assertEquals(0, w.opened.get())
        w.slowMs = 0
        w.hasRoom = true
        w.t += 61_000
        e.again()
        until { e.isReady }
        assertTrue(e.isReady)
    }

    @Test
    fun aSignInPageIsNoRelease() = runBlocking {
        val w = world()
        val e = w.opened()
        w.isPage = true
        w.hasLive = false
        w.t += 3_600_000
        assertEquals("Plan ", e.said("Plan", alone = true))
        delay(50)
        assertTrue(e.isReady)
        assertEquals(1, w.opened.get())
    }

    @Test
    fun inTheBackgroundItIsClosed() = runBlocking {
        val w = world()
        val e = w.opened()
        // (also in the middle of a question)
        w.wants = listOf("ground/1")
        w.slowMs = 30_000
        val long = async { e.said("Plan") }
        until { w.asked.isNotEmpty() }
        e.isInFront(false)
        assertEquals("none", long.await())
        w.wants = emptyList()
        assertFalse(e.isReady)
        assertEquals(1, w.freed.get())
        assertEquals("none", e.said("Plan", alone = true))
        e.isInFront(true)
        until { e.isReady }
        assertEquals(2, w.opened.get())
    }

    @Test
    fun restsAfterAWhileAndClosesWhenMemoryStaysShort() = runBlocking {
        val w = world()
        val e = w.opened(restMs = 50)
        e.said("Plan")
        until { w.rested.get() == 1 }
        delay(80)
        assertEquals(1, w.rested.get())
        e.memoryIsShort()
        assertTrue(e.isReady)
        assertEquals(2, w.rested.get())
        w.t += 10_000
        e.memoryIsShort()
        assertFalse(e.isReady)
        assertEquals(1, w.freed.get())
    }

    @Test
    fun aQuestionStopsWhatIsGotReady() = runBlocking {
        val w = world()
        val e = w.opened()
        e.said("Reach")
        w.wants = listOf("ground/1")
        w.slowMs = 5_000
        e.prepare(NONE)
        until { "Prepare" in w.asked }
        w.wants = emptyList()
        val start = System.nanoTime()
        assertEquals("Plan  live", e.said("Plan"))
        assertTrue(System.nanoTime() - start < 3_000_000_000)
    }

    @Test
    fun whatIsCalledOffDoesNotSpoilTheLiveData() = runBlocking {
        val w = world()
        val e = w.opened()
        w.wants = listOf("live/profiles")
        w.profilesMs = 30_000
        val first = async { e.said("Plan") }
        until { w.times("live/profiles") == 1 }
        first.cancel()
        first.join()
        w.wants = emptyList()
        assertEquals("Plan  live", e.said("Plan"))
        assertEquals(1, w.times("live/now"))
    }

    @Test
    fun aNameThatIsNoFileIsNotAskedFor() = runBlocking {
        val w = world()
        val e = w.opened()
        w.wants = listOf("../../shared_prefs/x")
        assertEquals("none", e.said("Plan"))
        assertTrue(w.loaded.none { "shared_prefs" in it })
    }

    // ---------------------------------------------------------------- the app and the server

    /** The server beside it: its answer is "server", after [ms], or it is away. */
    private class Server {
        val asked = AtomicInteger()
        @Volatile var ms = 0L
        @Volatile var isOff = false

        private suspend fun there(): String {
            asked.incrementAndGet()
            delay(ms)
            if (isOff) throw KanteException(14, "down")
            return "server"
        }

        private fun read(data: ByteArray): String {
            val text = String(data)
            if (text == "bad") throw IOException("not to be read")
            return text
        }

        suspend fun asked(
            sides: EngineSides,
            method: String,
            isServers: Boolean = false,
            isLiveOnly: Boolean = false,
        ) = sides.answer(method, NONE, isServers, isLiveOnly = isLiveOnly, read = ::read, there = ::there)

        suspend fun answered(sides: EngineSides, method: String, isServers: Boolean = false) =
            asked(sides, method, isServers).value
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
    fun theAppAnswersFirst() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        val server = Server()
        assertEquals("Plan  live", server.answered(sides, "Plan"))
        assertEquals(0, server.asked.get())
        assertFalse(sides.isAlone)
        // What is the server's, and what is found only there.
        assertEquals("server", server.answered(sides, "Search", isServers = true))
        w.replies = mapOf("GetTrip" to EngineReply.Refused(5, "no"), "Reach" to EngineReply.Refused(3, "no"))
        assertEquals("server", server.answered(sides, "GetTrip"))
        val no = refusal { server.answered(sides, "Reach") }
        assertTrue(no.refused && no.code == 3)
        assertEquals("server", server.answered(sides, "Vehicles"))
        assertEquals(3, server.asked.get())
    }

    @Test
    fun theServerHelpsOutWhenItTakesLong() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t + System.nanoTime() / 1_000_000 }
        val server = Server()
        w.slowMs = 5_000
        // (what counts is the time the app had: on a slow computer it begins a little later than the clock)
        server.ms = 300
        for (n in 1..3) {
            w.wants = listOf("ground/$n")
            assertEquals("server", server.answered(sides, "Reverse"))
        }
        // Three times in a row: it rests, and the server is asked at once.
        w.wants = emptyList()
        w.asked.clear()
        assertEquals("server", server.answered(sides, "Reverse"))
        assertTrue(w.asked.isEmpty())
        w.t += 301_000
        assertTrue(server.answered(sides, "Reverse").startsWith("Reverse"))
    }

    @Test
    fun toWaitForOtherQuestionsIsNotSlow() = runBlocking {
        val w = world()
        val e = w.opened()
        val sides = EngineSides(e) { w.t + System.nanoTime() / 1_000_000 }
        val server = Server()
        w.wants = listOf("ground/1")
        w.slowMs = 30_000
        val long = async { e.said("Plan") }
        until { w.asked.isNotEmpty() }
        List(4) { async { server.answered(sides, "GetTrip") } }.forEach { assertEquals("server", it.await()) }
        long.cancel()
        w.wants = emptyList()
        w.asked.clear()
        assertEquals("Reverse  live", server.answered(sides, "Reverse"))
    }

    @Test
    fun aServerThatOnlyHangsIsNotWaitedForLong() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        val server = Server()
        w.hasLive = false
        server.ms = 60_000
        val start = System.nanoTime()
        val said = server.asked(sides, "Reverse")
        assertEquals("Reverse ", said.value)
        assertTrue(said.isTimetable && sides.isAlone)
        assertTrue(System.nanoTime() - start < 20_000_000_000)
    }

    @Test
    fun aSearchTheServerIsSlowWithIsAnsweredByTheApp() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        val server = Server()
        server.ms = 60_000
        assertEquals("Search  live", server.answered(sides, "Search", isServers = true))
        assertFalse(sides.isAlone)
    }

    @Test
    fun aSearchThatOnlyTheServerCanDoIsWaitedFor() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        w.replies = mapOf("Search" to EngineReply.Wants(listOf("server")))
        val server = Server()
        server.ms = 2_500
        assertEquals("server", server.answered(sides, "Search", isServers = true))
    }

    @Test
    fun anAnswerThatCannotBeReadIsNone() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        w.replies = mapOf("Plan" to EngineReply.Done("bad".toByteArray()))
        assertEquals("server", Server().answered(sides, "Plan"))
    }

    @Test
    fun aQuestionNobodyWaitsForStops() = runBlocking {
        val w = world()
        val e = w.opened()
        val sides = EngineSides(e) { w.t }
        w.wants = listOf("ground/1")
        w.slowMs = 60_000
        assertEquals("server", Server().answered(sides, "Reverse"))
        w.wants = emptyList()
        assertEquals("Plan  live", e.said("Plan"))
        assertEquals(1, w.givenUp.get())
    }

    /** A call of the library cannot be broken off, so nobody waits for its end. */
    @Test
    fun theServersAnswerDoesNotWaitForTheLibrary() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        w.workMs = 5_000
        val start = System.nanoTime()
        assertEquals("server", Server().answered(sides, "Reverse"))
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
        assertEquals("Search ", server.answered(sides, "Search", isServers = true))
        assertEquals(1, server.asked.get())
        w.isOff = false
        w.t += 20_000
        server.isOff = false
        sides.wake()
        assertEquals("server", server.answered(sides, "Search", isServers = true))
        assertFalse(sides.isAlone)
        // Nobody can: what the server's silence was is told.
        w.replies = mapOf("Plan" to EngineReply.Wants(listOf("server")))
        server.isOff = true
        val asked = w.asked.size
        assertEquals(14, refusal { server.answered(sides, "Plan") }.code)
        // (the app said at once that it is the server's: it is not asked again)
        assertEquals(asked + 1, w.asked.size)
    }

    @Test
    fun aRideWithKnownDelaysIsNotAnsweredByTheTimetable() = runBlocking {
        val w = world()
        val sides = EngineSides(w.opened()) { w.t }
        val server = Server()
        w.isOff = true
        server.isOff = true
        // (the second time the server is known to be away)
        repeat(2) { assertEquals(14, refusal { server.asked(sides, "GetTrip", isLiveOnly = true) }.code) }
        assertFalse(sides.isAlone)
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
    fun onlyPhonesWithTheMemoryForIt() {
        assertFalse(EngineRoom.isIn(isSmall = false, bytes = 2_900_000_000))
        assertFalse(EngineRoom.isIn(isSmall = true, bytes = 4_000_000_000))
        assertTrue(EngineRoom.isIn(isSmall = false, bytes = 3_700_000_000))
        assertEquals(150_000, EngineRoom.ways(3_700_000_000))
        assertEquals(0, EngineRoom.ways(7_500_000_000))
    }

    private companion object {
        val NONE = ByteArray(0)

        suspend fun until(what: () -> Boolean) {
            repeat(2_000) { if (what()) return else delay(5) }
            throw AssertionError("It did not come to that")
        }

        fun text(answer: LocalEngine.Answer) =
            when (answer) {
                is LocalEngine.Answer.Done ->
                    String(answer.data).also { assertEquals(it.endsWith(" live"), answer.isLive) }
                is LocalEngine.Answer.Refused -> "refused ${answer.code} ${answer.said}"
                LocalEngine.Answer.None -> "none"
                LocalEngine.Answer.Servers -> "the server's"
                LocalEngine.Answer.NoLive -> "no live data"
            }
    }
}
