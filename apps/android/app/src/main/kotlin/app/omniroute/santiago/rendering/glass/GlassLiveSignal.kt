package app.omniroute.santiago.rendering.glass

/**
 * Tells whether live glass is on screen, once per change. The first report always goes out (so a renderer that fails
 * before it ever drew still says so), later ones only when the value changes. A throwing callback never reaches the
 * render thread's caller.
 */
internal class GlassLiveSignal(private val onLive: (Boolean) -> Unit) {
    private var state = UNKNOWN
    /** How often the callback threw (for the renderer's log and the tests). */
    var callbackFailures = 0
        private set

    val live: Boolean
        get() = state == LIVE

    /** True when the value changed and the callback was called. */
    fun report(live: Boolean): Boolean {
        val next = if (live) LIVE else DOWN
        if (next == state) return false
        state = next
        try {
            onLive(live)
        } catch (t: Throwable) {
            callbackFailures++
        }
        return true
    }

    private companion object {
        const val UNKNOWN = -1
        const val DOWN = 0
        const val LIVE = 1
    }
}
