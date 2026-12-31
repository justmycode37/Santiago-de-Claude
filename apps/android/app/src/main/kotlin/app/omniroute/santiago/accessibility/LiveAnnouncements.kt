package app.omniroute.santiago.accessibility

import android.content.Context
import android.view.accessibility.AccessibilityManager
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.journeys.sameAs
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.ui.tr
import kante.v1.Journey
import kotlinx.coroutines.delay

/**
 * What a screen reader is told of the live data of the journey open or followed (src/app/live-say.ts,
 * apps/web/src/announce.ts): a ride now 2 min or more later or earlier than last said, a platform that has changed, a
 * ride cancelled. Said once, politely, in the app's language.
 *
 * Call it with the journey shown while it is shown (the one opened or followed, refreshed as the live data comes), and
 * with `null` where there is none (the list of results: nothing is said of the rows under it). A journey that is not
 * the one before (another ride list) is only taken as the state to measure from. `riding`: the legs of a followed one
 * they have been on, whose boarding stop no longer matters.
 *
 * It draws nothing and takes no input: one 1 dp polite live region, empty but for the seconds a message is in it, so a
 * screen reader reads what is put there after what it is reading and TalkBack's focus stays where it is. It never
 * speaks itself (no TextToSpeech, no sound): without a running accessibility service the work is only the diff.
 */
@Composable
fun LiveAnnouncements(journey: Journey?, riding: Set<Int> = emptySet(), modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val env = remember(context) { LiveAnnouncementEnv.system(context) }
    LiveAnnouncementsHost(journey, modifier, env, riding)
}

/** What the announcer needs from outside, so a test can stand in for the clock, the accessibility settings and time. */
internal class LiveAnnouncementEnv(
    val nowMs: () -> Long,
    /** Asked when something is to be said, not kept: the settings can change at any time. */
    val screenReaderOn: () -> Boolean,
    /** As announce.ts: emptied first and filled a moment later (the same words twice are a change too)... */
    val fillDelayMs: Long = FILL_DELAY_MS,
    /** ...and emptied again after a while (nothing old left to find by swiping). */
    val clearAfterMs: Long = CLEAR_AFTER_MS,
) {
    companion object {
        const val FILL_DELAY_MS = 120L
        const val CLEAR_AFTER_MS = 7_000L

        fun system(context: Context): LiveAnnouncementEnv {
            val app = context.applicationContext
            return LiveAnnouncementEnv(
                nowMs = EngineClock::nowMs,
                screenReaderOn = {
                    runCatching { app.getSystemService(AccessibilityManager::class.java)?.isEnabled == true }
                        .getOrDefault(false)
                },
            )
        }
    }
}

/** One message to put into the live region; the number tells two equal texts apart. */
private data class Utterance(val serial: Int, val text: String)

@Composable
internal fun LiveAnnouncementsHost(
    journey: Journey?,
    modifier: Modifier,
    env: LiveAnnouncementEnv,
    riding: Set<Int> = emptySet(),
) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val currentEnv by rememberUpdatedState(env)
    val currentRiding by rememberUpdatedState(riding)
    // tr: the words as the app has them now (a language switched or finished loading gives new ones). Read here, used
    // in
    // the effect below by the then current value.
    val words = LiveAnnouncementText.WORDS.associateWith { tr(it) }
    val currentWords by rememberUpdatedState(words)
    val tracker = remember { LiveRideTracker { currentEnv.nowMs() } }
    var utterance by remember { mutableStateOf<Utterance?>(null) }
    var spoken by remember { mutableStateOf("") }
    val serial = remember { intArrayOf(0) }
    val previous = remember { arrayOfNulls<Journey>(1) }

    // Out of sight (another app, the screen off): what is said waits for nothing, and what happens meanwhile is not
    // said
    // when you come back (the sheet shows it; the next change is measured from there).
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) {
                utterance = null
                tracker.rebase()
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }

    LaunchedEffect(journey) {
        val news = tracker.update(journey, currentRiding)
        // None, or another journey than the one before: a message about the old one, still waiting or still in the
        // region, is not about what is on screen now.
        if (journey == null || !journey.sameAs(previous[0])) utterance = null
        previous[0] = journey
        if (
            news.isEmpty() || !lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED) || !currentEnv.screenReaderOn()
        ) {
            return@LaunchedEffect
        }
        val table = currentWords
        val text = LiveAnnouncementText.say(news) { english -> table[english] ?: AppLocalization.translate(english) }
        if (text.isNotEmpty()) utterance = Utterance(++serial[0], text)
    }

    // A newer message cancels the one still waiting (announce.ts's seq): the effect is keyed by the message.
    LaunchedEffect(utterance) {
        val say = utterance
        spoken = ""
        if (say == null) return@LaunchedEffect
        delay(currentEnv.fillDelayMs)
        spoken = say.text
        delay(currentEnv.clearAfterMs)
        spoken = ""
        utterance = null
    }

    Box(
        modifier.size(1.dp).semantics {
            liveRegion = LiveRegionMode.Polite
            if (spoken.isNotEmpty()) contentDescription = spoken
        },
    )
}
