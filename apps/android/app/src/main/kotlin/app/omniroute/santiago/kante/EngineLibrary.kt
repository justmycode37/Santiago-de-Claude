package app.omniroute.santiago.kante

import android.util.Log
import java.io.File

/**
 * The team's engine as it runs in the app: the server's own answering code (engine/rust/crates/client) over those parts
 * of the timetable and the map that a question needs. Used by one at a time ([LocalEngine]).
 */
internal interface EngineCore {
    fun ask(method: String, request: ByteArray): EngineReply

    /** A file that was missing; null: there is none. */
    fun add(name: String, data: ByteArray?): EngineReply

    /** The server's live data and its clock (unix s, 0: not known); null: from here on the timetable alone. */
    fun live(data: ByteArray?, nowS: Long): EngineReply

    /** A question that wanted files is not asked again. */
    fun giveUp()

    /** There is a pause: gives back the memory that only makes the next question a little quicker. */
    fun rest(): EngineReply

    /** Gives all its memory back. Nothing is asked of it after that. */
    fun free()
}

internal sealed interface EngineReply {
    /** The message of the answer. */
    class Done(val data: ByteArray) : EngineReply

    /** These files are missing: `add` them and ask again. */
    data class Wants(val files: List<String>) : EngineReply

    /** The gRPC status and what is said of it. */
    data class Refused(val code: Int, val said: String) : EngineReply

    data class Failed(val why: String) : EngineReply

    /** It is not to be used any more, only freed. */
    data object Broken : EngineReply
}

internal class EngineLibrary private constructor(private val handle: Long) : EngineCore {
    override fun ask(method: String, request: ByteArray) = reply { KanteNative.ask(handle, method, request, it) }

    override fun add(name: String, data: ByteArray?) = reply { KanteNative.add(handle, name, data, it) }

    override fun live(data: ByteArray?, nowS: Long) = reply { KanteNative.live(handle, data, nowS, it) }

    override fun rest() = reply { KanteNative.rest(handle, it) }

    override fun giveUp() = KanteNative.giveUp(handle)

    override fun free() = KanteNative.free(handle)

    companion object {
        /** Of the files it reads; null where the app was built without it, or not for this phone (32 bits). */
        val format: Int? by lazy {
            try {
                System.loadLibrary("kanteengine")
                KanteNative.format()
            } catch (_: UnsatisfiedLinkError) {
                Log.i("Engine", "This build has no engine of its own")
                null
            }
        }

        /**
         * [folder]: where it keeps what it unpacks of [base] (100 MB), read from there without taking memory of the
         * app. [base]: the file of that name of the [release]; without it null when nothing is kept yet. [ways]: how
         * much of the map one question may need, beyond which it is the server's; 0: as much as the engine finds right.
         */
        fun open(folder: File, release: String, base: ByteArray?, ways: Int): EngineCore? {
            val out = LongArray(1)
            // (two cores stay for the map)
            val threads = (Runtime.getRuntime().availableProcessors() - 2).coerceIn(1, 4)
            val said = reply { KanteNative.open(folder.path, release, base, threads, ways, out, it) }
            if (out[0] != 0L) return EngineLibrary(out[0])
            if (said is EngineReply.Wants) return null
            throw EngineFailure(said)
        }

        private inline fun reply(call: (IntArray) -> ByteArray): EngineReply {
            val said = IntArray(2)
            val data =
                try {
                    call(said)
                } catch (_: OutOfMemoryError) {
                    return EngineReply.Failed("no memory for the answer")
                }
            return when (said[0]) {
                0 -> EngineReply.Done(data)
                1 -> EngineReply.Wants(String(data).split('\n').filter(String::isNotEmpty))
                2 -> EngineReply.Refused(said[1], String(data))
                3 -> EngineReply.Failed(String(data))
                else -> EngineReply.Broken
            }
        }
    }
}

/**
 * src/main/cpp/kante_engine_jni.cpp. Each returns the bytes of the reply; `said`: its kind and its code
 * (apps/ios/KanteEngine/include/kante_engine.h).
 */
internal object KanteNative {
    external fun format(): Int

    external fun open(
        folder: String,
        release: String,
        base: ByteArray?,
        threads: Int,
        ways: Int,
        out: LongArray,
        said: IntArray,
    ): ByteArray

    external fun free(handle: Long)

    external fun ask(handle: Long, method: String, request: ByteArray, said: IntArray): ByteArray

    external fun add(handle: Long, name: String, data: ByteArray?, said: IntArray): ByteArray

    external fun live(handle: Long, data: ByteArray?, nowS: Long, said: IntArray): ByteArray

    external fun rest(handle: Long, said: IntArray): ByteArray

    external fun giveUp(handle: Long)
}
