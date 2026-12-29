package app.omniroute.santiago.map

import android.opengl.GLES20
import android.opengl.GLES30
import app.omniroute.santiago.map.levels.LevelGlScene
import app.omniroute.santiago.map.levels.LevelShared
import app.omniroute.santiago.rendering.MapLayerFrame
import app.omniroute.santiago.rendering.MapLayerRenderer
import app.omniroute.santiago.rendering.MapLayerTarget
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements

/**
 * Verifies the two MapLibre 13.8.0 GL-state invariants in the city layer:
 * 1. [StationScene.init] runs inside `RenderCustomLayer::update()` without `setDirtyState()`, so it must preserve the
 *    caller's VAO, active texture unit, and unit 0 2D texture binding.
 * 2. `CityScene.render()` runs when `Context::setDirtyState()` does not mark `viewport` dirty, so it must composite
 *    into and preserve MapLibre's active `GL_VIEWPORT` instead of leaving `target.width x target.height`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], shadows = [ShadowCityGles20::class, ShadowCityGles30::class])
class CityGlStateTest {
    @Test
    fun stationSceneInitPreservesVaoActiveTextureAndTexture0() {
        CityRecordingGl.reset(vao = 11, activeUnit = GLES20.GL_TEXTURE2, texture0 = 23)
        val scene = StationScene(StationShared())
        assertTrue(scene.init())
        assertEquals(11, CityRecordingGl.vao)
        assertEquals(GLES20.GL_TEXTURE2, CityRecordingGl.activeTexture)
        assertEquals(23, CityRecordingGl.texture2D[0])
    }

    @Test
    fun citySceneRenderCompositesIntoAndPreservesActiveViewport() {
        CityRecordingGl.reset(vao = 0, activeUnit = GLES20.GL_TEXTURE0, texture0 = 0)
        CityRecordingGl.viewport[0] = 16
        CityRecordingGl.viewport[1] = 32
        CityRecordingGl.viewport[2] = 800
        CityRecordingGl.viewport[3] = 600

        val target =
            MapLayerTarget().apply {
                setField("framebuffer", 5)
                setField("program", 7)
                setField("vertexArray", 9)
                setField("width", 1080)
                setField("height", 2400)
            }
        val sceneClass = Class.forName("app.omniroute.santiago.map.CityScene")
        val ctor = sceneClass.declaredConstructors.single().apply { isAccessible = true }
        val shared = CityShared()
        val buildings =
            CityBuildingsRenderer(
                shared,
                { error("unused") },
                app.omniroute.santiago.terrain.WorldFrame(46.8, 8.23),
                kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.Dispatchers.Unconfined),
                {},
            ) {}
        val scene =
            ctor.newInstance(
                shared,
                buildings,
                StationScene(StationShared()),
                LevelGlScene(LevelShared()),
                1f,
                {},
                { _: Long -> },
                { _: Boolean -> },
                {},
            ) as MapLayerRenderer
        scene.setField("target", target)
        scene.setField("pass", 2) // DRAWN

        scene.render(MapLayerFrame())

        assertEquals(1, CityRecordingGl.drawCount)
        assertEquals(16, CityRecordingGl.viewport[0])
        assertEquals(32, CityRecordingGl.viewport[1])
        assertEquals(800, CityRecordingGl.viewport[2])
        assertEquals(600, CityRecordingGl.viewport[3])
    }

    private fun Any.setField(name: String, value: Any) {
        javaClass.getDeclaredField(name).apply { isAccessible = true }.set(this, value)
    }
}

private object CityRecordingGl {
    var nextId = 100
    var vao = 0
    var activeTexture = GLES20.GL_TEXTURE0
    val texture2D = IntArray(8)
    val viewport = IntArray(4)
    var drawCount = 0

    fun reset(vao: Int, activeUnit: Int, texture0: Int) {
        nextId = 100
        this.vao = vao
        activeTexture = activeUnit
        texture2D.fill(0)
        texture2D[0] = texture0
        viewport.fill(0)
        drawCount = 0
    }
}

@Implements(GLES20::class)
class ShadowCityGles20 {
    companion object {
        @JvmStatic
        @Implementation
        fun glGetIntegerv(pname: Int, params: IntArray, offset: Int) {
            when (pname) {
                GLES30.GL_VERTEX_ARRAY_BINDING -> params[offset] = CityRecordingGl.vao
                GLES20.GL_ACTIVE_TEXTURE -> params[offset] = CityRecordingGl.activeTexture
                GLES20.GL_TEXTURE_BINDING_2D ->
                    params[offset] = CityRecordingGl.texture2D[CityRecordingGl.activeTexture - GLES20.GL_TEXTURE0]
                GLES20.GL_VIEWPORT -> System.arraycopy(CityRecordingGl.viewport, 0, params, offset, 4)
                else -> params[offset] = 0
            }
        }

        @JvmStatic
        @Implementation
        fun glActiveTexture(texture: Int) {
            CityRecordingGl.activeTexture = texture
        }

        @JvmStatic
        @Implementation
        fun glBindTexture(target: Int, texture: Int) {
            if (target == GLES20.GL_TEXTURE_2D)
                CityRecordingGl.texture2D[CityRecordingGl.activeTexture - GLES20.GL_TEXTURE0] = texture
        }

        @JvmStatic
        @Implementation
        fun glGenTextures(n: Int, textures: IntArray, offset: Int) {
            for (i in 0 until n) textures[offset + i] = CityRecordingGl.nextId++
        }

        @JvmStatic
        @Implementation
        fun glTexImage2D(
            target: Int,
            level: Int,
            internalformat: Int,
            width: Int,
            height: Int,
            border: Int,
            format: Int,
            type: Int,
            pixels: java.nio.Buffer?,
        ) = Unit

        @JvmStatic @Implementation fun glTexParameteri(target: Int, pname: Int, param: Int) = Unit

        @JvmStatic @Implementation fun glCreateShader(type: Int): Int = CityRecordingGl.nextId++

        @JvmStatic @Implementation fun glShaderSource(shader: Int, string: String) = Unit

        @JvmStatic @Implementation fun glCompileShader(shader: Int) = Unit

        @JvmStatic
        @Implementation
        fun glGetShaderiv(shader: Int, pname: Int, params: IntArray, offset: Int) {
            params[offset] = 1
        }

        @JvmStatic @Implementation fun glCreateProgram(): Int = CityRecordingGl.nextId++

        @JvmStatic @Implementation fun glAttachShader(program: Int, shader: Int) = Unit

        @JvmStatic @Implementation fun glBindAttribLocation(program: Int, index: Int, name: String) = Unit

        @JvmStatic @Implementation fun glLinkProgram(program: Int) = Unit

        @JvmStatic @Implementation fun glDeleteShader(shader: Int) = Unit

        @JvmStatic
        @Implementation
        fun glGetProgramiv(program: Int, pname: Int, params: IntArray, offset: Int) {
            params[offset] = 1
        }

        @JvmStatic @Implementation fun glGetUniformLocation(program: Int, name: String): Int = 1

        @JvmStatic @Implementation fun glEnableVertexAttribArray(index: Int) = Unit

        @JvmStatic
        @Implementation
        fun glViewport(x: Int, y: Int, width: Int, height: Int) {
            CityRecordingGl.viewport[0] = x
            CityRecordingGl.viewport[1] = y
            CityRecordingGl.viewport[2] = width
            CityRecordingGl.viewport[3] = height
        }

        @JvmStatic @Implementation fun glDisable(cap: Int) = Unit

        @JvmStatic @Implementation fun glEnable(cap: Int) = Unit

        @JvmStatic @Implementation fun glDepthMask(flag: Boolean) = Unit

        @JvmStatic @Implementation fun glColorMask(r: Boolean, g: Boolean, b: Boolean, a: Boolean) = Unit

        @JvmStatic @Implementation fun glBlendEquation(mode: Int) = Unit

        @JvmStatic @Implementation fun glBlendFunc(sfactor: Int, dfactor: Int) = Unit

        @JvmStatic @Implementation fun glUseProgram(program: Int) = Unit

        @JvmStatic @Implementation fun glUniform1i(location: Int, x: Int) = Unit

        @JvmStatic
        @Implementation
        fun glDrawArrays(mode: Int, first: Int, count: Int) {
            CityRecordingGl.drawCount++
        }
    }
}

@Implements(GLES30::class)
class ShadowCityGles30 {
    companion object {
        @JvmStatic
        @Implementation
        fun glGenVertexArrays(n: Int, arrays: IntArray, offset: Int) {
            for (i in 0 until n) arrays[offset + i] = CityRecordingGl.nextId++
        }

        @JvmStatic
        @Implementation
        fun glBindVertexArray(array: Int) {
            CityRecordingGl.vao = array
        }

        @JvmStatic @Implementation fun glVertexAttribDivisor(index: Int, divisor: Int) = Unit
    }
}
