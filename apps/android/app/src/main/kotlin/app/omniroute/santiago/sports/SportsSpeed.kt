package app.omniroute.santiago.sports

import android.content.Context
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * Your measured speed for one sport (SpeedTracking.kt): switched on by you, fed the device's fixes by the app, kept on
 * the device. One per sport for the whole app, so it measures whether the sports sheet is open or not; the sheet offers
 * its speed as "Mine" once enough is measured. Fixes are matched against the app's own area files only: nothing is sent
 * anywhere.
 */
@Stable
class SportsSpeed
internal constructor(
    val sport: Sport,
    private val repo: SportsRepository,
    private val store: SportsStore,
    private val now: () -> Long = System::currentTimeMillis,
) {
    @set:JvmName("updateTrackingFlag")
    var tracking by mutableStateOf(store.tracking(sport))
        private set

    var history by mutableStateOf(SpeedTrack.fromJson(sport, store.history(sport)))
        private set

    private val tracker = StretchTracker(sport)
    private val lock = Mutex()
    private var unsaved = false
    private var savedAt = 0L

    /** The speed measured (ski: on an easy run; bike: on the flat), km/h, or null before enough is measured. */
    val kmh: Double?
        get() = if (sport == Sport.SKI) SpeedTrack.skiKmh(history) else SpeedTrack.bikeKmh(history)

    /**
     * The bike's climbing rate measured, m/h (null: not enough climbing measured; the speed's usual ratio is then
     * used).
     */
    val climb: Double?
        get() = kmh?.let { if (sport == Sport.BIKE) SpeedTrack.bikeClimb(history, it) else null }

    fun setTracking(on: Boolean) {
        tracking = on
        store.setTracking(sport, on)
        if (!on) save(force = true)
    }

    /** Deletes what was measured (and "Mine" as the speed picked). */
    fun delete() {
        history = emptyMap()
        unsaved = false
        store.setHistory(sport, null)
        store.setUseMine(sport, false)
    }

    /** The sums of the last day measured, and of all days, by kind (bike: "down2", "flat0", "up1"). */
    fun lastDay(): Pair<String, Map<String, Tally>>? =
        history.keys.maxOrNull()?.let { it to SpeedTrack.tally(history, listOf(it)) }

    fun all(): Map<String, Tally> = SpeedTrack.tally(history)

    /**
     * A fix from the device. Ignored unless tracking is on; matched against the area there (the app's files; loaded if
     * need be). Call it from a coroutine with every fix while the app has location; mocked and coarse fixes are left
     * out.
     */
    suspend fun take(fix: SportsFix) {
        if (!tracking) return
        lock.withLock {
            val list = repo.index(sport) ?: return
            val holding = areasHolding(list, fix.at, SpeedTrack.snapM(sport))
            if (holding.isEmpty()) return
            val loaded = repo.loaded(sport)
            val info = areasAt(holding, loaded, fix.lon, fix.lat, SpeedTrack.snapM(sport)).firstOrNull() ?: return
            val area = loaded[info.id] ?: repo.area(sport, info.id) ?: return
            // (a fix against every run of a large area: off the main thread)
            val x = withContext(Dispatchers.Default) { tracker.take(area, fix) } ?: return
            history = SpeedTrack.add(history, SportsTrips.swissDay(fix.t), x)
            unsaved = true
            save()
        }
    }

    /** Written at most every 30 s, not at every fix. */
    fun save(force: Boolean = false) {
        if (!unsaved) return
        val t = now()
        if (!force && t - savedAt < 30_000) return
        store.setHistory(sport, SpeedTrack.toJson(history))
        unsaved = false
        savedAt = t
    }

    companion object {
        private val shared = HashMap<Sport, SportsSpeed>()

        fun flush() = synchronized(shared) { shared.values.forEach { it.save(force = true) } }

        fun refresh() =
            synchronized(shared) {
                for (meter in shared.values) {
                    meter.tracking = meter.store.tracking(meter.sport)
                    if (!meter.unsaved)
                        meter.history = SpeedTrack.fromJson(meter.sport, meter.store.history(meter.sport))
                }
            }

        fun of(context: Context, sport: Sport): SportsSpeed =
            synchronized(shared) {
                shared.getOrPut(sport) { SportsSpeed(sport, SportsRepository.of(context), SportsStore.of(context)) }
            }
    }
}
