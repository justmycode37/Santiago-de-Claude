package app.omniroute.santiago.indoor

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationCatalog
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.StationScript
import app.omniroute.santiago.ui.tr
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.withContext

/**
 * The indoor position of the station that is open, for `StationScreen`: an [IndoorSession] with its lock, what the view
 * may draw ([shown], main thread), and the last sign read. Lives as long as the screen shows this station; nothing of
 * it is saved.
 */
class IndoorStation internal constructor(val session: IndoorSession) {
    internal val lock: Any = session
    private val main = Handler(Looper.getMainLooper())

    /** What the view may draw (null: nothing yet, or not here). */
    var shown by mutableStateOf<IndoorSession.Shown?>(null)
        private set

    /** Something has placed the filter and GPS does not say you are elsewhere: the motion sensors are worth running. */
    var placed by mutableStateOf(false)
        private set

    /** The last sign read, and whether it counted. */
    var lastSign by mutableStateOf<IndoorSession.SignResult?>(null)
        private set

    private fun now() = SystemClock.elapsedRealtime()

    /** Called from any thread after the session changed: publishes to the main thread. */
    internal fun refresh() {
        val (s, p) = synchronized(lock) { Pair(session.shown(), session.filter.initialised && !session.away) }
        main.post {
            shown = s
            placed = p
        }
    }

    /** The phone's fix (as the app knows it), taken at [takenMs] on [SystemClock.elapsedRealtime]; null: now. */
    fun gps(latitude: Double, longitude: Double, accuracy: Double?, takenMs: Long? = null) {
        synchronized(lock) {
            val n = now()
            session.gps(latitude, longitude, accuracy, n, takenMs ?: n)
        }
        refresh()
    }

    /**
     * Sign readings made before this view ([RecentStationSigns], same clock): counted only on fresh, accurate GPS
     * evidence near this station (see [IndoorSession.recentSigns]); call again after each fix, a reading counts once.
     */
    fun recentSigns(signs: List<RecentSign>, departures: List<SignMatch.Departure> = emptyList()) {
        if (signs.isEmpty()) return
        val r = synchronized(lock) { session.recentSigns(signs, now(), departures) }
        r.lastOrNull { !it.repeated && it.match.observations.isNotEmpty() }?.let { lastSign = it }
        refresh()
    }

    fun journeyStart(ref: String) {
        synchronized(lock) { session.journeyStart(ref, now()) }
        refresh()
    }

    /** One sign's text (OCR or typed). */
    fun sign(text: String, departures: List<SignMatch.Departure> = emptyList()): IndoorSession.SignResult? {
        val r = synchronized(lock) { session.sign(text, now(), departures) }
        lastSign = r
        refresh()
        return r
    }

    /** "I am here": on floor [level], maybe at (x, y) in the model's metres. */
    fun here(level: Double, x: Double? = null, y: Double? = null) {
        synchronized(lock) { session.here(level, x, y, now()) }
        refresh()
    }

    internal fun gap(dtMs: Long) {
        synchronized(lock) { session.gap(now(), dtMs) }
        refresh()
    }

    companion object {
        private val propsCache = LinkedHashMap<String, List<IndoorModel.Prop>>()

        /** The model script's `props` (sector signs): `Station3D.Model` does not keep them. Empty when unreadable. */
        internal fun props(context: Context, key: String): List<IndoorModel.Prop> {
            synchronized(propsCache) { propsCache[key] }
                ?.let {
                    return it
                }
            var res = emptyList<IndoorModel.Prop>()
            for (dir in StationCatalog.assetDirs) {
                val text =
                    try {
                        context.assets.open("$dir/$key.js").use { it.readBytes().toString(Charsets.UTF_8) }
                    } catch (_: java.io.IOException) {
                        continue
                    }
                res = runCatching { IndoorModel.propsOf(StationScript.parse(text)) }.getOrDefault(emptyList())
                break
            }
            synchronized(propsCache) {
                propsCache[key] = res
                while (propsCache.size > 3) propsCache.remove(propsCache.keys.first())
            }
            return res
        }
    }
}

/**
 * The indoor position for a loaded station ([model] and its asset [key]; [day] for closures, null: today). The motion
 * sensors run only while this is in the composition, the app is in the foreground, and something has placed you here;
 * they stop on pause and when the screen goes.
 */
@Composable
fun rememberIndoorStation(model: Station3D.Model?, key: String?, day: String?): IndoorStation? {
    val context = LocalContext.current.applicationContext
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val retention = viewModel { IndoorRetention() }
    var station by remember(model, key, day, lifecycle) { mutableStateOf<IndoorStation?>(null) }
    LaunchedEffect(model, key, day, lifecycle, retention) {
        if (model == null || key == null) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            val date = day ?: StationRouter.today()
            var loaded = retention.take(key, date, SystemClock.elapsedRealtime())
            var shown = false
            try {
                // Take ownership before switching back to Main so cancellation cannot leak a filter.
                if (loaded == null)
                    withContext(Dispatchers.Default) {
                        val props = IndoorStation.props(context, key)
                        loaded = IndoorSession(IndoorModel.of(model, date, props))
                    }
                val ready = loaded?.takeIf { it.filter.available } ?: return@repeatOnLifecycle
                station = IndoorStation(ready).also { it.refresh() }
                shown = true
                awaitCancellation()
            } finally {
                station = null
                loaded?.let {
                    if (shown) retention.leave(it, date, SystemClock.elapsedRealtime(), lifecycle)
                    else synchronized(it) { it.close() }
                }
            }
        }
    }
    val s = station
    val placed = s?.placed == true
    DisposableEffect(s, placed, lifecycle) {
        if (s == null || !placed) return@DisposableEffect onDispose {}
        val sensors = IndoorSensors(context, s.session, s.lock) { s.refresh() }
        var pausedAt: Long? = null
        if (lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) sensors.start()
        val obs = LifecycleEventObserver { _, e ->
            when (e) {
                Lifecycle.Event.ON_RESUME -> {
                    pausedAt?.let { s.gap(SystemClock.elapsedRealtime() - it) }
                    pausedAt = null
                    sensors.start()
                }
                Lifecycle.Event.ON_PAUSE -> {
                    sensors.stop()
                    pausedAt = SystemClock.elapsedRealtime()
                }
                else -> {}
            }
        }
        lifecycle.addObserver(obs)
        onDispose {
            lifecycle.removeObserver(obs)
            sensors.stop()
        }
    }
    return s
}

/** The fixed phrases of [SignMatch.describe], translated once per composition. */
private val SIGN_PHRASES =
    listOf(
        "On platform",
        "On one of the platforms",
        "sector",
        "Sign to platforms",
        "Sign to platform",
        "near the way there",
        "Sign to exit",
        "Exit",
        "Passage",
        "Departure board",
        "platform",
        "Shop or service",
        "places",
        "Nothing on this sign matches this station.",
    )

/**
 * A line under the view: where the indoor position puts you (the floor only when it is sure; otherwise the two
 * likeliest floors), what the last sign said, and a button to read a sign when the caller offers a camera.
 */
@Composable
fun IndoorStatus(
    station: IndoorStation?,
    levelName: (Double) -> String,
    onScanSign: (() -> Unit)?,
    modifier: Modifier = Modifier,
) {
    val scheme = MaterialTheme.colorScheme
    val words = SIGN_PHRASES.associateWith { tr(it) }
    val shown = station?.shown
    val sign = station?.lastSign
    val pos =
        when {
            shown == null -> null
            shown.levelSure && shown.level != null ->
                tr("Indoor position") + ": " + levelName(shown.level) + " · ±" + shown.accuracy.roundToInt() + " m"
            else -> {
                val top =
                    shown.levelProbs.take(2).joinToString(" " + tr("or") + " ") { (id, p) ->
                        levelName(id) + " (" + (p * 100).roundToInt() + " %)"
                    }
                tr("Floor unsure") + (if (top.isNotEmpty()) ": $top" else "")
            }
        }
    val signLine = sign?.let {
        if (it.repeated) tr("This sign was already counted.") else SignMatch.explain(it.match) { w -> words[w] ?: w }
    }
    if (pos == null && signLine == null && onScanSign == null) return
    Row(modifier.fillMaxWidth().padding(vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite }) {
            pos?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = scheme.onSurface) }
            signLine?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = scheme.onSurfaceVariant) }
        }
        if (onScanSign != null) {
            Spacer(Modifier.width(4.dp))
            TextButton(onClick = onScanSign) {
                Icon(Icons.Filled.CameraAlt, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(4.dp))
                Text(tr("Read a sign"))
            }
        }
    }
}
