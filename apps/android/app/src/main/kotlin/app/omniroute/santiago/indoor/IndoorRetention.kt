package app.omniroute.santiago.indoor

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.StartupPolicy
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject

/** Only the detached filter may outlive the view. Never retain its sensors, camera text or a Compose screen. */
internal class IndoorRetention : ViewModel() {
    private class Waiting(val session: IndoorSession, val day: String, val at: Long) {
        var cancel: () -> Unit = {}
    }

    private var waiting: Waiting? = null
    private var cleared = false

    /** Main-thread handoff. The expiry callback owns only this entry, even if a replacement has arrived. */
    fun park(session: IndoorSession, day: String, now: Long, schedule: (() -> Unit) -> (() -> Unit)) {
        discard()
        synchronized(session) {
            if (cleared || !session.filter.initialised || session.away) {
                session.close()
                return
            }
            session.detach()
        }
        val item = Waiting(session, day, now)
        waiting = item
        item.cancel = schedule { if (waiting === item) discard() }
    }

    fun take(key: String, day: String, now: Long): IndoorSession? {
        val item = waiting ?: return null
        waiting = null
        item.cancel()
        val elapsed = now - item.at
        val check =
            JSONObject().put("sameStation", item.session.model.key == key && item.day == day).put("elapsedMs", elapsed)
        val reuse = Rules.ask(RuleName.INDOOR, JSONObject().put("retain", check)) == true
        return synchronized(item.session) {
            if (reuse) item.session.gap(now, elapsed)
            if (reuse && item.session.filter.initialised) item.session
            else {
                item.session.close()
                null
            }
        }
    }

    fun discard() {
        val item = waiting ?: return
        waiting = null
        item.cancel()
        synchronized(item.session) { item.session.close() }
    }

    /** A stopped activity cannot leave a station parked for a later user. */
    fun leave(session: IndoorSession, day: String, now: Long, lifecycle: Lifecycle) {
        if (!lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) {
            synchronized(session) { session.close() }
            return
        }
        park(session, day, now) { expire ->
            val observer = LifecycleEventObserver { _, e ->
                if (e == Lifecycle.Event.ON_STOP || e == Lifecycle.Event.ON_DESTROY) expire()
            }
            lifecycle.addObserver(observer)
            val timeout = viewModelScope.launch {
                delay(StartupPolicy.indoorRetentionMs.toLong())
                expire()
            }
            val cancel: () -> Unit = {
                timeout.cancel()
                lifecycle.removeObserver(observer)
            }
            cancel
        }
    }

    override fun onCleared() {
        cleared = true
        discard()
    }
}
