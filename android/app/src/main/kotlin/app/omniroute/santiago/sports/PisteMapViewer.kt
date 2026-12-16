package app.omniroute.santiago.sports

import android.graphics.BitmapFactory
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.MyLocation
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import app.omniroute.santiago.ui.tr
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.math.max
import kotlin.math.min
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
    private val http by lazy { OkHttpClient.Builder().callTimeout(20, TimeUnit.SECONDS).followRedirects(true).build() }
    private var last: Pair<String, ImageBitmap>? = null

    sealed interface Result {
        class Ok(val image: ImageBitmap) : Result
        object TooLarge : Result
        object Failed : Result
    }

    suspend fun load(url: String): Result = withContext(Dispatchers.IO) {
        last?.let { (u, img) -> if (u == url) return@withContext Result.Ok(img) }
        if (!url.startsWith("https://")) return@withContext Result.Failed
        try {
            http.newCall(Request.Builder().url(url).header("Accept", "image/*").build()).execute().use { r ->
                val body = r.body ?: return@withContext Result.Failed
                if (!r.isSuccessful) return@withContext Result.Failed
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
                val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
                    ?: return@withContext Result.Failed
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
 * The operator's own piste map, full screen: pinch to zoom, drag to move, double tap to zoom in; you on it where its control
 * points put you (`you`, in the map's pixels; null: not on it, or no position). "Open the original" hands the address on.
 */
@Composable
internal fun PisteMapViewer(map: PisteMap, you: DoubleArray?, onOpen: (String) -> Unit, onDismiss: () -> Unit) {
    val state by produceState<PisteMapImages.Result?>(null, map.url) { value = PisteMapImages.load(map.url) }
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = Color(0xFF101114)) {
            Column(Modifier.fillMaxSize()) {
                Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(tr("Piste map"), style = MaterialTheme.typography.titleMedium, color = Color.White)
                        Text(
                            (if (you != null) tr("You are on it where the dot is.") else tr("Your position is not on this map.")) +
                                " " + tr("By the lift company") + " · " + hostOf(map.url),
                            style = MaterialTheme.typography.bodySmall, color = Color(0xFFBCBFCA), maxLines = 2,
                        )
                    }
                    IconButton(onClick = { onOpen(map.url) }) { Icon(Icons.AutoMirrored.Rounded.OpenInNew, tr("Open the original"), tint = Color.White) }
                    IconButton(onClick = onDismiss) { Icon(Icons.Rounded.Close, tr("Close"), tint = Color.White) }
                }
                Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                    when (val s = state) {
                        null -> Loading(tr("Loading the piste map…"))
                        is PisteMapImages.Result.Ok -> ZoomableMap(s.image, map, you)
                        else -> Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text(
                                tr(if (s is PisteMapImages.Result.TooLarge) "This piste map is too large to show here." else "The piste map could not be loaded."),
                                color = Color.White,
                            )
                            TextButton(onClick = { onOpen(map.url) }) { Text(tr("Open the original")) }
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
    BoxWithConstraints(Modifier.fillMaxSize().background(Color(0xFF101114))) {
        val w = with(density) { maxWidth.toPx() }
        val h = with(density) { maxHeight.toPx() }
        val fit = min(w / image.width, h / image.height)
        var k by remember(image, w, h) { mutableFloatStateOf(fit) }
        var offset by remember(image, w, h) { mutableStateOf(Offset((w - image.width * fit) / 2, (h - image.height * fit) / 2)) }
        // the map's pixels (its metadata's size) as the picture's own (it may be sampled down, or served at another size)
        val dot = you?.let { Offset((it[0] * image.width / map.w).toFloat(), (it[1] * image.height / map.h).toFloat()) }
        fun zoomAt(c: Offset, to: Float) {
            val nk = to.coerceIn(fit, fit * 10)
            offset = c - (c - offset) / k * nk
            k = nk
        }
        Canvas(
            Modifier.fillMaxSize()
                .pointerInput(image) { detectTransformGestures { c, pan, zoom, _ -> zoomAt(c, k * zoom); offset += pan } }
                .pointerInput(image) { detectTapGestures(onDoubleTap = { c -> zoomAt(c, if (k > fit * 2.5f) fit else k * 2.5f) }) },
        ) {
            drawImage(
                image, IntOffset.Zero, IntSize(image.width, image.height),
                IntOffset(offset.x.toInt(), offset.y.toInt()), IntSize((image.width * k).toInt(), (image.height * k).toInt()),
            )
            if (dot != null) {
                val at = offset + dot * k
                drawCircle(Color.White, 11.dp.toPx(), at)
                drawCircle(Color(0xFF2A6FDB), 7.dp.toPx(), at)
            }
        }
        if (dot != null) {
            IconButton(
                onClick = { val nk = max(k, fit * 3); k = nk; offset = Offset(w / 2, h / 2) - dot * nk },
                Modifier.align(Alignment.BottomEnd).padding(16.dp).background(Color(0xCC000000), androidx.compose.foundation.shape.CircleShape),
            ) { Icon(Icons.Rounded.MyLocation, tr("Show where I am"), tint = Color.White) }
        }
    }
}
