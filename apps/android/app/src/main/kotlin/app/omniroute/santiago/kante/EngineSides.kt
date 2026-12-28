package app.omniroute.santiago.kante

import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/** [isTimetable]: by the timetable alone, without live data. */
internal class Answered<T>(val value: T, val isTimetable: Boolean)

/**
 * Who answers a question where the engine also runs in the app: the app and the server are asked at the same time, and
 * the first good answer counts. The same as apps/web/src/engine-rpc.ts and apps/ios/Santiago/Kante/EngineSides.swift.
 */
internal class EngineSides(
    val local: LocalEngine,
    /** Who answered what, and how fast: to look at a phone. */
    private val log: ((String) -> Unit)? = null,
    private val clockMs: () -> Long = EngineClock::elapsedMs,
) {
    private var downAt = Long.MIN_VALUE / 2
    private var saidAlone = false

    private val tellAlone = Channel<Unit>(Channel.CONFLATED)

    /** The app answers without the server from now on. */
    val aloneBegan: Flow<Unit> = tellAlone.receiveAsFlow()

    private val isDown
        get() = synchronized(this) { clockMs() - downAt < DOWN_MS }

    /** The last answer was made in the app without the server: by the timetable, without delays. */
    val isAlone
        get() = local.isReady && synchronized(this) { saidAlone }

    /** The phone is online again. */
    fun wake() {
        isThere()
        local.again(atOnce = true)
    }

    fun prepare(request: ByteArray, wakes: Boolean) {
        if (local.isReady) local.prepare(request, wakes)
    }

    /**
     * [isServers]: the app is not asked while the server answers (it knows more words, and a trip through several
     * places takes many searches). [isLiveOnly]: by the timetable alone is no answer. [read]: the answer out of the
     * message the app has made. [there]: asks the server.
     */
    suspend fun <T> answer(
        method: String,
        request: ByteArray,
        isServers: Boolean,
        vias: Int = 0,
        isLiveOnly: Boolean = false,
        read: (ByteArray) -> T,
        there: suspend () -> T,
    ): Answered<T> {
        // (one that was only late may be quick again: what is asked of it alone tells)
        val lateMs = lateMs(method, vias) ?: return Answered(there(), false).also { isThere() }
        if (!local.isReady) local.again()
        val start = clockMs()
        var by = "nobody"
        try {
            return coroutineScope {
                val events = Channel<Event<T>>(Channel.UNLIMITED)
                var isAsked = false
                var isLate = false
                var isAtWork = false
                var hasSaidAll = isLiveOnly
                var failure: IOException? = null
                var refusal: KanteException? = null

                fun askServer() {
                    isAsked = true
                    launch {
                        events.trySend(
                            try {
                                Event.There(there())
                            } catch (e: IOException) {
                                Event.NotThere(e)
                            },
                        )
                    }
                }

                fun askApp(alone: Boolean) {
                    isAtWork = true
                    // (with live data a little longer than the server has)
                    val withinMs = if (alone) 60_000 else lateMs + 1_000
                    launch { events.trySend(here(method, request, alone, withinMs, read)) }
                }

                try {
                    val isSecond = local.isReady && isDown && !isLiveOnly
                    launch {
                        delay(if (isSecond) lateMs / 2 else lateMs)
                        events.trySend(Event.Late)
                    }
                    if (!isSecond) askServer()
                    if (isSecond || local.isReady && !isServers) askApp(alone = isSecond)
                    for (event in events) {
                        when (event) {
                            is Event.Here -> {
                                by = if (event.answer.isTimetable) "app by the timetable" else "app"
                                // (a search has no delays: a server that is only slow with it is there)
                                note(alone = event.answer.isTimetable && (method != "Search" || isDown))
                                return@coroutineScope event.answer
                            }
                            is Event.There -> {
                                by = "server"
                                isThere()
                                note(alone = false)
                                return@coroutineScope Answered(event.answer, false)
                            }
                            is Event.NotHere -> {
                                isAtWork = false
                                hasSaidAll = hasSaidAll || event.isAll
                                refusal = event.refusal ?: refusal
                            }
                            is Event.NotThere -> {
                                failure = event.why
                                if (!event.why.saysNo && !event.why.isBusy) isAway()
                            }
                            Event.Late -> isLate = true
                        }
                        if (!isAsked && (isLate || !isAtWork)) {
                            askServer()
                            continue
                        }
                        if (isAtWork) continue
                        val why = failure
                        if (why?.saysNo == true) throw why
                        if (why == null && !isLate) continue
                        // The server is away or late: the app answers by the timetable, beside it.
                        if (local.isReady && !hasSaidAll) {
                            if (!isServers && why?.isBusy != true) isAway()
                            askApp(alone = true)
                        } else if (why != null) {
                            throw refusal ?: why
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

    private sealed interface Event<out T> {
        class Here<T>(val answer: Answered<T>) : Event<T>

        /** [isAll]: nor will it have one when it is asked again. */
        class NotHere(val isAll: Boolean, val refusal: KanteException? = null) : Event<Nothing>

        class There<T>(val answer: T) : Event<T>

        class NotThere(val why: IOException) : Event<Nothing>

        data object Late : Event<Nothing>
    }

    private suspend fun <T> here(
        method: String,
        request: ByteArray,
        alone: Boolean,
        withinMs: Long,
        read: (ByteArray) -> T,
    ): Event<T> =
        when (val said = withTimeoutOrNull(withinMs) { local.ask(method, request, alone) }) {
            null,
            LocalEngine.Answer.None -> Event.NotHere(isAll = alone)
            LocalEngine.Answer.Servers -> Event.NotHere(isAll = true)
            is LocalEngine.Answer.Refused -> Event.NotHere(isAll = true, KanteException(said.code, said.said))
            is LocalEngine.Answer.Done ->
                try {
                    Event.Here(Answered(read(said.data), !said.isLive))
                } catch (_: IOException) {
                    Event.NotHere(isAll = true)
                }
        }

    private val IOException.saysNo
        get() = (this as? KanteException)?.refused == true

    /**
     * The server is there, but has been asked too much: this question the app answers, the next one it is asked again.
     */
    private val IOException.isBusy
        get() = (this as? KanteException)?.code == 8

    private fun isThere() = synchronized(this) { downAt = Long.MIN_VALUE / 2 }

    private fun isAway() = synchronized(this) { downAt = clockMs() }

    private fun note(alone: Boolean) {
        val began = synchronized(this) { (alone && !saidAlone).also { saidAlone = alone } }
        if (began) tellAlone.trySend(Unit)
    }

    companion object {
        /** So long the app is asked first when the server was away or late. */
        internal const val DOWN_MS = 30_000L

        /**
         * After this a server that has not answered yet is late: the app may answer by the timetable. Null: what only
         * the server does.
         */
        private fun lateMs(method: String, vias: Int): Long? =
            when (method) {
                // (a trip through several places takes long)
                "Plan" -> if (vias == 0) 7_000 else if (vias == 1) 12_000 else 22_000
                "PlanWalk",
                "Reach",
                "Departures",
                "GetTrip",
                "Refresh" -> 3_500
                "Reverse" -> 1_200
                // (somebody is typing)
                "Search" -> 700
                else -> null
            }
    }
}
