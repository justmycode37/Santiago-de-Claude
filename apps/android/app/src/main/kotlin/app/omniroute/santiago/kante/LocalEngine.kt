package app.omniroute.santiago.kante

import java.io.File
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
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
 * The engine in the app: answers questions as the server does, with the server's live data. What is to be done when is
 * said by its session, the same in every app (engine/rust/crates/client/src/session.rs); here are the network, and the
 * files that are kept for the time without it. docs/engine.md says what is kept where and for how long.
 */
internal class LocalEngine(private val parts: Parts) {
    sealed interface Answer {
        /**
         * [isLive]: with the server's live data, not by the timetable alone. [isLate]: without, but there may be some:
         * it did not come in time, or the server did not answer.
         */
        class Done(val data: ByteArray, val isLive: Boolean, val isLate: Boolean = false) : Answer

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

        /** Only the server can answer this. */
        data object Servers : Answer
    }

    /** What it is made of; the tests bring their own. */
    class Parts(
        /** Where its files are kept: of this server alone. */
        val folder: File,
        /** With the folder, what was noted at another start and the time; null where the app has no library. */
        val session: (File, ByteArray?, Long) -> EngineSession?,
        /** Asks the server for a file: its path, the longest pause in it (ms), the version there is. */
        val get: suspend (path: String, pauseMs: Int, etag: String?) -> EngineFile,
        val clockMs: () -> Long = EngineClock::elapsedMs,
        /** There is memory for it now. */
        val hasRoom: () -> Boolean = { true },
        /** There is storage for what it unpacks. (Without, it would keep all of that in memory.) */
        val hasStorage: () -> Boolean = { true },
        /** Why it is not open, or did not answer. */
        val log: (String) -> Unit = {},
        val worker: CoroutineDispatcher = Dispatchers.IO.limitedParallelism(1, "engine"),
    )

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

    /** The app has yet to say whether it opens it (`isInFront`): who asks without a server waits for that. */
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

    // (these on the worker's thread)
    private var session: EngineSession? = null
    private var isGoing = false
    private var waking: Job? = null
    private val coming = HashMap<String, Deferred<EngineFile>>()

    val state: StateFlow<State> = now.asStateFlow()

    /** Questions can be asked. */
    val isReady
        get() = now.value != State.Closed

    /** Counts how many times it was opened, but for when it only slept. */
    val opened: StateFlow<Int> = openings.asStateFlow()

    /** The app is in front: it is got ready. In the background it is given up, with its memory. */
    fun isInFront(on: Boolean) {
        tell(starts = on) { front(on, it) }
        soon?.isSaid?.complete(Unit)
        soon = null
    }

    /** Before `isInFront`: so long goes by, unless somebody asks who has no server. */
    suspend fun notYet(ms: Long) {
        val soon = this.soon ?: Soon().also { this.soon = it }
        withTimeoutOrNull(ms) { soon.isNeeded.await() }
    }

    /**
     * The phone has too little memory: it gives back what it can, and is closed until the app comes to the front again
     * if that was not enough.
     */
    fun memoryIsShort() = tell { memoryIsShort(it) }

    /** It should be open but is not, for want of a connection perhaps. [atOnce]: the phone has one again. */
    fun again(atOnce: Boolean = false) = tell { again(atOnce, it) }

    /**
     * Loads and works out ahead what a trip from or to the places of a `PlanRequest` needs. A question stops it.
     * [wakes]: also when it is asleep.
     */
    fun prepare(request: ByteArray, wakes: Boolean) = tell { prepare(request, wakes, it) }

    /**
     * [alone]: the server does not answer, so by the timetable alone where there is no live data. Who does not wait any
     * more leaves at once: a call of the library cannot be broken off.
     */
    suspend fun ask(method: String, request: ByteArray, alone: Boolean): Answer {
        if (alone)
            soon?.run {
                isNeeded.complete(Unit)
                isSaid.await()
            }
        val id = ids.incrementAndGet()
        val answer = CompletableDeferred<Answer>()
        waiting[id] = answer
        tell { ask(id, method, request, alone, it) }
        try {
            return answer.await()
        } finally {
            if (waiting.remove(id) != null) tell { cancel(id, it) }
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
                EngineTask.Room -> session.room(parts.hasRoom(), parts.hasStorage())
                is EngineTask.Said -> waiting.remove(task.id)?.complete(task.answer)
                is EngineTask.Is -> {
                    // (what wakes it is what it is to get ready for)
                    if (task.state == State.Open && now.value != State.Asleep) openings.value++
                    now.value = task.state
                }
                // (who asks again hears it with the answer)
                is EngineTask.Paths -> {}
                is EngineTask.Tidy -> {
                    // (looked up now: a newer release may be on its way)
                    val there = parts.folder.listFiles()?.toList().orEmpty()
                    own.launch(Dispatchers.IO) { tidy(task.release, there) }
                }
                is EngineTask.Log -> parts.log(task.what)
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
    private val noted = File(parts.folder, "release.json")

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
        // (the lines are few, and are loaded all or not at all)
        val pieces = files.filter { it.extension == "bin" && it.name != "base.bin" && it.parentFile?.name != "shapes" }
        if (pieces.size <= FILES_MOST) return
        // (looked up once: sorting by something that changes meanwhile fails)
        pieces
            .map { it to it.lastModified() }
            .sortedBy { it.second }
            .take(pieces.size - FILES_MOST + FILES_SPARE)
            .forEach { it.first.delete() }
    }

    private companion object {
        const val DAY_MS = 86_400_000L

        /** What the session is told of a file that came but could not be kept. */
        const val NOT_KEPT = 507
        const val FILES_MOST = 4000
        const val FILES_SPARE = 500
    }
}
