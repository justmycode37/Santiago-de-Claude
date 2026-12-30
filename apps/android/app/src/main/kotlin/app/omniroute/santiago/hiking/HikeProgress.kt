package app.omniroute.santiago.hiking

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.journeys.swissTime
import app.omniroute.santiago.journeys.swissZone
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.ui.tr
import java.time.Instant
import java.util.Locale
import kante.v1.Coord
import kotlin.math.ceil
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/** Same elapsed clock as the foreground map. Never saved or sent to a service. */
data class HikeFix(val point: Coord, val accuracy: Float, val elapsed: Long)

internal data class HikeProgress(
    val message: String?,
    val fraction: Float? = null,
    val reverse: Boolean = false,
    val gone: Double = 0.0,
    val left: Double? = null,
    val climb: ClimbStats? = null,
    val minutes: Double? = null,
    val arrival: String? = null,
)

internal fun readProgress(answer: JSONObject, now: Long): HikeProgress? {
    if (answer.optBoolean("waiting")) return HikeProgress("Waiting for GPS…")
    if (!answer.has("off")) return null
    val off = "Off the trail".takeIf { answer.getBoolean("off") }
    val p = answer.optJSONObject("progress") ?: return HikeProgress(off ?: "Walk on a little to see how far is left.")
    val fraction = p.getDouble("fraction").toFloat()
    val reverse = p.getBoolean("reverse")
    if (p.getBoolean("arrived")) {
        return HikeProgress(if (reverse) "You have reached the start." else "You have reached the end.", fraction)
    }
    val climb = p.optJSONObject("climb")
    val minutes = climb?.getDouble("minutes")
    val arrival = minutes?.let {
        val eta = (ceil((now + it * 60_000) / 300_000) * 300).toInt()
        val day = Instant.ofEpochMilli(now).atZone(swissZone).toLocalDate()
        if (Instant.ofEpochSecond(eta.toLong()).atZone(swissZone).toLocalDate() == day) swissTime(eta) else "–"
    }
    return HikeProgress(
        off,
        fraction,
        reverse,
        p.getDouble("gone"),
        p.getDouble("left"),
        climb?.let { ClimbStats(it.getInt("up"), it.getInt("down")) },
        minutes,
        arrival,
    )
}

internal fun heightFractions(index: TrailDistanceIndex, heights: List<Double>): List<Float> {
    // GPX elevations are thinned by point index. Keep their actual distances on unevenly sampled files.
    val own = thin(index.points.indices.filter { index.points[it].ele?.isFinite() == true }, PROFILE_MAX_POINTS)
    val file = own.size == heights.size && own.indices.all { index.points[own[it]].ele == heights[it] }
    return List(heights.size) { i ->
        if (file && index.totalKm > 0) (index.kmAt(own[i]) / index.totalKm).toFloat()
        else i.toFloat() / heights.lastIndex.coerceAtLeast(1)
    }
}

internal fun hikeProfile(index: TrailDistanceIndex, heights: List<Double>): JSONArray {
    val samples = JSONArray()
    val fractions = heightFractions(index, heights)
    heights.forEachIndexed { i, h ->
        if (h.isFinite()) samples.put(JSONArray().put(index.totalKm * fractions[i]).put(h))
    }
    return samples
}

@Composable
internal fun hikeProgress(
    index: TrailDistanceIndex,
    gap: Double,
    heights: List<Double>,
    fix: HikeFix?,
    speed: Double,
): HikeProgress? {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    // Build geometry on the worker once, including when the profile arrives after the first fix.
    val line by
        remember(index) {
            lazy {
                val points = JSONArray()
                index.points.forEachIndexed { i, p ->
                    points.put(JSONArray().put(p.lon).put(p.lat).put(index.kmAt(i)))
                }
                points
            }
        }
    val profile by remember(index, heights) { lazy { hikeProfile(index, heights) } }
    var state by remember(index) { mutableStateOf<JSONObject?>(null) }
    var shown by remember(index) { mutableStateOf<HikeProgress?>(null) }
    LaunchedEffect(index, gap, heights, fix, speed, lifecycle) {
        if (fix == null && state == null) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            withContext(Dispatchers.Default) {
                if (!Rules.isThere) return@withContext
                val query = JSONObject().put("line", line).put("gap", gap).put("speed", speed).put("heights", profile)
                fix?.let {
                    query.put(
                        "fix",
                        JSONObject()
                            .put("ll", JSONArray().put(it.point.lon).put(it.point.lat))
                            .put("acc", it.accuracy.toDouble())
                            .put("t", it.elapsed),
                    )
                }
                while (true) {
                    val answer =
                        Rules.ask(RuleName.HIKE, query.put("state", state).put("now", EngineClock.elapsedMs()))
                            as? JSONObject ?: return@withContext
                    val progress = readProgress(answer, EngineClock.nowMs())
                    withContext(Dispatchers.Main.immediate) {
                        state = answer.getJSONObject("state")
                        shown = progress
                    }
                    if (progress == null || answer.optBoolean("waiting")) break
                    delay(15_000)
                }
            }
        }
    }
    return shown
}

@Composable
internal fun ProgressSummary(progress: HikeProgress) {
    val palette = rememberHikingPalette()
    Column(Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) {
        progress.message?.let { Text(tr(it), color = palette.ink) }
        if (progress.left != null) {
            val label = tr(if (progress.reverse) "{1} km from the end" else "{1} km from the start")
            val gone = label.replace("{1}", String.format(Locale.getDefault(), "%.1f", progress.gone))
            val duration =
                progress.minutes?.let {
                    val minutes = ((it / 5).roundToInt() * 5).coerceAtLeast(5)
                    val h = minutes / 60
                    val m = minutes % 60
                    when {
                        h == 0 -> tr("{1} min to go").replace("{1}", m.toString())
                        m == 0 -> tr("{1} h to go").replace("{1}", h.toString())
                        else -> tr("{1} h {2} min to go").replace("{1}", h.toString()).replace("{2}", m.toString())
                    }
                }
            Text(listOfNotNull(gone, duration).joinToString(" · "), color = palette.ink2)
        }
    }
}
