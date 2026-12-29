package app.omniroute.santiago.kante

import android.util.Log
import java.io.File
import java.nio.ByteBuffer

/**
 * The team's engine as it runs in the app: the server's own answering code over those parts of the timetable and the
 * map that a question needs, with all that goes on round it (engine/rust/crates/client). It is told what happened, and
 * says what is to be done ([next]). Used by one at a time ([LocalEngine]). Times are in ms, of [EngineClock.elapsedMs].
 */
internal interface EngineSession {
    fun front(on: Boolean, now: Long)

    fun again(online: Boolean, now: Long)

    fun memoryIsShort(now: Long)

    fun ask(id: Long, method: String, request: ByteArray, alone: Boolean, now: Long)

    fun prepare(request: ByteArray, wakes: Boolean, now: Long)

    fun cancel(id: Long, now: Long)

    fun room(memory: Boolean, storage: Boolean)

    fun got(id: Long, file: EngineFile, came: Long, now: Long)

    /** May take a second. */
    fun next(now: Long): EngineTask

    fun free()
}

/** What the app is to do (apps/ios/KanteEngine/include/kante_engine.h). */
internal sealed interface EngineTask {
    /** Nothing, until something happens or it is so late (-1: no such time). */
    class Wait(val tillMs: Long) : EngineTask

    data object More : EngineTask

    /** A disk-only request must never reveal a missing map piece to the server. */
    class Get(val id: Long, val path: String, val etag: String?, val pauseMs: Int, val diskOnly: Boolean) : EngineTask

    class Drop(val path: String) : EngineTask

    class Note(val what: ByteArray) : EngineTask

    data object Room : EngineTask

    class Said(val id: Long, val answer: LocalEngine.Answer) : EngineTask

    class Is(val state: LocalEngine.State) : EngineTask

    /** Whether the footpaths for few stairs and none are here. */
    class Paths(val state: LocalEngine.Paths) : EngineTask

    class Tidy(val release: String) : EngineTask

    class Log(val what: String) : EngineTask

    /** After a mistake in it: it does nothing any more. */
    data object Ended : EngineTask
}

internal class EngineLibrary private constructor(private val handle: Long) : EngineSession {
    override fun front(on: Boolean, now: Long) = KanteNative.front(handle, on, now)

    override fun again(online: Boolean, now: Long) = KanteNative.again(handle, online, now)

    override fun memoryIsShort(now: Long) = KanteNative.memoryIsShort(handle, now)

    override fun ask(id: Long, method: String, request: ByteArray, alone: Boolean, now: Long) =
        KanteNative.ask(handle, id, method, request, alone, now)

    override fun prepare(request: ByteArray, wakes: Boolean, now: Long) =
        KanteNative.prepare(handle, request, wakes, now)

    override fun cancel(id: Long, now: Long) = KanteNative.cancel(handle, id, now)

    override fun room(memory: Boolean, storage: Boolean) = KanteNative.room(handle, memory, storage)

    override fun got(id: Long, file: EngineFile, came: Long, now: Long) =
        KanteNative.got(handle, id, file.code, file.data, file.etag, file.dateS, came, now)

    override fun free() = KanteNative.free(handle)

    override fun next(now: Long): EngineTask {
        val said = LongArray(6)
        val payload =
            try {
                KanteNative.next(handle, now, said)
            } catch (_: OutOfMemoryError) {
                // (no memory for an answer: there is none; and the rest it can do without)
                if (said[0] in SAID..SERVERS) {
                    val answer = if (said[0] == NOT_NOW) notNow(said[1]) else LocalEngine.Answer.None
                    return EngineTask.Said(said[2], answer)
                }
                return EngineTask.More
            }
        val kind = said[0]
        val code = said[1]
        val id = said[2]
        val ms = said[3]
        val ptr = said[4]
        val len = said[5]
        fun bytes() = payload as? ByteArray ?: EMPTY_BYTES
        fun text() = String(bytes())
        return when (kind) {
            0L -> EngineTask.Wait(ms)
            1L -> EngineTask.More
            2L -> {
                val parts = text().split('\n')
                EngineTask.Get(id, parts[0], parts.getOrNull(1).orEmpty(), ms.toInt(), diskOnly = code == 1L)
            }
            3L -> EngineTask.Drop(text())
            4L -> EngineTask.Note(bytes())
            5L -> EngineTask.Room
            SAID -> {
                val buffer = payload as? ByteBuffer
                val answer =
                    if (buffer != null) {
                        val close = if (ptr != 0L) ({ KanteNative.freeTask(ptr, len) }) else null
                        LocalEngine.Answer.Done(
                            buffer.asReadOnlyBuffer(),
                            isLive = code == 1L,
                            isLate = code == 2L,
                            onClose = close,
                        )
                    } else {
                        LocalEngine.Answer.Done(
                            EMPTY_BUFFER.duplicate(),
                            isLive = code == 1L,
                            isLate = code == 2L,
                        )
                    }
                EngineTask.Said(id, answer)
            }
            7L -> EngineTask.Said(id, LocalEngine.Answer.Refused(code.toInt(), text()))
            NOT_NOW -> EngineTask.Said(id, notNow(code))
            SERVERS -> EngineTask.Said(id, LocalEngine.Answer.Servers)
            10L -> EngineTask.Is(LocalEngine.State.entries[code.toInt()])
            11L -> EngineTask.Tidy(text())
            12L -> EngineTask.Log(text())
            14L -> EngineTask.Paths(LocalEngine.Paths.entries[code.toInt()])
            ENDED -> EngineTask.Ended
            // (what a newer engine says besides is nothing to stop for)
            else -> EngineTask.More
        }
    }

    private fun notNow(code: Long) =
        when (code) {
            1L -> LocalEngine.Answer.Later
            2L -> LocalEngine.Answer.PathsLater
            3L -> LocalEngine.Answer.PathsHeld
            else -> LocalEngine.Answer.None
        }

    companion object {
        private const val SAID = 6L
        private const val NOT_NOW = 8L
        private const val SERVERS = 9L
        private const val ENDED = 13L
        private val EMPTY_BYTES = ByteArray(0)
        private val EMPTY_BUFFER: ByteBuffer = ByteBuffer.allocate(0).asReadOnlyBuffer()

        /** False only in debug builds compiled without the engine library for this ABI. */
        val isThere by lazy {
            try {
                System.loadLibrary("kanteengine")
                true
            } catch (_: UnsatisfiedLinkError) {
                Log.i("Engine", "This build has no engine of its own")
                false
            }
        }

        /**
         * [folder]: where it keeps what it unpacks of the timetable, read from there without taking memory of the app.
         * [noted]: what [EngineTask.Note] said another time. [threads]: worker threads for the engine. [ways]: how much
         * of the map one question may need, beyond which it is the server's (or estimated); 0: as much as the engine
         * finds right.
         */
        fun open(folder: File, noted: ByteArray?, threads: Int, ways: Int, now: Long): EngineSession? {
            if (!isThere) return null
            return EngineLibrary(KanteNative.open(folder.path, noted, threads.coerceIn(1, 4), ways, now))
        }
    }
}

/** src/main/cpp/kante_engine_jni.cpp. */
internal object KanteNative {
    external fun open(folder: String, noted: ByteArray?, threads: Int, ways: Int, now: Long): Long

    external fun free(handle: Long)

    external fun front(handle: Long, on: Boolean, now: Long)

    external fun again(handle: Long, online: Boolean, now: Long)

    external fun memoryIsShort(handle: Long, now: Long)

    external fun ask(handle: Long, id: Long, method: String, request: ByteArray, alone: Boolean, now: Long)

    external fun prepare(handle: Long, request: ByteArray, wakes: Boolean, now: Long)

    external fun cancel(handle: Long, id: Long, now: Long)

    external fun room(handle: Long, memory: Boolean, storage: Boolean)

    external fun got(
        handle: Long,
        id: Long,
        status: Int,
        data: ByteArray,
        etag: String,
        date: Long,
        came: Long,
        now: Long,
    )

    /**
     * `said`: kind, code, id, time, native buffer pointer, native buffer length. Returns a direct [ByteBuffer] for
     * non-empty `KANTE_SAID` answers (freed with [freeTask]), a [ByteArray] for small tasks, or null when empty.
     */
    external fun next(handle: Long, now: Long, said: LongArray): Any?

    external fun freeTask(ptr: Long, len: Long)

    /** Of [Rules]. Empty after a mistake in them. */
    external fun rules(question: ByteArray): ByteArray
}
