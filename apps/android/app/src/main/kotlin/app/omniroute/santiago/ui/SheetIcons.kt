package app.omniroute.santiago.ui

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.unit.dp
import kante.v1.Mode

internal interface ModeIcons {
    val Rail: ImageVector
    val Tram: ImageVector
    val Boat: ImageVector
    val Cable: ImageVector
    val Bus: ImageVector

    fun forMode(mode: Mode?): ImageVector =
        when (mode) {
            Mode.MODE_RAIL,
            Mode.MODE_RACK -> Rail
            Mode.MODE_TRAM,
            Mode.MODE_METRO -> Tram
            Mode.MODE_BOAT -> Boat
            Mode.MODE_CABLEWAY,
            Mode.MODE_FUNICULAR,
            Mode.MODE_LIFT -> Cable
            else -> Bus
        }
}

/** The same outlines can have different stroke weights on the board and journey sheet. */
internal object SheetPaths {
    const val Alert = "M12 4L21.3 20H2.7ZM12 10V14.5"
    const val Boat =
        "M3 18.5C4.5 19.9 6 19.9 7.5 18.5C9 17.1 10.5 17.1 12 18.5C13.5 19.9 15 19.9 16.5 18.5C18 17.1 19.5 17.1 21 18.5M5.2 15L4.2 11H19.8L18.8 15M8 11V6.5H16V11M12 6.5V4"
    const val Bookmark = "M7 4H17V20L12 16.2L7 20Z"
    const val Bus =
        "M8 4H16A3 3 0 0 1 19 7V14A3 3 0 0 1 16 17H8A3 3 0 0 1 5 14V7A3 3 0 0 1 8 4ZM5 11H19M8 17V19.5M16 17V19.5"
    const val Cable =
        "M3 5.5L21 3M12 4.3V8M9.5 8H14.5A2.5 2.5 0 0 1 17 10.5V16A2.5 2.5 0 0 1 14.5 18.5H9.5A2.5 2.5 0 0 1 7 16V10.5A2.5 2.5 0 0 1 9.5 8ZM7 13H17"
    const val Check = "M5 12.5L9.5 17L19 7"
    const val Clock = "M3.5 12A8.5 8.5 0 1 1 20.5 12A8.5 8.5 0 1 1 3.5 12ZM12 7.5V12L15 14"
    const val Close = "M6 6L18 18M18 6L6 18"
    const val Cube = "M12 3L20 7.5V16.5L12 21L4 16.5V7.5ZM4 7.5L12 12L20 7.5M12 12V21"
    const val Info = "M3.5 12A8.5 8.5 0 1 1 20.5 12A8.5 8.5 0 1 1 3.5 12ZM12 11V16.5"
    const val Rail =
        "M9.5 3H14.5A3.5 3.5 0 0 1 18 6.5V13.5A3.5 3.5 0 0 1 14.5 17H9.5A3.5 3.5 0 0 1 6 13.5V6.5A3.5 3.5 0 0 1 9.5 3ZM6 10.5H18M9 21L11 17M15 21L13 17"
    const val Right = "M9 5L16 12L9 19"
    const val Tram =
        "M9 5.5H15A3 3 0 0 1 18 8.5V14A3 3 0 0 1 15 17H9A3 3 0 0 1 6 14V8.5A3 3 0 0 1 9 5.5ZM6 11.5H18M9.5 20.5L10.5 17M14.5 20.5L13.5 17M12 5.5V3M9 3H15"
    const val Refresh = "M19.5 12A7.5 7.5 0 1 1 17.1 6.5M19.5 4.5V8.5H15.5"
}

private val ink = SolidColor(Color.Black)

/** Parse each 24-unit SVG once, on first use. Details (usually dots) have a separate stroke. */
internal fun sheetIcon(
    name: String,
    path: String,
    width: Float = 2f,
    mirror: Boolean = false,
    filled: Boolean = false,
    detail: String? = null,
    detailWidth: Float = 2.6f,
): Lazy<ImageVector> = lazy {
    val icon = ImageVector.Builder(name, 24.dp, 24.dp, 24f, 24f, autoMirror = mirror)
    fun draw(data: String, weight: Float, fill: Boolean) {
        icon.addPath(
            pathData = addPathNodes(data),
            fill = if (fill) ink else null,
            stroke = ink,
            strokeLineWidth = weight,
            strokeLineCap = StrokeCap.Round,
            strokeLineJoin = StrokeJoin.Round,
            strokeLineMiter = 4f,
        )
    }
    draw(path, width, filled)
    if (detail != null) draw(detail, detailWidth, false)
    icon.build()
}
