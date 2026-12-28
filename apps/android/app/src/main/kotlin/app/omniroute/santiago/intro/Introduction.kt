package app.omniroute.santiago.intro

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp as lerpColor
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.community.GlyphIcon
import app.omniroute.santiago.i18n.languageTagOf
import app.omniroute.santiago.storage.Preferences
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.SantiagoSwitch
import app.omniroute.santiago.ui.WebIcons
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.rememberPressScale
import app.omniroute.santiago.ui.rememberSystemReducedMotion
import app.omniroute.santiago.ui.santiagoColors
import app.omniroute.santiago.ui.tr
import java.util.Locale
import java.util.WeakHashMap
import kotlinx.coroutines.delay

/**
 * Where the introduction is, kept with the app's model so that it survives a trip to Language (which covers it for a
 * moment) and a turn of the phone. Nothing in it is a setting: every answer goes straight into [Planner.settings].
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

    /** Jumps directly to [act] (`1..3`) when an act segment in the demo bar is tapped. */
    fun jumpToAct(act: Int, reduced: Boolean = false) {
        val target = act.coerceIn(1, 3)
        demoShown = true
        if (reduced) {
            still = target
            demoMs = DemoScript.actEndMs(target)
            demoArrived = target == 3
        } else {
            still = target
            demoMs = DemoScript.actStartMs(target)
            demoArrived = false
        }
    }

    /** Scrubs the demo to [barFraction] (`0..1`) across the three-act bar. */
    fun scrubTo(barFraction: Double, reduced: Boolean = false) {
        val clamped = clamp01(barFraction)
        demoShown = true
        if (reduced) {
            val target = DemoScript.actAt(DemoScript.msForBarFraction(clamped).coerceAtMost(DemoScript.endAt - 1.0))
            val finalAct = if (clamped >= 0.995) 3 else target
            still = finalAct
            demoMs = DemoScript.actEndMs(finalAct)
            demoArrived = finalAct == 3 && clamped >= 0.62
        } else {
            val ms = DemoScript.msForBarFraction(clamped)
            demoMs = ms
            still = DemoScript.actAt(ms)
            demoArrived = clamped >= 0.995
        }
    }

    fun reset() {
        page = IntroPage.Welcome
        startDemo()
    }
}

private val sessions = WeakHashMap<Planner, IntroSession>()

internal fun introSession(model: Planner): IntroSession =
    synchronized(sessions) {
        sessions.getOrPut(model) { IntroSession() }
    }

/** Settings › "Show the introduction again": from the welcome page, as on a first visit. */
internal fun Planner.replayIntroduction() {
    introSession(this).reset()
    push(Panel.Intro)
}

/** Reduced motion via `ui/SantiagoStyle` (`LocalReducedMotion`) plus Android's system animator scale fallback. */
@Composable internal fun rememberReducedMotion(): Boolean = isReducedMotion || rememberSystemReducedMotion()

/**
 * The screen's shape (`onboarding.css:237-251`): a phone held sideways puts the answers side by side and shrinks the
 * art.
 */
internal data class IntroShape(val short: Boolean, val sideways: Boolean)

internal fun introShape(width: Dp, height: Dp) = IntroShape(height < 520.dp, height < 520.dp && width >= 600.dp)

/** Responsive phone/tablet/landscape/large-type metrics mirrored from `onboarding.css`. */
internal data class IntroLayout(
    val shape: IntroShape,
    val compactHeight: Boolean,
    val tablet: Boolean,
    val largeType: Boolean,
    val horizontalPadding: Dp,
    val topPadding: Dp,
    val leadBottom: Dp,
    val artMaxHeight: Dp,
)

internal fun introLayout(width: Dp, height: Dp, fontScale: Float = 1f): IntroLayout {
    val shape = introShape(width, height)
    val compactHeight = height <= 760.dp
    val tablet = width >= 600.dp && !shape.sideways
    val largeType = fontScale >= 1.45f || width < 340.dp
    val hPad = if (width < 360.dp) 12.dp else 16.dp
    val topPad =
        when {
            shape.short -> 14.dp
            compactHeight -> 16.dp
            else -> 28.dp
        }
    val leadBottom =
        when {
            shape.sideways -> 10.dp
            shape.short -> 14.dp
            compactHeight -> 18.dp
            else -> 22.dp
        }
    val artMaxHeight =
        if (shape.sideways) {
            (height * 0.30f).coerceIn(96.dp, 156.dp)
        } else {
            (height * 0.40f).coerceIn(140.dp, 350.dp)
        }
    return IntroLayout(
        shape = shape,
        compactHeight = compactHeight,
        tablet = tablet,
        largeType = largeType,
        horizontalPadding = hPad,
        topPadding = topPad,
        leadBottom = leadBottom,
        artMaxHeight = artMaxHeight,
    )
}

/**
 * The introduction for a first visit (`docs/onboarding.md`, `apps/web/src/onboarding.ts`, `onboarding.css`): welcome,
 * the demo, walking speed, access needs, then the map. The back gesture goes one page back (and during the demo leads
 * on, as its button does); on the welcome page it is the app's own Back, which closes the introduction like "Open the
 * map" does: [Planner.back] marks it done.
 */
@Composable
internal fun Introduction(model: Planner, modifier: Modifier = Modifier) {
    val session = remember(model) { introSession(model) }
    val colors = santiagoColors
    val reduced = rememberReducedMotion()
    val dark = colors.isDark
    val fontScale = maxOf(LocalDensity.current.fontScale, LocalConfiguration.current.fontScale)
    val go: (IntroStep) -> Unit = { step ->
        when (step) {
            is IntroStep.Show -> {
                if (step.page == IntroPage.Demo) session.startDemo()
                session.page = step.page
            }
            IntroStep.Finish,
            IntroStep.Leave -> {
                session.reset()
                model.back()
            }
        }
    }
    BackHandler(enabled = session.page != IntroPage.Welcome) { go(IntroFlow.back(session.page)) }
    BoxWithConstraints(
        modifier
            .fillMaxSize()
            .drawBehind {
                // Paint `--sp-bg` edge-to-edge behind safe-drawing insets as well (important in dark mode: #000000)
                val pad = 512.dp.toPx()
                drawRect(
                    color = colors.settingsBg,
                    topLeft = Offset(-pad, -pad),
                    size = Size(size.width + pad * 2f, size.height + pad * 2f),
                )
            }
            .background(colors.settingsBg),
    ) {
        val layout = introLayout(maxWidth, maxHeight, fontScale)
        AnimatedContent(
            targetState = session.page,
            modifier = Modifier.fillMaxSize(),
            label = "intro page",
            transitionSpec = {
                if (reduced) {
                    EnterTransition.None togetherWith ExitTransition.None
                } else {
                    val dir = IntroFlow.transitionDirection(initialState, targetState)
                    val touchesDemo = initialState == IntroPage.Demo || targetState == IntroPage.Demo
                    val transform =
                        when {
                            touchesDemo && targetState == IntroPage.Demo ->
                                (fadeIn(tween(320, easing = SantiagoMotion.EaseEasing)) +
                                    scaleIn(
                                        tween(420, easing = SantiagoMotion.SpringEasing),
                                        initialScale = 0.97f,
                                    )) togetherWith fadeOut(tween(200))
                            touchesDemo ->
                                (fadeIn(tween(320, easing = SantiagoMotion.EaseEasing)) +
                                    slideInVertically(tween(420, easing = SantiagoMotion.SpringEasing)) {
                                        it / 22
                                    }) togetherWith fadeOut(tween(200))
                            dir >= 0 ->
                                (slideInHorizontally(tween(380, easing = SantiagoMotion.SpringEasing)) { it / 5 } +
                                    fadeIn(tween(260, easing = SantiagoMotion.EaseEasing))) togetherWith
                                    (slideOutHorizontally(tween(340, easing = SantiagoMotion.SpringEasing)) {
                                        -it / 7
                                    } + fadeOut(tween(180)))
                            else ->
                                (slideInHorizontally(tween(380, easing = SantiagoMotion.SpringEasing)) { -it / 5 } +
                                    fadeIn(tween(260, easing = SantiagoMotion.EaseEasing))) togetherWith
                                    (slideOutHorizontally(tween(340, easing = SantiagoMotion.SpringEasing)) { it / 5 } +
                                        fadeOut(tween(180)))
                        }
                    transform.using(SizeTransform(clip = false)).apply {
                        targetContentZIndex = 1f
                    }
                }
            },
        ) { page ->
            when (page) {
                IntroPage.Welcome -> WelcomePage(model, layout, reduced, go)
                IntroPage.Demo -> DemoPage(session, dark, reduced, layout.shape) { go(IntroFlow.toQuestions()) }
                IntroPage.Speed -> SpeedPage(model, layout, reduced, go)
                IntroPage.Access -> AccessPage(model, layout, reduced, go)
            }
        }
    }
}

// ---------- Staggered content entrance (`onboarding.css:34-35`, `--spring`) ----------

@Composable
private fun Modifier.introSectionRise(slot: Int, reduced: Boolean): Modifier {
    val progress = remember { Animatable(if (reduced) 1f else 0f) }
    LaunchedEffect(reduced) {
        if (reduced) {
            progress.snapTo(1f)
        } else if (progress.value < 1f) {
            if (slot > 0) delay(slot * 55L)
            progress.animateTo(1f, tween(durationMillis = 400, easing = SantiagoMotion.SpringEasing))
        }
    }
    return this.graphicsLayer {
        alpha = progress.value
        translationY = (1f - progress.value) * 14.dp.toPx()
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
    centerVertically: Boolean = false,
    layout: IntroLayout? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val colors = santiagoColors
    val density = LocalDensity.current
    val scrollState = rememberScrollState()
    val hPad = layout?.horizontalPadding ?: 16.dp
    val topPad = layout?.topPadding ?: if (shape.short) 14.dp else 28.dp

    Column(Modifier.fillMaxSize().background(colors.settingsBg)) {
        if (top != null) top()
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
            val viewportHeight = maxHeight
            Column(
                modifier =
                    Modifier.fillMaxSize()
                        .verticalScroll(scrollState)
                        .heightIn(min = if (centerVertically) viewportHeight else 0.dp)
                        .padding(horizontal = hPad)
                        .padding(
                            top = if (centerVertically && !shape.short) 12.dp else topPad,
                            bottom = if (centerVertically) 12.dp else 20.dp,
                        ),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = if (centerVertically) Arrangement.Center else Arrangement.Top,
            ) {
                Column(Modifier.widthIn(max = 600.dp).fillMaxWidth(), content = content)
            }
            // Bottom scroll fade (`onboarding.css:47-56`): fades into the buttons while more content remains below
            val fadePx = with(density) { 36.dp.toPx() }.coerceAtLeast(1f)
            Box(
                Modifier.align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .height(32.dp)
                    .graphicsLayer {
                        val remaining = scrollState.maxValue - scrollState.value
                        alpha = (remaining / fadePx).coerceIn(0f, 1f)
                    }
                    .background(Brush.verticalGradient(listOf(Color.Transparent, colors.settingsBg))),
            )
        }
        IntroActions(shape, primary, onPrimary, quiet, onQuiet, hPad)
    }
}

@Composable
internal fun IntroActions(
    shape: IntroShape,
    primary: String,
    onPrimary: () -> Unit,
    quiet: String,
    onQuiet: () -> Unit,
    horizontalPadding: Dp = 16.dp,
) {
    val box =
        Modifier.fillMaxWidth()
            .padding(horizontal = horizontalPadding)
            .padding(top = 10.dp, bottom = if (shape.sideways) 10.dp else 18.dp)
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
        if (shape.sideways) {
            Row(
                box.widthIn(max = 632.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                // The action going forward sits on the right, matching `onboarding.css:249` (`row-reverse`)
                QuietButton(quiet, onQuiet, Modifier.weight(1f))
                PrimaryButton(primary, onPrimary, Modifier.weight(1f))
            }
        } else {
            Column(box.widthIn(max = 632.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                PrimaryButton(primary, onPrimary, Modifier.fillMaxWidth())
                QuietButton(quiet, onQuiet, Modifier.fillMaxWidth())
            }
        }
    }
}

/** Web `.ob-btn.primary` (`onboarding.css:95-97`): `--user-blue` fill, white ink, 14dp radius, 52dp min height. */
@Composable
internal fun PrimaryButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = rememberPressScale(interaction, 0.985f),
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "primaryBtnScale",
        )
    val bg by
        animateColorAsState(
            targetValue = if (pressed) lerpColor(colors.userBlue, Color.Black, 0.18f) else colors.userBlue,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "primaryBtnBg",
        )
    Box(
        modifier =
            modifier
                .heightIn(min = 52.dp)
                .scale(scale)
                .clip(RoundedCornerShape(14.dp))
                .background(bg)
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .padding(horizontal = 16.dp, vertical = 12.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = text,
            color = Color.White,
            fontWeight = FontWeight.SemiBold,
            fontSize = 17.sp,
            lineHeight = 21.sp,
            textAlign = TextAlign.Center,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/**
 * Web `.ob-btn.quiet` (`onboarding.css:98-99`): transparent background, `--accent-ink`, weight 400, 48dp min height.
 */
@Composable
internal fun QuietButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val alpha by
        animateFloatAsState(
            targetValue = if (pressed) 0.55f else 1f,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "quietBtnAlpha",
        )
    Box(
        modifier =
            modifier
                .heightIn(min = 48.dp)
                .clip(RoundedCornerShape(14.dp))
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .padding(horizontal = 16.dp, vertical = 10.dp)
                .alpha(alpha),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = text,
            color = colors.accentInk,
            fontWeight = FontWeight.Normal,
            fontSize = 17.sp,
            lineHeight = 21.sp,
            textAlign = TextAlign.Center,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** Web `.ob-btn.soft` (`onboarding.css:134-135`): `--sp-fill` background, `--bar-text` ink, 52dp min height. */
@Composable
internal fun SoftButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val alpha by
        animateFloatAsState(
            targetValue = if (pressed) 0.7f else 1f,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "softBtnAlpha",
        )
    Box(
        modifier =
            modifier
                .heightIn(min = 52.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(colors.settingsFill)
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .padding(horizontal = 16.dp, vertical = 12.dp)
                .alpha(alpha),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = text,
            color = colors.barText,
            fontWeight = FontWeight.SemiBold,
            fontSize = 17.sp,
            lineHeight = 21.sp,
            textAlign = TextAlign.Center,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** The page's title (`onboarding.css:61`): 16dp horizontal margin, heading for TalkBack, focused when opened. */
@Composable
internal fun IntroHeading(text: String, shape: IntroShape, modifier: Modifier = Modifier) {
    val colors = santiagoColors
    val focus = remember { FocusRequester() }
    Text(
        text = text,
        modifier = modifier.padding(horizontal = 16.dp).semantics { heading() }.focusRequester(focus).focusable(),
        color = colors.barText,
        style =
            MaterialTheme.typography.headlineMedium.copy(
                fontSize = if (shape.sideways) 24.sp else 30.sp,
                lineHeight = if (shape.sideways) 28.sp else 34.5.sp,
                letterSpacing = 0.3.sp,
            ),
        fontWeight = FontWeight.Bold,
    )
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
}

@Composable
internal fun Dim(text: String, modifier: Modifier = Modifier, size: Int = 13) {
    Text(
        text = text,
        modifier = modifier,
        style =
            MaterialTheme.typography.bodyMedium.copy(
                fontSize = size.sp,
                lineHeight = (size * 1.38f).sp,
            ),
        color = santiagoColors.obDim(),
    )
}

@Composable
private fun Step(text: String) {
    val language = languageTagOf(currentTranslationSnapshot().language)
    Text(
        text = text.uppercase(Locale.forLanguageTag(language)),
        modifier = Modifier.padding(start = 16.dp, end = 16.dp, bottom = 6.dp),
        style = MaterialTheme.typography.labelMedium.copy(fontSize = 13.sp, lineHeight = 16.sp),
        letterSpacing = 0.26.sp,
        color = santiagoColors.obDim(),
    )
}

@Composable
private fun Lead(text: String, leadBottom: Dp) {
    Text(
        text = text,
        modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = leadBottom),
        style = MaterialTheme.typography.bodyLarge.copy(fontSize = 17.sp, lineHeight = 24.sp),
        color = santiagoColors.obDim(),
    )
}

/** Web `.set-group` (`index.html:2096`, `onboarding.css:6,23`): `--sp-card`, 20dp radius, 4dp vertical padding. */
@Composable
private fun SettingsGroupCard(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(20.dp),
        color = santiagoColors.settingsCard,
    ) {
        Column(Modifier.padding(vertical = 4.dp), content = content)
    }
}

@Composable
private fun IntroDivider(withIconInset: Boolean) {
    HorizontalDivider(
        modifier = Modifier.padding(start = if (withIconInset) 62.dp else 16.dp),
        thickness = 0.5.dp,
        color = santiagoColors.hair,
    )
}

// ---------- Welcome ----------

@Composable
private fun WelcomePage(model: Planner, layout: IntroLayout, reduced: Boolean, go: (IntroStep) -> Unit) {
    IntroFrame(
        shape = layout.shape,
        primary = tr("Yes, show me"),
        onPrimary = { go(IntroFlow.showDemo()) },
        quiet = tr("Skip demo"),
        onQuiet = { go(IntroFlow.toQuestions()) },
        centerVertically = true,
        layout = layout,
        top = {
            Box(
                modifier =
                    Modifier.fillMaxWidth()
                        .padding(horizontal = layout.horizontalPadding)
                        .padding(top = if (layout.shape.short) 4.dp else 8.dp),
                contentAlignment = Alignment.Center,
            ) {
                Row(
                    modifier = Modifier.widthIn(max = 600.dp).fillMaxWidth(),
                    horizontalArrangement = Arrangement.End,
                ) {
                    LanguageChooserPill(
                        languageCode = model.settings.language,
                        reduced = reduced,
                        onClick = { model.push(Panel.Language) },
                    )
                }
            }
        },
    ) {
        val artModifier =
            if (layout.shape.sideways) {
                Modifier.height(layout.artMaxHeight)
            } else {
                Modifier.fillMaxWidth().heightIn(max = layout.artMaxHeight)
            }
        WelcomeArt(
            modifier = Modifier.align(Alignment.CenterHorizontally).introSectionRise(0, reduced).then(artModifier),
        )
        Spacer(Modifier.height(if (layout.shape.short) 14.dp else 28.dp))
        Column(Modifier.introSectionRise(1, reduced)) {
            IntroHeading(tr("Want to see what the app can do for you?"), layout.shape)
            Lead(
                text =
                    tr(
                        "Walk to the tram, ride one stop and walk to Bern main station, guided by the app. About half a minute.",
                    ),
                leadBottom = if (layout.shape.short) 6.dp else 8.dp,
            )
        }
    }
}

@Composable
private fun LanguageChooserPill(languageCode: String, reduced: Boolean, onClick: () -> Unit) {
    val colors = santiagoColors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = rememberPressScale(interaction, 0.96f),
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "langPillScale",
        )
    val bg by
        animateColorAsState(
            targetValue = if (pressed) colors.settingsFill else colors.settingsCard,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "langPillBg",
        )
    Row(
        modifier =
            Modifier.heightIn(min = 44.dp)
                .scale(scale)
                .clip(RoundedCornerShape(22.dp))
                .border(0.5.dp, colors.hair, RoundedCornerShape(22.dp))
                .background(bg)
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .padding(horizontal = 14.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        GlyphIcon(
            path = WebIcons.Language,
            tint = colors.accentInk,
            modifier = Modifier.size(18.dp),
            stroke = 1.9f,
        )
        Text(
            text = tr("Language") + " · " + languageName(languageCode),
            color = colors.accentInk,
            fontSize = 15.sp,
            lineHeight = 19.sp,
            fontWeight = FontWeight.Medium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

private fun languageName(code: String): String {
    val locale = Locale.forLanguageTag(languageTagOf(code))
    return locale.getDisplayName(locale).replaceFirstChar { it.titlecase(locale) }
}

// ---------- Question 1: walking speed ----------

@Composable
private fun SpeedPage(model: Planner, layout: IntroLayout, reduced: Boolean, go: (IntroStep) -> Unit) {
    val settings = model.settings
    val prefs = settings.prefs
    val picked = IntroChoices.nearestSpeed(prefs.walkKmh)
    IntroFrame(
        shape = layout.shape,
        primary = tr("Next"),
        onPrimary = { go(IntroFlow.forward(IntroPage.Speed)) },
        quiet = tr("Back"),
        onQuiet = { go(IntroFlow.back(IntroPage.Speed)) },
        layout = layout,
    ) {
        Column(Modifier.introSectionRise(0, reduced)) {
            Step(tr("Question 1 of 2"))
            IntroHeading(tr("How fast do you walk?"), layout.shape)
            Lead(tr("Used for every walk. Not sure? Leave it on Normal."), layout.leadBottom)
        }
        SettingsGroupCard(Modifier.introSectionRise(1, reduced)) {
            Column(Modifier.selectableGroup()) {
                IntroChoices.speeds.forEachIndexed { i, speed ->
                    if (i > 0) IntroDivider(withIconInset = false)
                    SpeedChoiceRow(
                        speed = speed,
                        selected = i == picked,
                        largeType = layout.largeType,
                        reduced = reduced,
                        onSelect = { settings.update(IntroChoices.chooseSpeed(settings.prefs, i)) },
                    )
                }
            }
        }
        Spacer(Modifier.height(16.dp))
        SettingsGroupCard(Modifier.introSectionRise(2, reduced)) {
            IntroSwitchRow(
                title = tr("Adjust to how I walk"),
                note = tr("Measures your pace and sets the speed for you. Stays on this device."),
                checked = prefs.autoSpeed,
                reduced = reduced,
                onChange = { settings.update(settings.prefs.copy(autoSpeed = it)) },
            )
        }
        if (prefs.autoSpeed) {
            Spacer(Modifier.height(8.dp))
        }
    }
}

@Composable
private fun SpeedChoiceRow(
    speed: SpeedChoice,
    selected: Boolean,
    largeType: Boolean,
    reduced: Boolean,
    onSelect: () -> Unit,
) {
    val colors = santiagoColors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg by
        animateColorAsState(
            targetValue = if (pressed) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "speedRowBg",
        )
    val kmhText = IntroChoices.formatKmh(speed.kmh)

    Row(
        modifier =
            Modifier.fillMaxWidth()
                .background(bg)
                .selectable(
                    selected = selected,
                    interactionSource = interaction,
                    indication = null,
                    role = Role.RadioButton,
                    onClick = onSelect,
                )
                .heightIn(min = 60.dp)
                .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                text = tr(speed.label),
                style = MaterialTheme.typography.bodyLarge.copy(fontSize = 17.sp, lineHeight = 21.sp),
                fontWeight = FontWeight.Normal,
                color = colors.barText,
            )
            if (speed.note.isNotEmpty()) {
                Dim(tr(speed.note), Modifier.padding(top = 2.dp), size = 13)
            }
            if (largeType) {
                Text(
                    text = kmhText,
                    modifier = Modifier.padding(top = 3.dp),
                    style =
                        MaterialTheme.typography.bodyMedium.copy(
                            fontSize = 15.sp,
                            lineHeight = 19.sp,
                            fontFeatureSettings = "tnum",
                        ),
                    color = colors.obDim(),
                )
            }
        }
        if (!largeType) {
            Text(
                text = kmhText,
                style =
                    MaterialTheme.typography.bodyMedium.copy(
                        fontSize = 15.sp,
                        lineHeight = 19.sp,
                        fontFeatureSettings = "tnum",
                    ),
                color = colors.obDim(),
                maxLines = 1,
                softWrap = false,
            )
        }
        IntroSpeedCheck(selected = selected, reduced = reduced)
    }
}

// ---------- Question 2: access needs ----------

@Composable
private fun AccessPage(model: Planner, layout: IntroLayout, reduced: Boolean, go: (IntroStep) -> Unit) {
    val settings = model.settings
    val prefs: Preferences = settings.prefs
    IntroFrame(
        shape = layout.shape,
        primary = tr("Open the map"),
        onPrimary = { go(IntroFlow.forward(IntroPage.Access)) },
        quiet = tr("Back"),
        onQuiet = { go(IntroFlow.back(IntroPage.Access)) },
        layout = layout,
    ) {
        Column(Modifier.introSectionRise(0, reduced)) {
            Step(tr("Question 2 of 2"))
            IntroHeading(tr("Is there anything the app should plan around?"), layout.shape)
            Lead(tr("Switch on what applies to you."), layout.leadBottom)
        }
        SettingsGroupCard(Modifier.introSectionRise(1, reduced)) {
            Need.entries.forEachIndexed { i, need ->
                if (i > 0) IntroDivider(withIconInset = true)
                IntroSwitchRow(
                    title = tr(need.title),
                    note = if (need.note.isEmpty()) "" else tr(need.note),
                    checked = need.shownOn(prefs),
                    enabled = !need.impliedIn(prefs),
                    reduced = reduced,
                    leadingIcon = { IntroNeedTile(need) },
                    onChange = { settings.update(need.toggled(settings.prefs)) },
                )
            }
        }
        Column(Modifier.introSectionRise(2, reduced)) {
            Spacer(Modifier.height(12.dp))
            Dim(
                text = tr("Stays on this device. Change it anytime in Settings."),
                modifier = Modifier.padding(horizontal = 16.dp),
                size = 13,
            )
            Spacer(Modifier.height(8.dp))
            Dim(
                text = tr("You can type a starting point or allow location when you need it."),
                modifier = Modifier.padding(horizontal = 16.dp),
                size = 13,
            )
        }
    }
}

/**
 * Web `.set-row` switch row (`index.html:2103-2145`, `onboarding.css:124-127`): the whole row toggles the iOS-style
 * [SantiagoSwitch], and a need included in a stricter one shows on while dimming the whole row to 0.5 opacity (without
 * double-dimming the switch inside it).
 */
@Composable
private fun IntroSwitchRow(
    title: String,
    note: String,
    checked: Boolean,
    enabled: Boolean = true,
    reduced: Boolean = false,
    leadingIcon: (@Composable () -> Unit)? = null,
    onChange: (Boolean) -> Unit,
) {
    val colors = santiagoColors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg by
        animateColorAsState(
            targetValue = if (pressed && enabled) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "introSwitchRowBg",
        )
    val rowAlpha by
        animateFloatAsState(
            targetValue = if (enabled) 1f else 0.5f,
            animationSpec = if (reduced) snap() else tween(200, easing = SantiagoMotion.EaseEasing),
            label = "introSwitchRowAlpha",
        )
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .background(bg)
                .toggleable(
                    value = checked,
                    enabled = enabled,
                    role = Role.Switch,
                    interactionSource = interaction,
                    indication = null,
                    onValueChange = onChange,
                )
                .alpha(rowAlpha)
                .heightIn(min = 60.dp)
                .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        if (leadingIcon != null) leadingIcon()
        Column(Modifier.weight(1f)) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodyLarge.copy(fontSize = 17.sp, lineHeight = 21.sp),
                fontWeight = FontWeight.Normal,
                color = colors.barText,
            )
            if (note.isNotEmpty()) {
                Dim(note, Modifier.padding(top = 2.dp), size = 13)
            }
        }
        // Row already dims to 0.5 when disabled (`onboarding.css:126-127`: `.set-row .switch:disabled { opacity: 1 }`)
        SantiagoSwitch(
            checked = checked,
            onCheckedChange = null,
            enabled = true,
            pressed = pressed && enabled,
        )
    }
}
