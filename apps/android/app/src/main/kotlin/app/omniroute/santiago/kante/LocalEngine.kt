package app.omniroute.santiago.kante

import java.io.File
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONException
import org.json.JSONObject

internal class EngineFailure(why: String, val isBroken: Boolean = false) : IOException(why) {
    constructor(said: EngineReply) : this(said.toString(), said == EngineReply.Broken)
}

/** What the server says of its files (`client/release.json`). */
internal data class EngineRelease(val format: Int, val release: String) {
    fun json(): String = JSONObject().put("format", format).put("release", release).toString()

    companion object {
        /** The server has none. */
        val none = EngineRelease(0, "")

        fun read(json: String): EngineRelease? =
            try {
                JSONObject(json).let { EngineRelease(it.getInt("format"), it.getString("release")) }
            } catch (_: JSONException) {
                null
            }
    }
}

/**
 * What came of a file asked of the server. [dateS]: its clock then (unix s, 0: not said). [cameMs]: when it began to
 * come, by the clock of the phone (null: just now).
 */
internal class EngineFile(
    val code: Int,
    val data: ByteArray,
    val etag: String = "",
    val dateS: Long = 0,
    val cameMs: Long? = null,
)

/**
 * The engine in the app: answers questions as the server does, with the server's live data. The same as
 * apps/ios/Santiago/Kante/LocalEngine.swift. Loads the timetable and pieces of the map from the server's `client/` as
 * they are needed, and keeps them for the time without it. docs/engine.md says what is kept where and for how long.
 *
 * Everything in it runs on one thread at a time ([own]); while something is loaded, others get their turn there.
 */
internal class LocalEngine(private val parts: Parts) {
    sealed interface Answer {
        /** [isLive]: with the server's live data, not by the timetable alone. */
        class Done(val data: ByteArray, val isLive: Boolean) : Answer

        data class Refused(val code: Int, val said: String) : Answer

        /** Something is missing that cannot be had now. */
        data object None : Answer

        /** Only the server can answer this. */
        data object Servers : Answer

        /** There is no live data: only by the timetable (`alone`). */
        data object NoLive : Answer
    }

    /** What it is made of; the tests bring their own. */
    class Parts(
        /** Where its files are kept: of this server alone. */
        val folder: File,
        /** What files the library reads; null where there is none. Not asked before it is needed: that loads it. */
        val format: () -> Int?,
        /** With the folder of a release, its name and its file `base`; without that file null when it is needed. */
        val open: (File, String, ByteArray?) -> EngineCore?,
        /** Asks the server for a file: its path, the longest pause in it (ms), the version there is. */
        val get: suspend (path: String, pauseMs: Int, etag: String?) -> EngineFile,
        val clockMs: () -> Long = EngineClock::elapsedMs,
        /** There is memory for it now. */
        val hasRoom: () -> Boolean = { true },
        /** There is storage for what it unpacks. (Without, it would keep all of that in memory.) */
        val hasStorage: () -> Boolean = { true },
        /** So long after the last question it gives back what it can. */
        val restMs: Long = 5_000,
        /** Why it is not open, or did not answer. */
        val log: (String) -> Unit = {},
        val worker: CoroutineDispatcher = Dispatchers.IO.limitedParallelism(1, "engine"),
    )

    private val own = CoroutineScope(SupervisorJob() + parts.worker)

    /** Questions can be asked. */
    @Volatile
    var isReady = false
        private set

    private var core: EngineCore? = null
    private var release: EngineRelease? = null
    private var isWanted = false
    private var opening: Job? = null
    private var checkedAt = NEVER
    private var liveAt = NEVER
    private var liveTag = ""
    private var hasLive = false

    /** How many times it was opened: what waits for the server sees that it is another one meanwhile. */
    private var times = 0

    /** The server has files for it, or did not say. */
    private var mayOpen = true
    private var refreshing: Deferred<Boolean>? = null
    private var preparing: Job? = null
    private var resting: Job? = null

    /** When memory was short last. */
    private var shortAt = NEVER
    private val coming = HashMap<String, Deferred<ByteArray>>()
    private val news = AtomicInteger()

    /** The question it is at. */
    private var working: Job? = null

    /** One question after the other: the engine has one set of loaded pieces. */
    private val turn = Mutex()

    private val openings = MutableStateFlow(0)

    /** Counts how many times it was opened: questions can be asked from then on. */
    val opened: StateFlow<Int> = openings.asStateFlow()

    // ---------------------------------------------------------------- open or not

    /** The app is in front: it is got ready. In the background it is given up, with its memory. */
    suspend fun isInFront(on: Boolean) =
        withContext(parts.worker) {
            isWanted = on
            if (on) {
                // (not asked each time what a server has that has nothing for it, nor while it is open)
                if (mayOpen && core == null || parts.clockMs() - checkedAt > CHECK_MS) open()
                return@withContext
            }
            preparing?.cancel()
            working?.cancel()
            turn.withLock { if (!isWanted) close() }
        }

    /**
     * The phone has too little memory: it gives back what it can, and is closed until the app comes to the front again
     * if that was not enough.
     */
    suspend fun memoryIsShort() =
        withContext(parts.worker) {
            if (core == null) return@withContext
            val isAgain = parts.clockMs() - shortAt < SHORT_MS
            shortAt = parts.clockMs()
            if (isAgain) return@withContext isInFront(false)
            preparing?.cancel()
            working?.cancel()
            turn.withLock { rest() }
        }

    private fun rest() {
        if (core?.rest() == EngineReply.Broken) broke()
    }

    private fun restSoon() {
        resting?.cancel()
        resting = own.launch {
            delay(parts.restMs)
            // (called off when a question comes while it waits for its turn)
            turn.withLock { rest() }
        }
    }

    private fun close() {
        resting?.cancel()
        isReady = false
        core?.free()
        core = null
        noLive(NEVER)
    }

    private fun noLive(at: Long) {
        liveAt = at
        liveTag = ""
        hasLive = false
    }

    private fun open() {
        if (opening?.isActive == true) return
        opening = own.launch { start() }
    }

    /**
     * It should be open but is not, for want of a connection perhaps: tried again, once a minute; where the server has
     * nothing for it, as rarely as a new release is looked for.
     */
    fun again(atOnce: Boolean = false) {
        own.launch {
            val pause = if (!mayOpen) CHECK_MS else if (atOnce) 0 else AGAIN_MS
            if (isWanted && core == null && parts.clockMs() - checkedAt > pause) open()
        }
    }

    /** It is not to be relied on any more: a new one. */
    private fun broke() {
        close()
        // (nor is what it unpacked)
        release?.let(::unkeep)
        if (isWanted) open()
    }

    private suspend fun start() {
        checkedAt = parts.clockMs()
        val format = parts.format()
        mayOpen = format != null
        if (format == null) return
        val next = newest() ?: return parts.log("Not open: the server does not answer")
        if (next.format != format || !NAME.matches(next.release)) {
            mayOpen = false
            parts.log(
                "Not open: the server has ${if (next.format == 0) "no files" else "files of format ${next.format}"}",
            )
            return turn.withLock { close() }
        }
        if (next == release && core != null) return
        if (core == null && !parts.hasRoom()) return parts.log("Not open: too little memory is free")
        // (a file that is on its way still comes when the app leaves the screen, for the next time; none is begun)
        if (!isWanted) return
        // What it unpacked another time is enough; if that is no good after all, once more with the file.
        if (!(File(folder(next), "base.kept").exists() && opened(next, null))) {
            // (either way not tried again soon: that is 14 MB each time)
            if (!parts.hasStorage()) {
                mayOpen = false
                return parts.log("Not open: too little storage is free")
            }
            val base =
                try {
                    file("base", next, BASE_MS)
                } catch (e: IOException) {
                    return parts.log("Not open: the timetable did not come, ${e.message}")
                }
            if (!opened(next, base)) {
                mayOpen = false
                return parts.log("Not open: the timetable is no good")
            }
        }
        if (core == null) return
        openings.value++
        own.launch(Dispatchers.IO) {
            keep(File(parts.folder, "release.json"), next.json().toByteArray())
            tidy(next)
        }
    }

    /** False: not with that. (True also when it is not wanted any more.) */
    private suspend fun opened(next: EngineRelease, base: ByteArray?): Boolean = turn.withLock {
        if (!isWanted) return@withLock true
        // (never two of them in memory)
        close()
        // (it may have become less while the file came)
        if (!parts.hasRoom()) {
            parts.log("Not open: too little memory is free")
            return@withLock true
        }
        try {
            core = parts.open(folder(next), next.release, base)
            if (core == null) {
                unkeep(next)
                return@withLock false
            }
        } catch (_: EngineFailure) {
            if (base != null) drop("base", next)
            unkeep(next)
            return@withLock false
        }
        release = next
        times++
        isReady = true
        true
    }

    /** The newest release there is, or the one of last time when the server does not answer. */
    private suspend fun newest(): EngineRelease? {
        val said = got("client/release.json", 6_000)
        // (what is no release is the page of a network that wants a sign-in)
        if (said?.code == 200)
            EngineRelease.read(String(said.data))?.let {
                return it
            }
        if (said?.code == 404) return EngineRelease.none
        return kept(File(parts.folder, "release.json"))?.let { EngineRelease.read(String(it)) }
    }

    // ---------------------------------------------------------------- questions

    /**
     * [alone]: the server does not answer, so by the timetable alone where there is no live data. [began]: told when it
     * is this question's turn.
     */
    suspend fun ask(method: String, request: ByteArray, alone: Boolean, began: () -> Unit = {}): Answer = inEngine {
        preparing?.cancel()
        resting?.cancel()
        try {
            if (parts.clockMs() - checkedAt > CHECK_MS) open()
            if (!isReady) return@inEngine Answer.None
            // (without the server there is hardly any live data either: not waited for long)
            if (alone) withTimeoutOrNull(ALONE_MS) { freshLive() } else if (!freshLive()) return@inEngine Answer.NoLive
            // (its turn may come when the app has left the screen, or the live data has gone or is too old)
            turn.withLock {
                if (!isWanted) return@withLock Answer.None
                began()
                if (hasLive && parts.clockMs() - liveAt > LIVE_LAST_MS) noLiveInCore()
                if (hasLive || alone) answer(method, request) else Answer.NoLive
            }
        } finally {
            restSoon()
        }
    }

    /** Loads and works out ahead what a trip from or to the places of a `PlanRequest` needs. A question stops it. */
    fun prepare(request: ByteArray) {
        own.launch {
            preparing?.cancel()
            if (!isReady) return@launch
            resting?.cancel()
            preparing = own.launch {
                freshLive()
                turn.withLock { answer("Prepare", request) }
                restSoon()
            }
        }
    }

    /** Beside the caller, who leaves at once when nobody waits any more: a call of the library cannot be broken off. */
    private suspend fun <T> inEngine(body: suspend () -> T): T {
        val work = own.async { body() }
        try {
            return work.await()
        } finally {
            work.cancel()
        }
    }

    private suspend fun answer(method: String, request: ByteArray): Answer = coroutineScope {
        val work = async { workOut(method, request) }
        working = work
        try {
            work.await()
        } catch (e: CancellationException) {
            // (called off from here, for the background: the one who asked is told that there is no answer)
            if (!isActive) throw e
            Answer.None
        } finally {
            working = null
        }
    }

    private suspend fun workOut(method: String, request: ByteArray): Answer {
        val core = core ?: return Answer.None
        val release = release ?: return Answer.None
        var isOver = false
        try {
            repeat(ROUNDS) {
                currentCoroutineContext().ensureActive()
                when (val said = core.ask(method, request)) {
                    is EngineReply.Done -> {
                        isOver = true
                        return Answer.Done(said.data, hasLive)
                    }
                    is EngineReply.Refused -> {
                        isOver = true
                        return Answer.Refused(said.code, said.said)
                    }
                    is EngineReply.Wants -> {
                        if ("server" in said.files) {
                            parts.log("$method: for the server")
                            return Answer.Servers
                        }
                        load(said.files, release, core)
                    }
                    is EngineReply.Failed -> {
                        parts.log("$method: it failed")
                        return Answer.None
                    }
                    EngineReply.Broken -> throw EngineFailure(said)
                }
            }
        } catch (e: IOException) {
            // (not which: the pieces of the map tell where one was)
            parts.log("$method: a file did not come, or was no good")
            if ((e as? EngineFailure)?.isBroken == true) {
                isOver = true
                broke()
            }
        } finally {
            if (!isOver) core.giveUp()
        }
        return Answer.None
    }

    private suspend fun load(names: List<String>, release: EngineRelease, core: EngineCore) {
        val gate = Semaphore(AT_ONCE)
        val got = coroutineScope {
            names.map { name -> async { gate.withPermit { piece(name, release) } } }.awaitAll()
        }
        for ((name, data) in names zip got) {
            val said = core.add(name, data)
            if (said is EngineReply.Done) continue
            if (!isOfNow(name)) drop(name, release)
            throw EngineFailure(said)
        }
    }

    // ---------------------------------------------------------------- live data

    /** The delays and all that, not older than a minute. False: they cannot be had. */
    private suspend fun freshLive(): Boolean {
        val age = parts.clockMs() - liveAt
        if (age < if (hasLive) LIVE_MS else NO_LIVE_MS) return hasLive
        val fresh = refreshing?.takeIf { it.isActive } ?: own.async { refresh() }.also { refreshing = it }
        // (not waited for while those there are hardly older)
        return if (hasLive && age < LIVE_OLD_MS) true else fresh.await()
    }

    private suspend fun refresh(): Boolean {
        if (core == null) return false
        val was = times
        val said = got("live/now", 4_000, liveTag.takeIf { hasLive })
        // (it may have to wait for a long question now, and is not newer for that)
        val came = said?.cameMs ?: parts.clockMs()
        return turn.withLock {
            val core = core
            if (core == null || times != was) return@withLock false // (another one meanwhile)
            when {
                said?.code == 304 && hasLive -> {
                    liveAt = came
                    return@withLock true
                }
                said?.code == 200 ->
                    when (core.live(said.data, nowS(said.dateS, came))) {
                        is EngineReply.Done -> {
                            liveAt = came
                            liveTag = said.etag
                            hasLive = true
                            return@withLock true
                        }
                        EngineReply.Broken -> {
                            broke()
                            return@withLock false
                        }
                        else -> {}
                    }
                // One request that failed does not take away what is not old yet.
                (said == null || said.code >= 500) && hasLive && parts.clockMs() - liveAt < LIVE_OLD_MS ->
                    return@withLock true
            }
            if (!noLiveInCore()) return@withLock false
            noLive(parts.clockMs())
            // Perhaps the server has another timetable by now.
            if (parts.clockMs() - checkedAt > AGAIN_MS) open()
            false
        }
    }

    /**
     * The server's clock now: what it said when it answered, and the time since then (a long question may have been
     * before).
     */
    private fun nowS(dateS: Long, came: Long) = if (dateS > 0) dateS + (parts.clockMs() - came) / 1000 else 0

    /** From here on the timetable alone. False: it broke over that. */
    private fun noLiveInCore(): Boolean {
        if (!hasLive) return true
        if (core?.live(null, 0) == EngineReply.Broken) {
            broke()
            return false
        }
        noLive(NEVER)
        return true
    }

    // ---------------------------------------------------------------- files

    /** What the server said of itself last. */
    val meta: ByteArray?
        get() = kept(File(parts.folder, "meta"))

    fun keepMeta(meta: ByteArray) = keep(File(parts.folder, "meta"), meta)

    /** Null: the server did not answer. */
    private suspend fun got(path: String, pauseMs: Int, etag: String? = null): EngineFile? =
        try {
            parts.get(path, pauseMs, etag)
        } catch (e: IOException) {
            parts.log("$path: $e")
            null
        }

    private fun folder(of: EngineRelease) = File(parts.folder, of.release)

    private fun place(name: String, of: EngineRelease) = File(folder(of), "$name.bin")

    /** What the engine unpacks, in files of its own (`base.kept` and what they add up to). */
    private fun unkeep(of: EngineRelease) {
        folder(of).listFiles()?.forEach { if (it.extension == "kept" || it.extension == "sum") it.delete() }
    }

    private fun drop(name: String, of: EngineRelease) {
        place(name, of).delete()
    }

    /** Null: there is none (of what changes with the day; a release has all of its files). */
    private suspend fun piece(name: String, release: EngineRelease): ByteArray? {
        if (!isOfNow(name)) return file(name, release, FILE_MS)
        if (!hasLive) return null
        val said = got(if (name.startsWith("live/")) name else "live/$name", 20_000)
        if (said == null) {
            liveAt = NEVER // (whether there is any live data still is found out before the next question)
            throw EngineFailure("$name: not to be had")
        }
        return when (said.code) {
            200 -> said.data
            404 -> null
            else -> throw EngineFailure("$name: ${said.code}")
        }
    }

    /** What is on its way still comes when the question is called off: the next one is likely to need it. */
    private suspend fun file(name: String, release: EngineRelease, withinMs: Long): ByteArray {
        if (!FILE.matches(name)) throw EngineFailure("$name: no name of a file")
        val at = place(name, release)
        withContext(Dispatchers.IO) { kept(at) }
            ?.let {
                return it
            }
        val load =
            coming[at.path]
                ?: own.async {
                        try {
                            val said = parts.get("client/${release.release}/$name.bin", 20_000, null)
                            if (said.code != 200) throw EngineFailure("$name: ${said.code}")
                            withContext(Dispatchers.IO) { keep(at, said.data) }
                            said.data
                        } finally {
                            coming.remove(at.path)
                        }
                    }
                    .also { coming[at.path] = it }
        return withTimeoutOrNull(withinMs) { load.await() } ?: throw EngineFailure("$name: not waited for")
    }

    private fun kept(at: File): ByteArray? =
        try {
            at.readBytes().also {
                // (when it was used last, for `tidy`: to the day)
                val now = System.currentTimeMillis()
                if (now - at.lastModified() > DAY_MS) at.setLastModified(now)
            }
        } catch (_: IOException) {
            null
        }

    /** Whole or not at all. (A full disk only means that it is loaded again.) */
    private fun keep(at: File, data: ByteArray) {
        // (two may be at the same file)
        val new = File("${at.path}.${news.incrementAndGet()}.new")
        try {
            at.parentFile?.mkdirs()
            new.writeBytes(data)
            if (!new.renameTo(at)) new.delete()
        } catch (_: IOException) {
            new.delete()
        }
    }

    /**
     * What other servers and releases left goes, and of very many pieces of the map those not used for the longest
     * time.
     */
    private fun tidy(now: EngineRelease) {
        parts.folder.parentFile?.listFiles()?.forEach { if (it.name != parts.folder.name) it.deleteRecursively() }
        val stays = setOf(now.release, "release.json", "meta")
        val old = System.currentTimeMillis() - DAY_MS
        parts.folder.listFiles()?.forEach {
            // (one that is being written)
            val isNew = it.extension == "new" && it.lastModified() > old
            if (it.name !in stays && !isNew) it.deleteRecursively()
        }
        // (what the app left half written when it ended)
        folder(now).walk().filter { it.extension == "new" && it.lastModified() < old }.toList().forEach { it.delete() }
        val pieces = folder(now).walk().filter { it.isFile && it.extension == "bin" && it.name != "base.bin" }.toList()
        if (pieces.size <= FILES_MOST) return
        // (looked up once: sorting by something that changes meanwhile fails)
        pieces
            .map { it to it.lastModified() }
            .sortedBy { it.second }
            .take(pieces.size - FILES_MOST + FILES_SPARE)
            .forEach { it.first.delete() }
    }

    private companion object {
        const val NEVER = Long.MIN_VALUE / 2
        const val LIVE_MS = 25_000L
        const val LIVE_OLD_MS = 60_000L

        /** The live data of a question that had to wait for others may be a little older than when it was asked. */
        const val LIVE_LAST_MS = 90_000L
        const val ALONE_MS = 700L
        const val NO_LIVE_MS = 15_000L
        const val CHECK_MS = 30 * 60_000L
        const val AGAIN_MS = 60_000L
        const val SHORT_MS = 60_000L
        const val BASE_MS = 180_000L
        const val FILE_MS = 30_000L
        const val DAY_MS = 86_400_000L
        const val AT_ONCE = 24
        const val ROUNDS = 40
        const val FILES_MOST = 4000
        const val FILES_SPARE = 500
        val NAME = Regex("[0-9a-f]{16}")
        val FILE = Regex("[A-Za-z0-9_-]+(/[A-Za-z0-9_.-]*[A-Za-z0-9_-])*")

        fun isOfNow(name: String) = name.startsWith("live/") || name.startsWith("occupancy/")
    }
}
