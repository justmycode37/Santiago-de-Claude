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
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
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
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.GraphicsLayerScope
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.node.DrawModifierNode
import androidx.compose.ui.node.ModifierNodeElement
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
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope

// The planner's bar and Search's header are one plate. It belongs to the map's workspace, below both contents, and
// moves between the two places on one spring; only what stands on it crossfades. Everything here is read while
// measuring and drawing, so a frame of the motion composes nothing.

internal const val SEARCH_SHELL_TAG = "search-shell"

/** Critically damped: 90 % of the way after 0.2 s, at rest after 0.4 s, and it never overshoots from rest. */
internal const val SEARCH_SHELL_OMEGA = 20f

/** Corners of the plate that the planner and Search share. */
internal val SHELL_RADIUS = 23.dp

/** Corners of the results' card, in Search and on its way out. */
internal val SEARCH_PANE_RADIUS = 18.dp
private val PANE_LIFT = 10.dp
private const val PANE_SHRINK = 0.015f
private const val PRESS_SHRINK = 0.015f

/** Opacity of the planner's content on the way to Search (0: planner, 1: Search). */
internal fun plannerInk(progress: Float): Float = 1f - smoothstep(0f, 0.45f, progress)

/** Opacity of the search header's content. It overlaps [plannerInk] only while both are faint. */
internal fun headerInk(progress: Float): Float = smoothstep(0.3f, 0.85f, progress)

/** Opacity of the results below the header. */
internal fun paneInk(progress: Float): Float = smoothstep(0.25f, 0.95f, progress)

/** Opacity of the map's own buttons, which Search replaces. */
internal fun controlsInk(progress: Float): Float = 1f - smoothstep(0f, 0.5f, progress)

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

    fun forget(density: Density, direction: LayoutDirection) {
        if (!filled || source != null) return
        filled = false
        layer.record(density, direction, IntSize(1, 1)) {}
    }
}

@Stable
internal class SearchShellState(
    open: Boolean,
    val headerPicture: ShellPicture,
    val panePicture: ShellPicture,
) {
    private val spring = SpringValue(if (open) 1f else 0f, SEARCH_SHELL_OMEGA)

    /** 0: the planner's bar, 1: Search's header. Read it while measuring or drawing. */
    val progress: Float
        get() = spring.value.coerceIn(0f, 1f)

    val open: Boolean
        get() = spring.target >= 1f

    /** Something of Search is on screen, or about to be. */
    val visible: Boolean by derivedStateOf { spring.target >= 1f || spring.running || spring.value > 0f }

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

    /** Presses on the planner's fields: the whole plate answers. */
    val fieldPress = MutableInteractionSource()

    /** Plain memory for the layout: the planner is not composed while Search is open. */
    internal var plannerSize = IntSize.Zero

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
        when {
            animate -> spring.retarget(goal, reducedMotion = false, scope = scope)
            spring.running || spring.value != goal || spring.target != goal -> spring.snap(goal)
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
    val shell = remember(header, pane) { SearchShellState(open, ShellPicture(header), ShellPicture(pane)) }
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
    dragging: () -> Boolean,
    modifier: Modifier = Modifier,
    planner: (@Composable () -> Unit)?,
) {
    val reduced = rememberReducedMotion()
    val pinOut = dragging()
    val dragAlpha =
        animateFloatAsState(
            targetValue = if (pinOut) PIN_DRAG_CARD_ALPHA else 1f,
            animationSpec = tween(if (reduced) 0 else 150),
            label = "searchShellDragAlpha",
        )
    val pressed by shell.fieldPress.collectIsPressedAsState()
    val press =
        animateFloatAsState(
            targetValue = if (pressed && planner != null) 1f else 0f,
            animationSpec =
                if (reduced) snap() else spring(dampingRatio = 1f, stiffness = if (pressed) 1400f else 420f),
            label = "searchShellPress",
        )
    Layout(
        content = {
            ShellPlate(shell, press, dragAlpha, reduced)
            if (planner != null) {
                Box(
                    modifier =
                        Modifier.graphicsLayer {
                                alpha = dragAlpha.value
                                pressScale(shell, press)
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

/** One surface for the planner and for Search. */
@Composable
private fun ShellPlate(
    shell: SearchShellState,
    press: State<Float>,
    dragAlpha: State<Float>,
    reduced: Boolean,
) {
    val palette = chromePalette()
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
                pressScale(shell, press)
            }
            .shadow(6.dp, RoundedCornerShape(SHELL_RADIUS), clip = false)
            .drawBehind {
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
            // The map must not take a touch that misses the content's own targets.
            .pointerInput(Unit) {},
    )
}

/**
 * The place of Search's header: reports it and lets its content ride on the plate. Search draws no surface of its own
 * then.
 */
internal fun Modifier.searchShellHeader(shell: SearchShellState): Modifier =
    this.onGloballyPositioned { shell.header = Rect(it.positionInRoot(), it.size.toSize()) }
        .clipToPlate(shell) { shell.header }
        .graphicsLayer {
            compositingStrategy = CompositingStrategy.ModulateAlpha
            alpha = shell.headerAlpha()
            val move = shell.headerOffset()
            translationX = move.x
            translationY = move.y
        }
        .then(ShellPictureElement(shell.headerPicture))

/** The place of the results: they come out from under the header and go back there. */
internal fun Modifier.searchShellPane(shell: SearchShellState): Modifier =
    this.onGloballyPositioned { shell.pane = Rect(it.positionInRoot(), it.size.toSize()) }
        .graphicsLayer {
            // Without a layer of its own the shadow is not cut off at the pane's edge while it fades.
            compositingStrategy = CompositingStrategy.ModulateAlpha
            val ink = paneInk(shell.progress)
            alpha = ink
            transformOrigin = TransformOrigin(0.5f, 0f)
            translationY = -PANE_LIFT.toPx() * (1f - ink)
            scaleX = 1f - PANE_SHRINK * (1f - ink)
            scaleY = scaleX
        }

/** Keeps the last picture of the results, with their surface, for [SearchGhost]. */
internal fun Modifier.searchPanePicture(shell: SearchShellState?): Modifier =
    if (shell == null) this else then(ShellPictureElement(shell.panePicture))

/**
 * What is left of Search on its way out: pictures without touch targets, semantics or a text field. The header's stands
 * on the shared plate; the results' has their own surface in it.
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
                    alpha = paneInk(shell.progress)
                }
                .drawBehind {
                    val slot = shell.pane ?: return@drawBehind
                    val hidden = 1f - paneInk(shell.progress)
                    if (hidden >= 1f || !shell.panePicture.filled) return@drawBehind
                    val at = slot.topLeft - origin.value
                    val lift = PANE_LIFT.toPx() * hidden
                    val size = 1f - PANE_SHRINK * hidden
                    withTransform({
                        translate(at.x, at.y - lift)
                        scale(size, size, pivot = Offset(slot.width / 2f, 0f))
                    }) {
                        drawLayer(shell.panePicture.layer)
                    }
                },
        )
    }
}

private class GhostOrigin(var value: Offset = Offset.Zero)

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

private class ShellPictureElement(private val picture: ShellPicture) : ModifierNodeElement<ShellPictureNode>() {
    override fun create() = ShellPictureNode(picture)

    override fun update(node: ShellPictureNode) = node.retarget(picture)

    override fun InspectorInfo.inspectableProperties() {
        name = "shellPicture"
    }

    override fun equals(other: Any?) = other is ShellPictureElement && other.picture === picture

    override fun hashCode() = System.identityHashCode(picture)
}

/** Draws its content through the picture's layer, so the last frame is still there when the content is not. */
private class ShellPictureNode(private var picture: ShellPicture) : Modifier.Node(), DrawModifierNode {
    override fun onAttach() {
        picture.source = this
    }

    override fun onDetach() {
        if (picture.source === this) picture.source = null
    }

    fun retarget(next: ShellPicture) {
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
        target.filled = true
        drawLayer(target.layer)
    }
}
