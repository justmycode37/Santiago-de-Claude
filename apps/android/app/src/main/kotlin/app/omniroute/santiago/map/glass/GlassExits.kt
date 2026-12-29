package app.omniroute.santiago.map.glass

import app.omniroute.santiago.ui.glass.GlassEntry

/**
 * Main thread only: which surfaces this map may still show as glass, for as long as that is so ([GlassEntry.hold]),
 * whether or not they are still in the UI. The counterpart of [GlassReveal] for surfaces that leave.
 *
 * Snapshots are read in the order of their versions, one a frame. So a surface can only be drawn from when it is
 * published until a frame that read a later snapshot than the last one with it is swapped ([GlassDrawLedger.swapped]);
 * a frame that was under way with an older one proves nothing. One UI frame later the surface is let go, if a group
 * waits for it, else at once. [postFrame] asks for that UI frame, at most one at a time; then [frame] decides. It is
 * asked for only when a surface of a group left, and nothing here asks the map for a frame.
 */
internal class GlassExits(private val postFrame: () -> Unit) {
    private class Held(val entry: GlassEntry) {
        /** The last published snapshot with the surface. */
        var version = 0L
        /** A frame that read a later one was swapped. */
        var gone = false
        /** A UI frame was asked for since. */
        var due = false
    }

    private val held = ArrayList<Held>()
    private var current: GlassSnapshot? = null

    /** A UI frame is asked for. */
    var pending = false
        private set

    /** GL draws: [published] is what its next frame reads, [swapped] the version its last swapped frame read. */
    fun follow(published: GlassSnapshot, registered: List<GlassEntry>, swapped: Long) {
        if (published !== current) {
            current = published
            for (id in published.ids) take(id, published.version, registered)
        }
        var waits = false
        for (i in held.lastIndex downTo 0) {
            val surface = held[i]
            if (swapped <= surface.version) continue
            if (surface.entry.exitGroup == null) {
                held.removeAt(i)
                surface.entry.release()
            } else {
                surface.gone = true
                waits = true
            }
        }
        if (waits && !pending) ask()
    }

    private fun take(id: Long, version: Long, registered: List<GlassEntry>) {
        val surface =
            held.firstOrNull { it.entry.id == id }
                ?: Held(registered.firstOrNull { it.id == id } ?: return).also {
                    held += it
                    it.entry.hold()
                }
        surface.version = version
        // Back before its glass was let go.
        surface.gone = false
        surface.due = false
    }

    private fun ask() {
        pending = true
        for (surface in held) if (surface.gone) surface.due = true
        postFrame()
    }

    /** The UI frame came. Surfaces whose glass went after it was asked for get a frame of their own. */
    fun frame() {
        if (!pending) return
        pending = false
        var waits = false
        for (i in held.lastIndex downTo 0) {
            val surface = held[i]
            if (surface.due) {
                held.removeAt(i)
                surface.entry.release()
            } else if (surface.gone) {
                waits = true
            }
        }
        if (waits) ask()
    }

    /**
     * The context is gone, and maybe with it the swap that seemed to take a surface off the screen: only a frame that
     * [follow] hears of from now on counts.
     */
    fun doubt() {
        for (surface in held) {
            surface.gone = false
            surface.due = false
        }
    }

    /** No frame of this map will change the glass any more: nothing to wait for (the caller removes its callback). */
    fun clear() {
        current = null
        pending = false
        for (surface in held) surface.entry.release()
        held.clear()
    }
}
