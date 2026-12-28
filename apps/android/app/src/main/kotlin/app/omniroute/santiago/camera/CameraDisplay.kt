package app.omniroute.santiago.camera

import android.graphics.Bitmap
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.FlashlightOff
import androidx.compose.material.icons.outlined.FlashlightOn
import androidx.compose.material.icons.outlined.MoreHoriz
import androidx.compose.material.icons.outlined.PhotoLibrary
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.Sun
import app.omniroute.santiago.ui.tr
import kotlin.math.min
import kotlin.math.roundToInt

internal val CameraNight = Color(0xff071322)
internal val CameraPanel = Color(0xf0112035)
internal val CameraMuted = Color(0xffccdaee)
internal val CameraGreen = Color(0xff66f5b6)
internal val CameraRed = Color(0xffff9c8d)

@Composable
internal fun cameraText(key: String, vararg values: String): String {
    var text = tr(key)
    for ((i, value) in values.withIndex()) text = text.replace("{" + (i + 1) + "}", value)
    return text
}

internal fun photoBounds(w: Float, h: Float, photo: Bitmap?): Rect {
    if (photo == null) return Rect(0f, 0f, w, h)
    val scale = min(w / photo.width, h / photo.height)
    val dx = (w - photo.width * scale) * .5f
    val dy = (h - photo.height * scale) * .5f
    return Rect(dx, dy, w - dx, h - dy)
}

@Composable
internal fun CameraHeader(
    guide: Guidance,
    photo: Boolean,
    stationSign: Boolean,
    scanningVehicles: Boolean,
    controls: CameraControls?,
    onBack: () -> Unit,
    onPick: (() -> Unit)?,
    onMenu: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        CameraButton(Icons.Outlined.Close, tr("Close"), onBack)
        val title =
            when {
                photo -> tr("Photo")
                stationSign -> tr("Station sign")
                scanningVehicles -> tr("Vehicle")
                guide.phase == CameraPhase.SCAN -> tr("Scan for stops")
                else -> tr("AR camera")
            }
        Box(Modifier.weight(1f).padding(horizontal = 6.dp)) {
            Text(
                title,
                color = Color.White,
                style = MaterialTheme.typography.labelLarge,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.background(CameraPanel, CircleShape).padding(horizontal = 12.dp, vertical = 8.dp),
            )
        }
        if (controls?.flash == true) {
            CameraButton(
                if (controls.torch) Icons.Outlined.FlashlightOn else Icons.Outlined.FlashlightOff,
                tr(if (controls.torch) "Turn off flashlight" else "Turn on flashlight"),
                { controls.controller?.enableTorch(!controls.torch) },
                active = controls.torch,
            )
        }
        if (guide.scanning && onPick != null)
            CameraButton(Icons.Outlined.PhotoLibrary, tr("Use a photo instead"), onPick)
        CameraButton(Icons.Outlined.MoreHoriz, tr("More"), onMenu)
    }
}

@Composable
private fun CameraButton(icon: ImageVector, title: String, onClick: () -> Unit, active: Boolean = false) {
    IconButton(onClick, modifier = Modifier.size(48.dp)) {
        Box(
            Modifier.size(42.dp).background(if (active) Sun else CameraPanel, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, title, tint = if (active) CameraNight else Color.White, modifier = Modifier.size(23.dp))
        }
    }
}

@Composable
internal fun vehicleTitle(vehicle: VehicleLabel): String {
    val name = vehicle.names.joinToString(" / ") { it.title }.ifBlank { vehicle.raw }
    return when (vehicle.verdict) {
        Verdict.YOURS -> "✓ " + cameraText("This is your {1}", name)
        Verdict.OTHER,
        Verdict.SHORT_TURN -> "× " + cameraText("Not yours: {1}", name)
        Verdict.CLOSED -> "× " + tr("Not in service")
        Verdict.DISPLAY -> cameraText("Display: {1}", name)
    }
}

internal val Verdict.tint: Color
    get() =
        when (this) {
            Verdict.YOURS -> CameraGreen
            Verdict.OTHER,
            Verdict.SHORT_TURN,
            Verdict.CLOSED -> CameraRed
            Verdict.DISPLAY -> Color.White
        }

private data class Tag(val box: ViewBox, val text: String, val tint: Color, val display: Display? = null)

@Composable
internal fun CameraMarks(
    photo: Bitmap?,
    result: StopReading?,
    vehicles: List<VehicleLabel>,
    contrast: Boolean,
    focus: Focus?,
    showReticle: Boolean,
    onIdentify: (Display) -> Unit,
) {
    val tags = mutableListOf<Tag>()
    if (result?.box != null) {
        val conflict = result.evidence == StopEvidence.CONFLICT
        val edge = result.signEdge?.label?.takeIf { it.isNotBlank() }
        val title = (if (conflict) "! " else "✓ ") + result.place.name + if (edge != null) " · $edge" else ""
        tags.add(Tag(result.box, title, if (conflict) Sun else CameraGreen))
    }
    for (vehicle in vehicles) {
        tags.add(Tag(vehicle.box, vehicleTitle(vehicle), vehicle.verdict.tint, vehicle.names.singleOrNull()))
    }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val density = LocalDensity.current
        val w = constraints.maxWidth.toFloat()
        val h = constraints.maxHeight.toFloat()
        val frame = photoBounds(w, h, photo)
        fun position(box: ViewBox) =
            Rect(
                frame.left + frame.width * box.left,
                frame.top + frame.height * box.top,
                frame.left + frame.width * box.right,
                frame.top + frame.height * box.bottom,
            )
        Canvas(Modifier.fillMaxSize()) {
            val stroke = (if (contrast) 4.dp else 2.5.dp).toPx()
            if (showReticle || focus != null) {
                val center =
                    if (focus == null) Offset(w * .5f, h * .44f)
                    else Offset(frame.left + focus.x * frame.width, frame.top + focus.y * frame.height)
                val dx = if (focus != null) 31.dp.toPx() else min(w * .32f, 136.dp.toPx())
                val dy = if (focus != null) dx else min(h * .11f, 70.dp.toPx())
                val arc = min(18.dp.toPx(), min(dx, dy))
                for (x in listOf(-1f, 1f)) for (y in listOf(-1f, 1f)) {
                    val a = center + Offset(x * dx, y * dy)
                    val tint = if (focus != null) Sun else Color.White
                    drawLine(tint, a, a - Offset(x * arc, 0f), stroke, StrokeCap.Round)
                    drawLine(tint, a, a - Offset(0f, y * arc), stroke, StrokeCap.Round)
                }
            }
            for (tag in tags) {
                val box = position(tag.box)
                val r = min(12.dp.toPx(), box.height * .22f)
                if (photo != null && tag === tags.first() && result != null) {
                    val dim = Color.Black.copy(alpha = .42f)
                    drawRect(dim, size = Size(w, box.top))
                    drawRect(dim, Offset(0f, box.bottom), Size(w, h - box.bottom))
                    drawRect(dim, Offset(0f, box.top), Size(box.left, box.height))
                    drawRect(dim, Offset(box.right, box.top), Size(w - box.right, box.height))
                }
                drawRoundRect(
                    CameraNight.copy(alpha = .75f),
                    box.topLeft,
                    box.size,
                    CornerRadius(r),
                    style = Stroke(stroke + 2.dp.toPx()),
                )
                drawRoundRect(tag.tint, box.topLeft, box.size, CornerRadius(r), style = Stroke(stroke))
            }
        }
        val maxWidth = min(w - 16f, with(density) { 268.dp.toPx() }).coerceAtLeast(1f)
        val height = with(density) { 39.dp.toPx() }
        val offsets = mutableListOf<Rect>()
        for (tag in tags) {
            val box = position(tag.box)
            val x = box.left.coerceIn(8f, maxOf(8f, w - maxWidth - 8f))
            val y = maxOf(box.top - height, with(density) { 82.dp.toPx() })
            val candidates = listOf(y, y + height, y - height, y + height * 2)
            val slot =
                candidates
                    .map { Rect(x, it, x + maxWidth, it + height) }
                    .firstOrNull { r -> r.top > 0 && r.bottom < h && offsets.none { it.overlaps(r) } } ?: continue
            offsets.add(slot)
            val action =
                tag.display?.let { name -> Modifier.clickable(role = Role.Button) { onIdentify(name) } } ?: Modifier
            Surface(
                color = if (contrast) Color.Black else CameraNight,
                shape = RoundedCornerShape(10.dp),
                modifier =
                    Modifier.offset { IntOffset(slot.left.roundToInt(), slot.top.roundToInt()) }
                        .widthIn(max = with(density) { maxWidth.toDp() })
                        .then(action),
            ) {
                Text(
                    tag.text,
                    color = tag.tint,
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 7.dp),
                )
            }
        }
    }
}
