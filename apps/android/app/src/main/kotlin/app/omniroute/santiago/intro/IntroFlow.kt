package app.omniroute.santiago.intro

import app.omniroute.santiago.storage.Preferences
import app.omniroute.santiago.storage.paces
import kotlin.math.abs

/**
 * The introduction for a first visit, as on the web (docs/onboarding.md, apps/web/src/onboarding.ts): a welcome page,
 * the demo, two questions (walking speed, access needs), then the map. Pure: no Compose, no Android. Every answer is
 * written straight into the settings by the caller; nothing here is kept on its own.
 */
internal enum class IntroPage {
    Welcome,
    Demo,
    Speed,
    Access,
}

/** What a button or the back gesture leads to. [Finish] leaves the introduction (Planner.back() marks it done). */
internal sealed interface IntroStep {
    data class Show(val page: IntroPage) : IntroStep

    data object Finish : IntroStep

    /** Not ours to handle: the app's own Back (on the welcome page that closes the introduction, marked done). */
    data object Leave : IntroStep
}

internal object IntroFlow {
    /** "Yes, show me" on the welcome page. */
    fun showDemo(): IntroStep = IntroStep.Show(IntroPage.Demo)

    /** "Skip demo", "Skip the demo", "Continue"/"Next" after the demo, and the demo ending by itself. */
    fun toQuestions(): IntroStep = IntroStep.Show(IntroPage.Speed)

    /** The primary button of each page. */
    fun forward(page: IntroPage): IntroStep =
        when (page) {
            IntroPage.Welcome -> showDemo()
            IntroPage.Demo -> toQuestions()
            IntroPage.Speed -> IntroStep.Show(IntroPage.Access)
            IntroPage.Access -> IntroStep.Finish
        }

    /** The back gesture (and the quiet "Back" buttons). During the demo it leads on, as its button does. */
    fun back(page: IntroPage): IntroStep =
        when (page) {
            IntroPage.Welcome -> IntroStep.Leave
            IntroPage.Demo -> toQuestions()
            IntroPage.Speed -> IntroStep.Show(IntroPage.Welcome)
            IntroPage.Access -> IntroStep.Show(IntroPage.Speed)
        }

    /** "Question 1 of 2" etc.; null on the pages that are not a question. */
    fun questionNumber(page: IntroPage): Int? =
        when (page) {
            IntroPage.Speed -> 1
            IntroPage.Access -> 2
            else -> null
        }

    /** +1 when moving forward in the flow, -1 when going back, 0 when staying on the same page. */
    fun transitionDirection(from: IntroPage, to: IntroPage): Int = to.ordinal.compareTo(from.ordinal)
}

/** One of the five walking speeds of Settings, with a word on what it is like (as on the web). */
internal data class SpeedChoice(val label: String, val kmh: Double, val note: String)

internal object IntroChoices {
    private val labels = listOf("Slow", "Relaxed", "Normal", "Brisk", "Fast")
    private val notes =
        listOf(
            "A careful pace, or with small children",
            "A stroll",
            "The pace timetables assume",
            "Walking with a purpose",
            "Almost a jog",
        )

    val speeds: List<SpeedChoice> = paces.mapIndexed { i, kmh ->
        SpeedChoice(labels.getOrElse(i) { "$kmh km/h" }, kmh, if (paces.size == notes.size) notes[i] else "")
    }

    /** The choice closest to [kmh] (a saved speed between two presets ticks the nearer one). */
    fun nearestSpeed(kmh: Double): Int = speeds.indices.minBy { abs(speeds[it].kmh - kmh) }

    /** A chosen speed: set, and "Adjust to how I walk" stays as it is (it would change it again on its own later). */
    fun chooseSpeed(prefs: Preferences, index: Int): Preferences =
        prefs.copy(walkKmh = speeds[index.coerceIn(speeds.indices)].kmh)

    fun formatKmh(kmh: Double): String = (if (kmh % 1.0 == 0.0) kmh.toLong().toString() else kmh.toString()) + " km/h"
}

/** Optional 24×24 SVG circle element accompanying an access-need stroked path (`apps/web/src/onboarding.ts`, NEEDS). */
internal data class NeedCircle(val cx: Float, val cy: Float, val r: Float, val filled: Boolean)

/**
 * The access needs asked for: switches of Settings › Walking and accessibility (`apps/web/src/onboarding.ts`, NEEDS).
 */
internal enum class Need(
    val title: String,
    val note: String,
    val colorToken: String,
    val iconPath: String,
    val iconCircle: NeedCircle? = null,
) {
    Wheelchair(
        title = "I use a wheelchair",
        note = "Step-free routes that also avoid barriers a wheelchair can’t pass.",
        colorToken = "navy",
        iconPath = "M10 8v6h5.5l2.5 5M10 10.8h4.5M7.3 12.2a5 5 0 1 0 5.9 7",
        iconCircle = NeedCircle(cx = 10f, cy = 4.5f, r = 1.7f, filled = true),
    ),
    StepFree(
        title = "I can’t take stairs or escalators",
        note = "For example with a pushchair, a walking aid or heavy luggage.",
        colorToken = "sun",
        iconPath = "M3 18.5h18V9.5z",
    ),
    FewerStairs(
        title = "Stairs are hard for me",
        note = "Takes a lift or ramp when the detour is small.",
        colorToken = "tang",
        iconPath = "M4 20h5v-5h5v-5h5V5",
    ),
    NoEscalators(
        title = "I avoid escalators",
        note = "",
        colorToken = "rose",
        iconPath = "M3 15.5h4.5L15 7h6M3 20h6.5L17 11.5h4",
    ),
    LowVision(
        title = "I’m blind or have low vision",
        note = "Events and groups for you, with the Community events add-on. Doesn’t change routes yet.",
        colorToken = "rose",
        iconPath = "M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12z",
        iconCircle = NeedCircle(cx = 12f, cy = 12f, r = 3f, filled = false),
    );

    fun isOn(p: Preferences): Boolean =
        when (this) {
            Wheelchair -> p.wheelchair
            StepFree -> p.stepFree
            FewerStairs -> p.fewerStairs
            NoEscalators -> p.noEscalators
            LowVision -> p.lowVision
        }

    /** A stricter need includes the milder ones (as in Settings): those show as on and can't be switched off. */
    fun impliedIn(p: Preferences): Boolean =
        when (this) {
            StepFree -> p.wheelchair
            FewerStairs,
            NoEscalators -> p.needsStepFree
            else -> false
        }

    /** What the switch shows: on when set, or when included in a stricter need. */
    fun shownOn(p: Preferences) = isOn(p) || impliedIn(p)

    fun set(p: Preferences, on: Boolean): Preferences =
        when (this) {
            Wheelchair -> p.copy(wheelchair = on)
            StepFree -> p.copy(stepFree = on)
            FewerStairs -> p.copy(fewerStairs = on)
            NoEscalators -> p.copy(noEscalators = on)
            LowVision -> p.copy(lowVision = on)
        }

    /** The switch flipped: nothing happens to a need included in a stricter one. */
    fun toggled(p: Preferences): Preferences = if (impliedIn(p)) p else set(p, !isOn(p))
}
