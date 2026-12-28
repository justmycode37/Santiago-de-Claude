package app.omniroute.santiago.kante

import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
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
 * Who answers a question where the engine also runs in the app: the app first, the server beside it when that takes
 * long, and each of them where the other cannot. The same as apps/ios/Santiago/Kante/EngineSides.swift.
 */
internal class EngineSides(
    val local: LocalEngine,
    /** Who answered what, and how fast: to look at a phone. */
    private val log: ((String) -> Unit)? = null,
    private val clockMs: () -> Long = EngineClock::elapsedMs,
) {
    private var downAt = Long.MIN_VALUE / 2
    private var slow = 0
    private var restsTill = Long.MIN_VALUE / 2
    private var saidAlone = false

    private val tellAlone = Channel<Unit>(Channel.CONFLATED)

    /** The app answers without the server from now on. */
    val aloneBegan: Flow<Unit> = tellAlone.receiveAsFlow()

    private val isDown
        get() = synchronized(this) { clockMs() - downAt < DOWN_MS }

    private val rests
        get() = synchronized(this) { clockMs() < restsTill }

    /** The last answer was made in the app without the server: by the timetable, without delays. */
    val isAlone
        get() = local.isReady && synchronized(this) { saidAlone }

    /** The phone is online again. */
    fun wake() {
        synchronized(this) { downAt = Long.MIN_VALUE / 2 }
        local.again(atOnce = true)
    }

    fun prepare(request: ByteArray, wakes: Boolean) {
        if (local.isReady && !rests) local.prepare(request, wakes)
    }

    /**
     * [isServers]: better on the server while it answers (it knows more words, and a trip through several places takes
     * many searches). [isLiveOnly]: by the timetable alone is no answer. [read]: the answer out of the message the app
     * has made. [there]: asks the server.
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
        if (log == null) return answered(method, request, isServers, vias, isLiveOnly, read, there)
        val start = clockMs()
        var by = "nobody"
        try {
            val said =
                answered(
                    method,
                    request,
                    isServers,
                    vias,
                    isLiveOnly,
                    read = { data -> read(data).also { by = "app" } },
                    there = { there().also { by = "server" } },
                )
            if (said.isTimetable) by += " by the timetable"
            return said
        } finally {
            log.invoke("$method: $by, ${clockMs() - start} ms")
        }
    }

    private suspend fun <T> answered(
        method: String,
        request: ByteArray,
        isServers: Boolean,
        vias: Int,
        isLiveOnly: Boolean,
        read: (ByteArray) -> T,
        there: suspend () -> T,
    ): Answered<T> {
        val wait = WAITS[method] ?: return Answered(there(), false)
        if (!local.isReady) {
            local.again()
            return Answered(there(), false)
        }
        // (a trip through several places takes the server long, too)
        val serverMs = if (method == "Plan" && vias > 0) (if (vias == 1) 12_000L else 22_000L) else wait.serverMs
        if (isDown) {
            if (!isLiveOnly) {
                val said = here(method, request, read, alone = true, withinMs = wait.hereMs + serverMs)
                if (said is Here.Said) return said.answer
            }
            return Answered(there().also { isThere() }, false)
        }
        return coroutineScope {
            try {
                Race(this, method, request, isServers, isLiveOnly, wait.soonMs, serverMs, read, there).run()
            } finally {
                coroutineContext.cancelChildren()
            }
        }
    }

    private inner class Race<T>(
        private val scope: CoroutineScope,
        private val method: String,
        private val request: ByteArray,
        private val isServers: Boolean,
        private val isLiveOnly: Boolean,
        private val soonMs: Long,
        private val serverMs: Long,
        private val read: (ByteArray) -> T,
        private val there: suspend () -> T,
    ) {
        /** Whatever happens is told here, one after the other. */
        private val said = Channel<Event<T>>(Channel.UNLIMITED)
        private val asksHere = !isServers && !rests
        private var isAsked = false
        private var isAtWork = false

        /** When the app's engine came to this question (it may have had others before). */
        @Volatile private var begunMs: Long? = null

        private fun after(ms: Long, what: Event<T>): Job = scope.launch {
            delay(ms)
            said.trySend(what)
        }

        private fun askServer() {
            isAsked = true
            scope.launch {
                said.trySend(
                    try {
                        Event.There(there())
                    } catch (e: IOException) {
                        Event.NotThere(e)
                    },
                )
            }
            after(serverMs, Event.TooLate)
        }

        private fun askHere() {
            isAtWork = true
            // (as long as the server beside it has, and a little more)
            scope.launch {
                said.trySend(
                    try {
                        Event.OfHere(
                            here(method, request, read, false, soonMs + serverMs + 1_000) { begunMs = clockMs() },
                        )
                    } catch (e: KanteException) {
                        Event.RefusedHere(e)
                    },
                )
            }
        }

        suspend fun run(): Answered<T> {
            // (the app has no live data, but can answer by the timetable)
            var isSpare = false
            var isOnlyServers = false
            var isLate = false
            var failure: IOException? = null
            if (asksHere) askHere() else askServer()
            // (a search is not waited for as long as the server may take)
            if (asksHere || method == "Search" && !rests) after(soonMs, Event.Late)
            for (event in said) {
                when (event) {
                    is Event.OfHere -> {
                        if (event.here is Here.Said) {
                            fast()
                            return event.here.answer
                        }
                        isAtWork = false
                        if (event.here is Here.NoLive) isSpare = true
                        if (event.here is Here.Servers) isOnlyServers = true
                        if (!isAsked) askServer()
                    }
                    is Event.RefusedHere -> {
                        fast()
                        throw event.why
                    }
                    Event.Late -> if (!isAsked) askServer() else if (isServers && failure == null) askHere()
                    is Event.There -> {
                        isThere()
                        if (isAtWork && asksHere) tookLong()
                        return Answered(event.answer, false)
                    }
                    is Event.NotThere -> if (failure == null) failure = event.why
                    Event.TooLate -> isLate = true
                }
                // (that the server says no is not the end while the app may still answer)
                if (isAtWork) continue
                // While the app can answer instead, the server is not waited for as long.
                val isInstead = !isOnlyServers && !isLiveOnly && (isSpare || !asksHere)
                val why =
                    failure
                        ?: if (isLate && isInstead) KanteException(4, "The journey request timed out.") else continue
                if ((why as? KanteException)?.refused == true) throw why
                synchronized(this@EngineSides) { downAt = clockMs() }
                scope.coroutineContext.cancelChildren()
                // (asked again it would say the same)
                if (isOnlyServers || isLiveOnly) throw why
                val alone = here(method, request, read, alone = true, withinMs = 60_000)
                if (alone is Here.Said) return alone.answer
                throw why
            }
            throw CancellationException()
        }

        private fun fast() = synchronized(this@EngineSides) { slow = 0 }

        /** (that it had to wait for other questions does not make the phone slow) */
        private fun tookLong() =
            synchronized(this@EngineSides) {
                val begun = begunMs ?: return@synchronized
                if (clockMs() - begun < soonMs) return@synchronized
                if (++slow >= TOO_SLOW) {
                    slow = 0
                    restsTill = clockMs() + REST_MS
                }
            }
    }

    private sealed interface Event<out T> {
        class OfHere<T>(val here: Here<T>) : Event<T>

        class RefusedHere(val why: KanteException) : Event<Nothing>

        class There<T>(val answer: T) : Event<T>

        class NotThere(val why: IOException) : Event<Nothing>

        data object Late : Event<Nothing>

        data object TooLate : Event<Nothing>
    }

    /** What the app says to a question. */
    private sealed interface Here<out T> {
        class Said<T>(val answer: Answered<T>) : Here<T>

        data object None : Here<Nothing>

        data object NoLive : Here<Nothing>

        data object Servers : Here<Nothing>
    }

    private fun isThere() =
        synchronized(this) {
            downAt = Long.MIN_VALUE / 2
            saidAlone = false
        }

    private suspend fun <T> here(
        method: String,
        request: ByteArray,
        read: (ByteArray) -> T,
        alone: Boolean,
        withinMs: Long,
        began: () -> Unit = {},
    ): Here<T> =
        // (nobody waits for it any more after that: it does not go on either)
        when (val said = withTimeoutOrNull(withinMs) { local.ask(method, request, alone, began) }) {
            null,
            LocalEngine.Answer.None -> Here.None
            LocalEngine.Answer.NoLive -> Here.NoLive
            LocalEngine.Answer.Servers -> Here.Servers
            is LocalEngine.Answer.Refused ->
                // (a ride or a stop that came with the server's newest live data, perhaps)
                if (said.code == NOT_FOUND && !alone) Here.None else throw KanteException(said.code, said.said)
            is LocalEngine.Answer.Done ->
                try {
                    Here.Said(Answered(read(said.data), !said.isLive)).also { note(alone = !said.isLive) }
                } catch (_: IOException) {
                    Here.None
                }
        }

    private fun note(alone: Boolean) {
        val began = synchronized(this) { (alone && !saidAlone).also { saidAlone = alone } }
        if (began) tellAlone.trySend(Unit)
    }

    /**
     * How long the app on its own, and the server while the app could answer instead, are waited for. [soonMs]: after
     * this the server is asked as well, and the first answer counts.
     */
    private class Wait(val hereMs: Long, val serverMs: Long, val soonMs: Long = 500)

    companion object {
        internal const val DOWN_MS = 30_000L
        internal const val TOO_SLOW = 3
        internal const val REST_MS = 5 * 60_000L
        private const val NOT_FOUND = 5
        private val other = Wait(3_500, 3_500)
        private val WAITS =
            mapOf(
                "Plan" to Wait(6_000, 7_000, soonMs = 900),
                "PlanWalk" to other,
                "Reach" to other,
                "Departures" to other,
                "GetTrip" to other,
                "Reverse" to Wait(1_400, 1_200, soonMs = 300),
                "Search" to Wait(0, 1_800, soonMs = 700),
            )
    }
}
