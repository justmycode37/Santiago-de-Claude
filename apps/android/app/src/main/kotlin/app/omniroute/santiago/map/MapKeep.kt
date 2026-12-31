package app.omniroute.santiago.map

import android.content.Context
import android.net.ConnectivityManager
import android.os.SystemClock
import app.omniroute.santiago.kante.EngineFiles
import app.omniroute.santiago.kante.MapFilesWire
import app.omniroute.santiago.kante.MapFilesWire.Shelf
import app.omniroute.santiago.tracking.RideStep
import app.omniroute.santiago.tracking.Step
import app.omniroute.santiago.tracking.TripModel
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Keeps the map round where they are and along the journey they follow on the phone ([MapFiles]), for tunnels,
 * mountains and abroad: Rust says which files these are, and when a place is worth it. Of the main thread.
 */
internal class MapKeep(
    private val files: MapFiles,
    /** Data Saver, or no network at all. */
    private val isDear: () -> Boolean,
    private val scope: CoroutineScope = MainScope(),
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val seconds: () -> Double = { SystemClock.elapsedRealtime() / 1e3 },
) {
    private val policy by lazy { MapFilesWire.policy(MapFilesWire.Access(located = true)) }
    private var stay: MapFilesWire.Stay? = null
    /** What is kept, or on its way: one place and one journey, the next takes the place of the last. */
    private var place: String? = null
    private var journey: List<MapFilesWire.Wanted>? = null
    private val work = HashMap<Shelf, Job>()

    /** @param isKept false: there is no map of ours there */
    fun place(lat: Double, lon: Double, speed: Float?, isKept: Boolean) {
        if (!isKept) return
        val here =
            MapFilesWire.Place(
                at = MapFilesWire.Point(lat, lon),
                key = place,
                now = seconds(),
                speed = speed?.toDouble(),
                stay = stay,
            )
        val round = MapFilesWire.place(here) ?: return
        stay = round.stay
        place = round.key
        round.files?.let { keep(it, Shelf.PLACE, policy?.placeAfterS ?: 0.0) { place = null } }
    }

    fun journey(trip: TripModel) {
        val (rides, walks) = trip.steps.partition { it is RideStep }
        fun ways(steps: List<Step>) = steps.map { s -> s.line.map { MapFilesWire.Point(it.lat, it.lon) } }
        val lines = ways(rides)
        keep(
            MapFilesWire.Journey(
                lines,
                lines.flatMap { listOfNotNull(it.firstOrNull(), it.lastOrNull()) },
                ways(walks),
            ),
        )
    }

    private fun keep(parts: MapFilesWire.Journey) {
        val wanted = MapFilesWire.journey(parts)
        if (wanted.isNullOrEmpty() || wanted == journey) return
        journey = wanted
        keep(wanted, Shelf.JOURNEY, policy?.journeyAfterS ?: 0.0) { journey = null }
    }

    /** @param failed it is tried again when it is asked for again */
    private fun keep(wanted: List<MapFilesWire.Wanted>, shelf: Shelf, after: Double, failed: () -> Unit) {
        work[shelf]?.cancel()
        work[shelf] = scope.launch {
            delay((after * 1000).toLong()) // (after what is seen)
            val isDone = withContext(io) { !isDear() && files.keep(wanted, shelf) { isActive && !isDear() } }
            if (!isDone) failed()
        }
    }

    /** The app may not know where they are any more: what tells of it goes, and what is on its way does not come. */
    fun forgetPlace() {
        work.remove(Shelf.PLACE)?.cancel()
        stay = null
        place = null
        files.forget()
    }

    companion object {
        @Volatile private var instance: MapKeep? = null

        fun of(context: Context): MapKeep =
            instance
                ?: synchronized(this) {
                    instance
                        ?: context.applicationContext.let { app ->
                            MapKeep(MapFiles.of(app), { isDear(app) }).also { instance = it }
                        }
                }

        private fun isDear(app: Context): Boolean =
            app.getSystemService(ConnectivityManager::class.java)?.activeNetwork == null || EngineFiles.savesData(app)
    }
}
