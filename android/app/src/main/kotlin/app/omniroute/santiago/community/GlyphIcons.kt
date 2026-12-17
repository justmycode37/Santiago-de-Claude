package app.omniroute.santiago.community

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas as AndroidCanvas
import android.graphics.Matrix
import android.graphics.Paint
import android.util.LruCache
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kante.v1.Place
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** A stroked glyph of the map (SVG path data on a 24×24 grid), the way the web draws them. */
@Composable
internal fun GlyphIcon(path: String, tint: Color, modifier: Modifier = Modifier.size(24.dp), stroke: Float = 2f) {
    val parsed = remember(path) { PathParser().parsePathString(path).toPath() }
    Canvas(modifier) {
        val scale = size.minDimension / 24f
        withTransform({ scale(scale, scale, pivot = Offset.Zero) }) {
            drawPath(parsed, tint, style = Stroke(width = stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
    }
}

/** A coloured circle with a glyph on it: an event's kind, or a group of places. */
@Composable
internal fun GlyphBadge(glyph: String, fill: Long, ink: Long, size: Dp, modifier: Modifier = Modifier) {
    Box(modifier.size(size).clip(CircleShape).background(Color(fill)), contentAlignment = Alignment.Center) {
        GlyphIcon(glyph, Color(ink), Modifier.size(size * 0.58f))
    }
}

@Composable
internal fun KindBadge(kind: EventKind, size: Dp, modifier: Modifier = Modifier) = GlyphBadge(kind.glyph, kind.fill, kind.ink, size, modifier)

@Composable
internal fun GroupBadge(group: PlaceGroup, size: Dp, modifier: Modifier = Modifier) {
    val (fill, ink) = PlaceCatalog.colors[group.color] ?: (0xFF344D77L to 0xFFFFFFFFL)
    GlyphBadge(PlaceCatalog.glyphs[group.glyph].orEmpty(), fill, ink, size, modifier)
}

// ---------- pictures from the app's own files (public/event-images/…), never from the network ----------

private val pictures = object : LruCache<String, ImageBitmap>(10 * 1024 * 1024) {
    override fun sizeOf(key: String, value: ImageBitmap): Int = value.width * value.height * 4
}

internal fun loadAssetPicture(context: Context, path: String, maxPx: Int): ImageBitmap? {
    val key = "$path@$maxPx"
    pictures.get(key)?.let { return it }
    val assets = context.applicationContext.assets
    return runCatching {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        assets.open("public/$path").use { BitmapFactory.decodeStream(it, null, bounds) }
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= maxPx && bounds.outHeight / (sample * 2) >= maxPx) sample *= 2
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        assets.open("public/$path").use { BitmapFactory.decodeStream(it, null, options) }?.asImageBitmap()
    }.getOrNull()?.also { pictures.put(key, it) }
}

/** An event picture of the app's assets, decoded to about [maxPx] on the shorter side; null while loading or when there is none. */
@Composable
internal fun rememberPicture(path: String?, maxPx: Int): ImageBitmap? {
    val context = LocalContext.current
    val image by produceState<ImageBitmap?>(null, path, maxPx) {
        value = if (path == null) null else withContext(Dispatchers.IO) { loadAssetPicture(context, path, maxPx) }
    }
    return image
}

// ---------- a pin as a bitmap, for the native map's style ----------

/**
 * A round pin for a pin made by this package, drawn the way the web map draws its icons: the group's or kind's colour,
 * its glyph in ink on it, and a white ring. Null for any other place.
 */
internal fun pinColor(fill: Long, dark: Boolean) =
    if (dark && fill == 0xFF344D77L) 0xFF4A6AA3L else fill

fun communityPinBitmap(place: Place, sizePx: Int, dark: Boolean = false): Bitmap? {
    val style = communityPinStyle(place) ?: return null
    val bitmap = Bitmap.createBitmap(sizePx, sizePx, Bitmap.Config.ARGB_8888)
    val canvas = AndroidCanvas(bitmap)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    val half = sizePx / 2f
    paint.color = 0xFFFFFFFF.toInt()
    canvas.drawCircle(half, half, half, paint)
    paint.color = pinColor(style.fill, dark).toInt()
    canvas.drawCircle(half, half, half - sizePx * 0.06f, paint)
    val glyph = androidx.core.graphics.PathParser.createPathFromPathData(style.glyph)
    val side = sizePx * 0.56f
    val scale = side / 24f
    val matrix = Matrix().apply {
        setScale(scale, scale)
        postTranslate((sizePx - side) / 2f, (sizePx - side) / 2f)
    }
    glyph.transform(matrix)
    paint.style = Paint.Style.STROKE
    paint.color = style.ink.toInt()
    paint.strokeWidth = 2.2f * scale
    paint.strokeCap = Paint.Cap.ROUND
    paint.strokeJoin = Paint.Join.ROUND
    canvas.drawPath(glyph, paint)
    return bitmap
}
