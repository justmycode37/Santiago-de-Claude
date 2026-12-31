package app.omniroute.santiago.kante

import com.google.protobuf.MessageLite
import java.io.File
import java.io.IOException
import java.util.concurrent.ConcurrentLinkedQueue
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

internal class CachedPlanSession(private val respond: (PlanRequest) -> LocalEngine.Answer) : EngineSession {
    constructor(answer: LocalEngine.Answer) : this({ answer })

    private lateinit var engine: LocalEngine
    var pending: Set<String> = emptySet()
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
    val queries = mutableListOf<PlanRequest>()
    val localMethods = ConcurrentLinkedQueue<String>()
    private val tasks = ConcurrentLinkedQueue<EngineTask>()

    override fun front(on: Boolean, now: Long) {
        tasks += EngineTask.Is(LocalEngine.State.Open)
    }

    override fun ask(id: Long, method: String, request: ByteArray, alone: Boolean, now: Long) {
        check(alone)
        localMethods.add(method)
        if (method in pending) return
        val answerPublic = this.request
        if (!method.startsWith("Cached") && answerPublic != null) {
            // A delayed answer must not block the session from receiving a cancellation or a newer query.
            Dispatchers.IO.asExecutor().execute {
                val answer =
                    try {
                        LocalEngine.Answer.Done(answerPublic(method, request).toByteArray(), true)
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
        val answer =
            if (method == "CachedPlan") {
                val query = PlanRequest.parseFrom(request)
                queries += query
                respond(query)
            } else if (method == "CachedReverse")
                reverse?.invoke(ReverseRequest.parseFrom(request)) ?: LocalEngine.Answer.None
            else if (method == "CachedVehicles")
                vehicles?.invoke(VehiclesRequest.parseFrom(request)) ?: LocalEngine.Answer.None
            else if (method == "CachedGetTrip") trips?.invoke(TripRequest.parseFrom(request)) ?: LocalEngine.Answer.None
            else LocalEngine.Answer.None
        tasks += EngineTask.Said(id, answer)
    }

    override fun next(now: Long) = tasks.poll() ?: EngineTask.Wait(-1)

    override fun again(online: Boolean, now: Long) {}

    override fun memoryIsShort(now: Long) {}

    override fun prepare(request: ByteArray, wakes: Boolean, now: Long) = error("prepare")

    override fun cancel(id: Long, now: Long) {}

    override fun room(memory: Boolean, storage: Boolean) {}

    override fun got(id: Long, file: EngineFile, came: Long, now: Long) {}

    override fun free() {}
}

/** Public and cache-only questions pass through the real local dispatcher. No server replies are simulated. */
internal fun localClient(
    session: CachedPlanSession = CachedPlanSession(LocalEngine.Answer.None),
    answer: (String, ByteArray) -> MessageLite,
): KanteClient {
    session.request = answer
    return runBlocking {
        session.offlineClient(File(System.getProperty("java.io.tmpdir"), "unused-${java.util.UUID.randomUUID()}"))
    }
}
