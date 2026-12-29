package app.omniroute.santiago.rendering.glass

import android.opengl.GLES20
import android.opengl.GLES30
import android.os.Build
import android.os.Trace
import android.util.Log
import app.omniroute.santiago.rendering.MapLayerFrame
import app.omniroute.santiago.rendering.MapLayerPrograms
import app.omniroute.santiago.rendering.MapLayerRenderer
import app.omniroute.santiago.rendering.MsaaFallbackPolicy

private const val TAG = "GlassRenderer"

/** [block] inside a trace section named [label] when [on]; [on] already implies an SDK that has tracing. */
private inline fun <T> traced(on: Boolean, label: String, block: () -> T): T {
    if (on) Trace.beginSection(label)
    try {
        return block()
    } finally {
        if (on) Trace.endSection()
    }
}

/**
 * Answers whether any moving overlay drawn under the glass this frame reaches into a viewport rectangle `[x0, x1)
 * × [y0, y1)` in GL viewport pixels (y up, end-exclusive). A `fun interface` avoids primitive boxing on the per-region
 * query; callers should allocate one instance and reuse it across frames.
 */
internal fun interface GlassBackdropTouch {
    fun touches(x0: Int, y0: Int, x1: Int, y1: Int): Boolean
}

/**
 * Live Liquid Glass drawn inside MapLibre's frame. Bind it to the style's last custom layer through
 * [app.omniroute.santiago.rendering.MapLayerBridge]: when its turn comes the whole map is in the framebuffer.
 *
 * A frame with glass: (1) every region's padded backdrop is copied out of MapLibre's framebuffer before any glass is
 * drawn (glBlitFramebuffer, no CPU readback); (2) per lane with a wide blur, a 2 × 2 or 4 × 4 mean in linear light into
 * a small sRGB texture shared by the lanes of that factor; (3) per lane, a horizontal then a vertical Gaussian pass in
 * linear light, each downsampled after its own axis, once per group of overlapping regions; (4) each region is
 * composited over the map in list order with its refraction, toning, light and shadows. Compose's ink is drawn by
 * another view above the map, so it is never in the backdrop.
 *
 * Everything runs on MapLibre's render thread. [regions] and [style] are called there once a frame and must return
 * immutable snapshots. An empty list costs no GL call at all, and nothing here ever asks for another frame, so an idle
 * map stays idle.
 * - [onDrawn] follows every frame that read [regions]: bit i of its mask is set when regions[i] was composited in this
 *   frame (0: nothing was drawn, as for an empty list, a skipped frame or a failure). Its caller dedupes it.
 * - [onLive] says true once glass has really been drawn without a GL error, false after a context loss, a teardown or a
 *   failure, once per change.
 * - [holdTargets] true: frames without glass are a short suppression (pacing withholds the glass while the map moves),
 *   so they do not count towards freeing the targets; [trim] and teardown still free them.
 * - [onFailure] says, once per context, that this renderer gave up (shader, framebuffer, GL error, exception): it has
 *   freed its GL objects and draws nothing until the next context. A normal teardown never calls it. No exception
 *   leaves this class.
 */
internal open class GlassRenderer(
    private val regions: () -> List<GlassRegion>,
    private val onLive: (Boolean) -> Unit,
    private val style: () -> GlassStyle = { GlassStyle.LIVE },
    private val onDrawn: (Long) -> Unit = {},
    private val onFailure: () -> Unit = {},
    private val holdTargets: () -> Boolean = { false },
) : MapLayerRenderer {
    private val signal = GlassLiveSignal(onLive)
    private val plan = GlassPlan()
    private val state = GlassGlState()
    private val ints = IntArray(4)
    private val viewport = IntArray(4)

    private var built = false
    private var disabled = false
    /** The next frame that draws checks glGetError: after a context, a build, any new texture or framebuffer. */
    private var verify = true
    /** Contexts seen, for the one-line live diagnostic. */
    private var context = 0

    private var blurProgram = 0
    private var compositeProgram = 0
    private var shadowProgram = 0
    private var preProgram = 0
    private var blurPass = -1
    private var blurOthers = IntArray(0)
    private var preVectors = IntArray(0)
    private var preOthers = IntArray(0)
    private var compositeData = -1
    private var compositeQuad = -1
    private var compositeOthers = IntArray(0)
    private var shadowData = -1
    private var shadowView = -1
    private var shadowOuter = -1
    private var shadowInner = -1
    private var vertexArray = 0
    /** Viewport last uploaded to [compositeProgram]'s and [shadowProgram]'s `uView`. */
    private var viewX = Int.MIN_VALUE
    private var viewY = Int.MIN_VALUE
    private var viewW = Int.MIN_VALUE
    private var viewH = Int.MIN_VALUE
    private var shadowViewX = Int.MIN_VALUE
    private var shadowViewY = Int.MIN_VALUE
    private var shadowViewW = Int.MIN_VALUE
    private var shadowViewH = Int.MIN_VALUE
    /** Last lane & tap version uploaded to [blurProgram]'s `uTap`/`uTaps`/`uCenter`, plus `uDecode`. */
    private var blurTapLane = -1
    private var blurTapVersion = -1
    private var blurDecode = -1f

    private var targetWidth = 0
    private var targetHeight = 0
    private var captureTexture = 0
    private var captureFramebuffer = 0
    private var captureWidth = 0
    private var captureHeight = 0
    private var captureFormat = 0
    private val tmpTexture = IntArray(GlassPlan.LANES)
    private val tmpFramebuffer = IntArray(GlassPlan.LANES)
    private val frostTexture = IntArray(GlassPlan.LANES)
    private val frostFramebuffer = IntArray(GlassPlan.LANES)
    private val laneStep = IntArray(GlassPlan.LANES)
    private val lanePre = IntArray(GlassPlan.LANES)
    /** The pre-downsampled backdrop for each factor of [PRE_SLOT_FACTORS], shared by the lanes that use it. */
    private val smallTexture = IntArray(PRE_SLOTS)
    private val smallFramebuffer = IntArray(PRE_SLOTS)

    /** What MapLibre's framebuffer is, read again only when it or its size changes. */
    private var msaa = false
    private var targetFramebuffer = -1
    private var framebufferWidth = -1
    private var framebufferHeight = -1
    /** Capture formats a copy out of this framebuffer may use, best first; [formatIndex] is the one in use. */
    private var formats = SINGLE_SAMPLE_FORMATS
    private var formatIndex = 0
    /** No capture format works for this framebuffer: no glass until it or its size changes. */
    private var blocked = false

    /** Frames in a row that drew no glass while targets were held; [trim] asks to free them at the next such frame. */
    private var idleFrames = 0
    @Volatile private var trimRequested = false
    @Volatile private var backdropTrimmed = false

    private var mapFramebuffer = 0

    /** Pending one-shot replay hint, consumed and reset at the start of the next [render]. Render thread only. */
    private var replayCopy = 0
    private var replayMarkersMoved = true
    private var replayTouched: GlassBackdropTouch? = null

    /** Cached contents of [captureTexture] and [frostTexture] across [MapReplay] frames of one still map copy. */
    private var cachedCopyId = 0
    private var cachedVpX = 0
    private var cachedVpY = 0
    private var cachedVpW = 0
    private var cachedVpH = 0
    private var cachedMsaa = false
    private var cachedCaptureFormat = 0
    private var cachedOriginX = 0
    private var cachedOriginY = 0
    private var cachedCaptureCount = 0
    private val cachedCapture = IntArray(GlassPlan.MAX_REGIONS * 4)
    private val cachedCaptureDirty = BooleanArray(GlassPlan.MAX_REGIONS)

    private val cachedLaneValid = BooleanArray(GlassPlan.LANES)
    private val cachedLaneStep = IntArray(GlassPlan.LANES)
    private val cachedLanePre = IntArray(GlassPlan.LANES)
    private val cachedLaneHalf = BooleanArray(GlassPlan.LANES)
    private val cachedLaneRadius = IntArray(GlassPlan.LANES)
    private val cachedLaneSigma = FloatArray(GlassPlan.LANES)
    private val cachedLaneCount = IntArray(GlassPlan.LANES)
    private val cachedLaneFrost = IntArray(GlassPlan.LANES * GlassPlan.MAX_REGIONS * 4)
    private val cachedLaneFrostDirty = BooleanArray(GlassPlan.LANES * GlassPlan.MAX_REGIONS)

    /** Per-frame reuse plan computed by [prepareBackdropReuse] (primitive arrays, zero per-frame allocations). */
    private var activeOriginX = 0
    private var activeOriginY = 0
    private val laneCompatible = BooleanArray(GlassPlan.LANES)
    private val regionNeedsCapture = BooleanArray(GlassPlan.MAX_REGIONS)
    private val regionNextDirty = BooleanArray(GlassPlan.MAX_REGIONS)
    private val groupNeedsBlur = BooleanArray(GlassPlan.MAX_REGIONS)
    private var anyNeedsCapture = true
    private var allNeedCapture = true
    private var anyNeedsBlur = true

    /**
     * Render thread: optional hint for the very next [render] call (one-shot; consumed and reset by that call).
     * - [copy]: non-zero token identifying the still map copy and lifted pin sheets in the framebuffer (`0` means a
     *   fresh MapLibre frame and forces full recapture; change [copy] whenever the map copy or a pin sheet changes).
     * - [markersMoved]: `false` when nothing under the glass moved since the last frame this renderer drew.
     * - [touched]: whether any marker drawn THIS frame reaches into `[x0, x1) × [y0, y1)` (GL viewport pixels, y up,
     *   end-exclusive); `null` means unknown and recaptures. Called at most once per planned region and frame.
     */
    fun hintReplay(copy: Int, markersMoved: Boolean, touched: GlassBackdropTouch? = null) {
        replayCopy = copy
        replayMarkersMoved = markersMoved
        replayTouched = touched
    }

    /** Any thread: forget cached backdrops now and free offscreen targets at the next frame that draws no glass. */
    fun trim() {
        trimRequested = true
        backdropTrimmed = true
    }

    override fun contextCreated() {
        forget()
        disabled = false
        context++
    }

    override fun render(frame: MapLayerFrame) {
        val copy = replayCopy
        val moved = replayMarkersMoved
        val touch = replayTouched
        replayCopy = 0
        replayMarkersMoved = true
        replayTouched = null
        if (backdropTrimmed) {
            backdropTrimmed = false
            invalidateBackdropCache()
        }
        if (copy == 0 || copy != cachedCopyId) invalidateBackdropCache()
        if (disabled) return
        var read = false
        var mask = 0L
        try {
            val list = regions()
            read = true
            mask = draw(list, copy, moved, touch)
        } catch (t: Throwable) {
            fail("Glass failed", t)
        }
        if (read) drawn(mask)
    }

    override fun contextLost() {
        forget()
        report(false, "context lost")
    }

    override fun contextDestroyed() {
        try {
            release()
        } catch (t: Throwable) {
            log("Glass release failed", t)
        }
        forget()
        report(false, "layer removed")
    }

    /** The frame: the mask of the regions composited, or 0 when nothing was drawn. */
    private fun draw(list: List<GlassRegion>, copy: Int, markersMoved: Boolean, touched: GlassBackdropTouch?): Long {
        if (list.isEmpty()) return idle()
        val tracing = Build.VERSION.SDK_INT >= 29 && Trace.isEnabled()
        return traced(tracing, "Santiago.glass") { drawFrame(list, copy, markersMoved, touched, tracing) }
    }

    /** [draw] for a non-empty [list]; [tracing] adds a trace section around each part of the pass. */
    private fun drawFrame(
        list: List<GlassRegion>,
        copy: Int,
        markersMoved: Boolean,
        touched: GlassBackdropTouch?,
        tracing: Boolean,
    ): Long {
        // var: Kotlin cannot initialize a val from inside the lambda.
        var vpW = 0
        var vpH = 0
        traced(tracing, "Santiago.glass.query") {
            readViewport(viewport)
            vpW = viewport[2]
            vpH = viewport[3]
            if (vpW <= 0 || vpH <= 0) {
                invalidateBackdropCache()
                return 0L
            }
            mapFramebuffer = readDrawFramebuffer()
            if (mapFramebuffer != targetFramebuffer || vpW != framebufferWidth || vpH != framebufferHeight) {
                inspectFramebuffer(vpW, vpH)
            }
        }
        if (blocked) return idle()
        traced(tracing, "Santiago.glass.plan") {
            plan.plan(list, viewport[0], viewport[1], vpW, vpH, style(), msaa)
        }
        if (plan.count == 0) return idle()
        idleFrames = 0
        if (!built) traced(tracing, "Santiago.glass.build") { build() }
        if (disabled) return 0L
        if (verify) drainErrors()
        traced(tracing, "Santiago.glass.save") { save() }
        try {
            if (!traced(tracing, "Santiago.glass.targets") { ensureTargets(vpW, vpH) }) return 0L
            if (verify && !checkErrors("allocating the glass targets")) return 0L
            prepareBackdropReuse(copy, markersMoved, touched, vpW, vpH)
            traced(tracing, "Santiago.glass.bind") {
                plan.bind(captureWidth, captureHeight, activeOriginX, activeOriginY)
            }
            if (anyNeedsCapture) {
                traced(tracing, "Santiago.glass.capture") { capture() }
                // A refused copy leaves the capture undefined: never blur or composite it.
                if (verify && !captured()) return 0L
            }
            traced(tracing, "Santiago.glass.state") { passState() }
            if (anyNeedsBlur) traced(tracing, "Santiago.glass.blur") { blur() }
            traced(tracing, "Santiago.glass.composite") { composite() }
        } finally {
            traced(tracing, "Santiago.glass.restore") { restore() }
        }
        if (verify) {
            if (!checkErrors("drawing glass")) return 0L
            verify = false
        }
        commitBackdropCache(copy, vpW, vpH)
        report(true, "")
        return plan.plannedMask()
    }

    private fun drawn(mask: Long) {
        try {
            onDrawn(mask)
        } catch (t: Throwable) {
            log("onDrawn threw", t)
        }
    }

    private fun report(live: Boolean, why: String) {
        if (!signal.report(live)) return
        // One line per change, for checking a device or emulator: no user data.
        debug(if (live) "Glass live (context $context)" else "Glass not live (context $context): $why")
    }

    // --- MapLibre's framebuffer ----------------------------------------------------------------------------------

    /**
     * Reads whether MapLibre's framebuffer is multisampled and which capture formats a copy out of it may use (ES 3.0
     * resolves a multisampled framebuffer only into the identical format). Runs when the framebuffer or its size
     * changes, and arms the error check for the next frame that draws.
     */
    private fun inspectFramebuffer(vpW: Int, vpH: Int) {
        targetFramebuffer = mapFramebuffer
        framebufferWidth = vpW
        framebufferHeight = vpH
        msaa = integer(GLES20.GL_SAMPLE_BUFFERS) > 0
        formats =
            if (!msaa) SINGLE_SAMPLE_FORMATS
            else
                glassCaptureFormats(
                    true,
                    integer(GLES20.GL_RED_BITS),
                    integer(GLES20.GL_GREEN_BITS),
                    integer(GLES20.GL_BLUE_BITS),
                    integer(GLES20.GL_ALPHA_BITS),
                )
        formatIndex = 0
        blocked = formats.isEmpty()
        verify = true
        if (blocked) log("No capture format matches this multisampled framebuffer: glass stays frosted", null)
    }

    protected open fun readViewport(out: IntArray) {
        GLES20.glGetIntegerv(GLES20.GL_VIEWPORT, out, 0)
    }

    protected open fun readDrawFramebuffer(): Int {
        GLES20.glGetIntegerv(GLES30.GL_DRAW_FRAMEBUFFER_BINDING, ints, 0)
        return ints[0]
    }

    protected open fun integer(name: Int): Int {
        GLES20.glGetIntegerv(name, ints, 0)
        return ints[0].coerceAtLeast(0)
    }

    protected open fun glError(): Int = GLES20.glGetError()

    /** After the copies of a verified frame: false (and the next format, or none) when the framebuffer refused them. */
    private fun captured(): Boolean {
        val error = glError()
        if (error == GLES20.GL_NO_ERROR) return true
        drainErrors()
        invalidateBackdropCache()
        formatIndex++
        if (formatIndex >= formats.size) {
            blocked = true
            log(
                "The map's framebuffer refused the glass copy (0x${Integer.toHexString(error)}): glass stays frosted",
                null,
            )
        }
        return false
    }

    // --- GL objects ---------------------------------------------------------------------------------------------

    private fun build() {
        built = true
        verify = true
        buildObjects()
    }

    protected open fun buildObjects() {
        blurProgram = MapLayerPrograms.build(TAG, GlassShaders.BLUR_VERTEX, GlassShaders.BLUR_FRAGMENT, emptyList())
        compositeProgram =
            MapLayerPrograms.build(TAG, GlassShaders.VERTEX, GlassShaders.COMPOSITE_FRAGMENT, emptyList())
        shadowProgram = MapLayerPrograms.build(TAG, GlassShaders.RING_VERTEX, GlassShaders.SHADOW_FRAGMENT, emptyList())
        preProgram = MapLayerPrograms.build(TAG, GlassShaders.VERTEX, GlassShaders.PRE_FRAGMENT, emptyList())
        if (blurProgram == 0 || compositeProgram == 0 || shadowProgram == 0 || preProgram == 0) {
            fail("This GPU refuses the glass shaders", null)
            return
        }
        blurPass = GLES20.glGetUniformLocation(blurProgram, GlassShaders.BLUR_PASS)
        blurOthers = MapLayerPrograms.uniforms(blurProgram, GlassShaders.BLUR_OTHERS)
        preVectors = MapLayerPrograms.uniforms(preProgram, GlassShaders.PRE_VECTORS)
        preOthers = MapLayerPrograms.uniforms(preProgram, GlassShaders.PRE_OTHERS)
        compositeData = GLES20.glGetUniformLocation(compositeProgram, GlassShaders.COMPOSITE_DATA)
        compositeQuad = GLES20.glGetUniformLocation(compositeProgram, GlassShaders.QUAD_UNIFORM)
        compositeOthers = MapLayerPrograms.uniforms(compositeProgram, GlassShaders.COMPOSITE_OTHERS)
        shadowData = GLES20.glGetUniformLocation(shadowProgram, GlassShaders.COMPOSITE_DATA)
        shadowView = GLES20.glGetUniformLocation(shadowProgram, GlassShaders.COMPOSITE_OTHERS[C_VIEW])
        shadowOuter = GLES20.glGetUniformLocation(shadowProgram, GlassShaders.RING_OUTER)
        shadowInner = GLES20.glGetUniformLocation(shadowProgram, GlassShaders.RING_INNER)
        GLES30.glGenVertexArrays(1, ints, 0)
        vertexArray = ints[0]
        if (vertexArray == 0) {
            fail("No vertex array for the glass", null)
            return
        }
        // Sampler uniforms are per-program state: bind their fixed texture units once at link time.
        GLES20.glUseProgram(preProgram)
        GLES20.glUniform1i(preOthers[P_SRC], 0)
        GLES20.glUseProgram(blurProgram)
        GLES20.glUniform1i(blurOthers[B_SRC], 0)
        GLES20.glUseProgram(compositeProgram)
        GLES20.glUniform1i(compositeOthers[C_SHARP], 0)
        GLES20.glUniform1i(compositeOthers[C_BLURRED], 1)
    }

    /**
     * Arms error checking and clears any stale GL error left by MapLibre strictly before this frame's first new target
     * allocation (never on steady frames, and never again within the same frame so renderer errors are not masked).
     */
    private fun armVerification() {
        if (verify) return
        drainErrors()
        verify = true
    }

    /**
     * Textures for this viewport: the capture grows (in 128 px steps, never beyond the framebuffer) to the area the
     * frame needs and takes the format the framebuffer copies into, each lane's two textures follow its step. False
     * (after [fail]) where a texture or framebuffer cannot be made.
     */
    private fun ensureTargets(vpW: Int, vpH: Int): Boolean {
        if (vpW != targetWidth || vpH != targetHeight) {
            armVerification()
            releaseTargets()
            targetWidth = vpW
            targetHeight = vpH
        }
        val format = formats[formatIndex]
        if (plan.areaWidth > captureWidth || plan.areaHeight > captureHeight || format != captureFormat) {
            val limitW = if (msaa) viewport[0] + vpW else vpW
            val limitH = if (msaa) viewport[1] + vpH else vpH
            val w = maxOf(plan.areaWidth, minOf(roundUp(maxOf(plan.areaWidth, captureWidth)), limitW))
            val h = maxOf(plan.areaHeight, minOf(roundUp(maxOf(plan.areaHeight, captureHeight)), limitH))
            armVerification()
            invalidateBackdropCache()
            val oldTex = captureTexture
            val oldFb = captureFramebuffer
            captureTexture = 0
            captureFramebuffer = 0
            captureWidth = 0
            captureHeight = 0
            captureFormat = 0
            deleteTarget(oldTex, oldFb)
            captureTexture = texture(format, w, h)
            captureFramebuffer = framebuffer(captureTexture)
            if (captureFramebuffer == 0) return failTargets("capture", w, h)
            captureWidth = w
            captureHeight = h
            captureFormat = format
        }
        for (l in 0 until GlassPlan.LANES) {
            if (!plan.laneUsed[l] || !plan.laneFrosted[l]) continue
            val step = plan.laneStep[l]
            val pre = plan.lanePre[l]
            if (pre > 1) {
                val slot = preSlot(pre)
                if (slot < 0) return failTargets("downsample x$pre", plan.smallWidth(l), plan.smallHeight(l))
                if (smallFramebuffer[slot] == 0) {
                    armVerification()
                    val oldSmallTex = smallTexture[slot]
                    smallTexture[slot] = 0
                    deleteTarget(oldSmallTex, 0)
                    smallTexture[slot] = texture(GLES30.GL_SRGB8_ALPHA8, plan.smallWidth(l), plan.smallHeight(l))
                    smallFramebuffer[slot] = framebuffer(smallTexture[slot])
                    if (smallFramebuffer[slot] == 0)
                        return failTargets("downsample x$pre", plan.smallWidth(l), plan.smallHeight(l))
                }
            }
            if (tmpFramebuffer[l] != 0 && frostFramebuffer[l] != 0 && laneStep[l] == step && lanePre[l] == pre) continue
            armVerification()
            cachedLaneValid[l] = false
            cachedLaneCount[l] = 0
            val oldTmpTex = tmpTexture[l]
            val oldTmpFb = tmpFramebuffer[l]
            val oldFrostTex = frostTexture[l]
            val oldFrostFb = frostFramebuffer[l]
            tmpTexture[l] = 0
            tmpFramebuffer[l] = 0
            frostTexture[l] = 0
            frostFramebuffer[l] = 0
            laneStep[l] = 0
            lanePre[l] = 0
            deleteTarget(oldTmpTex, oldTmpFb)
            deleteTarget(oldFrostTex, oldFrostFb)
            tmpTexture[l] = texture(GLES30.GL_SRGB8_ALPHA8, plan.tmpWidth(l), plan.tmpHeight(l))
            tmpFramebuffer[l] = framebuffer(tmpTexture[l])
            if (tmpFramebuffer[l] == 0) {
                return failTargets("blur lane $l", plan.tmpWidth(l), plan.tmpHeight(l))
            }
            frostTexture[l] = texture(GLES30.GL_SRGB8_ALPHA8, plan.frostWidth(l), plan.frostHeight(l))
            frostFramebuffer[l] = framebuffer(frostTexture[l])
            if (frostFramebuffer[l] == 0) {
                return failTargets("blur lane $l", plan.frostWidth(l), plan.frostHeight(l))
            }
            laneStep[l] = step
            lanePre[l] = pre
        }
        return true
    }

    private fun failTargets(what: String, w: Int, h: Int): Boolean {
        fail("No $w x $h $what target for the glass", null)
        return false
    }

    private fun roundUp(v: Int) = (v + 127) / 128 * 128

    /** An immutable texture of [format], or 0 when GL gives no name (never touches texture 0). */
    protected open fun texture(format: Int, w: Int, h: Int): Int {
        GLES20.glGenTextures(1, ints, 0)
        val id = ints[0]
        if (id == 0) return 0
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, id)
        GLES30.glTexStorage2D(GLES20.GL_TEXTURE_2D, 1, format, w, h)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        return id
    }

    /** A framebuffer drawing into [texture], or 0 (deleted again) when incomplete. Leaves it bound for drawing. */
    protected open fun framebuffer(texture: Int): Int {
        if (texture == 0) return 0
        GLES20.glGenFramebuffers(1, ints, 0)
        val id = ints[0]
        if (id == 0) return 0
        GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, id)
        GLES20.glFramebufferTexture2D(
            GLES30.GL_DRAW_FRAMEBUFFER,
            GLES20.GL_COLOR_ATTACHMENT0,
            GLES20.GL_TEXTURE_2D,
            texture,
            0,
        )
        if (GLES20.glCheckFramebufferStatus(GLES30.GL_DRAW_FRAMEBUFFER) != GLES20.GL_FRAMEBUFFER_COMPLETE) {
            ints[0] = id
            GLES20.glDeleteFramebuffers(1, ints, 0)
            return 0
        }
        return id
    }

    // --- backdrop reuse -----------------------------------------------------------------------------------------

    private fun invalidateBackdropCache() {
        cachedCopyId = 0
        cachedCaptureCount = 0
        for (l in 0 until GlassPlan.LANES) {
            cachedLaneValid[l] = false
            cachedLaneCount[l] = 0
        }
    }

    /**
     * Decides per planned region whether [capture] and [blur] can reuse [captureTexture] and [frostTexture] from the
     * previous frame of the same still map [copy]. Calls [touched] at most once per planned region (0 times when `copy
     * == 0`, or when `!markersMoved` and every region is covered by the cached capture).
     */
    private fun prepareBackdropReuse(
        copy: Int,
        markersMoved: Boolean,
        touched: GlassBackdropTouch?,
        vpW: Int,
        vpH: Int,
    ) {
        var canReuse =
            copy != 0 &&
                copy == cachedCopyId &&
                cachedCaptureCount > 0 &&
                viewport[0] == cachedVpX &&
                viewport[1] == cachedVpY &&
                vpW == cachedVpW &&
                vpH == cachedVpH &&
                msaa == cachedMsaa &&
                captureFormat == cachedCaptureFormat
        if (canReuse) {
            val maxX = cachedOriginX + captureWidth
            val maxY = cachedOriginY + captureHeight
            val cap = plan.capture
            for (k in 0 until plan.count) {
                val c = k * 4
                if (cap[c] < cachedOriginX || cap[c + 1] < cachedOriginY || cap[c + 2] > maxX || cap[c + 3] > maxY) {
                    canReuse = false
                    break
                }
            }
        }
        if (!canReuse) {
            activeOriginX = plan.originX
            activeOriginY = plan.originY
            anyNeedsCapture = true
            allNeedCapture = true
            anyNeedsBlur = false
            val cap = plan.capture
            for (k in 0 until plan.count) {
                regionNeedsCapture[k] = true
                val blurs = plan.blurs[k]
                groupNeedsBlur[k] = blurs
                if (blurs) anyNeedsBlur = true
                regionNextDirty[k] =
                    if (copy == 0) {
                        true
                    } else {
                        val l = plan.lane[k]
                        val g = plan.group[k]
                        if (plan.laneFrosted[l] && g != k) {
                            regionNextDirty[g]
                        } else {
                            val c = k * 4
                            touched?.touches(cap[c], cap[c + 1], cap[c + 2], cap[c + 3]) ?: true
                        }
                    }
            }
            return
        }

        activeOriginX = cachedOriginX
        activeOriginY = cachedOriginY
        for (l in 0 until GlassPlan.LANES) {
            laneCompatible[l] =
                cachedLaneValid[l] &&
                    plan.laneUsed[l] &&
                    plan.laneFrosted[l] &&
                    cachedLaneStep[l] == plan.laneStep[l] &&
                    cachedLanePre[l] == plan.lanePre[l] &&
                    cachedLaneHalf[l] == plan.laneHalf[l] &&
                    cachedLaneRadius[l] == plan.laneRadius[l] &&
                    cachedLaneSigma[l] == plan.laneSigma[l]
        }
        anyNeedsCapture = false
        allNeedCapture = true
        anyNeedsBlur = false
        val cap = plan.capture
        val frost = plan.frost
        for (k in 0 until plan.count) {
            val l = plan.lane[k]
            val g = plan.group[k]
            if (plan.laneFrosted[l] && g != k) {
                // Same blur group shares identical capture and frost rectangles with its leader g.
                regionNeedsCapture[k] = regionNeedsCapture[g]
                regionNextDirty[k] = regionNextDirty[g]
                groupNeedsBlur[k] = false
            } else {
                val c = k * 4
                val capCover = captureCoverage(cap[c], cap[c + 1], cap[c + 2], cap[c + 3])
                if (!markersMoved) {
                    if (capCover >= 0) {
                        regionNeedsCapture[k] = false
                        regionNextDirty[k] = capCover != 0
                        groupNeedsBlur[k] =
                            plan.blurs[k] &&
                                !(laneCompatible[l] &&
                                    frostCoverage(l, frost[c], frost[c + 1], frost[c + 2], frost[c + 3]) >= 0)
                    } else {
                        regionNeedsCapture[k] = true
                        regionNextDirty[k] = touched?.touches(cap[c], cap[c + 1], cap[c + 2], cap[c + 3]) ?: true
                        groupNeedsBlur[k] = plan.blurs[k]
                    }
                } else {
                    val dirtyNow = touched?.touches(cap[c], cap[c + 1], cap[c + 2], cap[c + 3]) ?: true
                    regionNextDirty[k] = dirtyNow
                    if (!dirtyNow && capCover == 0) {
                        regionNeedsCapture[k] = false
                        groupNeedsBlur[k] =
                            plan.blurs[k] &&
                                !(laneCompatible[l] &&
                                    frostCoverage(l, frost[c], frost[c + 1], frost[c + 2], frost[c + 3]) == 0)
                    } else {
                        regionNeedsCapture[k] = true
                        groupNeedsBlur[k] = plan.blurs[k]
                    }
                }
            }
            if (regionNeedsCapture[k]) anyNeedsCapture = true else allNeedCapture = false
            if (groupNeedsBlur[k]) anyNeedsBlur = true
        }
    }

    /** -1: not covered by any cached capture rect; 0: covered by a clean entry; 1: covered only by a dirty entry. */
    private fun captureCoverage(x0: Int, y0: Int, x1: Int, y1: Int): Int {
        var foundDirty = false
        for (j in 0 until cachedCaptureCount) {
            val o = j * 4
            if (
                cachedCapture[o] <= x0 &&
                    cachedCapture[o + 1] <= y0 &&
                    cachedCapture[o + 2] >= x1 &&
                    cachedCapture[o + 3] >= y1
            ) {
                if (!cachedCaptureDirty[j]) return 0
                foundDirty = true
            }
        }
        return if (foundDirty) 1 else -1
    }

    /** -1: not covered in lane [l]'s cached frost; 0: covered by a clean entry; 1: covered only by a dirty entry. */
    private fun frostCoverage(l: Int, x0: Int, y0: Int, x1: Int, y1: Int): Int {
        var foundDirty = false
        val base = l * GlassPlan.MAX_REGIONS
        val count = cachedLaneCount[l]
        for (j in 0 until count) {
            val o = (base + j) * 4
            if (
                cachedLaneFrost[o] <= x0 &&
                    cachedLaneFrost[o + 1] <= y0 &&
                    cachedLaneFrost[o + 2] >= x1 &&
                    cachedLaneFrost[o + 3] >= y1
            ) {
                if (!cachedLaneFrostDirty[base + j]) return 0
                foundDirty = true
            }
        }
        return if (foundDirty) 1 else -1
    }

    private fun commitBackdropCache(copy: Int, vpW: Int, vpH: Int) {
        if (copy == 0) {
            invalidateBackdropCache()
            return
        }
        cachedCopyId = copy
        cachedVpX = viewport[0]
        cachedVpY = viewport[1]
        cachedVpW = vpW
        cachedVpH = vpH
        cachedMsaa = msaa
        cachedCaptureFormat = captureFormat
        cachedOriginX = activeOriginX
        cachedOriginY = activeOriginY
        cachedCaptureCount = plan.count
        for (k in 0 until plan.count) {
            val c = k * 4
            cachedCapture[c] = plan.capture[c]
            cachedCapture[c + 1] = plan.capture[c + 1]
            cachedCapture[c + 2] = plan.capture[c + 2]
            cachedCapture[c + 3] = plan.capture[c + 3]
            cachedCaptureDirty[k] = regionNextDirty[k]
        }
        for (l in 0 until GlassPlan.LANES) {
            if (!plan.laneUsed[l] || !plan.laneFrosted[l]) {
                cachedLaneValid[l] = false
                cachedLaneCount[l] = 0
                continue
            }
            cachedLaneValid[l] = true
            cachedLaneStep[l] = plan.laneStep[l]
            cachedLanePre[l] = plan.lanePre[l]
            cachedLaneHalf[l] = plan.laneHalf[l]
            cachedLaneRadius[l] = plan.laneRadius[l]
            cachedLaneSigma[l] = plan.laneSigma[l]
            var m = 0
            val base = l * GlassPlan.MAX_REGIONS
            for (k in 0 until plan.count) {
                if (plan.lane[k] != l || !plan.blurs[k]) continue
                val dst = (base + m) * 4
                val src = k * 4
                cachedLaneFrost[dst] = plan.frost[src]
                cachedLaneFrost[dst + 1] = plan.frost[src + 1]
                cachedLaneFrost[dst + 2] = plan.frost[src + 2]
                cachedLaneFrost[dst + 3] = plan.frost[src + 3]
                cachedLaneFrostDirty[base + m] = regionNextDirty[k]
                m++
            }
            cachedLaneCount[l] = m
        }
    }

    // --- the frame ----------------------------------------------------------------------------------------------

    /** Copies every dirty region's padded backdrop out of MapLibre's framebuffer before any glass is drawn. */
    protected open fun capture() {
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
        GLES20.glColorMask(true, true, true, true)
        GLES30.glBindFramebuffer(GLES30.GL_READ_FRAMEBUFFER, mapFramebuffer)
        GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, captureFramebuffer)
        val vx = viewport[0]
        val vy = viewport[1]
        val ox = activeOriginX
        val oy = activeOriginY
        if (allNeedCapture) {
            GLES30.glInvalidateFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, 1, COLOR, 0)
            val b = plan.blits
            for (i in 0 until plan.blitCount) {
                val c = i * 4
                val x0 = b[c]
                val y0 = b[c + 1]
                val x1 = b[c + 2]
                val y1 = b[c + 3]
                // (multisampled: origin = -viewport, so both rectangles are the same, as ES 3.0 then demands)
                GLES30.glBlitFramebuffer(
                    vx + x0,
                    vy + y0,
                    vx + x1,
                    vy + y1,
                    x0 - ox,
                    y0 - oy,
                    x1 - ox,
                    y1 - oy,
                    GLES20.GL_COLOR_BUFFER_BIT,
                    GLES20.GL_NEAREST,
                )
            }
        } else {
            val cap = plan.capture
            for (k in 0 until plan.count) {
                if (!regionNeedsCapture[k] || dirtyCaptureCoveredBefore(k)) continue
                val c = k * 4
                val x0 = cap[c]
                val y0 = cap[c + 1]
                val x1 = cap[c + 2]
                val y1 = cap[c + 3]
                GLES30.glBlitFramebuffer(
                    vx + x0,
                    vy + y0,
                    vx + x1,
                    vy + y1,
                    x0 - ox,
                    y0 - oy,
                    x1 - ox,
                    y1 - oy,
                    GLES20.GL_COLOR_BUFFER_BIT,
                    GLES20.GL_NEAREST,
                )
            }
        }
    }

    private fun dirtyCaptureCoveredBefore(k: Int): Boolean {
        val r = plan.capture
        val c = k * 4
        for (j in 0 until k) {
            if (!regionNeedsCapture[j]) continue
            val o = j * 4
            if (r[o] <= r[c] && r[o + 1] <= r[c + 1] && r[o + 2] >= r[c + 2] && r[o + 3] >= r[c + 3]) return true
        }
        return false
    }

    protected open fun passState() {
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glDisable(GLES20.GL_STENCIL_TEST)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glDepthMask(false)
        GLES20.glColorMask(true, true, true, true)
        GLES30.glBindVertexArray(vertexArray)
        // Clear any foreign sampler object so our textures' own LINEAR + CLAMP_TO_EDGE parameters apply.
        GLES30.glBindSampler(0, 0)
        GLES30.glBindSampler(1, 0)
    }

    protected open fun blur() {
        if (!anyNeedsBlur) return
        GLES20.glDisable(GLES20.GL_BLEND)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        downsample()
        GLES20.glUseProgram(blurProgram)
        for (l in 0 until GlassPlan.LANES) {
            if (!plan.laneUsed[l] || !plan.laneFrosted[l]) continue
            var laneAnyDirty = false
            var laneAllDirty = true
            for (k in 0 until plan.count) {
                if (plan.lane[k] != l || !plan.blurs[k]) continue
                if (groupNeedsBlur[k]) laneAnyDirty = true else laneAllDirty = false
            }
            if (!laneAnyDirty) continue
            val pairs = plan.lanePairs[l]
            val pre = plan.lanePre[l]
            val tapVersion = plan.laneTapVersion[l]
            if (blurTapLane != l || blurTapVersion != tapVersion) {
                blurTapLane = l
                blurTapVersion = tapVersion
                GLES20.glUniform2fv(blurOthers[B_TAP], pairs, plan.taps, l * GlassBlur.MAX_PAIRS * 2)
                GLES20.glUniform1i(blurOthers[B_TAPS], pairs)
                GLES20.glUniform1f(blurOthers[B_CENTER], plan.laneCenter[l])
            }
            // Horizontal: the small texture (linear, sRGB8 storage) or, without a pre-downsample, the capture
            // (sRGB-encoded, decoded per tap) into tmp, width downsampled.
            GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, tmpFramebuffer[l])
            GLES30.glInvalidateFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, 1, COLOR, 0)
            GLES20.glViewport(0, 0, plan.tmpWidth(l), plan.tmpHeight(l))
            val hDecode = if (pre > 1) 0f else 1f
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, if (pre > 1) smallTexture[preSlot(pre)] else captureTexture)
            if (blurDecode != hDecode) {
                blurDecode = hDecode
                GLES20.glUniform1f(blurOthers[B_DECODE], hDecode)
            }
            pass(l, 0)
            // Vertical: tmp (linear) into the frosted texture, height downsampled. Keep clean groups when partial.
            GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, frostFramebuffer[l])
            if (laneAllDirty) GLES30.glInvalidateFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, 1, COLOR, 0)
            GLES20.glViewport(0, 0, plan.frostWidth(l), plan.frostHeight(l))
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tmpTexture[l])
            if (blurDecode != 0f) {
                blurDecode = 0f
                GLES20.glUniform1f(blurOthers[B_DECODE], 0f)
            }
            pass(l, 1)
        }
    }

    /**
     * The capture into each used factor's small texture: one draw per dirty blurring region (a group of overlapping
     * regions draws once), none for a rectangle an earlier dirty draw of the same factor already covered.
     */
    private fun downsample() {
        var used = false
        for (k in 0 until plan.count) {
            if (groupNeedsBlur[k] && plan.lanePre[plan.lane[k]] > 1) {
                used = true
                break
            }
        }
        if (!used) return
        GLES20.glUseProgram(preProgram)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, captureTexture)
        for (slot in 0 until PRE_SLOTS) {
            val factor = PRE_SLOT_FACTORS[slot]
            var lane = -1
            for (k in 0 until plan.count) {
                if (groupNeedsBlur[k] && plan.lanePre[plan.lane[k]] == factor) {
                    lane = plan.lane[k]
                    break
                }
            }
            if (lane < 0) continue
            GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, smallFramebuffer[slot])
            GLES30.glInvalidateFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, 1, COLOR, 0)
            GLES20.glViewport(0, 0, plan.smallWidth(lane), plan.smallHeight(lane))
            GLES20.glUniform4i(preOthers[P_SHIFT], -activeOriginX, -activeOriginY, factor, 0)
            for (k in 0 until plan.count) {
                if (!groupNeedsBlur[k] || plan.lanePre[plan.lane[k]] != factor) continue
                if (dirtySmallCoveredBefore(k, factor)) continue
                GLES20.glUniform4fv(preVectors[0], 1, plan.preQuad, k * 4)
                GLES20.glUniform4iv(preVectors[1], 1, plan.preBox, k * 4)
                GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
            }
        }
    }

    /**
     * True when an earlier dirty blurring region of the same factor already wrote every small texel region [k] needs.
     */
    private fun dirtySmallCoveredBefore(k: Int, factor: Int): Boolean {
        val r = plan.down
        val c = k * 4
        for (j in 0 until k) {
            if (!groupNeedsBlur[j] || plan.lanePre[plan.lane[j]] != factor) continue
            val o = j * 4
            if (r[o] <= r[c] && r[o + 1] <= r[c + 1] && r[o + 2] >= r[c + 2] && r[o + 3] >= r[c + 3]) return true
        }
        return false
    }

    private fun pass(l: Int, which: Int) {
        val p = plan.passes
        for (k in 0 until plan.count) {
            if (plan.lane[k] != l || !groupNeedsBlur[k]) continue
            val base = (k * 2 + which) * GlassPlan.BLUR * 4
            GLES20.glUniform4fv(blurPass, GlassPlan.BLUR, p, base)
            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        }
    }

    protected open fun composite() {
        GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, mapFramebuffer)
        GLES20.glViewport(viewport[0], viewport[1], viewport[2], viewport[3])
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendEquation(GLES20.GL_FUNC_ADD)
        GLES20.glBlendFuncSeparate(
            GLES20.GL_ONE,
            GLES20.GL_ONE_MINUS_SRC_ALPHA,
            GLES20.GL_ONE,
            GLES20.GL_ONE_MINUS_SRC_ALPHA,
        )
        val u = plan.composite
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, captureTexture)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
        var bound = -1
        var active = 0
        var start = 0
        while (start < plan.count) {
            val end = plan.runEnd(start)
            for (k in start until end) {
                if (!plan.hasShadow[k]) continue
                if (active != shadowProgram) {
                    bindShadowProgram()
                    active = shadowProgram
                }
                drawShadow(k, u)
            }
            if (active != compositeProgram) {
                bindCompositeProgram()
                active = compositeProgram
            }
            for (k in start until end) {
                bound = bindFrost(k, bound)
                drawSurface(k, u)
            }
            start = end
        }
    }

    private fun bindShadowProgram() {
        GLES20.glUseProgram(shadowProgram)
        if (
            viewport[0] != shadowViewX ||
                viewport[1] != shadowViewY ||
                viewport[2] != shadowViewW ||
                viewport[3] != shadowViewH
        ) {
            shadowViewX = viewport[0]
            shadowViewY = viewport[1]
            shadowViewW = viewport[2]
            shadowViewH = viewport[3]
            GLES20.glUniform4f(
                shadowView,
                shadowViewX.toFloat(),
                shadowViewY.toFloat(),
                shadowViewW.toFloat(),
                shadowViewH.toFloat(),
            )
        }
    }

    private fun bindCompositeProgram() {
        GLES20.glUseProgram(compositeProgram)
        if (viewport[0] != viewX || viewport[1] != viewY || viewport[2] != viewW || viewport[3] != viewH) {
            viewX = viewport[0]
            viewY = viewport[1]
            viewW = viewport[2]
            viewH = viewport[3]
            GLES20.glUniform4f(
                compositeOthers[C_VIEW],
                viewX.toFloat(),
                viewY.toFloat(),
                viewW.toFloat(),
                viewH.toFloat(),
            )
        }
    }

    private fun bindFrost(k: Int, bound: Int): Int {
        val l = plan.lane[k]
        val frost = if (plan.laneFrosted[l]) frostTexture[l] else captureTexture
        if (frost != bound) GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, frost)
        return frost
    }

    private fun drawShadow(k: Int, u: FloatArray) {
        val base = k * GlassPlan.COMPOSITE * 4
        GLES20.glUniform4fv(shadowData, GlassPlan.COMPOSITE, u, base)
        GLES20.glUniform4fv(shadowOuter, 1, u, base + GlassPlan.V_QUAD * 4)
        GLES20.glUniform4fv(shadowInner, 1, plan.shadowInner, k * 4)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, RING_VERTICES)
    }

    private fun drawSurface(k: Int, u: FloatArray) {
        val base = k * GlassPlan.COMPOSITE * 4
        GLES20.glUniform4fv(compositeData, GlassPlan.COMPOSITE, u, base)
        GLES20.glUniform4fv(compositeQuad, 1, plan.surfaceQuad, k * 4)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
    }

    // --- state --------------------------------------------------------------------------------------------------

    /**
     * The part of MapLibre's state this layer changes. The draw framebuffer and viewport are this frame's own reading:
     * nothing between [drawFrame]'s query and here binds or sets either.
     */
    protected open fun save() {
        state.save(mapFramebuffer, viewport)
    }

    protected open fun restore() {
        state.restore()
    }

    private fun drainErrors() {
        var n = 0
        while (glError() != GLES20.GL_NO_ERROR && n++ < 16) {
            /* left by earlier layers */
        }
    }

    /** False (after [fail]) when GL reported an error since the last check. */
    private fun checkErrors(what: String): Boolean {
        val error = glError()
        if (error == GLES20.GL_NO_ERROR) return true
        fail("GL error 0x${Integer.toHexString(error)} while $what", null)
        return false
    }

    /**
     * A frame without glass (none asked for, none on this framebuffer). Its targets are freed when memory is short
     * ([trim]) or after a run of such frames outside [holdTargets], never while glass is drawn. Costs no GL call while
     * nothing is held.
     */
    private fun idle(): Long {
        invalidateBackdropCache()
        if (!holdsTargets()) {
            idleFrames = 0
            trimRequested = false
            return 0L
        }
        if (trimRequested || (!holdTargets() && ++idleFrames >= IDLE_RELEASE_FRAMES)) {
            trimRequested = false
            idleFrames = 0
            releaseTargets()
        }
        return 0L
    }

    private fun holdsTargets(): Boolean {
        if (captureTexture != 0 || captureFramebuffer != 0) return true
        for (l in 0 until GlassPlan.LANES) {
            if (tmpTexture[l] != 0 || tmpFramebuffer[l] != 0 || frostTexture[l] != 0 || frostFramebuffer[l] != 0)
                return true
        }
        for (slot in 0 until PRE_SLOTS) if (smallTexture[slot] != 0 || smallFramebuffer[slot] != 0) return true
        return false
    }

    /** Gives up for this context: frees what it made (the context is current here), then says so once. */
    private fun fail(reason: String, t: Throwable?) {
        val first = !disabled
        disabled = true
        try {
            release()
        } catch (ignored: Throwable) {
            // a broken context may refuse the deletes too; the names die with it
        }
        forget()
        report(false, reason)
        log(reason, t)
        if (signal.callbackFailures > 0) log("onLive threw ${signal.callbackFailures} time(s)", null)
        if (!first) return
        try {
            onFailure()
        } catch (e: Throwable) {
            log("onFailure threw", e)
        }
    }

    /** Logging must not be what throws out of the render thread either. */
    private fun log(message: String, t: Throwable?) {
        try {
            if (t != null) Log.e(TAG, message, t) else Log.w(TAG, message)
        } catch (ignored: Throwable) {
            // no log on this platform (plain JVM tests)
        }
    }

    private fun debug(message: String) {
        try {
            Log.d(TAG, message)
        } catch (ignored: Throwable) {
            // no log on this platform (plain JVM tests)
        }
    }

    protected open fun deleteTarget(texture: Int, framebuffer: Int) {
        if (framebuffer != 0) {
            ints[0] = framebuffer
            GLES20.glDeleteFramebuffers(1, ints, 0)
        }
        if (texture != 0) {
            ints[0] = texture
            GLES20.glDeleteTextures(1, ints, 0)
        }
    }

    /** Deletes the targets; every name is cleared first, so a delete that throws never leaves one to delete twice. */
    private fun releaseTargets() {
        invalidateBackdropCache()
        val texture = captureTexture
        val framebuffer = captureFramebuffer
        captureTexture = 0
        captureFramebuffer = 0
        captureWidth = 0
        captureHeight = 0
        captureFormat = 0
        verify = true
        deleteTarget(texture, framebuffer)
        for (l in 0 until GlassPlan.LANES) {
            val tmp = tmpTexture[l]
            val tmpFb = tmpFramebuffer[l]
            val frost = frostTexture[l]
            val frostFb = frostFramebuffer[l]
            tmpTexture[l] = 0
            tmpFramebuffer[l] = 0
            frostTexture[l] = 0
            frostFramebuffer[l] = 0
            laneStep[l] = 0
            lanePre[l] = 0
            deleteTarget(tmp, tmpFb)
            deleteTarget(frost, frostFb)
        }
        for (slot in 0 until PRE_SLOTS) {
            val small = smallTexture[slot]
            val smallFb = smallFramebuffer[slot]
            smallTexture[slot] = 0
            smallFramebuffer[slot] = 0
            deleteTarget(small, smallFb)
        }
    }

    private fun release() {
        releaseTargets()
        val blur = blurProgram
        val composite = compositeProgram
        val shadow = shadowProgram
        val down = preProgram
        val arrays = vertexArray
        blurProgram = 0
        compositeProgram = 0
        shadowProgram = 0
        preProgram = 0
        vertexArray = 0
        blurPass = -1
        compositeData = -1
        compositeQuad = -1
        shadowData = -1
        shadowView = -1
        shadowOuter = -1
        shadowInner = -1
        if (blur != 0) GLES20.glDeleteProgram(blur)
        if (composite != 0) GLES20.glDeleteProgram(composite)
        if (shadow != 0) GLES20.glDeleteProgram(shadow)
        if (down != 0) GLES20.glDeleteProgram(down)
        if (arrays != 0) {
            ints[0] = arrays
            GLES30.glDeleteVertexArrays(1, ints, 0)
        }
    }

    /** Every GL name is void (a new or lost context, or deleted already): forget them without deleting. */
    private fun forget() {
        built = false
        verify = true
        blurProgram = 0
        compositeProgram = 0
        shadowProgram = 0
        preProgram = 0
        vertexArray = 0
        blurPass = -1
        compositeData = -1
        compositeQuad = -1
        shadowData = -1
        shadowView = -1
        shadowOuter = -1
        shadowInner = -1
        viewX = Int.MIN_VALUE
        viewY = Int.MIN_VALUE
        viewW = Int.MIN_VALUE
        viewH = Int.MIN_VALUE
        shadowViewX = Int.MIN_VALUE
        shadowViewY = Int.MIN_VALUE
        shadowViewW = Int.MIN_VALUE
        shadowViewH = Int.MIN_VALUE
        blurTapLane = -1
        blurTapVersion = -1
        blurDecode = -1f
        captureTexture = 0
        captureFramebuffer = 0
        captureWidth = 0
        captureHeight = 0
        captureFormat = 0
        targetWidth = 0
        targetHeight = 0
        for (l in 0 until GlassPlan.LANES) {
            tmpTexture[l] = 0
            tmpFramebuffer[l] = 0
            frostTexture[l] = 0
            frostFramebuffer[l] = 0
            laneStep[l] = 0
            lanePre[l] = 0
        }
        for (slot in 0 until PRE_SLOTS) {
            smallTexture[slot] = 0
            smallFramebuffer[slot] = 0
        }
        targetFramebuffer = -1
        framebufferWidth = -1
        framebufferHeight = -1
        formats = SINGLE_SAMPLE_FORMATS
        formatIndex = 0
        blocked = false
        idleFrames = 0
        replayCopy = 0
        replayMarkersMoved = true
        replayTouched = null
        backdropTrimmed = false
        invalidateBackdropCache()
    }

    internal companion object {
        /** About two seconds of a moving map without glass: then its offscreen targets are freed. */
        const val IDLE_RELEASE_FRAMES = 120
        private const val RING_VERTICES = 10

        private val SINGLE_SAMPLE_FORMATS = intArrayOf(GLES30.GL_RGBA8)
        private val COLOR = intArrayOf(GLES20.GL_COLOR_ATTACHMENT0)
        // indices into GlassShaders.BLUR_OTHERS and COMPOSITE_OTHERS
        private const val B_SRC = 0
        private const val B_TAP = 1
        private const val B_TAPS = 2
        private const val B_CENTER = 3
        private const val B_DECODE = 4
        private const val C_VIEW = 0
        private const val C_SHARP = 1
        private const val C_BLURRED = 2
        // indices into GlassShaders.PRE_OTHERS
        private const val P_SRC = 0
        private const val P_SHIFT = 1

        /** The pre-downsample factors that have a shared small texture, one slot each. */
        val PRE_SLOT_FACTORS = intArrayOf(2, 4)
        val PRE_SLOTS = PRE_SLOT_FACTORS.size

        /** The slot of a pre-downsample factor, -1 for one without a texture. */
        fun preSlot(factor: Int): Int {
            for (i in PRE_SLOT_FACTORS.indices) if (PRE_SLOT_FACTORS[i] == factor) return i
            return -1
        }
    }
}

/**
 * The capture texture formats a copy out of MapLibre's framebuffer may use, best first. A single-sampled framebuffer
 * converts into RGBA8. A multisampled one resolves only into its identical format (ES 3.0), so the capture matches its
 * bit depths: RGBA8, RGB8 (then RGBA8, for drivers backed by RGBX8888) or RGB565, the formats the map's own MSAA
 * fallback uses. Empty: no format is known to match, and the glass stays frosted rather than sample garbage.
 */
internal fun glassCaptureFormats(msaa: Boolean, redBits: Int, greenBits: Int, blueBits: Int, alphaBits: Int): IntArray =
    if (!msaa) intArrayOf(GLES30.GL_RGBA8)
    else MsaaFallbackPolicy.colorFormatCandidates(redBits, greenBits, blueBits, alphaBits).toIntArray()
