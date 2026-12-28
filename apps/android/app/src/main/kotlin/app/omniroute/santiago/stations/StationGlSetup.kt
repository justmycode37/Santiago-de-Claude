package app.omniroute.santiago.stations

import android.opengl.GLSurfaceView
import app.omniroute.santiago.rendering.Es3FallbackContextFactory
import app.omniroute.santiago.rendering.MsaaFallbackPolicy
import javax.microedition.khronos.egl.EGL10
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.egl.EGLDisplay

/** Queried attributes of one EGL config candidate, for pure deterministic ranking and unit testing. */
internal data class StationEglTraits(
    val red: Int,
    val green: Int,
    val blue: Int,
    val alpha: Int,
    val depth: Int,
    val stencil: Int,
    val sampleBuffers: Int,
    val samples: Int,
    val coverageBuffers: Int = 0,
    val coverageSamples: Int = 0,
    val caveat: Int = StationGlSetup.EGL_NONE_CAVEAT,
    val surfaceType: Int = StationGlSetup.EGL_WINDOW_BIT,
    val renderableType: Int = StationGlSetup.EGL_OPENGL_ES2_BIT,
)

/**
 * Station-specific OpenGL ES 2.0 surface and MSAA configuration helper.
 *
 * Ranks all stencil-capable ES 2.0 window configs across 4× MSAA, 2× MSAA, Tegra CSAA and non-MSAA fallbacks, keeping
 * 24-bit depth and 8-bit stencil priority so large multi-level stations stay free of Z-fighting while smoothing fine
 * architectural lines wherever the device or emulator supports multisampling.
 */
internal object StationGlSetup {
    const val DEFAULT_MSAA_SAMPLES = 4
    const val LOW_MEMORY_MSAA_SAMPLES = 2

    const val EGL_OPENGL_ES2_BIT = 4
    const val EGL_WINDOW_BIT = 4
    const val EGL_NONE_CAVEAT = 0x3038
    const val EGL_SLOW_CONFIG = 0x3050
    const val EGL_NON_CONFORMANT_CONFIG = 0x3051
    const val EGL_COVERAGE_BUFFERS_NV = 0x30E0
    const val EGL_COVERAGE_SAMPLES_NV = 0x30E1
    const val EGL_CONTEXT_CLIENT_VERSION = Es3FallbackContextFactory.EGL_CONTEXT_CLIENT_VERSION

    /**
     * Context client versions tried in order: ES 3.0 first (enables multisampled FBO fallback when window MSAA is 0×),
     * then ES 2.0.
     */
    fun preferredContextVersions(): IntArray = Es3FallbackContextFactory.preferredContextVersions()

    /**
     * Whether an internal ES 3.0 multisampled FBO should be used to anti-alias a non-multisampled (`0×`) window
     * surface.
     */
    fun shouldUseMsaaFbo(windowSamples: Int, isEs3: Boolean, targetSamples: Int, maxFboSamples: Int): Int =
        MsaaFallbackPolicy.chooseSamplesForCapabilities(windowSamples, isEs3, targetSamples, maxFboSamples)

    /** Recommended MSAA target sample count (2× on low-memory devices to cap tile-buffer memory, 4× otherwise). */
    fun recommendedSamples(lowMemory: Boolean): Int = if (lowMemory) LOW_MEMORY_MSAA_SAMPLES else DEFAULT_MSAA_SAMPLES

    /** Fallback sample ladder tried in order when querying EGL configs. */
    fun sampleFallbackLadder(targetSamples: Int): List<Int> =
        when {
            targetSamples > 4 -> listOf(targetSamples, 4, 2, 0)
            targetSamples >= 4 -> listOf(4, 2, 0)
            targetSamples >= 2 -> listOf(targetSamples, 0)
            else -> listOf(0)
        }

    /**
     * Attribute queries used to gather candidate configs from `eglChooseConfig`.
     *
     * Requests `EGL_DEPTH_SIZE >= 16` (not exact 24) and omits `EGL_ALPHA_SIZE` so drivers and emulators exporting
     * `RGBA8888 + D24S8 + MSAA` or `RGB888 + D16S8 + MSAA` are all returned and scored together by [selectBestIndex].
     */
    fun querySpecs(targetSamples: Int): List<IntArray> = buildList {
        for (samples in sampleFallbackLadder(targetSamples)) {
            if (samples > 1) {
                add(
                    intArrayOf(
                        EGL10.EGL_RED_SIZE,
                        8,
                        EGL10.EGL_GREEN_SIZE,
                        8,
                        EGL10.EGL_BLUE_SIZE,
                        8,
                        EGL10.EGL_DEPTH_SIZE,
                        16,
                        EGL10.EGL_STENCIL_SIZE,
                        8,
                        EGL10.EGL_RENDERABLE_TYPE,
                        EGL_OPENGL_ES2_BIT,
                        EGL10.EGL_SURFACE_TYPE,
                        EGL_WINDOW_BIT,
                        EGL10.EGL_SAMPLE_BUFFERS,
                        1,
                        EGL10.EGL_SAMPLES,
                        samples,
                        EGL10.EGL_NONE,
                    ),
                )
            }
        }
        if (targetSamples > 1) {
            add(
                intArrayOf(
                    EGL10.EGL_RED_SIZE,
                    8,
                    EGL10.EGL_GREEN_SIZE,
                    8,
                    EGL10.EGL_BLUE_SIZE,
                    8,
                    EGL10.EGL_DEPTH_SIZE,
                    16,
                    EGL10.EGL_STENCIL_SIZE,
                    8,
                    EGL10.EGL_RENDERABLE_TYPE,
                    EGL_OPENGL_ES2_BIT,
                    EGL10.EGL_SURFACE_TYPE,
                    EGL_WINDOW_BIT,
                    EGL_COVERAGE_BUFFERS_NV,
                    1,
                    EGL_COVERAGE_SAMPLES_NV,
                    2,
                    EGL10.EGL_NONE,
                ),
            )
        }
        add(
            intArrayOf(
                EGL10.EGL_RED_SIZE,
                8,
                EGL10.EGL_GREEN_SIZE,
                8,
                EGL10.EGL_BLUE_SIZE,
                8,
                EGL10.EGL_DEPTH_SIZE,
                16,
                EGL10.EGL_STENCIL_SIZE,
                8,
                EGL10.EGL_RENDERABLE_TYPE,
                EGL_OPENGL_ES2_BIT,
                EGL10.EGL_SURFACE_TYPE,
                EGL_WINDOW_BIT,
                EGL10.EGL_NONE,
            ),
        )
        add(
            intArrayOf(
                EGL10.EGL_DEPTH_SIZE,
                16,
                EGL10.EGL_STENCIL_SIZE,
                8,
                EGL10.EGL_RENDERABLE_TYPE,
                EGL_OPENGL_ES2_BIT,
                EGL10.EGL_NONE,
            ),
        )
    }

    /**
     * Selects the best index from [candidates] for [targetSamples], or null when none meet the minimum depth (>=16) and
     * stencil (>=8) requirements for station stencil-fill rendering.
     */
    fun selectBestIndex(candidates: List<StationEglTraits>, targetSamples: Int): Int? {
        if (candidates.isEmpty()) return null
        val eligible =
            candidates.indices.filter { i ->
                val c = candidates[i]
                c.stencil >= 8 && c.depth >= 16 && c.red >= 5 && c.green >= 6 && c.blue >= 5
            }
        if (eligible.isEmpty()) return null
        val windowFiltered =
            eligible.filter { (candidates[it].surfaceType and EGL_WINDOW_BIT) != 0 }.ifEmpty { eligible }
        val es2Filtered =
            windowFiltered
                .filter { (candidates[it].renderableType and EGL_OPENGL_ES2_BIT) != 0 }
                .ifEmpty { windowFiltered }

        var bestIndex: Int? = null
        var bestPenalty = Long.MAX_VALUE
        for (i in es2Filtered) {
            val penalty = scorePenalty(candidates[i], targetSamples)
            if (penalty < bestPenalty) {
                bestPenalty = penalty
                bestIndex = i
            }
        }
        return bestIndex
    }

    internal fun scorePenalty(c: StationEglTraits, targetSamples: Int): Long {
        var p = 0L
        // 1. True 8-bit RGB channels over RGB565 / high-bit-depth formats
        if (c.red != 8 || c.green != 8 || c.blue != 8) p += 100_000L
        // 2. Hardware-accelerated conformant configs over slow/software caveats
        p +=
            when (c.caveat) {
                EGL_NONE_CAVEAT -> 0L
                EGL_SLOW_CONFIG -> 50_000L
                else -> 80_000L
            }
        // 3. 24-bit depth strongly preferred on 600 m stations to prevent slab/platform Z-fighting
        if (c.depth < 24) p += 20_000L
        // 4. Multisampling preference: exact target > 2× > higher MSAA > NV CSAA > 0×
        val hasMsaa = c.sampleBuffers >= 1 && c.samples >= 2
        val hasCsaa = c.coverageBuffers >= 1 && c.coverageSamples >= 2
        p +=
            if (targetSamples > 1) {
                when {
                    hasMsaa && c.samples == targetSamples -> 0L
                    hasMsaa && c.samples < targetSamples -> (targetSamples - c.samples) * 1_000L
                    hasMsaa -> 3_500L + (c.samples - targetSamples) * 500L
                    hasCsaa -> 7_000L
                    else -> 10_000L
                }
            } else {
                if (!hasMsaa && !hasCsaa) 0L else 5_000L + c.samples * 200L
            }
        // 5. Native RGBA8888 / RGBX8888 tiebreakers
        p +=
            when (c.alpha) {
                8 -> 0L
                0 -> 5L
                else -> 20L
            }
        if (c.stencil != 8) p += 10L
        return p
    }

    /** Optional one-call GLSurfaceView setup hook for StationScreen.kt (also respects low-memory devices). */
    fun configure(view: GLSurfaceView, renderer: StationRenderer, lowMemory: Boolean = false) {
        val samples = recommendedSamples(lowMemory)
        renderer.targetMsaaSamples = samples
        renderer.lowMemory = lowMemory
        view.setEGLContextClientVersion(2)
        view.setEGLContextFactory(StationContextFactory)
        view.setEGLConfigChooser(StationConfigChooser(samples))
        view.preserveEGLContextOnPause = true
        view.setRenderer(renderer)
        view.renderMode = GLSurfaceView.RENDERMODE_WHEN_DIRTY
    }

    /** Queries EGL across the fallback ladder and returns the highest-ranked [EGLConfig]. */
    fun chooseConfig(egl: EGL10, display: EGLDisplay, targetSamples: Int = DEFAULT_MSAA_SAMPLES): EGLConfig {
        val seenIds = HashSet<Int>()
        val configs = ArrayList<EGLConfig>()
        val traits = ArrayList<StationEglTraits>()
        val count = IntArray(1)
        for (spec in querySpecs(targetSamples)) {
            if (!egl.eglChooseConfig(display, spec, null, 0, count) || count[0] <= 0) continue
            val batch = arrayOfNulls<EGLConfig>(count[0])
            if (!egl.eglChooseConfig(display, spec, batch, count[0], count)) continue
            for (i in 0 until count[0]) {
                val cfg = batch[i] ?: continue
                val id = attr(egl, display, cfg, EGL10.EGL_CONFIG_ID, -1)
                if (id >= 0 && !seenIds.add(id)) continue
                configs.add(cfg)
                traits.add(readTraits(egl, display, cfg))
            }
        }
        val best = selectBestIndex(traits, targetSamples)
        if (best != null) return configs[best]
        throw IllegalArgumentException("No EGL config with depth and stencil")
    }

    private fun readTraits(egl: EGL10, display: EGLDisplay, cfg: EGLConfig) =
        StationEglTraits(
            red = attr(egl, display, cfg, EGL10.EGL_RED_SIZE, 0),
            green = attr(egl, display, cfg, EGL10.EGL_GREEN_SIZE, 0),
            blue = attr(egl, display, cfg, EGL10.EGL_BLUE_SIZE, 0),
            alpha = attr(egl, display, cfg, EGL10.EGL_ALPHA_SIZE, 0),
            depth = attr(egl, display, cfg, EGL10.EGL_DEPTH_SIZE, 0),
            stencil = attr(egl, display, cfg, EGL10.EGL_STENCIL_SIZE, 0),
            sampleBuffers = attr(egl, display, cfg, EGL10.EGL_SAMPLE_BUFFERS, 0),
            samples = attr(egl, display, cfg, EGL10.EGL_SAMPLES, 0),
            coverageBuffers = attr(egl, display, cfg, EGL_COVERAGE_BUFFERS_NV, 0),
            coverageSamples = attr(egl, display, cfg, EGL_COVERAGE_SAMPLES_NV, 0),
            caveat = attr(egl, display, cfg, EGL10.EGL_CONFIG_CAVEAT, EGL_NONE_CAVEAT),
            surfaceType = attr(egl, display, cfg, EGL10.EGL_SURFACE_TYPE, EGL_WINDOW_BIT),
            renderableType = attr(egl, display, cfg, EGL10.EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT),
        )

    private fun attr(egl: EGL10, display: EGLDisplay, cfg: EGLConfig, name: Int, fallback: Int): Int {
        val v = IntArray(1)
        return if (egl.eglGetConfigAttrib(display, cfg, name, v)) v[0] else fallback
    }
}

/**
 * Creates an OpenGL ES 3.0 context when supported (still running GLSL ES 1.00 shaders), falling back cleanly to ES 2.0.
 */
internal object StationContextFactory : GLSurfaceView.EGLContextFactory by Es3FallbackContextFactory
