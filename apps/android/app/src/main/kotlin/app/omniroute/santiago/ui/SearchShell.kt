package app.omniroute.santiago.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.lerp
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.GraphicsLayerScope
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.inset
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.KeyInputModifierNode
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerEvent
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerId
import androidx.compose.ui.input.pointer.changedToDownIgnoreConsumed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChangedIgnoreConsumed
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.node.DrawModifierNode
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.node.PointerInputModifierNode
import androidx.compose.ui.node.requireDensity
import androidx.compose.ui.node.requireLayoutCoordinates
import androidx.compose.ui.platform.InspectorInfo
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.toSize
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.ui.glass.AnalyticalSpring
import app.omniroute.santiago.ui.glass.GlassExitGroup
import app.omniroute.santiago.ui.glass.GlassVeilPainter
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import app.omniroute.santiago.ui.glass.SpringSpecConfig
import app.omniroute.santiago.ui.glass.glassSmoothstep
import app.omniroute.santiago.ui.glass.liquidGlassSurface
import app.omniroute.santiago.ui.glass.unit
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope

// The planner's bar and Search's header are one plate. It belongs to the map's workspace, below both contents, and
// moves between the two places on one spring; only what stands on it crossfades. Everything here is read while
// measuring and drawing, so a frame of the motion composes nothing.

internal const val SEARCH_SHELL_TAG = "search-shell"

/** Critically damped: 90 % of the way after 0.2 s, at rest after 0.4 s, and it never overshoots from rest. */
internal val SearchShellSpring = SpringSpecConfig(omega = 20f, zeta = 1f)

/** Corners of the plate that the planner and Search share. */
internal val SHELL_RADIUS = 23.dp

/** Corners of the results' card, in Search and on its way out. */
internal val SEARCH_PANE_RADIUS = 18.dp
private val PANE_LIFT = 10.dp
private const val PANE_SHRINK = 0.015f
private const val PRESS_SHRINK = 0.015f

/** Quick under the finger; let go, it swings past its rest once, by about an eighth. */
internal val ShellContactSpring = SpringSpecConfig(omega = 22f, zeta = 0.55f)
private val ShellGlideSpring = SpringSpecConfig(omega = 26f, zeta = 1f)

/** Speed a touch gives a plate at rest, so that even the shortest tap shows. */
private const val CONTACT_KICK = 10f

/** Strength of a held finger. Below 1, so the swing of the spring shows in the glass, too. */
internal const val CONTACT_PEAK = 0.85f

/** How far each edge of the glass gives under a held finger. */
private val CONTACT_SWELL = 1.25.dp
private val CONTACT_LIGHT_RADIUS = 48.dp
internal const val CONTACT_LIGHT_DAY = 0.16f
// Kept at 2% so night glass inks stay above WCAG 4.5:1 even at peak spring overshoot under touch.
internal const val CONTACT_LIGHT_NIGHT = 0.02f

// The still answer on night glass: a darker inset, which only helps white ink, and a rim at the edge, clear of text.
internal val SHELL_PRESS_SHADE_NIGHT = Color.Black.copy(alpha = 0.2f)
private val SHELL_PRESS_RIM_NIGHT = Color.White.copy(alpha = 0.3f)
private val SHELL_PRESS_RIM = 1.5.dp

/** A finger this far outside its target no longer presses it. */
private val CONTACT_SLACK = 8.dp

/** How much of the frosted body stays over live glass once the plate holds more than one row of text. */
private const val TALL_PLATE_BODY = 0.34f

/** Opacity of the planner's content on the way to Search (0: planner, 1: Search). */
internal fun plannerInk(progress: Float): Float = 1f - glassSmoothstep(0f, 0.45f, progress)

/** Opacity of the search header's content. It overlaps [plannerInk] only while both are faint. */
internal fun headerInk(progress: Float): Float = glassSmoothstep(0.3f, 0.85f, progress)

/** Opacity of the results below the header. */
internal fun paneInk(progress: Float): Float = glassSmoothstep(0.25f, 0.95f, progress)

/** Opacity of the map's own buttons, which Search replaces. */
internal fun controlsInk(progress: Float): Float = 1f - glassSmoothstep(0f, 0.5f, progress)

/**
 * Where the plate stands at [progress]. Without a planner to come from ([anchored] false: a sheet or another card has
 * its place) it enters and leaves above the top edge of the window instead.
 */
internal fun shellPlate(planner: Rect?, header: Rect?, anchored: Boolean, progress: Float): Rect? {
    val open = header ?: planner ?: return null
    val closed = if (anchored && planner != null) planner else open.translate(0f, -(open.bottom + open.height * 0.5f))
    return when {
        progress <= 0f -> closed
        progress >= 1f -> open
        else -> lerp(closed, open, progress)
    }
}

/**
 * How far the planner's content has moved. It stays on the plate and lets its field travel to where Search has its own:
 * [fieldShift] along the reading direction, [rowShift] up to the first row.
 */
internal fun shellPlannerOffset(
    plate: Rect,
    planner: Rect,
    progress: Float,
    fieldShift: Float,
    rowShift: Float,
    rtl: Boolean,
): Offset =
    Offset(
        if (rtl) plate.right - planner.right - fieldShift * progress
        else plate.left - planner.left + fieldShift * progress,
        plate.top - planner.top - rowShift * progress,
    )

/** The counterpart of [shellPlannerOffset] for Search's header, so both fields run on top of each other. */
internal fun shellHeaderOffset(
    plate: Rect,
    header: Rect,
    progress: Float,
    fieldShift: Float,
    rowShift: Float,
    rtl: Boolean,
): Offset {
    val left = 1f - progress
    return Offset(
        if (rtl) plate.right - header.right + fieldShift * left else plate.left - header.left - fieldShift * left,
        plate.top - header.top + rowShift * left,
    )
}

/**
 * The last picture of a part of Search. It outlives the part itself: the field, its keyboard and its touch targets go
 * in the frame that closes Search, and only the picture fades.
 */
internal class ShellPicture(val layer: GraphicsLayer) {
    /** The node that may draw into [layer]. A layer can ask for its content again after that content is gone. */
    var source: Any? = null
    var filled = false

    /**
     * The glass its content stood on when it was drawn, which is not in [layer]: whoever shows the picture without the
     * content puts that surface under it. Null: the picture has all there was.
     */
    var glass: GlassStyle? = null

    /** That glass was the denser one ([searchPaneSurface]). */
    var dense = false

    fun forget(density: Density, direction: LayoutDirection) {
        if (!filled || source != null) return
        filled = false
        glass = null
        dense = false
        layer.record(density, direction, IntSize(1, 1)) {}
    }
}

/**
 * A finger on the shared plate, for its glass: where it is and how much the glass gives. It only looks on; clicks,
 * drags and text belong to what stands on the plate. Read it while drawing. At rest, and under a finger that is held
 * still, nothing runs. Main thread only.
 */
@Stable
internal class ShellContact(private val scope: CoroutineScope) {
    private val spring = AnalyticalSpring(0f, ShellContactSpring)

    /** 1: still where the finger before it was, 0: at the finger. */
    private val glide = AnalyticalSpring(0f, ShellGlideSpring)
    private var finger by mutableStateOf(Offset(0.5f, 0.5f))
    private var behind = Offset.Zero
    private var holder: Any? = null
    private var enabled = false

    /** The latest press on the plate came from a pointer. It outlasts the finger, as the field's own release does. */
    var byPointer by mutableStateOf(false)
        private set

    /** 0..1, for the map's glass. */
    val strength: Float
        get() = unit(spring.value * CONTACT_PEAK)

    /** The same with its swing below 0 and above 1. */
    val swell: Float
        get() = spring.value.coerceIn(-0.3f, 1.3f)

    val running: Boolean
        get() = spring.running || glide.running

    /** Share of the plate from its physical left and top. It stays when the finger goes, so the bulge fades there. */
    val focus: Offset
        get() {
            val left = glide.value
            return if (left == 0f) finger else finger + behind * left
        }

    /** Without glass, or with reduced motion, no touch counts. */
    fun enable(on: Boolean) {
        enabled = on
        if (on) return
        holder = null
        spring.snap(0f)
        glide.snap(0f)
    }

    /** True when [by] now holds the plate. The first finger keeps it until it leaves. */
    fun press(by: Any, at: Offset): Boolean {
        byPointer = true
        if (!enabled || holder != null) return false
        holder = by
        if (strength > 0f) {
            // Caught again while it still gives: the bulge runs over to the new place.
            behind = focus - at
            glide.snap(1f)
            glide.retarget(0f, reducedMotion = false, scope = scope)
        } else {
            glide.snap(0f)
        }
        finger = at
        spring.retarget(
            1f,
            reducedMotion = false,
            scope = scope,
            initialVelocityOverride = if (spring.running) null else CONTACT_KICK,
        )
        return true
    }

    fun move(by: Any, at: Offset) {
        if (holder === by) finger = at
    }

    /** A key went down. Under a finger that still holds the plate, the finger keeps answering alone. */
    fun key() {
        if (holder == null) byPointer = false
    }

    fun release(by: Any) {
        if (holder !== by) return
        holder = null
        spring.retarget(0f, reducedMotion = false, scope = scope)
    }
}

/**
 * Whether the whole plate answers a field's press with a still shade. Where the glass follows a finger ([animated]),
 * only a press from a keyboard or the like gets one.
 */
internal fun shellShaded(pressed: Boolean, animated: Boolean, byPointer: Boolean): Boolean =
    pressed && !(animated && byPointer)

/** Scale that moves both edges of something [extent] long by [grow] (same unit) at full [amount]. */
internal fun shellSwell(amount: Float, extent: Float, grow: Float): Float =
    if (extent > 0f) 1f + 2f * grow * amount / extent else 1f

@Stable
internal class SearchShellState(
    open: Boolean,
    val contact: ShellContact,
    val headerPicture: ShellPicture,
    val panePicture: ShellPicture,
) {
    private val spring = AnalyticalSpring(if (open) 1f else 0f, SearchShellSpring)

    /** The results come with the plate, but only leave once no glass of the map is left under them. */
    private val results = AnalyticalSpring(if (open) 1f else 0f, SearchShellSpring)
    private var resultsGlide = true

    /** The map's glass under the results. It may be on screen for many frames after they gave it up. */
    val paneGlass = GlassExitGroup()

    /** 0: the planner's bar, 1: Search's header. Read it while measuring or drawing. */
    val progress: Float
        get() = spring.value.coerceIn(0f, 1f)

    /** The same for the results. Differs from [progress] only while they wait for the map, and on the way out after. */
    val paneProgress: Float
        get() = results.value.coerceIn(0f, 1f)

    val open: Boolean
        get() = spring.target >= 1f

    /** Something of Search is on screen, or about to be. */
    val visible: Boolean by derivedStateOf {
        spring.target >= 1f || spring.running || spring.value > 0f || results.running || results.value > 0f
    }

    /** Search has arrived: nothing under it moves any more. */
    val settledOpen: Boolean by derivedStateOf { spring.target >= 1f && !spring.running }

    /** Search still covers the place of the map's buttons. */
    val coversControls: Boolean by derivedStateOf { spring.value >= 0.5f }

    /** There is a planner bar to return to. */
    var anchored by mutableStateOf(false)

    /** Resting places in root pixels. */
    var planner by mutableStateOf<Rect?>(null)
    var header by mutableStateOf<Rect?>(null)
    var pane by mutableStateOf<Rect?>(null)

    var plannerTall by mutableStateOf(false)
    var headerTall by mutableStateOf(false)

    /** Height of the planner's start row, or 0 while it shows only the destination. */
    var startRow by mutableFloatStateOf(0f)
    var forStart by mutableStateOf(false)
    var fieldShift by mutableFloatStateOf(0f)
    var rtl by mutableStateOf(false)
    var focused by mutableStateOf(false)

    /** Presses on the planner's fields: the whole plate answers. Under a finger, animated glass follows [contact]. */
    val fieldPress = MutableInteractionSource()

    /** Plain memory for the layout: the planner is not composed while Search is open. */
    internal var plannerSize = IntSize.Zero

    /** Plain memory for the layout, too: how tall the results were when they last had the map's glass. */
    internal var glassHeight = 0

    val tall: Boolean
        get() = if (open) headerTall else plannerTall

    private val rowShift: Float
        get() = if (forStart) 0f else startRow

    /**
     * Heads for Search or the planner. Call it whenever the goal may have changed: the same goal again does nothing,
     * and a new one takes over position and speed from wherever the plate is.
     */
    fun aim(open: Boolean, animate: Boolean, scope: CoroutineScope) {
        val goal = if (open) 1f else 0f
        spring.send(goal, animate, scope)
        resultsGlide = animate
        if (open || !paneGlass.pending) results.send(goal, animate, scope)
    }

    /** The map's glass is gone from the screen. Results that waited for that on their way out leave now. */
    internal fun glassGone(scope: CoroutineScope) {
        if (!open && !paneGlass.pending) results.send(0f, resultsGlide, scope)
    }

    private fun AnalyticalSpring.send(goal: Float, animate: Boolean, scope: CoroutineScope) {
        when {
            animate -> retarget(goal, reducedMotion = false, scope = scope)
            running || value != goal || target != goal -> snap(goal)
        }
    }

    fun plate(planner: Rect? = this.planner): Rect? = shellPlate(planner, header, anchored, progress)

    fun plannerAlpha(): Float = if (anchored) plannerInk(progress) else 1f

    /** Without a planner there is nothing to crossfade with: the content leaves on its plate. */
    fun headerAlpha(): Float = if (anchored) headerInk(progress) else 1f

    fun plannerOffset(): Offset {
        val from = planner ?: return Offset.Zero
        val plate = plate() ?: return Offset.Zero
        return if (anchored) shellPlannerOffset(plate, from, progress, fieldShift, rowShift, rtl) else Offset.Zero
    }

    fun headerOffset(): Offset {
        val slot = header ?: return Offset.Zero
        val plate = plate() ?: return Offset.Zero
        return if (anchored) shellHeaderOffset(plate, slot, progress, fieldShift, rowShift, rtl)
        else Offset(0f, plate.top - slot.top)
    }
}

@Composable
internal fun rememberSearchShell(open: Boolean): SearchShellState {
    val header = rememberGraphicsLayer()
    val pane = rememberGraphicsLayer()
    val scope = rememberCoroutineScope()
    val shell =
        remember(header, pane) {
            SearchShellState(open, ShellContact(scope), ShellPicture(header), ShellPicture(pane))
        }
    LaunchedEffect(shell) {
        // Wakes up when the map has taken its glass away, and asks for no frame until then.
        snapshotFlow { shell.paneGlass.pending }.collect { pending -> if (!pending) shell.glassGone(scope) }
    }
    val density = LocalDensity.current
    val direction = LocalLayoutDirection.current
    LaunchedEffect(shell, shell.visible) {
        // The recording holds on to the page it was made from.
        if (!shell.visible) {
            shell.headerPicture.forget(density, direction)
            shell.panePicture.forget(density, direction)
        }
    }
    return shell
}

/**
 * The plate with the [planner]'s content on it. Its layout is always the planner's own place, whatever the plate does,
 * so nothing around it moves; [planner] is null while Search covers it.
 */
@Composable
internal fun SearchShell(
    shell: SearchShellState,
    live: Boolean,
    dragging: () -> Boolean,
    modifier: Modifier = Modifier,
    planner: (@Composable () -> Unit)?,
) {
    val reduced = rememberReducedMotion()
    val glass = LocalLiquidGlassEnabled.current
    val touchable = glass && !reduced
    DisposableEffect(shell, touchable) {
        shell.contact.enable(touchable)
        onDispose { shell.contact.enable(false) }
    }
    val pinOut = dragging()
    val dragAlpha =
        animateFloatAsState(
            targetValue = if (pinOut) PIN_DRAG_CARD_ALPHA else 1f,
            animationSpec = tween(if (reduced) 0 else 150),
            label = "searchShellDragAlpha",
        )
    val solid by
        remember(pinOut) {
            derivedStateOf { plannerBarLiveBackdrop(pinOut, if (pinOut) PIN_DRAG_CARD_ALPHA else dragAlpha.value) }
        }
    val pressed by shell.fieldPress.collectIsPressedAsState()
    val press =
        animateFloatAsState(
            targetValue = if (shellShaded(pressed && planner != null, touchable, shell.contact.byPointer)) 1f else 0f,
            animationSpec =
                if (reduced) snap() else spring(dampingRatio = 1f, stiffness = if (pressed) 1400f else 420f),
            label = "searchShellPress",
        )
    Layout(
        content = {
            ShellPlate(shell, live && solid, press, dragAlpha, reduced)
            if (planner != null) {
                Box(
                    modifier =
                        Modifier.graphicsLayer {
                                alpha = dragAlpha.value
                                // Words stay put on glass that gives.
                                if (!glass) pressScale(shell, press)
                            }
                            .clipToPlate(shell) { shell.planner }
                            .graphicsLayer {
                                compositingStrategy = CompositingStrategy.ModulateAlpha
                                alpha = shell.plannerAlpha()
                                val move = shell.plannerOffset()
                                translationX = move.x
                                translationY = move.y
                            },
                    propagateMinConstraints = true,
                ) {
                    planner()
                }
            }
        },
        modifier = modifier,
    ) { measurables, constraints ->
        val content = measurables.getOrNull(1)?.measure(constraints)
        if (content != null) shell.plannerSize = IntSize(content.width, content.height)
        val size =
            if (content != null) shell.plannerSize
            else
                IntSize(
                    constraints.constrainWidth(shell.plannerSize.width),
                    constraints.constrainHeight(
                        if (shell.plannerSize.height > 0) shell.plannerSize.height else 46.dp.roundToPx(),
                    ),
                )
        // Its size does not depend on where the planner is, only its place does.
        val extent = shell.plate(Rect(Offset.Zero, size.toSize()))?.size ?: size.toSize()
        val plate =
            measurables[0].measure(
                Constraints.fixed(
                    extent.width.roundToInt().coerceAtLeast(0),
                    extent.height.roundToInt().coerceAtLeast(0),
                ),
            )
        layout(size.width, size.height) {
            val here = coordinates?.takeIf { it.isAttached }?.positionInRoot()
            if (here == null) {
                plate.place(0, 0)
            } else {
                val rest = Rect(here, size.toSize())
                shell.planner = rest
                val at = (shell.plate(rest)?.topLeft ?: here) - here
                plate.place(at.x.roundToInt(), at.y.roundToInt())
            }
            content?.place(0, 0)
        }
    }
}

/** Presses only happen on the resting planner, where the plate and the content share their centre. */
private fun GraphicsLayerScope.pressScale(shell: SearchShellState, press: State<Float>) {
    val scale = 1f - PRESS_SHRINK * press.value * (1f - shell.progress)
    scaleX = scale
    scaleY = scale
}

/**
 * One surface for the planner and for Search. It keeps its glass through the whole motion: the same registration, the
 * same optics whatever its height, and more body instead of another kind once it carries several rows.
 */
@Composable
private fun ShellPlate(
    shell: SearchShellState,
    live: Boolean,
    press: State<Float>,
    dragAlpha: State<Float>,
    reduced: Boolean,
) {
    val glass = LocalLiquidGlassEnabled.current
    val palette = rememberChromePalette(glass)
    val contact = shell.contact
    val focus = remember(contact) { { contact.focus } }
    val pressure = remember(contact) { { contact.strength } }
    val dayGlass = LocalGlassLight.current
    val light = if (dayGlass) CONTACT_LIGHT_DAY else CONTACT_LIGHT_NIGHT
    val body =
        animateFloatAsState(
            targetValue = if (shell.tall) TALL_PLATE_BODY else 0f,
            animationSpec = tween(if (reduced) 0 else 200),
            label = "searchShellBody",
        )
    val bodyLevel = remember(body) { { body.value } }
    val fill =
        animateColorAsState(
            targetValue = palette.barBg,
            animationSpec = tween(if (reduced) 0 else 300),
            label = "searchShellFill",
        )
    Box(
        Modifier.testTag(SEARCH_SHELL_TAG)
            .graphicsLayer {
                alpha = dragAlpha.value
                if (glass) {
                    val swell = contact.swell
                    scaleX = shellSwell(swell, size.width, CONTACT_SWELL.toPx())
                    scaleY = shellSwell(swell, size.height, CONTACT_SWELL.toPx())
                } else {
                    pressScale(shell, press)
                }
            }
            .then(
                if (glass) {
                    Modifier.liquidGlassSurface(
                            kind = GlassKind.PILL,
                            radius = SHELL_RADIUS,
                            liveBackdrop = live,
                            body = bodyLevel,
                            focus = focus,
                            pressure = pressure,
                        )
                        .drawBehind {
                            if (press.value > 0f) {
                                // Reduced motion or no pointer: a plain shade, without a place or a movement.
                                val corner = CornerRadius(min(SHELL_RADIUS.toPx(), size.minDimension / 2f))
                                if (dayGlass) {
                                    drawRoundRect(palette.pressed, cornerRadius = corner, alpha = press.value)
                                } else {
                                    drawNightPress(corner, press.value)
                                }
                            }
                            drawContactLight(contact, light)
                        }
                } else {
                    Modifier.shadow(6.dp, RoundedCornerShape(SHELL_RADIUS), clip = false).drawBehind {
                        val corner = CornerRadius(min(SHELL_RADIUS.toPx(), size.minDimension / 2f))
                        drawRoundRect(fill.value, cornerRadius = corner)
                        if (press.value > 0f) drawRoundRect(palette.pressed, cornerRadius = corner, alpha = press.value)
                        val open = shell.progress
                        if (open > 0f) {
                            val width = (if (shell.focused) 1.25.dp else 0.5.dp).toPx()
                            val ink = if (shell.focused) palette.accentInk.copy(alpha = 0.45f) else palette.hair
                            drawRoundRect(
                                color = ink,
                                topLeft = Offset(width / 2f, width / 2f),
                                size = Size(size.width - width, size.height - width),
                                cornerRadius = CornerRadius((corner.x - width / 2f).coerceAtLeast(0f)),
                                style = Stroke(width),
                                alpha = open,
                            )
                        }
                    }
                },
            )
            // The map must not take a touch that misses the content's own targets.
            .pointerInput(Unit) {},
    )
}

private fun DrawScope.drawNightPress(corner: CornerRadius, amount: Float) {
    drawRoundRect(SHELL_PRESS_SHADE_NIGHT, cornerRadius = corner, alpha = amount)
    val width = SHELL_PRESS_RIM.toPx()
    drawRoundRect(
        color = SHELL_PRESS_RIM_NIGHT,
        topLeft = Offset(width / 2f, width / 2f),
        size = Size(size.width - width, size.height - width),
        cornerRadius = CornerRadius((corner.x - width / 2f).coerceAtLeast(0f)),
        style = Stroke(width),
        alpha = amount,
    )
}

/** A faint light under the finger. It is all that answers while the plate is frosted and the map bends nothing. */
private fun DrawScope.drawContactLight(contact: ShellContact, peak: Float) {
    val strength = contact.strength
    if (strength <= 0f || size.minDimension <= 0f) return
    val at = contact.focus
    val alpha = peak * strength
    drawRoundRect(
        brush =
            Brush.radialGradient(
                0f to Color.White.copy(alpha = alpha),
                0.45f to Color.White.copy(alpha = alpha * 0.45f),
                1f to Color.White.copy(alpha = 0f),
                center = Offset(at.x * size.width, at.y * size.height),
                radius = CONTACT_LIGHT_RADIUS.toPx(),
            ),
        cornerRadius = CornerRadius(min(SHELL_RADIUS.toPx(), size.minDimension / 2f)),
    )
}

/** Shows the plate's glass the finger on this part of it. Consumes nothing and claims no gesture. */
internal fun Modifier.searchShellTouch(shell: SearchShellState): Modifier = then(ShellTouchElement(shell))

private class ShellTouchElement(private val shell: SearchShellState) : ModifierNodeElement<ShellTouchNode>() {
    override fun create() = ShellTouchNode(shell)

    override fun update(node: ShellTouchNode) = node.retarget(shell)

    override fun InspectorInfo.inspectableProperties() {
        name = "searchShellTouch"
    }

    override fun equals(other: Any?) = other is ShellTouchElement && other.shell === shell

    override fun hashCode() = System.identityHashCode(shell)
}

private class ShellTouchNode(private var shell: SearchShellState) :
    Modifier.Node(), PointerInputModifierNode, KeyInputModifierNode {
    private var finger: PointerId? = null

    // Looks on before the field's click hears the key, and consumes nothing.
    override fun onPreKeyEvent(event: KeyEvent): Boolean {
        if (event.type == KeyEventType.KeyDown) shell.contact.key()
        return false
    }

    override fun onKeyEvent(event: KeyEvent): Boolean = false

    override fun onPointerEvent(pointerEvent: PointerEvent, pass: PointerEventPass, bounds: IntSize) {
        if (pass != PointerEventPass.Initial) return
        val held = finger
        if (held == null) {
            val down = pointerEvent.changes.firstOrNull { it.changedToDownIgnoreConsumed() } ?: return
            val at = onPlate(down.position) ?: return
            if (shell.contact.press(this, at)) finger = down.id
            return
        }
        val change = pointerEvent.changes.firstOrNull { it.id == held }
        if (change == null || !change.pressed || outside(change.position, bounds)) {
            letGo()
        } else if (change.positionChangedIgnoreConsumed()) {
            onPlate(change.position)?.let { shell.contact.move(this, it) }
        }
    }

    override fun onCancelPointerInput() = letGo()

    override fun onDetach() = letGo()

    fun retarget(next: SearchShellState) {
        if (next === shell) return
        letGo()
        shell = next
    }

    private fun letGo() {
        if (finger == null) return
        finger = null
        shell.contact.release(this)
    }

    private fun outside(at: Offset, bounds: IntSize): Boolean {
        val slack = with(requireDensity()) { CONTACT_SLACK.toPx() }
        return at.x < -slack || at.y < -slack || at.x > bounds.width + slack || at.y > bounds.height + slack
    }

    /** Physical coordinates all the way, so right-to-left needs no mirroring. */
    private fun onPlate(at: Offset): Offset? {
        val plate = shell.plate()?.takeIf { it.width > 0f && it.height > 0f } ?: return null
        val here = requireLayoutCoordinates().takeIf { it.isAttached }?.localToRoot(at) ?: return null
        return Offset(
            ((here.x - plate.left) / plate.width).coerceIn(0f, 1f),
            ((here.y - plate.top) / plate.height).coerceIn(0f, 1f),
        )
    }
}

/**
 * The place of Search's header: reports it and lets its content ride on the plate. Search draws no surface of its own
 * then.
 */
internal fun Modifier.searchShellHeader(shell: SearchShellState): Modifier =
    this.onGloballyPositioned { shell.header = Rect(it.positionInRoot(), it.size.toSize()) }
        .searchShellTouch(shell)
        .clipToPlate(shell) { shell.header }
        .graphicsLayer {
            compositingStrategy = CompositingStrategy.ModulateAlpha
            alpha = shell.headerAlpha()
            val move = shell.headerOffset()
            translationX = move.x
            translationY = move.y
        }
        .then(ShellPictureElement(shell.headerPicture))

/**
 * The place of the results: they come out from under the header and go back there. Their surface is
 * [searchPaneSurface], further in.
 */
internal fun Modifier.searchShellPane(shell: SearchShellState): Modifier =
    this.onGloballyPositioned { shell.pane = Rect(it.positionInRoot(), it.size.toSize()) }
        .graphicsLayer {
            // Without a layer of its own the shadow is not cut off at the pane's edge while it fades.
            compositingStrategy = CompositingStrategy.ModulateAlpha
            val ink = paneInk(shell.paneProgress)
            alpha = ink
            transformOrigin = TransformOrigin(0.5f, 0f)
            translationY = -PANE_LIFT.toPx() * (1f - ink)
            scaleX = 1f - PANE_SHRINK * (1f - ink)
            scaleY = scaleX
        }

/**
 * Keeps the results over the glass the map drew for them, for as long as it may show it. The first letter takes the
 * card's glass away and mostly makes it smaller; it only shrinks once nothing would be left standing below it. What is
 * in the card changes at once. [live]: the card claims glass now, so its own size is the one to remember.
 */
@Composable
internal fun Modifier.coverPaneGlass(shell: SearchShellState, live: Boolean): Modifier =
    then(
        remember(shell, live) {
            Modifier.layout { measurable, constraints ->
                val least = if (!live && shell.paneGlass.pending) shell.glassHeight else 0
                val card =
                    measurable.measure(
                        constraints.copy(minHeight = least.coerceIn(constraints.minHeight, constraints.maxHeight)),
                    )
                if (live) shell.glassHeight = card.height
                layout(card.width, card.height) { card.place(0, 0) }
            }
        },
    )

/**
 * The glass of the results; without Liquid Glass they bring a plain surface of their own. [dense]: the nearly opaque
 * look for rows of text, which gets no glass from the map: names on the map would read through any other.
 *
 * Over live glass this draws a thin veil and no shadow, and the map takes its share away with the node that claimed it.
 * So the picture for the way out is taken inside the glass: it holds the words alone and which glass they stood on, and
 * [SearchGhost] puts all of that glass under them, as every surface shows it when the map's is gone. A plain surface is
 * drawn further in and is part of the picture.
 */
@Composable
internal fun Modifier.searchPaneSurface(
    shell: SearchShellState?,
    live: Boolean,
    minBody: Float,
    dense: Boolean = false,
): Modifier {
    val surface =
        liquidGlassSurface(
            kind = GlassKind.CARD,
            radius = SEARCH_PANE_RADIUS,
            liveBackdrop = live,
            opaqueBackdrop = dense,
            minBody = minBody,
        )
    if (shell == null) return surface
    val appearance = LocalGlassAppearance.current
    val light = LocalGlassLight.current
    val glass =
        if (LocalLiquidGlassEnabled.current) {
            GlassStyle.adjusted(light, appearance.frost, appearance.tint, appearance.depth)
        } else null
    return surface.then(ShellPictureElement(shell.panePicture, glass, dense))
}

/**
 * What is left of Search on its way out: pictures without touch targets, semantics or a text field. The header's stands
 * on the shared plate, which keeps its glass; the results' on a frosted surface drawn here, with the only shadow.
 */
@Composable
internal fun SearchGhost(shell: SearchShellState, modifier: Modifier = Modifier) {
    val origin = remember { GhostOrigin() }
    Box(modifier.fillMaxSize().onPlaced { origin.value = it.positionInRoot() }) {
        Spacer(
            Modifier.fillMaxSize()
                .clipToPlate(shell) { Rect(origin.value, Size.Zero) }
                .graphicsLayer {
                    compositingStrategy = CompositingStrategy.ModulateAlpha
                    alpha = shell.headerAlpha()
                }
                .drawBehind {
                    val slot = shell.header ?: return@drawBehind
                    if (!shell.headerPicture.filled) return@drawBehind
                    val at = slot.topLeft + shell.headerOffset() - origin.value
                    withTransform({ translate(at.x, at.y) }) { drawLayer(shell.headerPicture.layer) }
                },
        )
        Spacer(
            Modifier.fillMaxSize()
                .graphicsLayer {
                    compositingStrategy = CompositingStrategy.ModulateAlpha
                    alpha = paneInk(shell.paneProgress)
                }
                .drawWithCache {
                    val picture = shell.panePicture
                    // As large as the picture, and in the tone its ink was made for. Built once for the whole way out.
                    val surface = picture.glass?.let { frostedPane(picture.layer.size.toSize(), density, it) }
                    val thickness = if (picture.dense) 1f else 0f
                    onDrawBehind {
                        val slot = shell.pane ?: return@onDrawBehind
                        val hidden = 1f - paneInk(shell.paneProgress)
                        if (hidden >= 1f || !picture.filled) return@onDrawBehind
                        val at = slot.topLeft - origin.value
                        val lift = PANE_LIFT.toPx() * hidden
                        val size = 1f - PANE_SHRINK * hidden
                        withTransform({
                            translate(at.x, at.y - lift)
                            scale(size, size, pivot = Offset(slot.width / 2f, 0f))
                        }) {
                            if (surface != null) {
                                // The painter fills the scope it draws in, and this one is the whole window.
                                inset(
                                    0f,
                                    0f,
                                    this.size.width - surface.size.width,
                                    this.size.height - surface.size.height,
                                ) {
                                    surface.draw(this, level = 1f, thickness = thickness, shadow = true, press = 0f)
                                }
                            }
                            drawLayer(picture.layer)
                        }
                    }
                },
        )
    }
}

private class GhostOrigin(var value: Offset = Offset.Zero)

/** The look [searchPaneSurface] has in [style] while the map draws no glass under it. */
private fun frostedPane(size: Size, density: Float, style: GlassStyle) =
    GlassVeilPainter(
        size = size,
        density = density,
        radius = SEARCH_PANE_RADIUS,
        spec = LiquidGlassTokens.specFor(GlassKind.CARD, opaqueBackdrop = false, style),
        dense = LiquidGlassTokens.specFor(GlassKind.CARD, opaqueBackdrop = true, style),
    )

/** Clips to the plate's outline. [slot] is this node's own place in root pixels. */
private fun Modifier.clipToPlate(shell: SearchShellState, slot: () -> Rect?): Modifier = drawWithCache {
    val outline = Path()
    val radius = SHELL_RADIUS.toPx()
    onDrawWithContent {
        val plate = shell.plate()
        val here = slot()
        if (plate == null || here == null) {
            drawContent()
        } else {
            outline.rewind()
            outline.addRoundRect(
                RoundRect(
                    plate.translate(-here.left, -here.top),
                    CornerRadius(min(radius, min(plate.width, plate.height) / 2f)),
                ),
            )
            clipPath(outline) { this@onDrawWithContent.drawContent() }
        }
    }
}

private class ShellPictureElement(
    private val picture: ShellPicture,
    private val glass: GlassStyle? = null,
    private val dense: Boolean = false,
) : ModifierNodeElement<ShellPictureNode>() {
    override fun create() = ShellPictureNode(picture, glass, dense)

    override fun update(node: ShellPictureNode) = node.retarget(picture, glass, dense)

    override fun InspectorInfo.inspectableProperties() {
        name = "shellPicture"
    }

    override fun equals(other: Any?) =
        other is ShellPictureElement && other.picture === picture && other.glass == glass && other.dense == dense

    override fun hashCode() = 31 * (31 * System.identityHashCode(picture) + glass.hashCode()) + dense.hashCode()
}

/** Draws its content through the picture's layer, so the last frame is still there when the content is not. */
private class ShellPictureNode(
    private var picture: ShellPicture,
    private var glass: GlassStyle?,
    private var dense: Boolean,
) : Modifier.Node(), DrawModifierNode {
    override fun onAttach() {
        picture.source = this
    }

    override fun onDetach() {
        if (picture.source === this) picture.source = null
    }

    fun retarget(next: ShellPicture, on: GlassStyle?, denser: Boolean) {
        glass = on
        dense = denser
        if (next === picture) return
        onDetach()
        picture = next
        next.source = this
    }

    override fun ContentDrawScope.draw() {
        val content = this
        val target = picture
        target.layer.record {
            if (target.source === this@ShellPictureNode) content.drawContent()
        }
        target.glass = glass
        target.dense = dense
        target.filled = true
        drawLayer(target.layer)
    }
}
