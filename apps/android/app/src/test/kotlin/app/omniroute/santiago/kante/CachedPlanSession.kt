package app.omniroute.santiago.kante

import java.io.File
import java.io.IOException
import java.util.concurrent.ConcurrentLinkedQueue
import kante.v1.PlanRequest
import kante.v1.ReverseRequest
import kante.v1.VehiclesRequest
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeout
import okhttp3.OkHttpClient

internal class CachedPlanSession(private val respond: (PlanRequest) -> LocalEngine.Answer) : EngineSession {
    constructor(answer: LocalEngine.Answer) : this({ answer })

    val remoteCalls = ConcurrentLinkedQueue<String>()

    suspend fun offlineClient(folder: File) =
        KanteClient(
            sides = sides(folder),
            http =
                OkHttpClient.Builder()
                    .addInterceptor {
                        remoteCalls.add(it.request().url.pathSegments.last())
                        throw IOException("offline")
                    }
                    .build(),
        )

    suspend fun sides(folder: File): EngineSides {
        val local = LocalEngine(LocalEngine.Parts(folder, { _, _, _ -> this }, { _, _, _ -> error("fetch") }))
        local.isInFront(true)
        withTimeout(2_000) { local.state.first { it == LocalEngine.State.Open } }
        return EngineSides(local)
    }

    var reverse: ((ReverseRequest) -> LocalEngine.Answer)? = null
    var vehicles: ((VehiclesRequest) -> LocalEngine.Answer)? = null
    val queries = mutableListOf<PlanRequest>()
    private val tasks = ArrayDeque<EngineTask>()

    override fun front(on: Boolean, now: Long) {
        tasks += EngineTask.Is(LocalEngine.State.Open)
    }

    override fun ask(id: Long, method: String, request: ByteArray, alone: Boolean, now: Long) {
        val answer =
            if (method == "CachedPlan" && alone) {
                val query = PlanRequest.parseFrom(request)
                queries += query
                respond(query)
            } else if (method == "CachedReverse" && alone)
                reverse?.invoke(ReverseRequest.parseFrom(request)) ?: LocalEngine.Answer.None
            else if (method == "CachedVehicles" && alone)
                vehicles?.invoke(VehiclesRequest.parseFrom(request)) ?: LocalEngine.Answer.None
            else LocalEngine.Answer.None
        tasks += EngineTask.Said(id, answer)
    }

    override fun next(now: Long) = tasks.removeFirstOrNull() ?: EngineTask.Wait(-1)

    override fun again(online: Boolean, now: Long) {}

    override fun memoryIsShort(now: Long) {}

    override fun prepare(request: ByteArray, wakes: Boolean, now: Long) = error("prepare")

    override fun cancel(id: Long, now: Long) {}

    override fun room(memory: Boolean, storage: Boolean) {}

    override fun got(id: Long, file: EngineFile, came: Long, now: Long) {}

    override fun free() {}
}
