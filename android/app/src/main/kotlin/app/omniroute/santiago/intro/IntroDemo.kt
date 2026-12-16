package app.omniroute.santiago.intro

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DirectionsWalk
import androidx.compose.material.icons.rounded.FastForward
import androidx.compose.material.icons.rounded.Place
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material.icons.rounded.Tram
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.map.MapCamera
import app.omniroute.santiago.map.SantiagoMap
import app.omniroute.santiago.ui.tr
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicLong

/** A map that has not come by then is not coming: the demo goes on as a drawing. */
private const val LOAD_MS = 12_000L
private val cameraIds = AtomicLong(System.currentTimeMillis() shl 8)

/** true: the demo draws its journey without the map (as in previews). For UI tests that run without OpenGL. */
internal val LocalDemoWithoutMap = staticCompositionLocalOf { false }

/**
 * The demo (docs/onboarding.md, "The demo"): a short journey in Bern on a tilted map, in three acts, above a bar that
 * shows the act and a button: "Skip the demo", "Continue" on arrival. With "Remove animations" nothing moves by itself:
 * the button reads "Next" and each press shows the next act as a still picture. A finger held on the picture plays it
 * twice as fast. Where there is no OpenGL (previews, tests), or the map does not come within [LOAD_MS], the same
 * journey is drawn instead of the map, so the demo never waits on the network.
 */
@Composable
internal fun DemoPage(session: IntroSession, dark: Boolean, reduced: Boolean, shape: IntroShape, onDone: () -> Unit) {
    val inspection = LocalInspectionMode.current || LocalDemoWithoutMap.current
    val run = session.run
    var mapReady by remember(run) { mutableStateOf(false) }
    var sketch by remember(run) { mutableStateOf(inspection) }
    var minRead by remember(run) { mutableStateOf(session.demoShown) }
    var fast by remember(run) { mutableStateOf(false) }
    val arrived = session.demoArrived
    val shown = session.demoShown

    // The trip at a glance covers the map until it is there, and for long enough to be read
    LaunchedEffect(run) {
        if (!minRead) { delay(if (reduced) 400 else 3800); minRead = true }
    }
    LaunchedEffect(run) {
        delay(LOAD_MS)
        if (!mapReady) sketch = true
    }
    LaunchedEffect(run, minRead, mapReady, sketch) {
        if (!shown && minRead && (mapReady || sketch)) {
            delay(350)                                  // a few frames of the finished map, behind the cover
            session.demoShown = true
        }
    }
    // The journey plays on its own clock; a finger on the picture holds it fast
    LaunchedEffect(run, shown, reduced) {
        if (!shown || reduced || session.demoArrived) return@LaunchedEffect
        if (session.demoMs == 0.0) delay(700)           // the cover has faded
        val clock = DemoClock(session.demoMs)
        var last = 0L
        while (clock.ms < DemoScript.endAt) {
            withFrameNanos { now ->
                clock.fast = fast
                if (last != 0L) session.demoMs = clock.advance((now - last) / 1e6)
                last = now
            }
        }
        fast = false
        delay(400)
        session.demoArrived = true
    }

    val frame = when {
        reduced -> DemoScript.still(session.still)
        else -> DemoScript.frame(session.demoMs)
    }
    val act = if (!shown) 1 else frame.act
    val ride = rememberRideColors()
    val skip = remember { FocusRequester() }
    LaunchedEffect(arrived) { if (arrived) runCatching { skip.requestFocus() } }

    Column(Modifier.fillMaxSize()) {
        Text(tr("The demo: a walk, a tram ride and a walk in Bern"),
            Modifier.size(1.dp).semantics { heading() }, color = Color.Transparent, fontSize = 1.sp)
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
            val density = LocalDensity.current
            val topInset = demoTopInset(maxHeight.value)
            val youAt = { size: Size -> puckPoint(size, density.density, topInset) }
            if (!sketch) DemoMap(frame, dark, topInset.dp, onReady = { mapReady = true }, onFail = { sketch = true })
            else DemoSketch(frame, ride.line(dark), youAt)
            Puck(frame.onTram, reduced, ride, youAt)
            if (!sketch) Text("© swisstopo · © OpenStreetMap", Modifier.align(Alignment.BottomStart).padding(8.dp)
                .background(if (dark) Color(0xCC14161A) else Color(0xD9FFFFFF), RoundedCornerShape(8.dp))
                .padding(horizontal = 6.dp, vertical = 1.dp),
                color = if (dark) Color.White else Color(0xFF30333A), fontSize = 10.sp, lineHeight = 14.sp)
            // A touch on the picture does not move the map: while held, the journey runs twice as fast
            Box(Modifier.fillMaxSize().pointerInput(reduced) {
                awaitEachGesture {
                    awaitFirstDown(requireUnconsumed = false).consume()
                    if (!reduced) fast = true
                    try {
                        while (true) {
                            val event = awaitPointerEvent()
                            event.changes.forEach { it.consume() }
                            if (event.changes.none { it.pressed }) break
                        }
                    } finally { fast = false }
                }
            }) {
                if (!reduced && shown && !arrived) HoldButton(fast, { fast = !fast }, Modifier.align(Alignment.CenterEnd))
            }
            StatusCard(frame.card, reduced, ride, Modifier.align(Alignment.TopCenter))
            val cover by animateFloatAsState(if (shown) 0f else 1f, if (reduced) snap() else tween(800), label = "cover")
            if (cover > 0f) PlanCover(reduced, shape, Modifier.graphicsLayer { alpha = cover })
        }
        Column(Modifier.fillMaxWidth().widthIn(max = 632.dp).align(Alignment.CenterHorizontally)
            .padding(horizontal = 16.dp).padding(top = 10.dp, bottom = if (shape.sideways) 10.dp else 16.dp)) {
            ActsBar(act)
            Spacer(Modifier.height(6.dp))
            val label = when {
                arrived -> tr("Continue")
                reduced -> tr("Next")
                else -> tr("Skip the demo")
            }
            val press = {
                when {
                    arrived -> onDone()
                    reduced -> if (shown) {
                        if (session.still < 3) session.still++
                        if (session.still == 3) session.demoArrived = true
                    }
                    else -> onDone()
                }
            }
            val button = Modifier.fillMaxWidth().heightIn(min = 52.dp).focusRequester(skip)
            if (arrived) Button(press, button, shape = RoundedCornerShape(14.dp)) {
                Text(label, fontWeight = FontWeight.SemiBold, fontSize = 17.sp)
            } else FilledTonalButton(press, button, shape = RoundedCornerShape(14.dp)) {
                Text(label, fontWeight = FontWeight.SemiBold, fontSize = 17.sp)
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
    fun parse(hex: String, fallback: Color) = runCatching { Color(android.graphics.Color.parseColor(hex)) }.getOrDefault(fallback)
    runCatching {
        val c = lineColors(DemoJourney.line)
        RideColors(parse(c.bg, ArtRed), parse(c.fg, Color.White), parse(c.line, ArtRed), parse(c.dline, ArtRed))
    }.getOrDefault(RideColors(ArtRed, Color.White, ArtRed, ArtRed))
}

@Composable
private fun DemoMap(frame: DemoFrame, dark: Boolean, topInset: Dp, onReady: () -> Unit, onFail: () -> Unit) {
    val camera = remember(frame) {
        MapCamera(cameraIds.incrementAndGet(), DemoRoute.coordOf(frame.you), frame.zoom,
            (frame.bearing % 360 + 360) % 360, DemoScript.PITCH, animate = false)
    }
    SantiagoMap(
        modifier = Modifier.fillMaxSize(), dark = dark, journey = DemoJourney.journey, camera = camera,
        topInset = topInset, bottomInset = 0.dp, onFailure = { onFail() }, onMapReady = onReady,
        rotateGestures = false, activeLeg = frame.act - 1, buildings = true, showAttribution = false,
        stations3d = false, relief = false,
    )
}

/** You on the map: the blue dot of your position, which becomes tram 9's badge once the app knows you are on it. */
@Composable
private fun Puck(onTram: Boolean, reduced: Boolean, ride: RideColors, at: (Size) -> Offset) {
    val spec = if (reduced) snap<Float>() else tween(550, easing = FastOutSlowInEasing)
    val tram by animateFloatAsState(if (onTram) 1f else 0f, spec, label = "tram")
    val pulse = if (reduced) 0f else rememberInfiniteTransition(label = "pulse").animateFloat(0f, 1f,
        infiniteRepeatable(tween(1800, easing = LinearEasing), RepeatMode.Restart), label = "pulse").value
    Box(Modifier.fillMaxSize().clearAndSetSemantics { }) {
        Box(Modifier.layout { measurable, constraints ->
            val placeable = measurable.measure(Constraints())
            val p = at(Size(constraints.maxWidth.toFloat(), constraints.maxHeight.toFloat()))
            layout(constraints.maxWidth, constraints.maxHeight) {
                placeable.place((p.x - placeable.width / 2f).toInt(), (p.y - placeable.height / 2f).toInt())
            }
        }, contentAlignment = Alignment.Center) {
            Box(Modifier.size(48.dp).graphicsLayer {
                alpha = (1 - tram) * (.4f * (1 - pulse)); scaleX = .45f + .8f * pulse; scaleY = scaleX
            }.background(You, CircleShape))
            Box(Modifier.size(22.dp).graphicsLayer { alpha = 1 - tram; scaleX = 1 - .6f * tram; scaleY = scaleX }
                .background(Color.White, CircleShape).padding(3.5.dp).background(You, CircleShape))
            Row(Modifier.graphicsLayer { alpha = tram; scaleX = .3f + .7f * tram; scaleY = scaleX }
                .border(3.dp, Color.White, RoundedCornerShape(18.dp)).padding(3.dp)
                .background(ride.bg, RoundedCornerShape(16.dp)).heightIn(min = 30.dp)
                .padding(start = 7.dp, end = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Rounded.Tram, null, Modifier.size(20.dp), tint = ride.fg)
                Spacer(Modifier.width(3.dp))
                Text(DemoRoute.LINE, color = ride.fg, fontWeight = FontWeight.Bold, fontSize = 17.sp)
            }
        }
    }
}

private fun DemoCard.kind(): String = when (this) {
    DemoCard.Walk1, DemoCard.Walk3 -> "walk"
    DemoCard.Waiting -> "wait"
    DemoCard.Riding -> "tram"
    DemoCard.There, DemoCard.Done -> "off"
}

/** What the app tells you at this moment of the journey. TalkBack hears each new one. */
@Composable
private fun StatusCard(card: DemoCard, reduced: Boolean, ride: RideColors, modifier: Modifier) {
    val dark = MaterialTheme.colorScheme.background.luminance() < .4f
    val bg = if (dark) Color(0xFFF2F3F5) else Ink
    val ink = if (dark) Ink else Color.White
    val title = tr(card.title)
    val detail = tr(card.detail)
    Row(modifier.fillMaxWidth().padding(12.dp).widthIn(max = 560.dp)
        .border(1.5.dp, if (dark) Color(0xFF0B0D10) else Color.White.copy(alpha = .92f), RoundedCornerShape(20.dp))
        .background(bg, RoundedCornerShape(20.dp)).padding(start = 9.dp, end = 14.dp, top = 9.dp, bottom = 9.dp)
        .clearAndSetSemantics { liveRegion = LiveRegionMode.Polite; contentDescription = "$title. $detail" },
        verticalAlignment = Alignment.CenterVertically) {
        val (icon, tint) = when (card.kind()) {
            "walk" -> Icons.AutoMirrored.Rounded.DirectionsWalk to You
            "wait" -> Icons.Rounded.Schedule to Color(0xFF8E8E93)
            "tram" -> Icons.Rounded.Tram to ride.bg
            else -> Icons.Rounded.Place to You
        }
        val circle by animateColorAsState(tint, if (reduced) snap() else tween(450), label = "card icon")
        Box(Modifier.size(40.dp).background(circle, CircleShape), contentAlignment = Alignment.Center) {
            Icon(icon, null, Modifier.size(23.dp), tint = if (card.kind() == "tram") ride.fg else Color.White)
        }
        Spacer(Modifier.width(11.dp))
        AnimatedContent(card, Modifier.weight(1f), label = "card", transitionSpec = {
            if (reduced) EnterTransition.None togetherWith ExitTransition.None
            else fadeIn(tween(300)) togetherWith fadeOut(tween(150))
        }) { shown ->
            Column {
                Text(tr(shown.title), color = ink, fontWeight = FontWeight.Bold, fontSize = 15.5.sp, lineHeight = 19.sp)
                Spacer(Modifier.height(3.dp))
                Text(tr(shown.detail), color = ink.copy(alpha = .8f), fontSize = 13.sp, lineHeight = 16.sp)
            }
        }
    }
}

/** Hold to go faster, where the thumb rests. TalkBack switches it on and off with a double tap. */
@Composable
private fun HoldButton(fast: Boolean, toggle: () -> Unit, modifier: Modifier) {
    val label = tr("Hold to play twice as fast")
    val on = tr("On")
    val off = tr("Off")
    val scale by animateFloatAsState(if (fast) 1.08f else 1f, label = "hold")
    Column(modifier.padding(end = 10.dp).graphicsLayer { scaleX = scale; scaleY = scale }
        .widthIn(min = 58.dp).heightIn(min = 68.dp)
        .border(1.5.dp, Color.White.copy(alpha = .55f), RoundedCornerShape(20.dp))
        .background(if (fast) You else Ink.copy(alpha = .62f), RoundedCornerShape(20.dp))
        .padding(horizontal = 8.dp, vertical = 6.dp)
        .semantics {
            contentDescription = label
            role = Role.Button
            stateDescription = if (fast) on else off
            onClick(label) { toggle(); true }
        },
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        Icon(Icons.Rounded.FastForward, null, Modifier.size(26.dp), tint = Color.White)
        Text(if (fast) "${DemoClock.FAST.toInt()}×" else tr("Hold"), color = Color.White, fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold, lineHeight = 13.sp)
    }
}

/** Where the journey is: walk, tram, walk. TalkBack hears the card instead. */
@Composable
private fun ActsBar(act: Int) {
    val names = listOf(tr("Walk to the stop"), tr("Tram 9"), tr("Walk to the station"))
    val done = MaterialTheme.colorScheme.primary
    val todo = MaterialTheme.colorScheme.outlineVariant
    Row(Modifier.fillMaxWidth().clearAndSetSemantics { }, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        names.forEachIndexed { i, name ->
            val line by animateColorAsState(if (i < act) done else todo, label = "act")
            Text(name, Modifier.weight(1f).drawBehind {
                drawRect(line, size = Size(size.width, 3.dp.toPx()))
            }.padding(top = 9.dp), fontSize = 12.sp, lineHeight = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                fontWeight = if (i + 1 == act) FontWeight.SemiBold else FontWeight.Normal,
                color = if (i + 1 == act) MaterialTheme.colorScheme.onBackground else MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

private data class PlanLeg(val icon: ImageVector, val title: String, val detail: String, val tram: Boolean)

/** Before act 1: the trip at a glance, over the map while it loads behind it. It comes in slowly, leg by leg. */
@Composable
private fun PlanCover(reduced: Boolean, shape: IntroShape, modifier: Modifier) {
    val legs = listOf(
        PlanLeg(Icons.AutoMirrored.Rounded.DirectionsWalk, tr("Walk to the tram"), tr("Across Hirschengraben to platform B, 40 m"), false),
        PlanLeg(Icons.Rounded.Tram, tr("Tram 9"), tr("One stop to Bern, Bahnhof"), true),
        PlanLeg(Icons.AutoMirrored.Rounded.DirectionsWalk, tr("Walk to the station"), tr("Under the Baldachin to the main entrance, 100 m"), false),
    )
    // each part rises in after its own delay (ms), as on the web
    val delays = listOf(0, 150, 700, 1500, 2300)
    val rise = remember { delays.map { Animatable(if (reduced) 1f else 0f) } }
    val bar = remember { Animatable(if (reduced) 1f else 0f) }
    LaunchedEffect(Unit) {
        if (reduced) return@LaunchedEffect
        delays.forEachIndexed { i, d -> launch { delay(d.toLong()); rise[i].animateTo(1f, tween(1000, easing = FastOutSlowInEasing)) } }
        bar.animateTo(1f, tween(4200, easing = FastOutSlowInEasing))
    }
    fun Modifier.risen(i: Int) = graphicsLayer { alpha = rise[i].value; translationY = (1 - rise[i].value) * 16.dp.toPx() }
    Box(modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).pointerInput(Unit) { }, contentAlignment = Alignment.Center) {
        Column(Modifier.widthIn(max = 600.dp).fillMaxWidth().verticalScroll(rememberScrollState())
            .padding(horizontal = 24.dp, vertical = if (shape.short) 14.dp else 24.dp)) {
            Text(tr("Your trip").uppercase(), Modifier.risen(0), style = MaterialTheme.typography.labelMedium,
                letterSpacing = .3.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.height(6.dp))
            Text(tr("Hirschengraben to Bern main station"), Modifier.risen(1).semantics { heading() },
                fontSize = if (shape.short) 22.sp else 28.sp, lineHeight = if (shape.short) 26.sp else 32.sp, fontWeight = FontWeight.Bold)
            Spacer(Modifier.height(if (shape.short) 14.dp else 26.dp))
            val ride = rememberRideColors()
            legs.forEachIndexed { i, leg ->
                Row(Modifier.risen(i + 2).semantics(mergeDescendants = true) { }.padding(bottom = if (i < 2) (if (shape.short) 14.dp else 26.dp) else 0.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(46.dp).background(if (leg.tram) ride.bg else MaterialTheme.colorScheme.primary, CircleShape),
                        contentAlignment = Alignment.Center) {
                        Icon(leg.icon, null, Modifier.size(25.dp),
                            tint = if (leg.tram) ride.fg else MaterialTheme.colorScheme.onPrimary)
                    }
                    Spacer(Modifier.width(14.dp))
                    Column {
                        Text(leg.title, fontSize = 18.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold)
                        Text(leg.detail, fontSize = 15.sp, lineHeight = 20.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            Spacer(Modifier.height(if (shape.short) 16.dp else 34.dp))
            LinearProgressIndicator(progress = { bar.value }, Modifier.fillMaxWidth().height(4.dp).clearAndSetSemantics { },
                drawStopIndicator = {}, gapSize = 0.dp)
        }
    }
}
