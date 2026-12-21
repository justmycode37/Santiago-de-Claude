package app.omniroute.santiago.ui.glass

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.findRootCoordinates
import androidx.compose.ui.node.GlobalPositionAwareModifierNode
import androidx.compose.ui.node.ModifierNodeElement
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
 * in a frame; it turns false at once when the map, its GL context or the surface goes away.
 */
@Stable
internal class GlassRegistration internal constructor(
    private val entry: GlassEntry?,
    val modifier: Modifier,
) {
    val live: Boolean get() = entry?.live?.value == true

    internal companion object {
        val Inert = GlassRegistration(null, Modifier)
    }
}

/**
 * Registers a glass surface of [kind] with corner [radius] for as long as it is composed and [active] (false: no
 * registration, as over a sheet). Without the liquid glass setting, or outside a [GlassHost], nothing is registered
 * and [GlassRegistration.live] stays false. [press] (0..1) is the pressed look, for the renderer.
 */
@Composable
internal fun rememberGlassRegistration(
    kind: GlassKind,
    radius: Dp,
    active: Boolean = true,
    press: Float = 0f,
): GlassRegistration {
    val registry = LocalGlassRegistry.current
    val enabled = LocalLiquidGlassEnabled.current
    val root = LocalView.current
    val density = LocalDensity.current
    val radiusPx = with(density) { radius.toPx() }
    val on = registry != null && enabled && active
    val entry = remember(registry, root, on, kind) {
        if (on) GlassEntry(root).apply { style(kind, radiusPx, density.density, press) } else null
    }
    SideEffect {
        if (entry != null && entry.style(kind, radiusPx, density.density, press)) registry?.changed(urgent = false)
    }
    DisposableEffect(registry, entry) {
        if (entry != null) registry?.register(entry)
        onDispose { if (entry != null) registry?.unregister(entry) }
    }
    return remember(registry, entry) {
        if (entry != null && registry != null) GlassRegistration(entry, GlassRegionElement(entry, registry))
        else GlassRegistration.Inert
    }
}

private class GlassRegionElement(
    private val entry: GlassEntry,
    private val registry: GlassRegistry,
) : ModifierNodeElement<GlassRegionNode>() {
    override fun create() = GlassRegionNode(entry, registry)

    override fun update(node: GlassRegionNode) = node.retarget(entry, registry)

    override fun InspectorInfo.inspectableProperties() {
        name = "glassRegion"
        properties["kind"] = entry.kind
    }

    override fun equals(other: Any?) =
        other is GlassRegionElement && other.entry === entry && other.registry === registry

    override fun hashCode() = 31 * System.identityHashCode(entry) + System.identityHashCode(registry)
}

/** Tracks where the surface really is, transforms included and clipping not: the glass keeps its full shape. */
private class GlassRegionNode(
    private var entry: GlassEntry,
    private var registry: GlassRegistry,
) : Modifier.Node(), GlobalPositionAwareModifierNode {
    private var lastCoordinates: LayoutCoordinates? = null

    override fun onGloballyPositioned(coordinates: LayoutCoordinates) {
        if (!coordinates.isAttached) return
        lastCoordinates = coordinates
        val box = coordinates.findRootCoordinates().localBoundingBoxOf(coordinates, clipBounds = false)
        if (entry.place(box.left, box.top, box.right, box.bottom)) registry.changed(urgent = false)
    }

    override fun onDetach() {
        lastCoordinates = null
        if (entry.unplace()) registry.changed(urgent = true)
    }

    fun retarget(entry: GlassEntry, registry: GlassRegistry) {
        if (entry === this.entry && registry === this.registry) return
        val previousEntry = this.entry
        val previousRegistry = this.registry
        this.entry = entry
        this.registry = registry
        if (previousEntry.unplace()) previousRegistry.changed(urgent = true)
        val coords = lastCoordinates
        if (isAttached && coords != null && coords.isAttached) {
            val box = coords.findRootCoordinates().localBoundingBoxOf(coords, clipBounds = false)
            if (entry.place(box.left, box.top, box.right, box.bottom)) registry.changed(urgent = false)
        }
    }
}
