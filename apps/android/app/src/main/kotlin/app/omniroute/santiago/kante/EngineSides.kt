package app.omniroute.santiago.kante

import java.io.IOException
import java.nio.ByteBuffer
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** [isTimetable]: by the timetable alone, without live data. */
internal class Answered<T>(val value: T, val isTimetable: Boolean)

/** Rust decides whom to ask next. The calls, their answers and any errors stay here. */
internal class EngineSides(
    val local: LocalEngine,
    /** Who answered what, and how fast: to look at a phone. */
    private val log: ((String) -> Unit)? = null,
    private val clockMs: () -> Long = EngineClock::elapsedMs,
) {
    @Volatile private var downAt: Long? = null
    private var saidAlone = false

    private val tellAlone = Channel<Unit>(Channel.CONFLATED)

    /** The app answers without the server from now on. */
    val aloneBegan: Flow<Unit> = tellAlone.receiveAsFlow()

    /** The last answer was made in the app without the server: by the timetable, without delays. */
    val isAlone
        get() = local.isReady && synchronized(this) { saidAlone }

    /** The phone is online again. */
    fun wake() {
        downAt = null
        local.again(atOnce = true)
    }

    fun prepare(request: ByteArray, wakes: Boolean) {
        if (local.isReady) local.prepare(request, wakes)
    }

    suspend fun <T> answer(
        method: String,
        request: ByteArray,
        vias: Int = 0,
        isLiveOnly: Boolean = false,
        read: (ByteBuffer) -> T,
        there: suspend () -> T,
    ): Answered<T> {
        val question = JSONObject().put("method", method).put("vias", vias).put("liveOnly", isLiveOnly)
        suspend fun next(event: String): JSONObject? {
            question.put("event", event).put("ready", local.isReady)
            question.put("awayForMs", downAt?.let { clockMs() - it })
            return withContext(Dispatchers.Default) { Rules.ask("sides", question) as? JSONObject }
        }

        val first = next("start")
        if (first == null || first.optString("finish") == "direct")
            return Answered(there(), false).also { downAt = null }
        if (!local.isReady) local.again()
        val start = clockMs()
        var by = "nobody"
        try {
            return coroutineScope {
                val events = Channel<Event<T>>(Channel.UNLIMITED)
                var failure: IOException? = null
                var refusal: IOException? = null

                fun act(decision: JSONObject) {
                    question.put("state", decision.getJSONObject("state"))
                    if (decision.getBoolean("server"))
                        launch {
                            val event: Event<T> =
                                try {
                                    Event("server", Answered(there(), false))
                                } catch (e: IOException) {
                                    Event(e.event, error = e)
                                }
                            events.trySend(event)
                        }
                    if (!decision.isNull("withinMs")) {
                        val within = decision.getLong("withinMs")
                        val timetable = decision.getBoolean("timetable")
                        launch { events.trySend(here(method, request, timetable, within, read)) }
                    }
                    if (!decision.isNull("afterMs"))
                        launch {
                            delay(decision.getLong("afterMs"))
                            events.trySend(Event("timer"))
                        }
                }

                try {
                    act(first)
                    for (event in events) {
                        event.error?.let { if (event.name == "refused") refusal = it else failure = it }
                        val decision = next(event.name) ?: throw KanteException(14, "The engine could not answer.")
                        if (!decision.isNull("online")) downAt = if (decision.getBoolean("online")) null else clockMs()
                        when (decision.optString("finish")) {
                            "failure" -> throw checkNotNull(failure)
                            "refusal" -> throw checkNotNull(refusal)
                            "server",
                            "local" -> {
                                val answer = checkNotNull(event.answer)
                                by =
                                    when {
                                        event.name == "server" -> "server"
                                        answer.isTimetable -> "app by the timetable"
                                        else -> "app"
                                    }
                                note(decision.getBoolean("alone"))
                                return@coroutineScope answer
                            }
                            else -> act(decision)
                        }
                    }
                    throw CancellationException()
                } finally {
                    coroutineContext.cancelChildren()
                }
            }
        } finally {
            log?.invoke("$method: $by, ${clockMs() - start} ms")
        }
    }

    private class Event<T>(val name: String, val answer: Answered<T>? = null, val error: IOException? = null)

    private val IOException.event
        get() =
            when {
                this !is KanteException -> "down"
                code == 8 -> "busy"
                refused -> "rejected"
                else -> "down"
            }

    private suspend fun <T> here(
        method: String,
        request: ByteArray,
        timetable: Boolean,
        withinMs: Long,
        read: (ByteBuffer) -> T,
    ): Event<T> =
        when (val said = askWithin(withinMs) { local.ask(method, request, timetable) }) {
            null,
            LocalEngine.Answer.Later,
            LocalEngine.Answer.PathsLater,
            LocalEngine.Answer.PathsHeld,
            LocalEngine.Answer.None -> Event("miss")
            LocalEngine.Answer.Servers -> Event("unavailable")
            is LocalEngine.Answer.Refused -> Event("refused", error = KanteException(said.code, said.said))
            is LocalEngine.Answer.Done ->
                try {
                    val value = withContext(Dispatchers.Default) { read(said.buffer) }
                    Event(if (said.isLive) "live" else "timetable", Answered(value, !said.isLive))
                } catch (_: IOException) {
                    Event("unavailable")
                } finally {
                    said.close()
                }
        }

    private fun note(alone: Boolean) {
        val began = synchronized(this) { (alone && !saidAlone).also { saidAlone = alone } }
        if (began) tellAlone.trySend(Unit)
    }
}
