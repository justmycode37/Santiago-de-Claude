package app.omniroute.santiago.live

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.compose.runtime.snapshotFlow
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.EngineSides
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.kante.asRef
import app.omniroute.santiago.storage.metres
import app.omniroute.santiago.system.Fix
import kante.v1.Coord
import kante.v1.PlaceRef
import kante.v1.PlanRequest
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch

/**
 * What the engine in the app gets ready for while the app is on the screen: a trip from where you are, or to the first
 * place a search finds. Also says when it answers without the server.
 */
internal class EngineReady(private val model: Planner, private val sides: EngineSides) {
    private val client = model.client
    private var last: Coord? = null

    /** Which opening of the engine was seen last (the screen may be turned, or left for a moment). */
    private var seen = 0
    private var isOffline = false

    suspend fun run(activity: ComponentActivity) =
        activity.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            launch {
                sides.aloneBegan.collect {
                    model.tell("No connection to the server: times by the timetable, without delays")
                }
            }
            launch { wakeWhenOnline(activity.applicationContext) }
            launch {
                sides.local.opened.collectLatest { times ->
                    if (times == 0) return@collectLatest
                    if (times != seen) {
                        seen = times
                        last = null
                        launch { client.localOpened() }
                    }
                    snapshotFlow { model.fix }.collect { if (it != null) isNear(it) }
                }
            }
            launch {
                snapshotFlow { model.searchReply?.items?.firstOrNull()?.takeIf { model.category == null } }
                    .distinctUntilChanged()
                    .collectLatest { found ->
                        if (found == null || !found.hasPos()) return@collectLatest
                        delay(TYPED_MS)
                        client.prepare(
                            PlanRequest.newBuilder().setTo(found.asRef()).setOptions(options()).build(),
                            wakes = true,
                        )
                    }
            }
        }

    private fun options() = model.settings.prefs.options()

    private suspend fun wakeWhenOnline(context: Context) {
        networkAvailability(context).collect { online ->
            if (online && isOffline) sides.wake()
            isOffline = !online
        }
    }

    /** (on a ride the surroundings are others every minute; while it sleeps it does not get ready for them) */
    private fun isNear(here: Fix) {
        if ((here.speed ?: 0f) >= ON_FOOT_MPS || !model.ready) return
        if (sides.local.state.value != LocalEngine.State.Open) return
        if (last?.let { metres(it, here.point) <= MOVED_M } == true) return
        last = here.point
        val from = PlaceRef.newBuilder().setPos(here.point)
        client.prepare(PlanRequest.newBuilder().setFrom(from).setOptions(options()).build(), wakes = false)
    }

    private companion object {
        const val TYPED_MS = 600L
        const val MOVED_M = 300.0
        const val ON_FOOT_MPS = 3f
    }
}
