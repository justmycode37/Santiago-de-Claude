package app.omniroute.santiago.intro

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.i18n.languageTagOf
import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.map.MapCamera
import app.omniroute.santiago.map.SantiagoMap
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.santiagoColors
import app.omniroute.santiago.ui.tr
import java.util.Locale
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** A map that has not come by then is not coming: the demo goes on as a drawing. */
private const val LOAD_MS = 12_000L
private const val OFFLINE_LOAD_MS = 3_800L
private val PlanFillEasing = CubicBezierEasing(0.3f, 0.1f, 0.3f, 1f)
private val PuckPulseEasing = CubicBezierEasing(0f, 0f, 0.58f, 1f)
private val cameraIds = AtomicLong(System.currentTimeMillis() shl 8)

/** true: the demo draws its journey without the map (as in previews). For UI tests that run without OpenGL. */
internal val LocalDemoWithoutMap = staticCompositionLocalOf { false }

private fun isDeviceOffline(context: Context): Boolean = runCatching {
    val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
    val network = cm.activeNetwork ?: return true
    val caps = cm.getNetworkCapabilities(network) ?: return true
    !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
}
    .getOrDefault(false)

/**
 * The demo (`docs/onboarding.md`, "The demo"): a short journey in Bern on a tilted map, in three acts, above a bar that
 * shows the act, supports tapping/scrubbing across the three acts, and offers a button ("Skip the demo", becoming
 * "Next" on arrival). With reduced motion nothing moves by itself: the button reads "Next" and each press shows the
 * next act as a still picture. Holding a finger on the picture plays it twice as fast. Where there is no OpenGL
 * (previews, tests), or the map does not come in time, the same journey is drawn instead of the map so the demo never
 * blocks on the network.
 */
@Composable
internal fun DemoPage(session: IntroSession, dark: Boolean, reduced: Boolean, shape: IntroShape, onDone: () -> Unit) {
    val colors = santiagoColors
    val context = LocalContext.current
    val inspection = LocalInspectionMode.current || LocalDemoWithoutMap.current
    val run = session.run
    var mapReady by remember(run) { mutableStateOf(false) }
    var sketch by remember(run) { mutableStateOf(inspection) }
    var minRead by remember(run) { mutableStateOf(session.demoShown) }
    var fast by remember(run) { mutableStateOf(false) }
    var scrubbing by remember(run) { mutableStateOf(false) }
    val arrived = session.demoArrived
    val shown = session.demoShown

    // The trip at a glance covers the map until it is there, and for long enough to be read
    LaunchedEffect(run) {
        if (!minRead) {
            delay(if (reduced) 400 else 3800)
            minRead = true
        }
    }
    LaunchedEffect(run) {
        val offline = isDeviceOffline(context)
        delay(if (offline) OFFLINE_LOAD_MS else LOAD_MS)
        if (!mapReady) sketch = true
    }
    LaunchedEffect(run, minRead, mapReady, sketch) {
        if (!shown && minRead && (mapReady || sketch)) {
            delay(if (reduced) 0 else 350) // a few frames of the finished map, behind the cover
            session.demoShown = true
        }
    }
    // The journey plays on its own clock; holding the picture doubles pace, and scrubbing pauses auto-advance while
    // held
    LaunchedEffect(run, shown, reduced, arrived, scrubbing) {
        if (!shown || reduced || arrived || scrubbing) return@LaunchedEffect
        if (session.demoMs == 0.0) delay(700) // the cover has faded
        while (session.demoMs < DemoScript.endAt) {
            val clock = DemoClock(session.demoMs)
            var last = 0L
            while (clock.ms < DemoScript.endAt) {
                withFrameNanos { now ->
                    clock.ms = session.demoMs
                    clock.fast = fast
                    if (last != 0L) session.demoMs = clock.advance((now - last) / 1e6)
                    last = now
                }
            }
            fast = false
            delay(400)
            if (session.demoMs >= DemoScript.endAt) {
                session.demoArrived = true
                break
            }
        }
    }

    val frame =
        when {
            reduced -> DemoScript.still(session.still)
            else -> DemoScript.frame(session.demoMs)
        }
    val act = if (!shown) 1 else frame.act
    val ride = rememberRideColors()
    val skip = remember { FocusRequester() }
    LaunchedEffect(arrived) { if (arrived) runCatching { skip.requestFocus() } }

    Column(Modifier.fillMaxSize().background(colors.settingsBg)) {
        Text(
            text = tr("The demo: a walk, a tram ride and a walk in Bern"),
            modifier = Modifier.size(1.dp).semantics { heading() },
            color = Color.Transparent,
            fontSize = 1.sp,
        )
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
            val density = LocalDensity.current
            val topInset = demoTopInset(maxHeight.value)
            val youAt = { size: Size -> puckPoint(size, density.density, topInset) }
            if (!sketch) {
                DemoMap(frame, dark, topInset.dp, onReady = { mapReady = true }, onFail = { sketch = true })
            } else {
                DemoSketch(frame, ride.line(dark), youAt)
            }
            Puck(frame.onTram, reduced, inspection, ride, youAt)
            if (!sketch) {
                Text(
                    text = "© swisstopo · © OpenStreetMap",
                    modifier =
                        Modifier.align(Alignment.BottomStart)
                            .padding(8.dp)
                            .background(if (dark) Color(0xCC14161A) else Color(0xD9FFFFFF), RoundedCornerShape(8.dp))
                            .padding(horizontal = 6.dp, vertical = 1.dp),
                    color = if (dark) Color.White else Color(0xFF30333A),
                    fontSize = 10.sp,
                    lineHeight = 14.sp,
                )
            }
            // A touch on the picture does not move the map: while held, the journey runs twice as fast
            Box(
                Modifier.fillMaxSize().pointerInput(reduced) {
                    awaitEachGesture {
                        awaitFirstDown(requireUnconsumed = false).consume()
                        if (!reduced) fast = true
                        try {
                            while (true) {
                                val event = awaitPointerEvent()
                                event.changes.forEach { it.consume() }
                                if (event.changes.none { it.pressed }) break
                            }
                        } finally {
                            fast = false
                        }
                    }
                },
            ) {
                if (!reduced && shown && !arrived) {
                    HoldButton(fast, { fast = !fast }, Modifier.align(Alignment.CenterEnd))
                }
            }
            val cover by
                animateFloatAsState(
                    targetValue = if (shown) 0f else 1f,
                    animationSpec = if (reduced) snap() else tween(700),
                    label = "cover",
                )
            if (cover > 0f) {
                PlanCover(reduced, shape, Modifier.graphicsLayer { alpha = cover })
            } else {
                StatusCard(frame.card, dark, reduced, ride, Modifier.align(Alignment.TopCenter))
            }
        }
        Column(
            Modifier.fillMaxWidth()
                .widthIn(max = 632.dp)
                .align(Alignment.CenterHorizontally)
                .padding(horizontal = 16.dp)
                .padding(top = 12.dp, bottom = if (shape.sideways) 10.dp else 18.dp),
        ) {
            ActsBar(
                act = act,
                demoMs = session.demoMs,
                shown = shown,
                arrived = arrived,
                reduced = reduced,
                onSelectAct = { targetAct ->
                    if (!mapReady) sketch = true
                    fast = false
                    session.jumpToAct(targetAct, reduced)
                },
                onScrubStart = {
                    if (!mapReady) sketch = true
                    fast = false
                    scrubbing = true
                },
                onScrub = { fraction ->
                    if (!mapReady) sketch = true
                    session.scrubTo(fraction.toDouble(), reduced)
                },
                onScrubEnd = {
                    scrubbing = false
                },
            )
            Spacer(Modifier.height(8.dp))
            val label =
                when {
                    arrived || reduced -> tr("Next")
                    else -> tr("Skip the demo")
                }
            val press = {
                when {
                    arrived -> onDone()
                    reduced ->
                        if (shown) {
                            if (session.still < 3) session.still++
                            if (session.still == 3) session.demoArrived = true
                        } else {
                            if (!mapReady) sketch = true
                            session.demoShown = true
                        }
                    else -> onDone()
                }
            }
            val buttonModifier = Modifier.fillMaxWidth().focusRequester(skip)
            if (arrived) {
                PrimaryButton(label, press, buttonModifier)
            } else {
                SoftButton(label, press, buttonModifier)
            }
        }
    }
}

/** Tram 9's colours as the map draws its ride (journeys/LineColors.kt), with the web's red until they are known. */
internal data class RideColors(val bg: Color, val fg: Color, val light: Color, val night: Color) {
    fun line(dark: Boolean) = if (dark) night else light
}

@Composable
private fun rememberRideColors(): RideColors = remember {
    fun parse(hex: String, fallback: Color) = runCatching {
        Color(android.graphics.Color.parseColor(hex))
    }
        .getOrDefault(fallback)
    runCatching {
            val c = lineColors(DemoJourney.line)
            RideColors(parse(c.bg, ArtRed), parse(c.fg, Color.White), parse(c.line, ArtRed), parse(c.dline, ArtRed))
        }
        .getOrDefault(RideColors(ArtRed, Color.White, ArtRed, ArtRed))
}

@Composable
private fun DemoMap(frame: DemoFrame, dark: Boolean, topInset: Dp, onReady: () -> Unit, onFail: () -> Unit) {
    val camera =
        remember(frame) {
            MapCamera(
                cameraIds.incrementAndGet(),
                DemoRoute.coordOf(frame.you),
                frame.zoom,
                (frame.bearing % 360 + 360) % 360,
                DemoScript.PITCH,
                animate = false,
            )
        }
    SantiagoMap(
        modifier = Modifier.fillMaxSize(),
        dark = dark,
        journey = DemoJourney.journey,
        camera = camera,
        topInset = topInset,
        bottomInset = 0.dp,
        onFailure = { onFail() },
        onMapReady = onReady,
        rotateGestures = false,
        activeLeg = frame.act - 1,
        buildings = true,
        showAttribution = false,
        stations3d = false,
        relief = false,
    )
}

/** You on the map: the blue dot of your position, which becomes tram 9's badge once the app knows you are on it. */
@Composable
private fun Puck(onTram: Boolean, reduced: Boolean, inspection: Boolean, ride: RideColors, at: (Size) -> Offset) {
    val spec = if (reduced) snap<Float>() else tween(560, easing = SantiagoMotion.BounceEasing)
    val tram by animateFloatAsState(if (onTram) 1f else 0f, spec, label = "tram")
    val pulse =
        if (reduced || inspection) 0f
        else
            rememberInfiniteTransition(label = "pulse")
                .animateFloat(
                    initialValue = 0f,
                    targetValue = 1f,
                    animationSpec = infiniteRepeatable(tween(1800, easing = PuckPulseEasing), RepeatMode.Restart),
                    label = "pulse",
                )
                .value
    val density = LocalDensity.current
    val badgeFontSp = (17f / density.fontScale.coerceAtLeast(1f) * density.fontScale.coerceAtMost(1.2f)).sp

    Box(Modifier.fillMaxSize().clearAndSetSemantics {}) {
        Box(
            Modifier.layout { measurable, constraints ->
                val placeable = measurable.measure(Constraints())
                val p = at(Size(constraints.maxWidth.toFloat(), constraints.maxHeight.toFloat()))
                layout(constraints.maxWidth, constraints.maxHeight) {
                    placeable.place((p.x - placeable.width / 2f).toInt(), (p.y - placeable.height / 2f).toInt())
                }
            },
            contentAlignment = Alignment.Center,
        ) {
            Box(
                Modifier.size(48.dp)
                    .graphicsLayer {
                        val dotVis = (1f - tram).coerceIn(0f, 1f)
                        alpha = dotVis * (0.4f * (1f - pulse))
                        scaleX = 0.45f + 0.8f * pulse
                        scaleY = scaleX
                    }
                    .background(You, CircleShape),
            )
            Box(
                Modifier.size(22.dp)
                    .graphicsLayer {
                        val dotVis = (1f - tram).coerceIn(0f, 1f)
                        alpha = dotVis
                        scaleX = (1f - 0.6f * tram).coerceAtLeast(0.2f)
                        scaleY = scaleX
                    }
                    .shadow(4.dp, CircleShape, clip = false)
                    .background(Color.White, CircleShape)
                    .padding(3.5.dp)
                    .background(You, CircleShape),
            )
            Row(
                Modifier.graphicsLayer {
                        alpha = tram.coerceIn(0f, 1f)
                        val s = (0.3f + 0.7f * tram).coerceAtLeast(0.2f)
                        scaleX = s
                        scaleY = s
                    }
                    .shadow(8.dp, RoundedCornerShape(21.dp), clip = false)
                    .background(Color.White, RoundedCornerShape(21.dp))
                    .padding(3.dp)
                    .background(ride.bg, RoundedCornerShape(18.dp))
                    .heightIn(min = 36.dp)
                    .padding(start = 8.dp, end = 11.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                DemoGlyph(DemoGlyphKind.Tram, ride.fg, Modifier.size(20.dp))
                Spacer(Modifier.width(4.dp))
                Text(
                    DemoRoute.LINE,
                    color = ride.fg,
                    fontWeight = FontWeight.Bold,
                    fontSize = badgeFontSp,
                    lineHeight = badgeFontSp,
                )
            }
        }
    }
}

private fun DemoCard.kind(): String =
    when (this) {
        DemoCard.Walk1,
        DemoCard.Walk3 -> "walk"
        DemoCard.Waiting -> "wait"
        DemoCard.Riding -> "tram"
        DemoCard.There,
        DemoCard.Done -> "off"
    }

/** What the app tells you at this moment of the journey (`onboarding.css:143-164`). TalkBack hears each new one. */
@Composable
private fun StatusCard(card: DemoCard, dark: Boolean, reduced: Boolean, ride: RideColors, modifier: Modifier) {
    val bg = if (dark) Color(0xFFF2F3F5) else Ink
    val ink = if (dark) Ink else Color.White
    val ring = if (dark) Color(0xFF0B0D10) else Color.White.copy(alpha = 0.92f)
    val title = tr(card.title)
    val detail = tr(card.detail)
    val kind = card.kind()
    val (glyph, tint) =
        when (kind) {
            "walk" -> DemoGlyphKind.Walk to You
            "wait" -> DemoGlyphKind.Wait to ObRail
            "tram" -> DemoGlyphKind.Tram to ride.bg
            else -> DemoGlyphKind.Off to You
        }
    val circle by animateColorAsState(tint, if (reduced) snap() else tween(450), label = "cardIconBg")

    Row(
        modifier
            .fillMaxWidth()
            .padding(12.dp)
            .widthIn(max = 560.dp)
            .shadow(if (dark) 12.dp else 10.dp, RoundedCornerShape(20.dp), clip = false)
            .border(1.5.dp, ring, RoundedCornerShape(20.dp))
            .background(bg, RoundedCornerShape(20.dp))
            .padding(start = 9.dp, end = 14.dp, top = 9.dp, bottom = 9.dp)
            .clearAndSetSemantics {
                liveRegion = LiveRegionMode.Polite
                contentDescription = "$title. $detail"
            },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.size(40.dp).background(circle, CircleShape), contentAlignment = Alignment.Center) {
            AnimatedContent(
                targetState = glyph to (kind == "tram"),
                label = "cardGlyph",
                transitionSpec = {
                    if (reduced) EnterTransition.None togetherWith ExitTransition.None
                    else
                        (fadeIn(tween(220)) +
                            scaleIn(tween(260, easing = SantiagoMotion.SpringEasing), 0.8f)) togetherWith
                            (fadeOut(tween(140)) + scaleOut(tween(140), 0.8f))
                },
            ) { (g, isTram) ->
                DemoGlyph(g, if (isTram) ride.fg else Color.White, Modifier.size(23.dp))
            }
        }
        Spacer(Modifier.width(11.dp))
        AnimatedContent(
            targetState = card,
            modifier = Modifier.weight(1f),
            label = "cardText",
            transitionSpec = {
                if (reduced) EnterTransition.None togetherWith ExitTransition.None
                else
                    (fadeIn(tween(260)) +
                        slideInVertically(tween(320, easing = SantiagoMotion.SpringEasing)) { it / 4 }) togetherWith
                        fadeOut(tween(140))
            },
        ) { shown ->
            Column {
                Text(
                    text = tr(shown.title),
                    color = ink,
                    fontWeight = FontWeight.Bold,
                    fontSize = 15.5.sp,
                    letterSpacing = (-0.15).sp,
                    lineHeight = 19.sp,
                )
                Spacer(Modifier.height(3.dp))
                Text(
                    text = tr(shown.detail),
                    color = ink.copy(alpha = 0.8f),
                    fontSize = 13.sp,
                    lineHeight = 16.5.sp,
                )
            }
        }
    }
}

/**
 * Hold to go faster (`onboarding.css:210-226`), where the thumb rests. TalkBack switches it on and off with a double
 * tap.
 */
@Composable
private fun HoldButton(fast: Boolean, toggle: () -> Unit, modifier: Modifier) {
    val label = tr("Hold to play twice as fast")
    val on = tr("On")
    val off = tr("Off")
    val scale by
        animateFloatAsState(
            targetValue = if (fast) 1.08f else 1f,
            animationSpec = tween(200, easing = SantiagoMotion.SpringEasing),
            label = "holdScale",
        )
    val fill by
        animateColorAsState(
            targetValue = if (fast) You else Ink.copy(alpha = 0.62f),
            animationSpec = tween(200, easing = SantiagoMotion.EaseEasing),
            label = "holdFill",
        )
    Column(
        modifier
            .padding(end = 10.dp)
            .graphicsLayer {
                scaleX = scale
                scaleY = scale
            }
            .widthIn(min = 58.dp)
            .heightIn(min = 68.dp)
            .shadow(6.dp, RoundedCornerShape(20.dp), clip = false)
            .border(1.5.dp, Color.White.copy(alpha = 0.55f), RoundedCornerShape(20.dp))
            .background(fill, RoundedCornerShape(20.dp))
            .padding(horizontal = 8.dp, vertical = 6.dp)
            .semantics {
                contentDescription = label
                role = Role.Button
                stateDescription = if (fast) on else off
                onClick(label) {
                    toggle()
                    true
                }
            },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        DemoGlyph(DemoGlyphKind.Fast, Color.White, Modifier.size(26.dp))
        Spacer(Modifier.height(1.dp))
        Text(
            text = if (fast) "${DemoClock.FAST.toInt()}×" else tr("Hold"),
            color = Color.White,
            fontSize = if (fast) 13.sp else 12.sp,
            fontWeight = if (fast) FontWeight.Bold else FontWeight.SemiBold,
            lineHeight = 14.sp,
        )
    }
}

/**
 * Where the journey is: walk, tram, walk (`onboarding.css:229-233`), with interactive act tapping and horizontal demo
 * scrubbing.
 */
@Composable
private fun ActsBar(
    act: Int,
    demoMs: Double,
    shown: Boolean,
    arrived: Boolean,
    reduced: Boolean,
    onSelectAct: (Int) -> Unit,
    onScrubStart: () -> Unit,
    onScrub: (Float) -> Unit,
    onScrubEnd: () -> Unit,
) {
    val colors = santiagoColors
    val names = listOf(tr("Walk to the stop"), tr("Tram 9"), tr("Walk to the station"))
    val weights = listOf(DemoScript.ACT_1_WEIGHT, DemoScript.ACT_2_WEIGHT, DemoScript.ACT_3_WEIGHT)
    val activeColor = if (colors.isDark) colors.accentInk else colors.userBlue
    val idleColor = colors.settingsFill
    val dimInk = colors.obDim()

    val barProgress =
        when {
            reduced ->
                when (act) {
                    1 -> 0f
                    2 -> 0.5f
                    else -> 1f
                }
            arrived -> 1f
            !shown -> 0f
            else -> DemoScript.barFractionForMs(demoMs)
        }

    Row(
        modifier =
            Modifier.fillMaxWidth()
                .testTag("demo-scrub")
                .semantics {
                    progressBarRangeInfo = ProgressBarRangeInfo(current = barProgress, range = 0f..1f)
                    setProgress { value ->
                        onScrub(value.coerceIn(0f, 1f))
                        true
                    }
                }
                .pointerInput(reduced) {
                    detectHorizontalDragGestures(
                        onDragStart = { start ->
                            onScrubStart()
                            val w = size.width.coerceAtLeast(1)
                            onScrub((start.x / w).coerceIn(0f, 1f))
                        },
                        onDragEnd = { onScrubEnd() },
                        onDragCancel = { onScrubEnd() },
                        onHorizontalDrag = { change, _ ->
                            change.consume()
                            val w = size.width.coerceAtLeast(1)
                            onScrub((change.position.x / w).coerceIn(0f, 1f))
                        },
                    )
                },
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        names.forEachIndexed { i, name ->
            val actNumber = i + 1
            val isCurrent = actNumber == act
            val fillFraction =
                when {
                    !shown -> if (actNumber == 1) 1f else 0f
                    reduced || arrived -> if (actNumber <= act) 1f else 0f
                    actNumber < act -> 1f
                    actNumber > act -> 0f
                    else -> DemoScript.actProgress(demoMs, actNumber)
                }
            val litBase by
                animateColorAsState(
                    targetValue =
                        if (actNumber <= act) activeColor.copy(alpha = if (fillFraction >= 0.99f) 1f else 0.34f)
                        else idleColor,
                    animationSpec = if (reduced) snap() else tween(260),
                    label = "actRailBase",
                )
            Column(
                modifier =
                    Modifier.weight(weights[i])
                        .heightIn(min = 44.dp)
                        .clickable(
                            role = Role.Tab,
                            interactionSource = remember { MutableInteractionSource() },
                            indication = null,
                            onClick = { onSelectAct(actNumber) },
                        )
                        .semantics { selected = isCurrent }
                        .drawBehind {
                            val railH = 3.dp.toPx()
                            val r = CornerRadius(railH / 2f, railH / 2f)
                            drawRoundRect(idleColor, size = Size(size.width, railH), cornerRadius = r)
                            drawRoundRect(litBase, size = Size(size.width, railH), cornerRadius = r)
                            if (fillFraction > 0f) {
                                drawRoundRect(
                                    activeColor,
                                    size = Size(size.width * fillFraction.coerceIn(0f, 1f), railH),
                                    cornerRadius = r,
                                )
                            }
                        }
                        .padding(top = 10.dp, bottom = 4.dp),
            ) {
                Text(
                    text = name,
                    fontSize = 12.sp,
                    lineHeight = 15.sp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    fontWeight = if (isCurrent) FontWeight.SemiBold else FontWeight.Normal,
                    color = if (isCurrent) colors.barText else dimInk,
                )
            }
        }
    }
}

private data class PlanLeg(val kind: DemoGlyphKind, val title: String, val detail: String, val tram: Boolean)

/**
 * Before act 1 (`onboarding.css:182-207`): the trip at a glance, over the map while it loads behind it. Comes in
 * slowly, leg by leg, with growing vertical connector lines joining the three circles.
 */
@Composable
private fun PlanCover(reduced: Boolean, shape: IntroShape, modifier: Modifier) {
    val colors = santiagoColors
    val dimInk = colors.obDim()
    val language = languageTagOf(currentTranslationSnapshot().language)
    val legs =
        listOf(
            PlanLeg(DemoGlyphKind.Walk, tr("Walk to the tram"), tr("Across Hirschengraben to platform B, 40 m"), false),
            PlanLeg(DemoGlyphKind.Tram, tr("Tram 9"), tr("One stop to Bern, Bahnhof"), true),
            PlanLeg(
                DemoGlyphKind.Walk,
                tr("Walk to the station"),
                tr("Under the Baldachin to the main entrance, 100 m"),
                false,
            ),
        )
    // Each part rises in after its own delay (ms), and each connecting rail grows down behind it, matching
    // onboarding.css
    val riseDelays = listOf(0L, 150L, 700L, 1500L, 2300L)
    val growDelays = listOf(1200L, 2000L)
    val rise = remember { riseDelays.map { Animatable(if (reduced) 1f else 0f) } }
    val grow = remember { growDelays.map { Animatable(if (reduced) 1f else 0f) } }
    val bar = remember { Animatable(if (reduced) 1f else 0f) }

    LaunchedEffect(reduced) {
        if (reduced) {
            rise.forEach { it.snapTo(1f) }
            grow.forEach { it.snapTo(1f) }
            bar.snapTo(1f)
            return@LaunchedEffect
        }
        riseDelays.forEachIndexed { i, d ->
            launch {
                delay(d)
                rise[i].animateTo(1f, tween(if (i == 0) 1000 else 1100, easing = SantiagoMotion.SpringEasing))
            }
        }
        growDelays.forEachIndexed { i, d ->
            launch {
                delay(d)
                grow[i].animateTo(1f, tween(900, easing = SantiagoMotion.EaseEasing))
            }
        }
        bar.animateTo(1f, tween(4200, easing = PlanFillEasing))
    }

    fun Modifier.risen(i: Int) = graphicsLayer {
        alpha = rise[i].value
        translationY = (1f - rise[i].value) * 16.dp.toPx()
    }

    val legGap = if (shape.short) 14.dp else 26.dp
    val ride = rememberRideColors()
    val barFillColor = if (colors.isDark) colors.accentInk else colors.userBlue

    Box(
        modifier.fillMaxSize().background(colors.settingsBg).pointerInput(Unit) {},
        contentAlignment = Alignment.Center,
    ) {
        Column(
            Modifier.widthIn(max = 600.dp)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 24.dp, vertical = if (shape.short) 14.dp else 24.dp),
        ) {
            Text(
                text = tr("Your trip").uppercase(Locale.forLanguageTag(language)),
                modifier = Modifier.risen(0),
                style = MaterialTheme.typography.labelMedium.copy(fontSize = 13.sp, lineHeight = 16.sp),
                letterSpacing = 0.26.sp,
                color = dimInk,
            )
            Spacer(Modifier.height(6.dp))
            Text(
                text = tr("Hirschengraben to Bern main station"),
                modifier = Modifier.risen(1).semantics { heading() },
                color = colors.barText,
                fontSize = if (shape.short) 22.sp else 28.sp,
                lineHeight = if (shape.short) 26.sp else 32.sp,
                letterSpacing = 0.28.sp,
                fontWeight = FontWeight.Bold,
            )
            Spacer(Modifier.height(if (shape.short) 14.dp else 26.dp))
            legs.forEachIndexed { i, leg ->
                Row(
                    modifier =
                        Modifier.fillMaxWidth().height(IntrinsicSize.Min).risen(i + 2).semantics(
                            mergeDescendants = true,
                        ) {},
                    verticalAlignment = Alignment.Top,
                ) {
                    Column(
                        modifier = Modifier.width(46.dp).fillMaxHeight(),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Box(
                            modifier =
                                Modifier.size(46.dp)
                                    .background(if (leg.tram) ride.bg else colors.userBlue, CircleShape),
                            contentAlignment = Alignment.Center,
                        ) {
                            DemoGlyph(
                                kind = leg.kind,
                                tint = if (leg.tram) ride.fg else Color.White,
                                modifier = Modifier.size(25.dp),
                            )
                        }
                        if (i < legs.lastIndex) {
                            Box(
                                modifier =
                                    Modifier.weight(1f)
                                        .padding(vertical = 2.dp)
                                        .width(4.dp)
                                        .graphicsLayer {
                                            scaleY = grow[i].value
                                            transformOrigin = TransformOrigin(0.5f, 0f)
                                        }
                                        .background(colors.settingsFill, RoundedCornerShape(2.dp)),
                            )
                        }
                    }
                    Spacer(Modifier.width(14.dp))
                    Column(
                        modifier =
                            Modifier.weight(1f)
                                .defaultMinSize(minHeight = 46.dp)
                                .padding(bottom = if (i < legs.lastIndex) legGap else 0.dp),
                        verticalArrangement = Arrangement.Center,
                    ) {
                        Text(
                            text = leg.title,
                            color = colors.barText,
                            fontSize = 18.sp,
                            lineHeight = 22.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Spacer(Modifier.height(2.dp))
                        Text(
                            text = leg.detail,
                            color = dimInk,
                            fontSize = 15.sp,
                            lineHeight = 20.sp,
                        )
                    }
                }
            }
            Spacer(Modifier.height(if (shape.short) 16.dp else 34.dp))
            Box(
                Modifier.fillMaxWidth()
                    .height(4.dp)
                    .clip(RoundedCornerShape(2.dp))
                    .background(colors.settingsFill)
                    .clearAndSetSemantics {},
            ) {
                Box(
                    Modifier.fillMaxHeight()
                        .fillMaxWidth(bar.value.coerceIn(0f, 1f))
                        .clip(RoundedCornerShape(2.dp))
                        .background(barFillColor),
                )
            }
        }
    }
}
