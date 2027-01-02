package app.omniroute.santiago.map

import android.content.Context
import android.graphics.Rect
import android.os.Bundle
import android.view.MotionEvent
import android.view.View
import android.view.accessibility.AccessibilityManager
import androidx.core.view.ViewCompat
import androidx.core.view.accessibility.AccessibilityNodeInfoCompat
import androidx.customview.widget.ExploreByTouchHelper
import kante.v1.Mode
import kotlin.math.max
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject

/**
 * What TalkBack finds on the map: the stops, pins, places, vehicles and the journey that the engine showed in its last frame, in
 * its own words. Nothing is drawn here.
 */
internal class MarkReader(
    context: Context,
    /** Asks for all the engine shows, the most important first. It draws on another thread: the answer comes later. */
    private val shown: (then: (String?) -> Unit) -> Unit,
    /** Whether a tap on it opens something now. */
    private val opens: (JSONObject) -> Boolean,
    private val open: (JSONObject) -> Boolean,
) : View(context) {
    private class Mark(val id: Int, val hit: JSONObject, val area: Rect)

    private val density = resources.displayMetrics.density
    /** A mark keeps its number while it is there, so that the focus stays on it. */
    private val numbers = mutableMapOf<String, Int>()
    private var last = 0
    private var marks = emptyList<Mark>()
    private var isAsking = false
    private val later = Runnable(::changed)

    private val helper =
        object : ExploreByTouchHelper(this) {
            override fun getVirtualViewAt(x: Float, y: Float): Int {
                if (marks.isEmpty()) changed()
                // (beside them the finger is on the map itself)
                return marks
                    .filter { it.area.contains(x.roundToInt(), y.roundToInt()) }
                    .minByOrNull { it.area.width() * it.area.height() }
                    ?.id ?: INVALID_ID
            }

            override fun getVisibleVirtualViews(ids: MutableList<Int>) {
                if (marks.isEmpty()) changed()
                marks.mapTo(ids) { it.id }
            }

            override fun onPopulateNodeForVirtualView(id: Int, node: AccessibilityNodeInfoCompat) {
                val mark = marks.find { it.id == id }
                // (one that is gone since the list was read has to say something, and lies nowhere)
                node.contentDescription = mark?.hit?.optString("spoken").orEmpty()
                @Suppress("DEPRECATION") node.setBoundsInParent(mark?.area ?: Rect(0, 0, 1, 1))
                val isOpening = mark != null && opens(mark.hit)
                node.className = if (isOpening) "android.widget.Button" else "android.widget.ImageView"
                if (isOpening) node.addAction(AccessibilityNodeInfoCompat.AccessibilityActionCompat.ACTION_CLICK)
            }

            override fun onPerformActionForVirtualView(id: Int, action: Int, arguments: Bundle?): Boolean =
                action == AccessibilityNodeInfoCompat.ACTION_CLICK &&
                    marks.find { it.id == id }?.let { open(it.hit) } == true
        }

    init {
        ViewCompat.setAccessibilityDelegate(this, helper)
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
    }

    /** Somebody listens to the screen. */
    private val isRead: Boolean
        get() = context.getSystemService(AccessibilityManager::class.java)?.isEnabled == true

    /** The map stands still, or something else is on it. */
    fun changed() {
        // (who turns their screen reader on later finds none that have gone since: they are asked for anew)
        if (!isRead) marks = emptyList()
        if (!isRead || isAsking) return
        isAsking = true
        shown { all ->
            isAsking = false
            val before = marks
            read(all)
            if (before.isNotEmpty() || marks.isNotEmpty()) helper.invalidateRoot()
        }
    }

    /** The same once the engine has drawn what it was just told. */
    fun changesSoon() {
        removeCallbacks(later)
        if (isRead) postDelayed(later, FRAME_MS)
    }

    private fun read(shown: String?) {
        val all = shown?.let(::JSONArray) ?: JSONArray()
        val keys = mutableSetOf<String>()
        marks =
            (0 until all.length()).mapNotNull { i ->
                val hit = all.getJSONObject(i)
                val sides = hit.getJSONArray("rect")
                val area = Rect().apply { set(side(sides, 0), side(sides, 1), side(sides, 2), side(sides, 3)) }
                if (hit.optString("spoken").isBlank() || !area.intersects(0, 0, width, height)) return@mapNotNull null
                var key = listOf("kind", "id", "edge", "platform", "at").joinToString { hit.optString(it) }
                // (a ride's first stop and its board are two of one key)
                while (!keys.add(key)) key += "+"
                val room = (TOUCH * density).roundToInt()
                area.inset(-max(0, (room - area.width()) / 2), -max(0, (room - area.height()) / 2))
                Mark(numbers.getOrPut(key) { last++ }, hit, area)
            }
        numbers.keys.retainAll(keys)
    }

    private fun side(sides: JSONArray, i: Int) = (sides.getDouble(i) * density).roundToInt()

    override fun dispatchHoverEvent(event: MotionEvent): Boolean =
        helper.dispatchHoverEvent(event) || super.dispatchHoverEvent(event)

    private companion object {
        /** What a finger needs, in dp. */
        const val TOUCH = 48f
        const val FRAME_MS = 100L
    }
}

/** What a vehicle on the map is called. */
internal data class VehicleWords(
    val train: String = "Train",
    val tram: String = "Tram",
    val bus: String = "Bus",
    val boat: String = "Boat",
    val cableCar: String = "Cable car",
    val vehicle: String = "Vehicle",
    val timetableOnly: String = "Timetable only",
) {
    fun of(mode: Mode?): String =
        when (mode) {
            Mode.MODE_RAIL,
            Mode.MODE_RACK -> train
            Mode.MODE_TRAM,
            Mode.MODE_METRO -> tram
            Mode.MODE_BUS,
            Mode.MODE_ON_DEMAND -> bus
            Mode.MODE_BOAT -> boat
            Mode.MODE_CABLEWAY,
            Mode.MODE_FUNICULAR,
            Mode.MODE_LIFT -> cableCar
            else -> vehicle
        }
}

internal const val HEADSIGN = "headsign"

/** [marks], and after them the vehicles of which a badge is seen, as marks of their own. */
internal fun spoken(marks: String?, vehicles: String?, words: VehicleWords): String {
    val all = marks?.let(::JSONArray) ?: JSONArray()
    val seen = vehicles?.let(::JSONArray) ?: JSONArray()
    for (i in 0 until seen.length()) {
        val one = seen.getJSONObject(i)
        val badge = one.optJSONArray("badge") ?: continue
        val name = listOf(words.of(Mode.forNumber(one.getInt("mode"))), one.getString("label")).filter { it.isNotBlank() }
        val said = listOf(name.joinToString(" "), one.getString(HEADSIGN)).filter { it.isNotBlank() }.joinToString(", ")
        val spoken = if (one.getBoolean("live")) said else "$said: ${words.timetableOnly}"
        val mark = JSONObject().put("kind", "vehicle").put("id", one.getString("id")).put("rect", badge)
        all.put(mark.put(HEADSIGN, one.getString(HEADSIGN)).put("spoken", spoken))
    }
    return all.toString()
}
