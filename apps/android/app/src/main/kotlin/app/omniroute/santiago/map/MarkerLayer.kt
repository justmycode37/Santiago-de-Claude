package app.omniroute.santiago.map

import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.util.Log
import app.omniroute.santiago.rendering.MapLayerBridge
import app.omniroute.santiago.rendering.MapReplay
import app.omniroute.santiago.rendering.MarkerAtlas
import app.omniroute.santiago.rendering.MarkerPictures
import app.omniroute.santiago.rendering.MarkerRenderer
import app.omniroute.santiago.rendering.MarkerSprite
import kotlin.math.PI
import kotlin.math.pow
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.Style

private const val TAG = "MarkerLayer"

/** The style layers the markers are drawn under, so they keep their place among the map's own layers. */
internal const val VEHICLE_LAYER = "vehicle-markers"
internal const val VEHICLE_LAYER_BELOW = "trip-trail-pin"
internal const val FOLLOW_LAYER = "follow-markers"
internal const val FOLLOW_LAYER_BELOW = "trip-trail-cursor"

/**
 * One layer of markers that move at animation rate, drawn by the map itself: the main thread writes a [MarkerScene] a
 * motion step ([next], [publish]) and MapLibre's render thread lays the last one out for every frame's camera. No style
 * source is touched, so a step over a still map draws only the markers again ([MapReplay]), a step while the map moves
 * costs one plain redraw of it, and a step that changed nothing costs none.
 *
 * Where the map cannot draw the layer (the native library is missing from the build, or the GPU refuses the program)
 * [inMap] is false and the owner draws [latest] itself.
 */
internal class MarkerLayer(private val id: String, private val below: String, atlasSize: Int = 1024) {
    val atlas = MarkerAtlas(atlasSize)
    private val pictures = MarkerPictures { MarkerScene() }
    private val main = Handler(Looper.getMainLooper())
    private val renderer =
        MarkerRenderer(
            id,
            pictures,
            atlas,
            onSpritesLost = { main.post { spritesLost() } },
            onUnsupported = { main.post { unsupported() } },
        )
    val bridge = MapLayerBridge(renderer) { main.post { unsupported() } }
    private var supported = true
    private var fingerprint = 0L
    private var published = false

    var map: MapLibreMap? = null
    /** Shows a new scene over a still map without the map being drawn again (null: whole frames of the map). */
    var replay: MapReplay? = null
    /** The layer is in the style now on the map. */
    var inMap = false
        private set

    /** The sprites must be placed again, or the map stopped drawing the layer: the owner steps and publishes anew. */
    var onStale: () -> Unit = {}

    /** A style was loaded (null: it is being replaced): the layer goes into it, under the layer it belongs below. */
    fun styleLoaded(style: Style?) {
        inMap = false
        published = false
        if (style == null || !supported) return
        if (style.getLayer(id) != null) {
            inMap = true
            return
        }
        val layer = bridge.layer(id)
        if (layer == null) {
            supported = false
            return
        }
        try {
            if (style.getLayer(below) != null) style.addLayerBelow(layer, below) else style.addLayer(layer)
            inMap = true
        } catch (e: RuntimeException) {
            Log.w(TAG, "The layer could not be added", e)
            supported = false
        }
    }

    /** The scene to fill for the next step. */
    fun next(): MarkerScene = pictures.next()

    /** The scene from [next] is complete. Asks the map for a frame only when it draws differently from the last one. */
    fun publish(): Boolean {
        val print = pictures.next().fingerprint()
        if (published && print == fingerprint) return false
        fingerprint = print
        published = true
        pictures.publish()
        if (inMap) replay?.markersChanged() ?: map?.triggerRepaint()
        return true
    }

    /** The scene last published, to compare the next one with (null: none yet). */
    fun published(): MarkerScene? = pictures.published()

    /** The scene last published, for drawing it without the map layer (only while [inMap] is false). */
    fun latest(): MarkerScene = pictures.latest()

    /** Every sprite gets a new place with the next step (memory is short, or the texture was lost). */
    fun trim() {
        atlas.reset()
        published = false
    }

    private fun spritesLost() {
        trim()
        onStale()
    }

    private fun unsupported() {
        if (!supported) return
        supported = false
        inMap = false
        published = false
        onStale()
    }
}

/**
 * Draws [MarkerScene]s on a Canvas over the map, for a device where the map cannot draw the marker layers itself. The
 * same rules decide what shows, but coaches stay flat and everything trails the map by a frame while it moves.
 */
internal class MarkerCanvas {
    private var coords = DoubleArray(64)
    private var pixels = DoubleArray(64)
    private var count = 0
    private val path = Path()
    private val shape = Paint(Paint.ANTI_ALIAS_FLAG)
    private val image = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val dst = RectF()
    private val sprite = MarkerSprite()
    private var dashDensity = 0f
    private var dash: DashPathEffect? = null

    private fun add(scene: MarkerScene, x: Float, y: Float) {
        if (2 * count + 2 > coords.size) coords = coords.copyOf(coords.size * 2)
        coords[2 * count] = scene.latitude(y.toDouble())
        coords[2 * count + 1] = scene.longitude(x.toDouble())
        count++
    }

    private fun color(argb: Int, alpha: Float) =
        ((alpha.coerceIn(0f, 1f) * 255f + 0.5f).toInt() shl 24) or (argb and 0xffffff)

    /**
     * [project] turns latitude and longitude pairs into view pixels; [density] is view pixels a logical pixel,
     * [bearing] the map's turn in degrees.
     */
    fun draw(
        canvas: Canvas,
        scene: MarkerScene,
        atlas: MarkerAtlas,
        zoom: Double,
        tilt: Double,
        bearing: Double,
        density: Float,
        project: (DoubleArray, DoubleArray) -> Unit,
    ) {
        if (scene.empty) return
        count = 0
        val carAt = count
        for (c in 0 until scene.cars) {
            val f = c * MarkerScene.CAR_F
            for (k in 0 until scene.carI[c * MarkerScene.CAR_I]) add(
                scene,
                scene.carF[f + 2 * k],
                scene.carF[f + 2 * k + 1],
            )
        }
        val bellowsAt = count
        for (b in 0 until scene.bellows) {
            val f = b * MarkerScene.BELLOWS_F
            add(scene, scene.bellowsF[f], scene.bellowsF[f + 1])
            add(scene, scene.bellowsF[f + 2], scene.bellowsF[f + 3])
        }
        val discAt = count
        for (d in 0 until scene.discs) add(
            scene,
            scene.discF[d * MarkerScene.DISC_F],
            scene.discF[d * MarkerScene.DISC_F + 1],
        )
        val focusAt = count
        for (r in 0 until scene.focuses) add(
            scene,
            scene.focusF[r * MarkerScene.FOCUS_F],
            scene.focusF[r * MarkerScene.FOCUS_F + 1],
        )
        val sectorAt = count
        for (s in 0 until scene.sectors) add(
            scene,
            scene.sectorF[s * MarkerScene.SECTOR_F],
            scene.sectorF[s * MarkerScene.SECTOR_F + 1],
        )
        val badgeAt = count
        for (b in 0 until scene.badges) add(
            scene,
            scene.badgeF[b * MarkerScene.BADGE_F],
            scene.badgeF[b * MarkerScene.BADGE_F + 1],
        )
        val followAt = count
        add(scene, scene.estimatedX, scene.estimatedY)
        add(scene, scene.rideX, scene.rideY)
        add(scene, scene.gpsX, scene.gpsY)
        if (pixels.size < 2 * count) pixels = DoubleArray(coords.size)
        project(coords.copyOf(2 * count), pixels)

        fun px(index: Int) = pixels[2 * index].toFloat()
        fun py(index: Int) = pixels[2 * index + 1].toFloat()
        val table = atlas.table.takeIf { it.generation == scene.atlasGeneration }
        val raised = tilt >= MarkerRules.RAISED_MIN_TILT

        fun sprite(slot: Int, at: Int, scale: Double, anchorY: Float, offsetY: Double, alpha: Float) {
            val bitmap = atlas.bitmap(slot) ?: return
            if (table == null || !atlas.sprite(table, slot, sprite) || !px(at).isFinite() || !py(at).isFinite()) return
            val w = sprite.width * scale.toFloat() * density
            val h = sprite.height * scale.toFloat() * density
            val top = py(at) + (offsetY * scale).toFloat() * density - anchorY * h
            dst.set(px(at) - w / 2, top, px(at) + w / 2, top + h)
            image.alpha = (alpha.coerceIn(0f, 1f) * 255f + 0.5f).toInt()
            canvas.drawBitmap(bitmap, null, dst, image)
        }

        if (MarkerRules.bodies(zoom)) {
            shape.style = Paint.Style.STROKE
            shape.strokeCap = Paint.Cap.BUTT
            shape.pathEffect = null
            shape.strokeWidth = MarkerRules.bellowsPx(zoom).toFloat() * density
            for (b in 0 until scene.bellows) {
                val at = bellowsAt + 2 * b
                shape.color =
                    color(
                        if (scene.dark) MarkerRules.BELLOWS_DARK else MarkerRules.BELLOWS_LIGHT,
                        scene.bellowsF[b * MarkerScene.BELLOWS_F + 4],
                    )
                canvas.drawLine(px(at), py(at), px(at + 1), py(at + 1), shape)
            }
            if (dashDensity != density) {
                dashDensity = density
                val w = MarkerRules.OUTLINE_PX * density
                dash = DashPathEffect(floatArrayOf(2.5f * w, 1.5f * w), 0f)
            }
            var at = carAt
            for (c in 0 until scene.cars) {
                val i = c * MarkerScene.CAR_I
                val n = scene.carI[i]
                val alpha = scene.carF[c * MarkerScene.CAR_F + 17]
                val under = scene.carI[i + 3] != 0
                path.rewind()
                for (k in 0 until n) if (k == 0) path.moveTo(px(at), py(at)) else path.lineTo(px(at + k), py(at + k))
                path.close()
                at += n
                shape.pathEffect = null
                shape.style = Paint.Style.FILL
                shape.color = color(scene.carI[i + 1], alpha)
                canvas.drawPath(path, shape)
                shape.style = Paint.Style.STROKE
                shape.strokeWidth = MarkerRules.OUTLINE_PX * density
                shape.pathEffect = if (under) dash else null
                shape.color = color(scene.carI[i + 2], if (under) 1f else alpha)
                canvas.drawPath(path, shape)
            }
            shape.pathEffect = null
            val radius = MarkerRules.discPx(zoom).toFloat() * density
            for (d in 0 until scene.discs) {
                val alpha = scene.discF[d * MarkerScene.DISC_F + 2]
                shape.style = Paint.Style.FILL
                shape.color = color(scene.discI[d * MarkerScene.DISC_I], alpha)
                canvas.drawCircle(px(discAt + d), py(discAt + d), radius, shape)
                shape.style = Paint.Style.STROKE
                shape.strokeWidth = MarkerRules.DISC_STROKE_PX.toFloat() * density
                shape.color = color(scene.discI[d * MarkerScene.DISC_I + 1], alpha)
                canvas.drawCircle(px(discAt + d), py(discAt + d), radius, shape)
            }
        }
        for (r in 0 until scene.focuses) {
            val radius = MarkerRules.focusPx(zoom).toFloat() * density
            shape.style = Paint.Style.FILL
            shape.color = color(scene.focusI[r], MarkerRules.FOCUS_FILL_ALPHA)
            canvas.drawCircle(px(focusAt + r), py(focusAt + r), radius, shape)
            shape.style = Paint.Style.STROKE
            shape.strokeWidth = MarkerRules.FOCUS_STROKE_PX.toFloat() * density
            shape.color = color(scene.focusI[r], MarkerRules.FOCUS_STROKE_ALPHA)
            canvas.drawCircle(px(focusAt + r), py(focusAt + r), radius + shape.strokeWidth / 2, shape)
        }
        if (MarkerRules.labels(zoom)) {
            for (s in 0 until scene.sectors) sprite(
                scene.sectorI[s],
                sectorAt + s,
                1.0,
                0.5f,
                MarkerRules.SECTOR_OFFSET_PX,
                1f,
            )
        }
        if (!MarkerRules.bodies(zoom)) {
            val scale = MarkerRules.pictogramScale(zoom)
            for (b in 0 until scene.badges) {
                sprite(
                    scene.badgeI[b * MarkerScene.BADGE_I],
                    badgeAt + b,
                    scale,
                    0.5f,
                    0.0,
                    scene.badgeF[b * MarkerScene.BADGE_F + 2],
                )
            }
        } else {
            val pill = MarkerRules.pill(zoom)
            val scale = if (pill) MarkerRules.badgeScale(zoom) else 0.8
            for (b in 0 until scene.badges) {
                val i = b * MarkerScene.BADGE_I
                if (scene.badgeI[i + 3] != 0) continue
                val slot = if (pill && scene.badgeI[i + 1] >= 0) scene.badgeI[i + 1] else scene.badgeI[i]
                sprite(
                    slot,
                    badgeAt + b,
                    scale,
                    1f,
                    MarkerRules.badgeOffset(raised),
                    scene.badgeF[b * MarkerScene.BADGE_F + 3],
                )
            }
            if (MarkerRules.labels(zoom)) {
                val lift = MarkerRules.headsignOffset(zoom, raised) + MarkerScene.HEADSIGN_BELOW_TEXT_PX
                for (b in 0 until scene.badges) {
                    val i = b * MarkerScene.BADGE_I
                    if (scene.badgeI[i + 3] == 0)
                        sprite(
                            scene.badgeI[i + 2],
                            badgeAt + b,
                            1.0,
                            1f,
                            lift,
                            scene.badgeF[b * MarkerScene.BADGE_F + 3],
                        )
                }
            }
        }

        if (scene.estimatedSprite >= 0) sprite(scene.estimatedSprite, followAt, 1.0, 0.5f, 0.0, scene.estimatedAlpha)
        if (scene.rideSprite >= 0) sprite(scene.rideSprite, followAt + 1, 1.0, 0.5f, 0.0, scene.rideAlpha)
        if (scene.gpsSprite >= 0 && px(followAt + 2).isFinite() && py(followAt + 2).isFinite()) {
            val x = px(followAt + 2)
            val y = py(followAt + 2)
            val alpha = scene.gpsAlpha
            if (scene.gpsAccuracy > 0f) {
                shape.style = Paint.Style.STROKE
                shape.strokeWidth = density
                shape.color = color(MarkerRules.GPS_BLUE, MarkerRules.GPS_ACCURACY_ALPHA * alpha)
                val pixelsAMetre = density * 512.0 * 2.0.pow(zoom) / (2 * PI * 6_378_137.0)
                canvas.drawCircle(x, y, (scene.gpsAccuracy * pixelsAMetre).toFloat(), shape)
            }
            shape.style = Paint.Style.FILL
            shape.color = color(MarkerRules.GPS_BLUE, MarkerRules.GPS_HALO_ALPHA * alpha)
            canvas.drawCircle(x, y, MarkerRules.GPS_HALO_PX.toFloat() * density, shape)
            if (!scene.gpsHeading.isNaN()) {
                val save = canvas.save()
                canvas.rotate((scene.gpsHeading - bearing).toFloat(), x, y)
                sprite(scene.gpsCone, followAt + 2, 1.0, 0.5f, 0.0, alpha)
                canvas.restoreToCount(save)
            }
            sprite(scene.gpsSprite, followAt + 2, 1.0, 0.5f, 0.0, alpha)
        }
    }
}
