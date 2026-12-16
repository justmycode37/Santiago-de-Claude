package app.omniroute.santiago.intro

import android.provider.Settings as SystemSettings
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Accessible
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.storage.Preferences
import app.omniroute.santiago.ui.Navy
import app.omniroute.santiago.ui.Sun
import app.omniroute.santiago.ui.Tang
import app.omniroute.santiago.ui.tr
import java.util.Locale
import java.util.WeakHashMap

/**
 * Where the introduction is, kept with the app's model so that it survives a trip to Language or Add-ons (which
 * cover it for a moment) and a turn of the phone. Nothing in it is a setting: every answer goes straight into
 * [Planner.settings].
 */
internal class IntroSession {
    var page by mutableStateOf(IntroPage.Welcome)
    /** The demo's own clock (DemoScript milliseconds), so a turn of the phone does not start it again. */
    var demoMs by mutableDoubleStateOf(0.0)
    /** Reduced motion: the act shown as a still picture. */
    var still by mutableIntStateOf(1)
    /** The cover with the trip at a glance has been read and the journey is under way. */
    var demoShown by mutableStateOf(false)
    var demoArrived by mutableStateOf(false)
    /** Counts demo runs: a new run starts from the beginning. */
    var run by mutableIntStateOf(0)

    fun startDemo() {
        demoMs = 0.0
        still = 1
        demoShown = false
        demoArrived = false
        run++
    }

    fun reset() {
        page = IntroPage.Welcome
        startDemo()
    }
}

private val sessions = WeakHashMap<Planner, IntroSession>()

internal fun introSession(model: Planner): IntroSession = synchronized(sessions) {
    sessions.getOrPut(model) { IntroSession() }
}

/** Settings › "Show the introduction again": from the welcome page, as on a first visit. */
internal fun Planner.replayIntroduction() {
    introSession(this).reset()
    push(Panel.Intro)
}

/** Android's "Remove animations" (animator duration scale 0): nothing moves by itself. */
@Composable
internal fun rememberReducedMotion(): Boolean {
    val context = LocalContext.current
    return remember(context) {
        runCatching {
            SystemSettings.Global.getFloat(context.contentResolver, SystemSettings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        }.getOrDefault(false)
    }
}

/** The screen's shape: a phone held sideways has the answers side by side and a smaller drawing. */
internal data class IntroShape(val short: Boolean, val sideways: Boolean)

internal fun introShape(width: Dp, height: Dp) = IntroShape(height < 520.dp, height < 520.dp && width >= 600.dp)

/**
 * The introduction for a first visit (docs/onboarding.md): welcome, the demo, walking speed, access needs, the map.
 * The back gesture goes one page back (and during the demo leads on, as its button does); on the welcome page it is
 * the app's own Back, which closes the introduction like "Open the map" does: [Planner.back] marks it done.
 */
@Composable
internal fun Introduction(model: Planner, modifier: Modifier = Modifier) {
    val session = remember(model) { introSession(model) }
    val reduced = rememberReducedMotion()
    val dark = MaterialTheme.colorScheme.background.luminance() < .4f
    val go: (IntroStep) -> Unit = { step ->
        when (step) {
            is IntroStep.Show -> {
                if (step.page == IntroPage.Demo) session.startDemo()
                session.page = step.page
            }
            IntroStep.Finish, IntroStep.Leave -> {
                session.reset()
                model.back()
            }
        }
    }
    BackHandler(enabled = session.page != IntroPage.Welcome) { go(IntroFlow.back(session.page)) }
    BoxWithConstraints(modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        val shape = introShape(maxWidth, maxHeight)
        AnimatedContent(session.page, Modifier.fillMaxSize(), label = "intro page", transitionSpec = {
            if (reduced) EnterTransition.None togetherWith ExitTransition.None
            else (fadeIn(tween(380)) + slideInVertically(tween(450)) { it / 40 }) togetherWith fadeOut(tween(180))
        }) { page ->
            when (page) {
                IntroPage.Welcome -> WelcomePage(model, shape, go)
                IntroPage.Demo -> DemoPage(session, dark, reduced, shape) { go(IntroFlow.toQuestions()) }
                IntroPage.Speed -> SpeedPage(model, shape, go)
                IntroPage.Access -> AccessPage(model, shape, go)
            }
        }
    }
}

// ---------- The frame every page shares: what scrolls, and the buttons that stay at the bottom ----------

@Composable
internal fun IntroFrame(
    shape: IntroShape,
    primary: String,
    onPrimary: () -> Unit,
    quiet: String,
    onQuiet: () -> Unit,
    top: @Composable (() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column(Modifier.fillMaxSize()) {
        if (top != null) top()
        Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp).padding(top = if (shape.short) 14.dp else 24.dp, bottom = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            Column(Modifier.widthIn(max = 600.dp).fillMaxWidth(), content = content)
        }
        IntroActions(shape, primary, onPrimary, quiet, onQuiet)
    }
}

@Composable
internal fun IntroActions(shape: IntroShape, primary: String, onPrimary: () -> Unit, quiet: String, onQuiet: () -> Unit) {
    val box = Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(top = 8.dp, bottom = if (shape.sideways) 10.dp else 16.dp)
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
        if (shape.sideways) Row(box.widthIn(max = 632.dp), horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically) {
            // the one going on at the right, as Android's dialogs have it
            QuietButton(quiet, onQuiet, Modifier.weight(1f))
            PrimaryButton(primary, onPrimary, Modifier.weight(1f))
        } else Column(box.widthIn(max = 632.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            PrimaryButton(primary, onPrimary, Modifier.fillMaxWidth())
            QuietButton(quiet, onQuiet, Modifier.fillMaxWidth())
        }
    }
}

@Composable
internal fun PrimaryButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    Button(onClick, modifier.heightIn(min = 52.dp), shape = RoundedCornerShape(14.dp)) {
        Text(text, fontWeight = FontWeight.SemiBold, fontSize = 17.sp)
    }
}

@Composable
private fun QuietButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    TextButton(onClick, modifier.heightIn(min = 48.dp), shape = RoundedCornerShape(14.dp)) {
        Text(text, fontSize = 17.sp)
    }
}

/** The page's title: a heading for TalkBack, and where focus goes when the page opens. */
@Composable
internal fun IntroHeading(text: String, shape: IntroShape, modifier: Modifier = Modifier) {
    val focus = remember { FocusRequester() }
    Text(text, modifier.padding(horizontal = 4.dp).semantics { heading() }.focusRequester(focus).focusable(),
        style = MaterialTheme.typography.headlineMedium.copy(
            fontSize = if (shape.sideways) 24.sp else 30.sp, lineHeight = if (shape.sideways) 28.sp else 35.sp),
        fontWeight = FontWeight.Bold)
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
}

@Composable
internal fun Dim(text: String, modifier: Modifier = Modifier, size: Int = 15) {
    Text(text, modifier, style = MaterialTheme.typography.bodyMedium.copy(fontSize = size.sp, lineHeight = (size * 1.35f).sp),
        color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun Step(text: String) {
    val language = app.omniroute.santiago.ui.currentTranslationSnapshot().language
    Text(text.uppercase(Locale.forLanguageTag(language)), Modifier.padding(horizontal = 4.dp, vertical = 4.dp),
        style = MaterialTheme.typography.labelMedium, letterSpacing = .3.sp,
        color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun Lead(text: String, shape: IntroShape) {
    Text(text, Modifier.padding(start = 4.dp, end = 4.dp, top = 10.dp, bottom = if (shape.short) 12.dp else 20.dp),
        style = MaterialTheme.typography.bodyLarge.copy(fontSize = 17.sp, lineHeight = 24.sp),
        color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun Card(content: @Composable ColumnScope.() -> Unit) {
    Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(19.dp), color = MaterialTheme.colorScheme.surface) {
        Column(content = content)
    }
}

// ---------- Welcome ----------

@Composable
private fun WelcomePage(model: Planner, shape: IntroShape, go: (IntroStep) -> Unit) {
    IntroFrame(shape, tr("Yes, show me"), { go(IntroFlow.showDemo()) }, tr("Skip demo"), { go(IntroFlow.toQuestions()) },
        top = {
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp), horizontalArrangement = Arrangement.End) {
                TextButton({ model.push(Panel.Language) }, Modifier.heightIn(min = 48.dp)) {
                    Icon(Icons.Rounded.Translate, null, Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(tr("Language") + " · " + languageName(model.settings.language))
                }
            }
        }) {
        WelcomeArt(Modifier.align(Alignment.CenterHorizontally)
            .then(if (shape.sideways) Modifier.heightIn(max = 130.dp) else Modifier.fillMaxWidth()))
        Spacer(Modifier.height(if (shape.short) 14.dp else 28.dp))
        IntroHeading(tr("Want to see what the app can do for you?"), shape)
        Lead(tr("Walk to the tram, ride one stop and walk to Bern main station, guided by the app. About half a minute."), shape)
    }
}

private fun languageName(code: String): String {
    val locale = Locale.forLanguageTag(code)
    return locale.getDisplayName(locale).replaceFirstChar { it.titlecase(locale) }
}

// ---------- Question 1: walking speed ----------

@Composable
private fun SpeedPage(model: Planner, shape: IntroShape, go: (IntroStep) -> Unit) {
    val settings = model.settings
    val prefs = settings.prefs
    val picked = IntroChoices.nearestSpeed(prefs.walkKmh)
    IntroFrame(shape, tr("Next"), { go(IntroFlow.forward(IntroPage.Speed)) }, tr("Back"),
        { go(IntroFlow.back(IntroPage.Speed)) }) {
        Step(tr("Question 1 of 2"))
        IntroHeading(tr("How fast do you walk?"), shape)
        Lead(tr("Used for every walk. Not sure? Leave it on Normal."), shape)
        Card {
            Column(Modifier.selectableGroup()) {
                IntroChoices.speeds.forEachIndexed { i, speed ->
                    if (i > 0) HorizontalDivider(Modifier.padding(start = 16.dp), color = MaterialTheme.colorScheme.outlineVariant)
                    Row(Modifier.fillMaxWidth().selectable(i == picked, role = Role.RadioButton) {
                        settings.update(IntroChoices.chooseSpeed(settings.prefs, i))
                    }.heightIn(min = 56.dp).padding(start = 16.dp, end = 8.dp, top = 6.dp, bottom = 6.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(tr(speed.label), style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
                            if (speed.note.isNotEmpty()) Dim(tr(speed.note), size = 14)
                        }
                        Dim(IntroChoices.formatKmh(speed.kmh), Modifier.padding(horizontal = 8.dp))
                        RadioButton(i == picked, onClick = null, Modifier.minimumInteractiveComponentSize())
                    }
                }
            }
        }
        Spacer(Modifier.height(16.dp))
        Card {
            SwitchRow(tr("Adjust to how I walk"), tr("Measures your pace and sets the speed for you. Stays on this device."),
                prefs.autoSpeed, onChange = { settings.update(settings.prefs.copy(autoSpeed = it)) })
        }
    }
}

// ---------- Question 2: access needs ----------

private val Rose = Color(0xFFC55A82)

private fun Need.look(): Triple<ImageVector, Color, Color> = when (this) {
    Need.Wheelchair -> Triple(Icons.AutoMirrored.Rounded.Accessible, Navy, Color.White)
    Need.StepFree -> Triple(Icons.Rounded.Elevator, Sun, Navy)
    Need.FewerStairs -> Triple(Icons.Rounded.Stairs, Tang, Color.White)
    Need.NoEscalators -> Triple(Icons.Rounded.Escalator, Rose, Color.White)
    Need.LowVision -> Triple(Icons.Rounded.Visibility, Rose, Color.White)
}

@Composable
private fun AccessPage(model: Planner, shape: IntroShape, go: (IntroStep) -> Unit) {
    val settings = model.settings
    val prefs: Preferences = settings.prefs
    IntroFrame(shape, tr("Open the map"), { go(IntroFlow.forward(IntroPage.Access)) }, tr("Back"),
        { go(IntroFlow.back(IntroPage.Access)) }) {
        Step(tr("Question 2 of 2"))
        IntroHeading(tr("Is there anything the app should plan around?"), shape)
        Lead(tr("Switch on what applies to you."), shape)
        Card {
            Need.entries.forEachIndexed { i, need ->
                if (i > 0) HorizontalDivider(Modifier.padding(start = 60.dp), color = MaterialTheme.colorScheme.outlineVariant)
                val (icon, color, ink) = need.look()
                SwitchRow(tr(need.title), if (need.note.isEmpty()) "" else tr(need.note), need.shownOn(prefs),
                    enabled = !need.impliedIn(prefs), icon = icon, iconColor = color, iconInk = ink,
                    onChange = { settings.update(need.toggled(settings.prefs)) })
            }
        }
        Spacer(Modifier.height(12.dp))
        Dim(tr("Stays on this device. Change it anytime in Settings."), Modifier.padding(horizontal = 4.dp), 14)
        Spacer(Modifier.height(6.dp))
        Dim(tr("You can type a starting point or allow location when you need it."), Modifier.padding(horizontal = 4.dp), 14)
        Spacer(Modifier.height(16.dp))
        Card {
            Row(Modifier.fillMaxWidth().clickable(role = Role.Button) { model.push(Panel.Addons) }
                .heightIn(min = 56.dp).padding(horizontal = 16.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                NeedIcon(Icons.Rounded.Extension, MaterialTheme.colorScheme.primary, MaterialTheme.colorScheme.onPrimary)
                Column(Modifier.weight(1f)) {
                    Text(tr("Add-ons"), style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
                    Dim(tr("3D stations, camera, hiking and more"), size = 14)
                }
                Icon(Icons.Rounded.ChevronRight, null, tint = MaterialTheme.colorScheme.outline)
            }
        }
    }
}

@Composable
private fun NeedIcon(icon: ImageVector, color: Color, ink: Color) {
    Box(Modifier.size(30.dp).background(color, RoundedCornerShape(8.dp)), contentAlignment = Alignment.Center) {
        Icon(icon, null, Modifier.size(20.dp), tint = ink)
    }
}

/** A row of the settings page with a switch: the whole row toggles it, and TalkBack hears a switch. A need included
 * in a stricter one shows on, and the whole row is dimmed so a tap on it isn't taken for a missed one. */
@Composable
private fun SwitchRow(
    title: String,
    note: String,
    checked: Boolean,
    enabled: Boolean = true,
    icon: ImageVector? = null,
    iconColor: Color = Color.Unspecified,
    iconInk: Color = Color.White,
    onChange: (Boolean) -> Unit,
) {
    Row(Modifier.fillMaxWidth().toggleable(checked, enabled = enabled, role = Role.Switch, onValueChange = onChange)
        .alpha(if (enabled) 1f else .5f).heightIn(min = 56.dp).padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        if (icon != null) NeedIcon(icon, iconColor, iconInk)
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
            if (note.isNotEmpty()) Dim(note, size = 14)
        }
        Switch(checked, onCheckedChange = null, enabled = enabled)
    }
}
