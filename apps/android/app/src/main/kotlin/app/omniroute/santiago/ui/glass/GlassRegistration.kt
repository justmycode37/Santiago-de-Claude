package app.omniroute.santiago.ui.glass

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.remember
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.node.GlobalPositionAwareModifierNode
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.node.ObserverModifierNode
import androidx.compose.ui.node.observeReads
import androidx.compose.ui.platform.InspectorInfo
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.Dp
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled

/**
 * A surface's claim on real glass. Put [modifier] on the surface (`Modifier.then(registration.modifier)`), and while
 * [live] is true leave its shape transparent: the map draws the glass under it. While [live] is false, paint the
 * surface's own frosted fallback. [live] is Compose state and turns true only after the map drew this surface's glass
 * in a frame; it turns false at once when the map, its GL context or the surface goes away. [veiling] announces that
 * the map is about to take the glass away on its own accord: cover the surface now, while [live] still holds.
 */
@Stable
internal class GlassRegistration
internal constructor(
    private val entry: GlassEntry?,
    val modifier: Modifier,
) {
    val live: Boolean
        get() = entry?.live?.value == true

    val veiling: Boolean
        get() = entry?.veiling?.value == true

    internal companion object {
        val Inert = GlassRegistration(null, Modifier)
    }
}

/**
 * Registers a glass surface of [kind] with corner [radius] for as long as it is composed and [active] (false: no
 * registration, as over a sheet). Without the liquid glass setting, or outside a [GlassHost], nothing is registered and
 * [GlassRegistration.live] stays false. [press] (0..1) is the pressed look, for the renderer.
 *
 * [focus] and [pressure] are for a look that follows a finger ([GlassTouch]): back them with state, and the renderer
 * hears of each change without composition or layout. They are not read while nothing is registered.
 *
 * The surface is the same one for as long as it stays registered: a move, a new [radius] or a new [kind] restyles it in
 * place, and the map alone decides whether what it drew before still stands in for it. One that was inactive, or came
 * to another window or map, is a new surface.
 *
 * It belongs to the [LocalGlassExitGroup] around it, which knows of its glass until the map no longer shows it.
 */
@Composable
internal fun rememberGlassRegistration(
    kind: GlassKind,
    radius: Dp,
    active: Boolean = true,
    press: Float = 0f,
    focus: (() -> Offset)? = null,
    pressure: (() -> Float)? = null,
): GlassRegistration {
    val registry = LocalGlassRegistry.current
    val enabled = LocalLiquidGlassEnabled.current
    val exitGroup = LocalGlassExitGroup.current
    val root = LocalView.current
    val density = LocalDensity.current
    val radiusPx = with(density) { radius.toPx() }
    val on = registry != null && enabled && active
    val touch =
        remember(registry, root, on) {
            if (!on) return@remember null
            GlassTouch(GlassEntry(root), focus, pressure).also {
                // The finger must not recompose the surface.
                Snapshot.withoutReadObservation { it.style(kind, radiusPx, density.density, press) }
            }
        }
    val entry = touch?.entry
    SideEffect {
        if (touch != null) {
            touch.entry.exitGroup = exitGroup
            touch.source(focus, pressure)
            if (touch.style(kind, radiusPx, density.density, press)) registry?.changed(touch.entry)
        }
    }
    DisposableEffect(registry, entry) {
        if (entry != null) registry?.register(entry)
        onDispose { if (entry != null) registry?.unregister(entry) }
    }
    return remember(registry, touch) {
        if (touch != null && registry != null) GlassRegistration(touch.entry, GlassRegionElement(touch, registry))
        else GlassRegistration.Inert
    }
}

private class GlassRegionElement(
    private val touch: GlassTouch,
    private val registry: GlassRegistry,
) : ModifierNodeElement<GlassRegionNode>() {
    override fun create() = GlassRegionNode(touch, registry)

    override fun update(node: GlassRegionNode) = node.retarget(touch, registry)

    override fun InspectorInfo.inspectableProperties() {
        name = "glassRegion"
        properties["kind"] = touch.entry.kind
    }

    override fun equals(other: Any?) =
        other is GlassRegionElement && other.touch === touch && other.registry === registry

    override fun hashCode() = 31 * System.identityHashCode(touch) + System.identityHashCode(registry)
}

/**
 * Tracks where the surface really is, transforms included and clipping not: the glass keeps its full shape. Also passes
 * the finger on ([GlassTouch]) whenever what it read of it changed, once for all changes of a frame.
 */
private class GlassRegionNode(
    private var touch: GlassTouch,
    private var registry: GlassRegistry,
) : Modifier.Node(), GlobalPositionAwareModifierNode, ObserverModifierNode {
    private val entry
        get() = touch.entry

    private var lastCoordinates: LayoutCoordinates? = null
    private var restyled = false
    private val readTouch: () -> Unit = { restyled = touch.refresh() }

    override fun onAttach() = follow()

    override fun onObservedReadsChanged() = follow()

    private fun follow() {
        observeReads(readTouch)
        // A finger only bends the glass, it never voids it: nothing to check on the way.
        if (restyled) registry.changed(urgent = false)
    }

    override fun onGloballyPositioned(coordinates: LayoutCoordinates) {
        if (!coordinates.isAttached) return
        lastCoordinates = coordinates
        place(coordinates)
    }

    /** Runs after layout and before the frame is drawn, so glass that a move voids is covered in that frame. */
    private fun place(coordinates: LayoutCoordinates) {
        entry.coordinates = coordinates
        val box = coordinates.boxInRoot()
        if (entry.place(box.left, box.top, box.right, box.bottom)) registry.changed(entry)
    }

    override fun onDetach() {
        lastCoordinates = null
        if (entry.unplace()) registry.changed(urgent = true)
    }

    fun retarget(touch: GlassTouch, registry: GlassRegistry) {
        if (touch === this.touch && registry === this.registry) return
        val previousEntry = this.entry
        val previousRegistry = this.registry
        this.touch = touch
        this.registry = registry
        if (previousEntry.unplace()) previousRegistry.changed(urgent = true)
        if (isAttached) follow()
        val coords = lastCoordinates
        if (isAttached && coords != null && coords.isAttached) place(coords)
    }
}
