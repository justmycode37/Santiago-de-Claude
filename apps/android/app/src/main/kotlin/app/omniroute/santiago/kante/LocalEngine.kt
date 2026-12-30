package app.omniroute.santiago.kante

import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.yield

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
 * The engine in the app uses local files and the live feed. What is to be done when is said by its session, the same in
 * every app (engine/rust/crates/client/src/session.rs); here are the network, and the files that are kept for the time
 * without it. docs/engine.md says what is kept where and for how long.
 */
internal class LocalEngine(private val parts: Parts) {
    sealed interface Answer : AutoCloseable {
        override fun close() {}

        /**
         * [buffer]: direct native memory from JNI (or a heap buffer in tests). Callers must [close] (e.g. with [use])
         * after parsing so native memory is released without copying into the Java heap. [isLive]: with the server's
         * live data, not by the timetable alone. [isLate]: without, but there may be some: it did not come in time, or
         * the server did not answer.
         */
        class Done(
            val buffer: ByteBuffer,
            val isLive: Boolean,
            val isLate: Boolean = false,
            private val onClose: (() -> Unit)? = null,
        ) : Answer {
            constructor(data: ByteArray, isLive: Boolean) : this(ByteBuffer.wrap(data), isLive)

            private val closed = AtomicBoolean(false)

            /** Copies the remaining bytes; prefer parsing [buffer] directly inside [use]. */
            val data: ByteArray
                get() {
                    val view = buffer.duplicate()
                    return ByteArray(view.remaining()).also(view::get)
                }

            override fun close() {
                if (closed.compareAndSet(false, true)) onClose?.invoke()
            }
        }

        data class Refused(val code: Int, val said: String) : Answer

        /** Something is missing that cannot be had now: a file, or live data (unless `alone`). */
        data object None : Answer

        /**
         * Not ready yet: what it needs is still on its way, so ask again in a moment. Only for what is asked `alone`.
         */
        data object Later : Answer

        /** The same, and all that is missing are the footpaths for few stairs and none. */
        data object PathsLater : Answer

        /** They are missing, and are not being loaded now: that failed, or there is no room for them. */
        data object PathsHeld : Answer
    }

    /** Why the local engine could not open for now, when known from the session. */
    enum class ClosedReason {
        None,
        NoStorage,
        UpdateNeeded,
        LowMemory,
        /** It would have to load the timetable first, and Data Saver is on. */
        DataSaver,
        /** The app ended several times with it open: it is not opened for some days. */
        LeftAlone,
    }

    /** What it is made of; the tests bring their own. */
    class Parts
    private constructor(
        private val folderProvider: () -> File,
        /** With the folder, what was noted at another start and the time; null where the app has no library. */
        val session: (File, ByteArray?, Long) -> EngineSession?,
        /** Asks the server for a file: its path, the longest pause in it (ms), the version there is. */
        val get: suspend (path: String, pauseMs: Int, etag: String?) -> EngineFile,
        val clockMs: () -> Long,
        /** There is memory for it now. */
        val hasRoom: () -> Boolean,
        /** There is storage for what it unpacks. (Without, it would keep all of that in memory.) */
        val hasStorage: () -> Boolean,
        /** Why it is not open, or did not answer. */
        val log: (String) -> Unit,
        val worker: CoroutineDispatcher,
        /** Nothing is loaded just now: Data Saver is on. */
        val savesData: () -> Boolean,
    ) {
        constructor(
            folder: File,
            session: (File, ByteArray?, Long) -> EngineSession?,
            get: suspend (path: String, pauseMs: Int, etag: String?) -> EngineFile,
            clockMs: () -> Long = EngineClock::elapsedMs,
            hasRoom: () -> Boolean = { true },
            hasStorage: () -> Boolean = { true },
            log: (String) -> Unit = {},
            worker: CoroutineDispatcher = Dispatchers.IO.limitedParallelism(1, "engine"),
            savesData: () -> Boolean = { false },
        ) : this({ folder }, session, get, clockMs, hasRoom, hasStorage, log, worker, savesData)

        constructor(
            folderProvider: () -> File,
            session: (File, ByteArray?, Long) -> EngineSession?,
            get: suspend (path: String, pauseMs: Int, etag: String?) -> EngineFile,
            hasRoom: () -> Boolean = { true },
            hasStorage: () -> Boolean = { true },
            log: (String) -> Unit = {},
            savesData: () -> Boolean = { false },
        ) : this(
            folderProvider,
            session,
            get,
            EngineClock::elapsedMs,
            hasRoom,
            hasStorage,
            log,
            Dispatchers.IO.limitedParallelism(1, "engine"),
            savesData,
        )

        /** Where its files are kept: of this server alone. Evaluated lazily off the UI thread. */
        val folder: File by lazy(folderProvider)
    }

    enum class State {
        Closed,
        Open,
        /** Nobody asked for a while: it has given its memory back, and opens with the next question. */
        Asleep,
    }

    /** The footpaths for few stairs and none: without them there is no trip for who asks for that. */
    enum class Paths {
        Held,
        Loading,
        There,
    }

    /** The app has yet to say whether it opens it (`isInFront`): an early request waits for that. */
    private class Soon {
        val isNeeded = CompletableDeferred<Unit>()
        val isSaid = CompletableDeferred<Unit>()
    }

    private val own = CoroutineScope(SupervisorJob() + parts.worker)
    @Volatile private var soon: Soon? = Soon()
    private val waiting = ConcurrentHashMap<Long, CompletableDeferred<Answer>>()
    private val ids = AtomicLong()
    private val news = AtomicInteger()
    private val now = MutableStateFlow(State.Closed)
    private val openings = MutableStateFlow(0)
    private val reason = MutableStateFlow(ClosedReason.None)

    // (these on the worker's thread)
    private var session: EngineSession? = null
    private var isGoing = false
    private var waking: Job? = null
    /** As the session has it: it is meant to be open, and when memory was short last. */
    private var isFront = false
    private var shortMs: Long? = null
    private val coming = HashMap<String, Deferred<EngineFile>>()

    val state: StateFlow<State> = now.asStateFlow()

    /** Why the local engine stayed closed, if a terminal reason such as low storage or format mismatch occurred. */
    val closedReason: StateFlow<ClosedReason> = reason.asStateFlow()

    /** Questions can be asked. */
    val isReady
        get() = now.value != State.Closed

    /** Counts how many times it was opened, but for when it only slept. */
    val opened: StateFlow<Int> = openings.asStateFlow()

    /** The app is in front: it is got ready. In the background it is given up, with its memory. */
    fun isInFront(on: Boolean) {
        tell(starts = on) {
            if (on && !isFront) shortMs = null
            isFront = on
            if (on && reason.value != ClosedReason.UpdateNeeded) reason.value = ClosedReason.None
            front(on, it)
        }
        soon?.isSaid?.complete(Unit)
        soon = null
    }

    /** Closed, and it stays so until `isInFront` is said again: the app ended too often with it open. */
    fun leaveAlone() {
        isInFront(false)
        own.launch { reason.value = ClosedReason.LeftAlone }
    }

    /** There is memory to open it now. */
    fun hasRoom() = parts.hasRoom()

    /** Ends the initial cold-start pause early (for example right after the first UI frame commits). */
    fun wakeSoon() {
        soon?.isNeeded?.complete(Unit)
    }

    /** Before `isInFront`: so long goes by, unless a query arrives. */
    suspend fun notYet(ms: Long) {
        val soon = this.soon ?: Soon().also { this.soon = it }
        withTimeoutOrNull(ms) { soon.isNeeded.await() }
    }

    /**
     * The phone has too little memory: it gives back what it can, and is closed until the app comes to the front again
     * if that was not enough.
     */
    fun memoryIsShort() = tell {
        val isAgain = shortMs?.let { last -> it - last < SHORT_MS } == true
        shortMs = it
        memoryIsShort(it)
        if (isAgain && isFront) {
            isFront = false
            if (reason.value != ClosedReason.UpdateNeeded) reason.value = ClosedReason.LowMemory
        }
    }

    /** It should be open but is not, for want of a connection perhaps. [atOnce]: the phone has one again. */
    fun again(atOnce: Boolean = false) = tell {
        // (the other reasons hold until it was tried again, which the network has no part in)
        if (atOnce && reason.value == ClosedReason.DataSaver) reason.value = ClosedReason.None
        again(atOnce, it)
    }

    /**
     * Loads and works out ahead what a trip from or to the places of a `PlanRequest` needs. A question stops it.
     * [wakes]: also when it is asleep.
     */
    fun prepare(request: ByteArray, wakes: Boolean) = tell { prepare(request, wakes, it) }

    /**
     * [alone]: the caller permits a timetable answer where there is no live data. Who does not wait any more leaves at
     * once: a call of the library cannot be broken off.
     */
    @OptIn(ExperimentalCoroutinesApi::class)
    suspend fun ask(method: String, request: ByteArray, alone: Boolean): Answer {
        if (alone)
            soon?.run {
                isNeeded.complete(Unit)
                isSaid.await()
            }
        val id = ids.incrementAndGet()
        val answer = CompletableDeferred<Answer>()
        waiting[id] = answer
        tell {
            // Only a held-ride refresh can wake an already activated background session.
            val operation = if (!isFront && method == "Refresh") EnginePolicy.cachedRefresh else method
            ask(id, operation, request, alone, it)
        }
        try {
            return answer.await()
        } catch (t: Throwable) {
            // (called off first: what comes from now on is closed where it comes)
            answer.cancel()
            if (waiting.remove(id) != null) tell { cancel(id, it) }
            if (!answer.isCancelled) answer.getCompleted().close()
            throw t
        }
    }

    /**
     * What [ask] says once the timetable is there: asked again while that is on its way ([onWait]), for a minute in
     * all. It ends at once with the reason where it is known that it does not come.
     */
    suspend fun <T : Any> whenReady(onWait: () -> Unit, ask: suspend () -> T): T {
        val till = parts.clockMs() + READY_MS
        fun left() = till - parts.clockMs()
        fun orWhy(e: KanteException): KanteException {
            val why = closedReason.value
            return if (why == ClosedReason.None) e else KanteException(14, e.message.orEmpty(), closedReason = why)
        }
        var before: KanteException? = null
        while (true) {
            val late =
                try {
                    // (the first time it has its own limits: a long way takes long)
                    val last = before ?: return ask()
                    return withTimeoutOrNull(left()) { ask() } ?: throw orWhy(last)
                } catch (e: KanteException) {
                    if (!e.notReady) throw e
                    e
                }
            before = late
            val now = orWhy(late)
            if (!now.notReady || left() <= 0) throw now
            onWait()
            if (isReady) delay(READY_AGAIN_MS.coerceAtMost(left()))
            else {
                again()
                withTimeoutOrNull(left()) {
                    combine(state, closedReason) { at, why -> at != State.Closed || why != ClosedReason.None }
                        .first { it }
                }
                if (!isReady) throw orWhy(late)
            }
        }
    }

    private fun tell(starts: Boolean = false, what: EngineSession.(Long) -> Unit) {
        own.launch {
            val it = session ?: if (starts) parts.session(parts.folder, kept(noted), parts.clockMs()) else null
            session = it
            if (it == null) return@launch nothing()
            it.what(parts.clockMs())
            go()
        }
    }

    /** Without the library, or not started yet, or after it ended. */
    private fun nothing() {
        now.value = State.Closed
        for (id in waiting.keys) waiting.remove(id)?.complete(Answer.None)
    }

    private suspend fun go() {
        if (isGoing) return
        isGoing = true
        waking?.cancel()
        while (true) {
            val session = session ?: break
            val task = session.next(parts.clockMs())
            when (task) {
                is EngineTask.Wait -> {
                    if (task.tillMs >= 0)
                        waking = own.launch {
                            delay(task.tillMs - parts.clockMs())
                            waking = null // (what follows does not call this off)
                            go()
                        }
                    break
                }
                // (what happened meanwhile is told first)
                EngineTask.More -> yield()
                is EngineTask.Get -> get(task)
                is EngineTask.Drop -> place(task.path)?.delete()
                is EngineTask.Note -> keep(noted, task.what)
                EngineTask.Room -> {
                    val hasRoom = parts.hasRoom()
                    val hasStorage = parts.hasStorage()
                    if (hasRoom && hasStorage && reason.value != ClosedReason.UpdateNeeded) {
                        reason.value = ClosedReason.None
                    }
                    session.room(hasRoom, hasStorage)
                }
                is EngineTask.Said -> {
                    val waiter = waiting.remove(task.id)
                    if (waiter == null || !waiter.complete(task.answer)) task.answer.close()
                }
                is EngineTask.Is -> {
                    if (task.state == State.Open) reason.value = ClosedReason.None
                    // (what wakes it is what it is to get ready for)
                    if (task.state == State.Open && now.value != State.Asleep) openings.value++
                    now.value = task.state
                }
                // (who asks again hears it with the answer)
                is EngineTask.Paths -> {}
                is EngineTask.Tidy -> {
                    // (looked up now: a newer release may be on its way)
                    val there = parts.folder.listFiles()?.toList().orEmpty()
                    own.launch(Dispatchers.IO) {
                        EngineRoom.wasOpen(File(parts.folder, task.release))
                        tidy(task.release, there)
                    }
                }
                is EngineTask.Log -> {
                    val why = parseClosedReason(task.what)
                    if (why != null) reason.value = why
                    else if (isUnloaded(task.what) && parts.savesData()) reason.value = ClosedReason.DataSaver
                    parts.log(task.what)
                }
                EngineTask.Ended -> {
                    session.free()
                    this.session = null
                    nothing()
                }
            }
        }
        isGoing = false
    }

    // ---------------------------------------------------------------- files

    private fun get(task: EngineTask.Get) {
        val asks = session
        own.launch {
            val got =
                try {
                    val file = place(task.path)
                    when {
                        // A private lookup cannot start or join a download, even for a path we do not keep.
                        task.diskOnly -> file?.let { onDisk(it) } ?: EngineFile(0, ByteArray(0))
                        file == null -> parts.get(task.path, task.pauseMs, task.etag)
                        else -> piece(task, file)
                    }
                } catch (e: Exception) {
                    // (not which file: that tells where one is)
                    parts.log("A file did not come: ${e.javaClass.simpleName}")
                    EngineFile(0, ByteArray(0))
                }
            // (one that ended has no use for it, and a new one counts from the start)
            if (session === asks) tell { got(task.id, got, got.cameMs ?: it, it) }
        }
    }

    private suspend fun onDisk(at: File): EngineFile? =
        withContext(Dispatchers.IO) { kept(at) }?.let { EngineFile(200, it) }

    /** What is on its way for one is there for the next as well, and is kept also when nobody waits any more. */
    private suspend fun piece(task: EngineTask.Get, at: File): EngineFile {
        val load =
            coming.getOrPut(task.path) {
                own.async {
                    try {
                        onDisk(at)
                            ?: parts.get(task.path, task.pauseMs, null).let {
                                if (it.code != 200 || withContext(Dispatchers.IO) { keep(at, it.data) }) it
                                else EngineFile(NOT_KEPT, it.data, it.etag, it.dateS, it.cameMs)
                            }
                    } finally {
                        coming.remove(task.path)
                    }
                }
            }
        return load.await()
    }

    /** Which release it had last. */
    private val noted by lazy { File(parts.folder, "release.json") }

    /** Where a file of a release is kept; null for the others. */
    private fun place(path: String): File? =
        path.removePrefix("client/").takeIf { it != path && '/' in it }?.let { File(parts.folder, it) }

    /** What the server said of itself last. */
    val meta: ByteArray?
        get() = kept(File(parts.folder, "meta"))

    fun keepMeta(meta: ByteArray) {
        keep(File(parts.folder, "meta"), meta)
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

    /** Whole or not at all: false where the disk is full. */
    private fun keep(at: File, data: ByteArray): Boolean {
        // (two may be at the same file)
        val new = File("${at.path}.${news.incrementAndGet()}.new")
        try {
            at.parentFile?.mkdirs()
            new.writeBytes(data)
            if (new.renameTo(at)) return true
        } catch (_: IOException) {}
        new.delete()
        return false
    }

    /**
     * What other servers and releases left goes, and of very many pieces of the map those not used for the longest
     * time.
     */
    private fun tidy(release: String, there: List<File>) {
        parts.folder.parentFile?.listFiles()?.forEach { if (it.name != parts.folder.name) it.deleteRecursively() }
        val stays = setOf(release, noted.name, "meta")
        val old = System.currentTimeMillis() - DAY_MS
        there.forEach {
            // (one that is being written)
            val isNew = it.extension == "new" && it.lastModified() > old
            if (it.name !in stays && !isNew) it.deleteRecursively()
        }
        val files = File(parts.folder, release).walk().filter(File::isFile).toList()
        // (what the app left half written when it ended)
        files.filter { it.extension == "new" && it.lastModified() < old }.forEach { it.delete() }
        // (the footpaths and line shapes are loaded once per release and kept until the next release)
        val pieces = files.filter {
            it.extension == "bin" && it.name != "base.bin" && it.parentFile?.name !in setOf("shapes", "footpaths")
        }
        if (pieces.size <= FILES_MOST) return
        // (looked up once: sorting by something that changes meanwhile fails)
        pieces
            .map { it to it.lastModified() }
            .sortedBy { it.second }
            .take(pieces.size - FILES_MOST + FILES_SPARE)
            .forEach { it.first.delete() }
    }

    internal companion object {
        const val DAY_MS = 86_400_000L

        /** What the session is told of a file that came but could not be kept. */
        const val NOT_KEPT = 507

        /** Twice within this time, and the session closes for want of memory (SHORT in session.rs). */
        const val SHORT_MS = 60_000L

        /** How long somebody waits in all until the timetable is there, and how often it is asked again meanwhile. */
        const val READY_MS = 60_000L
        const val READY_AGAIN_MS = 2_500L
        const val FILES_MOST = 4000
        const val FILES_SPARE = 500

        private val FORMAT_LOG = Regex("""^Not open: the server has files of format (\d+)""")

        /** It is closed for want of something from the server. */
        fun isUnloaded(log: String) =
            log.startsWith("Not open: the server does not answer") ||
                log.startsWith("Not open: the timetable did not come")

        fun parseClosedReason(log: String): ClosedReason? =
            when {
                log.startsWith("Not open: too little storage") -> ClosedReason.NoStorage
                log.startsWith("Not open: too little memory") -> ClosedReason.LowMemory
                else ->
                    FORMAT_LOG.find(log)
                        ?.groupValues
                        ?.getOrNull(1)
                        ?.toIntOrNull()
                        ?.takeIf { it > 0 }
                        ?.let { ClosedReason.UpdateNeeded }
            }
    }
}

/** [ask], for [ms] at most (null: that was too long). An answer nobody takes any more gives its memory back. */
internal suspend fun askWithin(ms: Long, ask: suspend () -> LocalEngine.Answer): LocalEngine.Answer? {
    var came: LocalEngine.Answer? = null
    var said: LocalEngine.Answer? = null
    try {
        said = withTimeoutOrNull(ms) { ask().also { came = it } }
        return said
    } finally {
        if (said == null) came?.close()
    }
}
