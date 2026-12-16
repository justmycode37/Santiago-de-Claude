package app.omniroute.santiago.intro

import app.omniroute.santiago.storage.Preferences
import app.omniroute.santiago.storage.paces
import kotlin.math.abs

/**
 * The introduction for a first visit, as on the web (docs/onboarding.md, src/onboarding.ts): a welcome page, the demo,
 * two questions (walking speed, access needs), then the map. Pure: no Compose, no Android. Every answer is written
 * straight into the settings by the caller; nothing here is kept on its own.
 */
internal enum class IntroPage { Welcome, Demo, Speed, Access }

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

    /** "Skip demo", "Skip the demo", "Continue" after the demo, and the demo ending by itself. */
    fun toQuestions(): IntroStep = IntroStep.Show(IntroPage.Speed)

    /** The primary button of each page. */
    fun forward(page: IntroPage): IntroStep = when (page) {
        IntroPage.Welcome -> showDemo()
        IntroPage.Demo -> toQuestions()
        IntroPage.Speed -> IntroStep.Show(IntroPage.Access)
        IntroPage.Access -> IntroStep.Finish
    }

    /** The back gesture (and the quiet "Back" buttons). During the demo it leads on, as its button does. */
    fun back(page: IntroPage): IntroStep = when (page) {
        IntroPage.Welcome -> IntroStep.Leave
        IntroPage.Demo -> toQuestions()
        IntroPage.Speed -> IntroStep.Show(IntroPage.Welcome)
        IntroPage.Access -> IntroStep.Show(IntroPage.Speed)
    }

    /** "Question 1 of 2" etc.; null on the pages that are not a question. */
    fun questionNumber(page: IntroPage): Int? = when (page) {
        IntroPage.Speed -> 1
        IntroPage.Access -> 2
        else -> null
    }
}

/** One of the five walking speeds of Settings, with a word on what it is like (as on the web). */
internal data class SpeedChoice(val label: String, val kmh: Double, val note: String)

internal object IntroChoices {
    private val labels = listOf("Slow", "Relaxed", "Normal", "Brisk", "Fast")
    private val notes = listOf(
        "A careful pace, or with small children", "A stroll", "The pace timetables assume",
        "Walking with a purpose", "Almost a jog",
    )

    val speeds: List<SpeedChoice> = paces.mapIndexed { i, kmh ->
        SpeedChoice(labels.getOrElse(i) { "$kmh km/h" }, kmh, if (paces.size == notes.size) notes[i] else "")
    }

    /** The choice closest to [kmh] (a saved speed between two presets ticks the nearer one). */
    fun nearestSpeed(kmh: Double): Int = speeds.indices.minBy { abs(speeds[it].kmh - kmh) }

    /** A chosen speed: set, and "Adjust to how I walk" stays as it is (it would change it again on its own later). */
    fun chooseSpeed(prefs: Preferences, index: Int): Preferences =
        prefs.copy(walkKmh = speeds[index.coerceIn(speeds.indices)].kmh)

    fun formatKmh(kmh: Double): String =
        (if (kmh % 1.0 == 0.0) kmh.toLong().toString() else kmh.toString()) + " km/h"
}

/** The access needs asked for: switches of Settings › Walking and accessibility. */
internal enum class Need(val title: String, val note: String) {
    Wheelchair("I use a wheelchair", "Step-free routes that also avoid barriers a wheelchair can’t pass."),
    StepFree("I can’t take stairs or escalators", "For example with a pushchair, a walking aid or heavy luggage."),
    FewerStairs("Stairs are hard for me", "Takes a lift or ramp when the detour is small."),
    NoEscalators("I avoid escalators", ""),
    LowVision("I’m blind or have low vision",
        "Events and groups for you, with the Community events add-on. Doesn’t change routes yet.");

    fun isOn(p: Preferences): Boolean = when (this) {
        Wheelchair -> p.wheelchair
        StepFree -> p.stepFree
        FewerStairs -> p.fewerStairs
        NoEscalators -> p.noEscalators
        LowVision -> p.lowVision
    }

    /** A stricter need includes the milder ones (as in Settings): those show as on and can't be switched off. */
    fun impliedIn(p: Preferences): Boolean = when (this) {
        StepFree -> p.wheelchair
        FewerStairs, NoEscalators -> p.needsStepFree
        else -> false
    }

    /** What the switch shows: on when set, or when included in a stricter need. */
    fun shownOn(p: Preferences) = isOn(p) || impliedIn(p)

    fun set(p: Preferences, on: Boolean): Preferences = when (this) {
        Wheelchair -> p.copy(wheelchair = on)
        StepFree -> p.copy(stepFree = on)
        FewerStairs -> p.copy(fewerStairs = on)
        NoEscalators -> p.copy(noEscalators = on)
        LowVision -> p.copy(lowVision = on)
    }

    /** The switch flipped: nothing happens to a need included in a stricter one. */
    fun toggled(p: Preferences): Preferences = if (impliedIn(p)) p else set(p, !isOn(p))
}
