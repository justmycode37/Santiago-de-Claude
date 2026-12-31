package app.omniroute.santiago.map

import android.content.Context
import android.net.ConnectivityManager
import android.os.SystemClock
import app.omniroute.santiago.kante.EngineFiles
import app.omniroute.santiago.kante.MapFilesWire
import app.omniroute.santiago.kante.MapFilesWire.Shelf
import app.omniroute.santiago.live.unrestrictedNetwork
import app.omniroute.santiago.tracking.RideStep
import app.omniroute.santiago.tracking.Step
import app.omniroute.santiago.tracking.TripModel
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Keeps the map round where they are and along the journey they follow on the phone ([MapFiles]), for tunnels,
 * mountains and abroad. What that is, when a place is worth it, when it is tried again and what is given up is decided
 * in Rust (`Ahead` and `Step` in engine/rust/crates/rules/src/map_files.rs). Here it waits, loads and cancels as it is
 * told. Of the main thread.
 */
internal class MapKeep(
    private val files: MapFiles,
    /** Data Saver, or no network at all. */
    private val isDear: () -> Boolean,
    /** Whether there is a network that may be used, now and whenever that changes. */
    private val online: Flow<Boolean>,
    private val scope: CoroutineScope = MainScope(),
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val seconds: () -> Double = { SystemClock.elapsedRealtime() / 1e3 },
) {
    /** Rust's own, from one question to the next. */
    private var ahead: MapFilesWire.Ahead? = null
    private val wanted = HashMap<Shelf, List<MapFilesWire.Wanted>>()
    private val work = HashMap<Shelf, Job>()
    private var listening: Job? = null

    /** @param isKept false: there is no map of ours there */
    fun place(lat: Double, lon: Double, speed: Float?, isKept: Boolean) {
        if (!isKept) return
        val at = MapFilesWire.Point(lat, lon)
        take(MapFilesWire.place(MapFilesWire.Place(ahead, at, now = seconds(), speed = speed?.toDouble())))
    }

    /** The trip they follow, when its ways are others. Null: they follow none. */
    fun journey(trip: TripModel?) {
        val (rides, walks) = trip?.steps.orEmpty().partition { it is RideStep }
        fun ways(steps: List<Step>) = steps.map { s -> s.line.map { MapFilesWire.Point(it.lat, it.lon) } }
        val lines = ways(rides)
        val stops = lines.flatMap { listOfNotNull(it.firstOrNull(), it.lastOrNull()) }
        take(MapFilesWire.journey(MapFilesWire.Journey(ahead, lines, stops, ways(walks))))
    }

    /** The app may not know where they are any more: what tells of it goes, and what is on its way does not come. */
    fun forgetPlace() {
        take(MapFilesWire.forget(MapFilesWire.Before(ahead)))
        files.forget()
    }

    private fun take(step: MapFilesWire.Step?) {
        ahead = (step ?: return).ahead
        step.cancel.forEach { work.remove(it)?.cancel() }
        step.start.forEach(::begin)
    }

    private fun begin(start: MapFilesWire.Start) {
        val shelf = start.shelf
        start.files?.let { wanted[shelf] = it }
        val files = wanted[shelf] ?: return
        listen()
        work[shelf]?.cancel()
        work[shelf] = scope.launch {
            delay((start.afterS * 1000).toLong()) // (after what is seen)
            val outcome = withContext(io) { this@MapKeep.files.keep(files, shelf, isDear) { isActive } }
            take(MapFilesWire.ended(MapFilesWire.Ended(ahead, outcome, shelf, start.turn)))
        }
    }

    private fun listen() {
        if (listening != null) return
        listening = scope.launch { online.collect { if (it) take(MapFilesWire.online(MapFilesWire.Before(ahead))) } }
    }

    companion object {
        @Volatile private var instance: MapKeep? = null

        fun of(context: Context): MapKeep =
            instance
                ?: synchronized(this) {
                    instance
                        ?: context.applicationContext.let { app ->
                            MapKeep(MapFiles.of(app), { isDear(app) }, unrestrictedNetwork(app)).also { instance = it }
                        }
                }

        /** Offline, or Data Saver is on. */
        fun isDear(app: Context): Boolean =
            app.getSystemService(ConnectivityManager::class.java)?.activeNetwork == null || EngineFiles.savesData(app)
    }
}
