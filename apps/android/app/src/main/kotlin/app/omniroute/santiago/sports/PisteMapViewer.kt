package app.omniroute.santiago.sports

import android.graphics.BitmapFactory
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import app.omniroute.santiago.network.SharedHttp
import app.omniroute.santiago.ui.tr
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request

/**
 * Reads an operator's piste map picture: only on your tap, only https, GET with no cookies and nothing about you (your
 * position is put on it on the device), at most MAX_BYTES, decoded at most MAX_SIDE px wide. The last one is kept.
 */
internal object PisteMapImages {
    private const val MAX_BYTES = 12L * 1024 * 1024
    private const val MAX_SIDE = 4096
    private val http by lazy {
        SharedHttp.newBuilder()
            .callTimeout(20, TimeUnit.SECONDS)
            .followRedirects(true)
            .followSslRedirects(false)
            .build()
    }
    private var last: Pair<String, ImageBitmap>? = null

    sealed interface Result {
        class Ok(val image: ImageBitmap) : Result

        object TooLarge : Result

        object Failed : Result
    }

    suspend fun load(url: String): Result =
        withContext(Dispatchers.IO) {
            last?.let { (u, img) -> if (u == url) return@withContext Result.Ok(img) }
            if (!url.startsWith("https://")) return@withContext Result.Failed
            try {
                http.newCall(Request.Builder().url(url).header("Accept", "image/*").build()).execute().use { r ->
                    val body = r.body ?: return@withContext Result.Failed
                    if (!r.isSuccessful || !r.request.url.isHttps) return@withContext Result.Failed
                    val type = body.contentType()?.type
                    if (type != null && type != "image") return@withContext Result.Failed
                    if (body.contentLength() > MAX_BYTES) return@withContext Result.TooLarge
                    val src = body.source()
                    src.request(MAX_BYTES + 1)
                    if (src.buffer.size > MAX_BYTES) return@withContext Result.TooLarge
                    val bytes = src.buffer.readByteArray()
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return@withContext Result.Failed
                    var sample = 1
                    while (max(bounds.outWidth, bounds.outHeight) / sample > MAX_SIDE) sample *= 2
                    val bmp =
                        BitmapFactory.decodeByteArray(
                            bytes,
                            0,
                            bytes.size,
                            BitmapFactory.Options().apply { inSampleSize = sample },
                        ) ?: return@withContext Result.Failed
                    val img = bmp.asImageBitmap()
                    last = url to img
                    Result.Ok(img)
                }
            } catch (_: IOException) {
                Result.Failed
            } catch (_: IllegalArgumentException) {
                Result.Failed
            } catch (_: OutOfMemoryError) {
                Result.TooLarge
            }
        }
}

/**
 * The operator's own piste map, full screen: pinch to zoom, drag to move, double tap to zoom in; you on it where its
 * control points put you (`you`, in the map's pixels; null: not on it, or no position). "Open the original" hands the
 * address on.
 */
@Composable
internal fun PisteMapViewer(map: PisteMap, you: DoubleArray?, onOpen: (String) -> Unit, onDismiss: () -> Unit) {
    val state by produceState<PisteMapImages.Result?>(null, map.url) { value = PisteMapImages.load(map.url) }
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = Color(0xFF101114)) {
            Column(Modifier.fillMaxSize()) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 6.dp, top = 6.dp, bottom = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            text = tr("Piste map"),
                            fontSize = 17.sp,
                            lineHeight = 22.sp,
                            fontWeight = FontWeight.Bold,
                            color = Color.White,
                        )
                        Text(
                            text =
                                (if (you != null) tr("You are on it where the dot is.")
                                else tr("Your position is not on this map.")) +
                                    " " +
                                    tr("By the lift company") +
                                    " · " +
                                    hostOf(map.url),
                            fontSize = 12.5.sp,
                            lineHeight = 17.sp,
                            color = Color(0xFFBCBFCA),
                            maxLines = 2,
                        )
                    }
                    SportsCircleButton(
                        glyphPath = SportsGlyphs.ExternalLink,
                        contentDescriptionText = tr("Open the original"),
                        onClick = { onOpen(map.url) },
                        iconSize = 17.dp,
                        stroke = 2.1f,
                        containerColor = Color(0xFF2C2C2E),
                        contentColor = Color.White,
                    )
                    SportsCircleButton(
                        glyphPath = SportsGlyphs.Close,
                        contentDescriptionText = tr("Close"),
                        onClick = onDismiss,
                        iconSize = 16.dp,
                        stroke = 2.6f,
                        containerColor = Color(0xFF2C2C2E),
                        contentColor = Color.White,
                    )
                }
                Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                    when (val s = state) {
                        null -> Loading(tr("Loading the piste map…"))
                        is PisteMapImages.Result.Ok -> ZoomableMap(s.image, map, you)
                        else ->
                            Column(
                                modifier = Modifier.padding(24.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                Text(
                                    text =
                                        tr(
                                            if (s is PisteMapImages.Result.TooLarge)
                                                "This piste map is too large to show here."
                                            else "The piste map could not be loaded.",
                                        ),
                                    fontSize = 14.sp,
                                    color = Color.White,
                                )
                                TextButton(onClick = { onOpen(map.url) }) {
                                    Text(
                                        tr("Open the original"),
                                        color = Color(0xFF9DB4DD),
                                        fontWeight = FontWeight.SemiBold,
                                    )
                                }
                            }
                    }
                }
            }
        }
    }
}

private fun hostOf(url: String) = url.removePrefix("https://").substringBefore('/').removePrefix("www.")

@Composable
private fun ZoomableMap(image: ImageBitmap, map: PisteMap, you: DoubleArray?) {
    val density = LocalDensity.current
    BoxWithConstraints(Modifier.fillMaxSize().clipToBounds().background(Color(0xFF101114))) {
        val w = with(density) { maxWidth.toPx() }
        val h = with(density) { maxHeight.toPx() }
        val iw = image.width
        val ih = image.height
        var view by remember(image) { mutableStateOf(PisteViewport.fit(w, h, iw, ih)) }
        // a new size (rotation, insets): keep the zoom where it can be, but re-bound it, and centred again when it
        // showed all
        LaunchedEffect(image, w, h) {
            view =
                if (view.isFit(w, h, iw, ih) || view.k < PisteViewport.fitScale(w, h, iw, ih))
                    PisteViewport.fit(w, h, iw, ih)
                else view.bounded(w, h, iw, ih)
        }
        // the gesture handlers live across recompositions: read the size through these, never a captured copy
        val size by rememberUpdatedState(Size(w, h))
        val fit = PisteViewport.fitScale(w, h, iw, ih)
        // the map's pixels (its metadata's size) as the picture's own (it may be sampled down, or served at another
        // size)
        val dot =
            you?.takeIf { map.w > 0 && map.h > 0 }
                ?.let { Offset((it[0] * iw / map.w).toFloat(), (it[1] * ih / map.h).toFloat()) }
        Canvas(
            Modifier.fillMaxSize()
                .pointerInput(image) {
                    detectTransformGestures { c, pan, zoom, _ ->
                        val (vw, vh) = size
                        view = view.zoomAt(c.x, c.y, view.k * zoom, vw, vh, iw, ih).panBy(pan.x, pan.y, vw, vh, iw, ih)
                    }
                }
                .pointerInput(image) {
                    detectTapGestures(
                        onDoubleTap = { c ->
                            val (vw, vh) = size
                            val f = PisteViewport.fitScale(vw, vh, iw, ih)
                            view =
                                if (view.k > f * 2.5f) PisteViewport.fit(vw, vh, iw, ih)
                                else view.zoomAt(c.x, c.y, view.k * 2.5f, vw, vh, iw, ih)
                        },
                    )
                },
        ) {
            val v = view
            drawImage(
                image,
                IntOffset.Zero,
                IntSize(iw, ih),
                IntOffset(v.x.roundToInt(), v.y.roundToInt()),
                IntSize((iw * v.k).roundToInt(), (ih * v.k).roundToInt()),
            )
            if (dot != null) {
                val at = Offset(v.x + dot.x * v.k, v.y + dot.y * v.k)
                // Web .ski-map-dot: 30% blue halo, white 3dp border, #0A84FF user dot
                drawCircle(Color(0x4D0A84FF), 17.dp.toPx(), at)
                drawCircle(Color.White, 10.dp.toPx(), at)
                drawCircle(Color(0xFF0A84FF), 7.dp.toPx(), at)
            }
        }
        val atFit = view.isFit(w, h, iw, ih)
        val atMax = view.k >= fit * PisteViewport.MAX_ZOOM * 0.999f
        Row(
            Modifier.align(Alignment.BottomEnd)
                .padding(12.dp)
                .background(Color(0xCC1C1C1E), RoundedCornerShape(24.dp))
                .padding(horizontal = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            MapControl(SportsGlyphs.Minus, tr("Zoom out"), enabled = !atFit) {
                view = view.zoomAt(w / 2, h / 2, view.k / PisteViewport.STEP, w, h, iw, ih)
            }
            MapControl(SportsGlyphs.Plus, tr("Zoom in"), enabled = !atMax) {
                view = view.zoomAt(w / 2, h / 2, view.k * PisteViewport.STEP, w, h, iw, ih)
            }
            MapControl(SportsGlyphs.Fit, tr("Show the whole map"), enabled = !atFit) {
                view = PisteViewport.fit(w, h, iw, ih)
            }
            if (dot != null) {
                MapControl(SportsGlyphs.Locate, tr("Show where I am"), enabled = true) {
                    view = view.centreOn(dot.x, dot.y, fit * 3, w, h, iw, ih)
                }
            }
        }
    }
}

@Composable
private fun MapControl(glyphPath: String, label: String, enabled: Boolean, onClick: () -> Unit) {
    Box(
        modifier =
            Modifier.defaultMinSize(minWidth = 44.dp, minHeight = 44.dp)
                .clip(CircleShape)
                .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
                .alpha(if (enabled) 1f else 0.35f)
                .semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) {
        SportsGlyphIcon(
            path = glyphPath,
            tint = Color.White,
            modifier = Modifier.size(19.dp),
            stroke = 2.2f,
        )
    }
}
