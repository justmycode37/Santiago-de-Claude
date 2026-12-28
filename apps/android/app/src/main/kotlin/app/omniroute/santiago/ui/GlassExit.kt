package app.omniroute.santiago.ui

import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.toRect
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.ClipOp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.inset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.findRootCoordinates
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.node.DrawModifierNode
import androidx.compose.ui.node.GlobalPositionAwareModifierNode
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.node.invalidateDraw
import androidx.compose.ui.platform.InspectorInfo
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.toSize
import app.omniroute.santiago.map.glass.VEIL_SETTLE_FRAMES
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.ui.glass.GlassEntry
import app.omniroute.santiago.ui.glass.GlassExitGroup
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.GlassVeilPainter
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import app.omniroute.santiago.ui.glass.LocalGlassExitGroup
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import app.omniroute.santiago.ui.glass.VEIL_RISE_MS
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

// The map draws the glass of its controls, and its next frame can come half a second after the one without them. So
// controls that make way for Search leave their last picture on the map until their glass is gone, too. A busy map's
// next frame can as well be on screen before the UI's, so the map keeps their glass until the picture has a body of its
// own. Where Search has come over them meanwhile, they are not shown ([underSearch]). Without Liquid Glass there is
// nothing to wait for, and nothing here does anything.

/** The picture goes in this long once the map has let the glass go. */
internal const val GLASS_EXIT_DISSOLVE_MS = 110

/** The shadow of a frosted control reaches this far at most. */
private val SHADOW_ROOM = 48.dp

/** Whether controls at this opacity may have the map's glass. It is always whole: under faint ones, an empty slab. */
internal fun mayHaveGlass(ink: Float): Boolean = ink >= 0.98f

/** A slab of the map's glass, in the pixels of the picture that stands on it. */
internal class GlassPlate(private val kind: GlassKind, private val radius: Dp, val bounds: Rect) {
    /** What the surface itself would show without the map's glass. */
    fun painter(density: Float, style: GlassStyle) =
        GlassVeilPainter(
            size = bounds.size,
            density = density,
            radius = radius,
            spec = LiquidGlassTokens.specFor(kind, opaqueBackdrop = false, style),
            dense = LiquidGlassTokens.specFor(kind, opaqueBackdrop = true, style),
        )
}

/**
 * Controls that leave the screen together, and what stands in for them afterwards. Compose them in [GlassExitScope]
 * with [glassExitPicture], say in every composition whether they are there ([follow]), and put a [GlassExitGhost] right
 * over the map for as long as they are not. Main thread only.
 */
@Stable
internal class GlassExit(internal val picture: ShellPicture) {
    val group = GlassExitGroup()

    /** The picture stands on the map. */
    var standing by mutableStateOf(false)
        private set

    /**
     * How much of the controls is still to be seen, 0..1. It stays when they come back before their picture is gone, so
     * they can go on from there; 0 once it is. Read it while drawing.
     */
    var ink by mutableFloatStateOf(0f)
        private set

    /** Some of the controls is still to be seen. */
    val visible: Boolean by derivedStateOf { ink > 0f }

    /** How much of the frosted body stands under the picture. The map's glass goes unseen beneath it. */
    var body by mutableFloatStateOf(0f)
        private set

    // Plain memory: all of it is there before anything of the picture is composed.
    internal var enabled = false
    internal var registry: GlassRegistry? = null

    /** Where the controls are or were, in root pixels, and how wide the window was then. */
    internal var place = Rect.Zero
        private set

    internal var window = 0
        private set

    internal var plates: List<GlassPlate> = emptyList()
        private set

    private var shown = false
    /** Lets the map take away the glass it keeps for the picture (null: it keeps none). */
    private var release: (() -> Unit)? = null

    /**
     * Whether the controls are there in this composition: the one that takes them away still knows their glass. With
     * [handOver] their picture stays, at the opacity they had ([from]). Without it they are gone at once, which is
     * right wherever something opaque or an animation of its own takes their place.
     */
    fun follow(shown: Boolean, handOver: Boolean = false, from: () -> Float = { 1f }) {
        val leaves = this.shown && !shown
        val hands = handOver && enabled
        this.shown = shown
        when {
            shown -> standing = false
            leaves && hands && picture.filled && !place.isEmpty -> {
                val left = Snapshot.withoutReadObservation {
                    val glass = liveGlass()
                    plates = glass.map { plateOf(it) }
                    maxOf(from(), ink).also { if (it > 0f && glass.isNotEmpty()) release = registry?.keep(glass) }
                }
                ink = left
                body = 0f
                standing = left > 0f
            }
            leaves || !hands -> drop()
        }
    }

    /** Frosted surfaces are not among them: their body is in the picture. */
    private fun liveGlass(): List<GlassEntry> =
        registry?.registered.orEmpty().filter { it.exitGroup === group && it.placed && it.live.value }

    private fun plateOf(entry: GlassEntry) =
        GlassPlate(
            kind = entry.kind,
            radius = (entry.radius / entry.density).dp,
            bounds = Rect(entry.left, entry.top, entry.right, entry.bottom).translate(-place.left, -place.top),
        )

    /** The map need not keep the glass any longer: the body is on screen, or no picture stands there. */
    internal fun letGo() {
        release?.invoke()
        release = null
    }

    /** Waits for the map, then goes. Cancelled, it leaves everything as it is on screen. */
    internal suspend fun leave(reduced: Boolean) = coroutineScope {
        if (group.pending) {
            // As when the map takes glass away by itself: the frosted body first, so its going changes nothing.
            if (reduced) body = 1f
            launch {
                if (!reduced) {
                    animate(body, 1f, animationSpec = tween(VEIL_RISE_MS, easing = LinearOutSlowInEasing)) { value, _ ->
                        body = value
                    }
                }
                repeat(VEIL_SETTLE_FRAMES) { withFrameNanos {} }
                letGo()
            }
            snapshotFlow { group.pending }.first { !it }
        }
        // Sooner only if no map shows the glass any more: one that draws again must not bring it back.
        letGo()
        if (!reduced) {
            animate(ink, 0f, animationSpec = tween(GLASS_EXIT_DISSOLVE_MS)) { value, _ -> ink = value }
        }
        drop()
    }

    private fun drop() {
        standing = false
        ink = 0f
        body = 0f
        plates = emptyList()
    }

    internal fun placed(coordinates: LayoutCoordinates) {
        place = Rect(coordinates.positionInRoot(), coordinates.size.toSize())
        window = coordinates.findRootCoordinates().size.width
    }
}

/** Call it where [GlassExit.follow] is called, so that both hear of the setting together. */
@Composable
internal fun rememberGlassExit(): GlassExit {
    val layer = rememberGraphicsLayer()
    val exit = remember(layer) { GlassExit(ShellPicture(layer)) }
    exit.enabled = LocalLiquidGlassEnabled.current
    exit.registry = LocalGlassRegistry.current
    // After the controls left or came back in this composition, so the map hears of both together.
    SideEffect { if (!exit.standing) exit.letGo() }
    DisposableEffect(exit) { onDispose { exit.letGo() } }
    return exit
}

/** All glass in [content] leaves with [exit]. */
@Composable
internal fun GlassExitScope(exit: GlassExit, content: @Composable () -> Unit) =
    CompositionLocalProvider(LocalGlassExitGroup provides exit.group, content = content)

/** Keeps the last picture of what it is on, as large as that. Inside any fading of the controls as a whole. */
@Composable
internal fun Modifier.glassExitPicture(exit: GlassExit): Modifier =
    if (LocalLiquidGlassEnabled.current) this then GlassExitPictureElement(exit) else this

private class GlassExitPictureElement(private val exit: GlassExit) : ModifierNodeElement<GlassExitPictureNode>() {
    override fun create() = GlassExitPictureNode(exit)

    override fun update(node: GlassExitPictureNode) = node.retarget(exit)

    override fun InspectorInfo.inspectableProperties() {
        name = "glassExitPicture"
    }

    override fun equals(other: Any?) = other is GlassExitPictureElement && other.exit === exit

    override fun hashCode() = System.identityHashCode(exit)
}

/**
 * Draws its content through the picture's layer: the same commands, kept. Layers inside it still move by themselves.
 */
private class GlassExitPictureNode(private var exit: GlassExit) :
    Modifier.Node(), DrawModifierNode, GlobalPositionAwareModifierNode {

    override fun onAttach() {
        exit.picture.source = this
    }

    override fun onDetach() {
        if (exit.picture.source === this) exit.picture.source = null
    }

    fun retarget(next: GlassExit) {
        if (next === exit) return
        onDetach()
        exit = next
        onAttach()
    }

    override fun onGloballyPositioned(coordinates: LayoutCoordinates) {
        if (coordinates.isAttached) exit.placed(coordinates)
    }

    override fun ContentDrawScope.draw() {
        val content = this
        val target = exit.picture
        target.layer.record {
            if (target.source === this@GlassExitPictureNode) content.drawContent()
        }
        target.filled = true
        drawLayer(target.layer)
    }
}

/**
 * Leaves out of this what [shell] has in front of it: all that is under the shared plate, and under the results as much
 * as there is of them to be seen. Both are clear enough to read an icon through. It goes by the places and the motion
 * Search itself is drawn with, so it holds on the way in, on the way out and wherever that turns round, and at rest
 * nothing is drawn again. What Search does not reach stays whole. Put it outside any fading of the controls.
 */
@Composable
internal fun Modifier.underSearch(shell: SearchShellState): Modifier =
    // In a layer of its own: a frame of the motion draws this again and nothing around it.
    if (LocalLiquidGlassEnabled.current) this.graphicsLayer {}.then(UnderSearchElement(shell)) else this

private class UnderSearchElement(private val shell: SearchShellState) : ModifierNodeElement<UnderSearchNode>() {
    override fun create() = UnderSearchNode(shell)

    override fun update(node: UnderSearchNode) {
        node.shell = shell
    }

    override fun InspectorInfo.inspectableProperties() {
        name = "underSearch"
    }

    override fun equals(other: Any?) = other is UnderSearchElement && other.shell === shell

    override fun hashCode() = System.identityHashCode(shell)
}

private class UnderSearchNode(var shell: SearchShellState) :
    Modifier.Node(), DrawModifierNode, GlobalPositionAwareModifierNode {
    private val plateOutline = Path()
    private val resultsOutline = Path()
    private val layer = Paint()

    /** Its own place in root pixels, physical like those of Search. */
    private var here = Rect.Zero

    override fun onGloballyPositioned(coordinates: LayoutCoordinates) {
        if (!coordinates.isAttached) return
        val now = Rect(coordinates.positionInRoot(), coordinates.size.toSize())
        if (now == here) return
        here = now
        invalidateDraw()
    }

    override fun ContentDrawScope.draw() {
        val content = this
        val present = shell.visible
        val plate = if (present) plateInFront() else null
        // Where they rest: while they fade they are up to 10 dp above it, which no fade this soft shows.
        val results = if (present) shell.pane?.takeIf { it.overlaps(here) } else null
        val seen = if (results != null) paneInk(shell.paneProgress) else 0f
        if (results != null && seen > 0f) resultsOutline.follow(results, SEARCH_PANE_RADIUS.toPx())
        if (plate == null) {
            drawBesideResults(seen)
        } else {
            plateOutline.follow(plate, SHELL_RADIUS.toPx())
            clipPath(plateOutline, ClipOp.Difference) { content.drawBesideResults(seen) }
        }
    }

    /** The plate never gets below both of its places. What stands there, like the bar, hears nothing of its motion. */
    private fun plateInFront(): Rect? {
        val lowest = maxOf(shell.planner?.bottom ?: 0f, shell.header?.bottom ?: 0f)
        return if (here.top < lowest) shell.plate()?.takeIf { it.overlaps(here) } else null
    }

    private fun ContentDrawScope.drawBesideResults(seen: Float) {
        val content = this
        when {
            seen <= 0f -> drawContent()
            seen >= 1f -> clipPath(resultsOutline, ClipOp.Difference) { content.drawContent() }
            else -> {
                // Only while the results fade: drawn once, and then taken back under them.
                val canvas = drawContext.canvas
                canvas.saveLayer(size.toRect().inflate(SHADOW_ROOM.toPx()), layer)
                drawContent()
                drawPath(resultsOutline, Color.Black, alpha = seen, blendMode = BlendMode.DstOut)
                canvas.restore()
            }
        }
    }

    private fun Path.follow(place: Rect, radius: Float) {
        rewind()
        val corner = min(radius, min(place.width, place.height) / 2f)
        addRoundRect(RoundRect(place.translate(-here.left, -here.top), CornerRadius(corner)))
    }
}

/**
 * What is left of the controls of [exit]: a picture where they stood, without touch targets or semantics. Insets that
 * have changed since, such as a keyboard's, do not move it. Compose it right over the map while the controls are gone;
 * where [shell] covers their glass, it is not shown. While it waits for the map nothing runs, and its fades compose
 * nothing.
 */
@Composable
internal fun GlassExitGhost(exit: GlassExit, shell: SearchShellState) {
    val reduced = rememberReducedMotion()
    val density = LocalDensity.current
    val direction = LocalLayoutDirection.current
    LaunchedEffect(exit, exit.standing, reduced) {
        // The recording holds on to the controls it was made from.
        if (exit.standing) exit.leave(reduced) else exit.picture.forget(density, direction)
    }
    if (!exit.standing) return
    val appearance = LocalGlassAppearance.current
    val style = GlassStyle.adjusted(LocalGlassLight.current, appearance.frost, appearance.tint, appearance.depth)
    Spacer(
        Modifier.standWhereItWas(exit)
            .underSearch(shell)
            .graphicsLayer {
                compositingStrategy = CompositingStrategy.ModulateAlpha
                alpha = exit.ink
            }
            .drawWithCache {
                val bodies = exit.plates.map { it.bounds to it.painter(this.density, style) }
                onDrawBehind {
                    val body = exit.body
                    if (body > 0f)
                        for ((at, painter) in bodies) {
                            // The painter fills the scope it draws in. The shadow is the map's, and goes with its
                            // glass.
                            inset(at.left, at.top, size.width - at.right, size.height - at.bottom) {
                                painter.draw(this, level = body, thickness = 0f, shadow = false, press = 0f)
                            }
                        }
                    if (exit.picture.filled) drawLayer(exit.picture.layer)
                }
            },
    )
}

/**
 * Takes no room, and is as large as the picture. A window of another width has other places: there it is not shown, and
 * the map keeps no glass for it.
 */
private fun Modifier.standWhereItWas(exit: GlassExit): Modifier = layout { measurable, _ ->
    val place = exit.place
    val ghost = measurable.measure(Constraints.fixed(place.width.roundToInt(), place.height.roundToInt()))
    layout(0, 0) {
        val here = coordinates?.takeIf { it.isAttached }
        if (here != null && here.findRootCoordinates().size.width == exit.window) {
            val origin = here.positionInRoot()
            ghost.place((place.left - origin.x).roundToInt(), (place.top - origin.y).roundToInt())
        } else if (here != null) {
            exit.letGo()
        }
    }
}

/**
 * True from the way out of Search until its keyboard is down. [searching]: Search is open. The keyboard is only asked
 * about on that way out, so its coming composes nothing here; without Liquid Glass it never is.
 */
@Composable
internal fun rememberKeyboardLeaving(searching: Boolean): Boolean {
    if (!LocalLiquidGlassEnabled.current) return false
    val ime = WindowInsets.ime
    val density = LocalDensity.current
    val up by remember(ime, density) { derivedStateOf { ime.getBottom(density) > 0 } }
    val leaving = remember { BooleanArray(1) }
    if (searching) leaving[0] = true else if (leaving[0] && !up) leaving[0] = false
    return leaving[0] && !searching
}

/**
 * [safeDrawingPadding] for glass that comes back from Search. While Search's keyboard is still [keyboardLeaving], the
 * glass is where it will stay, and where its picture stood, instead of riding down on the keyboard.
 */
@Composable
internal fun Modifier.glassSafePadding(keyboardLeaving: Boolean): Modifier =
    if (keyboardLeaving) {
        windowInsetsPadding(WindowInsets.systemBars.union(WindowInsets.displayCutout))
    } else {
        safeDrawingPadding()
    }
