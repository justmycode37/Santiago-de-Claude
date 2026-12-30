package app.omniroute.santiago.camera

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import java.io.Closeable
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.roundToLong
import org.json.JSONArray
import org.json.JSONObject

/**
 * What the camera reads, matched with the stops and departures around by the rules all apps share (docs/ar-matching.md
 * lists what can be asked). Each of these keeps its own stops and departures in the library until it is closed. Where
 * the app was built without the library, or the phone has 32 bits, there is no answer, and the camera names nothing.
 */
internal class Sight : Closeable {
    private val camera = last.incrementAndGet()

    fun ask(what: String, with: JSONObject? = null): JSONObject? =
        Rules.ask(RuleName.SIGHT, JSONObject().put("camera", camera).put("ask", what).put("with", with)) as? JSONObject

    override fun close() {
        ask("forget")
    }

    companion object {
        private val last = AtomicInteger()

        /** Camera zero is reserved for questions that take all their state with them. */
        fun stateless(what: String, with: JSONObject): JSONObject? =
            Rules.ask(RuleName.SIGHT, JSONObject().put("camera", 0).put("ask", what).put("with", with)) as? JSONObject
    }
}

/** Much finer than a picture is, and short; and a Float of .7 is 0.7 again. */
private fun Float.plain() = (this * 1e5).roundToLong() / 1e5

/** x, y, width, height. */
internal fun ViewBox.json(): JSONArray = JSONArray().add(this)

private fun JSONArray.add(box: ViewBox) =
    put(box.left.plain()).put(box.top.plain()).put(box.width.plain()).put(box.height.plain())

/** The text, how sure it is, and its box. */
internal fun List<Reading>.json(): JSONArray {
    val all = JSONArray()
    for (item in this) all.put(JSONArray().put(item.text).put(item.score.plain()).add(item.box))
    return all
}

internal fun JSONArray.box(): ViewBox {
    fun side(at: Int, size: Int) = (getDouble(at) + getDouble(size)).toFloat().coerceIn(0f, 1f)
    return ViewBox(
        getDouble(0).toFloat().coerceIn(0f, 1f),
        getDouble(1).toFloat().coerceIn(0f, 1f),
        side(0, 2),
        side(1, 3),
    )
}

internal inline fun <T> JSONArray.each(read: JSONArray.(Int) -> T): List<T> = List(length()) { read(it) }
