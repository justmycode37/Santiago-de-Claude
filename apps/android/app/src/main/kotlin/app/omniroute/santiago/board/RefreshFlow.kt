package app.omniroute.santiago.board

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kotlin.math.ceil
import org.json.JSONObject

/** One request per visible card or board. The Rust state stays opaque between events. */
internal class RefreshFlow(
    private val kind: String,
    private val clockMs: () -> Long = { System.nanoTime() / 1_000_000 },
) {
    private var state: JSONObject? = null
    val ticket: Long
        get() = state?.getLong("ticket") ?: 0L

    internal class Reading(private val answer: JSONObject) {
        val accepted = answer.getBoolean("accepted")
        val replace = answer.getBoolean("replace")
        val store = answer.getBoolean("store")
        val stale = answer.getBoolean("stale")
        val said = answer.getBoolean("said")
        val moved = answer.getBoolean("moved")
        val waitMs = (answer.opt("wait") as? Number)?.let { ceil(it.toDouble() * 1000).toLong() }
    }

    private fun send(event: String, input: JSONObject): Reading? {
        val action = input.put("event", event).put("state", state).put("kind", kind).put("now", clockMs() / 1000.0)
        val answer = Rules.ask(RuleName.BOARD, JSONObject().put("flow", action)) as? JSONObject ?: return null
        state = answer.getJSONObject("state")
        return Reading(answer)
    }

    fun view(interval: Int? = null, offline: Boolean = false, reconnect: Boolean = false): Reading? =
        send("view", JSONObject().put("interval", interval).put("offline", offline).put("reconnect", reconnect))

    fun moved(distance: Double, evening: Boolean): Boolean =
        send("view", JSONObject().put("distance", distance).put("evening", evening))?.moved == true

    fun start(): Long? = if (send("start", JSONObject().put("force", true))?.accepted == true) ticket else null

    fun cancel(id: Long? = null): Boolean = send("cancel", JSONObject().put("ticket", id))?.accepted == true

    fun finish(
        id: Long,
        success: Boolean,
        kept: Boolean = false,
        allowStore: Boolean = false,
        refused: Boolean = false,
    ): Reading? =
        send(
                if (success) "success" else "failure",
                JSONObject().put("ticket", id).put("kept", kept).put("allowStore", allowStore).put("refused", refused),
            )
            ?.takeIf { it.accepted }
}
