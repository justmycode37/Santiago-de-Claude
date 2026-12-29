package app.omniroute.santiago.kante

import android.util.Log
import java.io.File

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
        val said = LongArray(4)
        val data =
            try {
                KanteNative.next(handle, now, said)
            } catch (_: OutOfMemoryError) {
                // (no memory for an answer: there is none; and the rest it can do without)
                if (said[0] in SAID..SERVERS) return EngineTask.Said(said[2], LocalEngine.Answer.None)
                return EngineTask.More
            }
        val (kind, code, id, ms) = said
        fun text() = String(data)
        return when (kind) {
            0L -> EngineTask.Wait(ms)
            1L -> EngineTask.More
            2L -> {
                val (path, etag) = text().split('\n')
                EngineTask.Get(id, path, etag, ms.toInt(), diskOnly = code == 1L)
            }
            3L -> EngineTask.Drop(text())
            4L -> EngineTask.Note(data)
            5L -> EngineTask.Room
            SAID -> EngineTask.Said(id, LocalEngine.Answer.Done(data, isLive = code == 1L, isLate = code == 2L))
            7L -> EngineTask.Said(id, LocalEngine.Answer.Refused(code.toInt(), text()))
            8L ->
                EngineTask.Said(
                    id,
                    when (code) {
                        1L -> LocalEngine.Answer.Later
                        2L -> LocalEngine.Answer.PathsLater
                        3L -> LocalEngine.Answer.PathsHeld
                        else -> LocalEngine.Answer.None
                    },
                )
            SERVERS -> EngineTask.Said(id, LocalEngine.Answer.Servers)
            10L -> EngineTask.Is(LocalEngine.State.entries[code.toInt()])
            11L -> EngineTask.Tidy(text())
            12L -> EngineTask.Log(text())
            14L -> EngineTask.Paths(LocalEngine.Paths.entries[code.toInt()])
            else -> EngineTask.Ended
        }
    }

    companion object {
        private const val SAID = 6L
        private const val SERVERS = 9L

        /** Not where the app was built without it, or for this phone (32 bits). */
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
         * [folder]: where it keeps what it unpacks of the timetable (100 MB), read from there without taking memory of
         * the app. [noted]: what [EngineTask.Note] said another time. [ways]: how much of the map one question may
         * need, beyond which it is the server's; 0: as much as the engine finds right.
         */
        fun open(folder: File, noted: ByteArray?, ways: Int, now: Long): EngineSession? {
            if (!isThere) return null
            // (two cores stay for the map)
            val threads = (Runtime.getRuntime().availableProcessors() - 2).coerceIn(1, 4)
            return EngineLibrary(KanteNative.open(folder.path, noted, threads, ways, now))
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

    /** `said`: its kind, code, id and time; returned: its data. */
    external fun next(handle: Long, now: Long, said: LongArray): ByteArray

    /** Of [Rules]. Empty after a mistake in them. */
    external fun rules(question: ByteArray): ByteArray
}
