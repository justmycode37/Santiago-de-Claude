package app.omniroute.santiago.kante

import com.google.protobuf.MessageLite
import java.io.File
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CopyOnWriteArrayList
import kante.v1.PlanRequest
import kante.v1.ReverseRequest
import kante.v1.TripRequest
import kante.v1.VehiclesRequest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asExecutor
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.OkHttpClient

/**
 * An engine that answers a plan with [respond], or every question with what [localClient] gave it. [vehicles], [trips]
 * and [reverse] go before both.
 */
internal class PlanSession(private val respond: (PlanRequest) -> LocalEngine.Answer) : EngineSession {
    constructor(answer: LocalEngine.Answer) : this({ answer })

    private lateinit var engine: LocalEngine
    var pending: Set<String> = emptySet()
    val held = ConcurrentHashMap<Long, String>()
    var request: ((String, ByteArray) -> MessageLite)? = null
    val remoteCalls = ConcurrentLinkedQueue<String>()

    suspend fun offlineClient(folder: File) =
        KanteClient(
            local = local(folder),
            http =
                OkHttpClient.Builder()
                    .addInterceptor {
                        remoteCalls.add(it.request().url.pathSegments.last())
                        throw IOException("offline")
                    }
                    .build(),
        )

    suspend fun local(folder: File): LocalEngine {
        val local = LocalEngine(LocalEngine.Parts(folder, { _, _, _ -> this }, { _, _, _ -> error("fetch") }))
        engine = local
        local.isInFront(true)
        withTimeout(2_000) { local.state.first { it == LocalEngine.State.Open } }
        return local
    }

    var reverse: ((ReverseRequest) -> LocalEngine.Answer)? = null
    var vehicles: ((VehiclesRequest) -> LocalEngine.Answer)? = null
    var trips: ((TripRequest) -> LocalEngine.Answer)? = null
    val queries = CopyOnWriteArrayList<PlanRequest>()
    val localMethods = ConcurrentLinkedQueue<String>()
    private val tasks = ConcurrentLinkedQueue<EngineTask>()

    override fun front(on: Boolean, now: Long) {
        tasks += EngineTask.Is(LocalEngine.State.Open)
    }

    override fun ask(id: Long, method: String, request: ByteArray, alone: Boolean, now: Long) {
        check(alone)
        localMethods.add(method)
        if (method in pending) {
            held[id] = method
            return
        }
        val plan = if (method == "Plan") PlanRequest.parseFrom(request).also(queries::add) else null
        val own =
            when (method) {
                "Reverse" -> reverse?.let { { it(ReverseRequest.parseFrom(request)) } }
                "Vehicles" -> vehicles?.let { { it(VehiclesRequest.parseFrom(request)) } }
                "GetTrip" -> trips?.let { { it(TripRequest.parseFrom(request)) } }
                else -> null
            }
        val reply = this.request
        if (own == null && reply != null) {
            // A delayed answer must not block the session from receiving a cancellation or a newer query.
            Dispatchers.IO.asExecutor().execute {
                val answer =
                    try {
                        LocalEngine.Answer.Done(reply(method, request).toByteArray(), true)
                    } catch (e: KanteException) {
                        LocalEngine.Answer.Refused(e.code, e.message.orEmpty())
                    } catch (_: IOException) {
                        LocalEngine.Answer.None
                    }
                tasks += EngineTask.Said(id, answer)
                engine.again()
            }
            return
        }
        val answer = own?.invoke() ?: plan?.let(respond) ?: LocalEngine.Answer.None
        tasks += EngineTask.Said(id, answer)
    }

    override fun next(now: Long) = tasks.poll() ?: EngineTask.Wait(-1)

    override fun again(online: Boolean, now: Long) {}

    override fun memoryIsShort(now: Long) {}

    override fun prepare(request: ByteArray, wakes: Boolean, now: Long) = error("prepare")

    override fun cancel(id: Long, now: Long) {
        held.remove(id)
    }

    override fun room(memory: Boolean, storage: Boolean) {}

    override fun got(id: Long, file: EngineFile, came: Long, now: Long) {}

    override fun free() {}
}

/** Questions pass through the real local dispatcher. No server replies are simulated. */
internal fun localClient(
    session: PlanSession = PlanSession(LocalEngine.Answer.None),
    answer: (String, ByteArray) -> MessageLite,
): KanteClient {
    session.request = answer
    return runBlocking {
        session.offlineClient(File(System.getProperty("java.io.tmpdir"), "unused-${java.util.UUID.randomUUID()}"))
    }
}
