package app.omniroute.santiago.board

import androidx.compose.ui.graphics.Color
import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.journeys.parseRgb
import app.omniroute.santiago.ui.ModeIcons
import app.omniroute.santiago.ui.SheetPaths
import app.omniroute.santiago.ui.sheetIcon
import kante.v1.Line

internal fun parseHexColor(hex: String): Color = Color(0xFF000000L or parseRgb(hex).toLong())

internal fun boardLineStrokeColor(line: Line?, headsign: String, isDark: Boolean): Color {
    val colors = lineColors(line ?: Line.getDefaultInstance(), headsign)
    return parseHexColor(if (isDark) colors.dline else colors.line)
}

internal object BoardIcons : ModeIcons {
    val Directions by
        sheetIcon(
            "board_directions",
            "M5.5 20V13.5A4 4 0 0 1 9.5 9.5H18.5M14.5 5.5L18.5 9.5L14.5 13.5",
            width = 2.3f,
            mirror = true,
        )
    val Widget by
        sheetIcon(
            "board_widget",
            "M5 3.5H9A1.5 1.5 0 0 1 10.5 5V9A1.5 1.5 0 0 1 9 10.5H5A1.5 1.5 0 0 1 3.5 9V5A1.5 1.5 0 0 1 5 3.5Z" +
                "M15 3.5H19A1.5 1.5 0 0 1 20.5 5V9A1.5 1.5 0 0 1 19 10.5H15A1.5 1.5 0 0 1 13.5 9V5A1.5 1.5 0 0 1 15 3.5Z" +
                "M5 13.5H9A1.5 1.5 0 0 1 10.5 15V19A1.5 1.5 0 0 1 9 20.5H5A1.5 1.5 0 0 1 3.5 19V15A1.5 1.5 0 0 1 5 13.5Z" +
                "M17 13.5V20.5M13.5 17H20.5",
        )
    val Cube by sheetIcon("board_cube", SheetPaths.Cube)
    val Alert by sheetIcon("board_alert", SheetPaths.Alert, width = 2.1f, detail = "M12 17.3H12.01")
    val Refresh by sheetIcon("board_refresh", SheetPaths.Refresh)
    val Close by sheetIcon("board_close", SheetPaths.Close, width = 2.1f)
    val Check by sheetIcon("board_check", SheetPaths.Check, width = 2.3f)
    val Right by sheetIcon("board_right", SheetPaths.Right, width = 2.1f, mirror = true)
    val Clock by sheetIcon("board_clock", SheetPaths.Clock)
    val Info by sheetIcon("board_info", SheetPaths.Info, detail = "M12 7.7H12.01")
    val Bookmark by sheetIcon("board_bookmark", SheetPaths.Bookmark)
    val BookmarkFilled by sheetIcon("board_bookmark_filled", SheetPaths.Bookmark, filled = true)
    override val Rail by sheetIcon("board_rail", SheetPaths.Rail, detail = "M9.5 13.8H9.51M14.5 13.8H14.51")
    override val Tram by sheetIcon("board_tram", SheetPaths.Tram, detail = "M9.5 14.2H9.51M14.5 14.2H14.51")
    override val Bus by sheetIcon("board_bus", SheetPaths.Bus, detail = "M8.6 14H8.61M15.4 14H15.41")
    override val Boat by sheetIcon("board_boat", SheetPaths.Boat)
    override val Cable by sheetIcon("board_cable", SheetPaths.Cable)
    val OriginRing by
        sheetIcon("board_origin_ring", "M6.5 12A5.5 5.5 0 1 1 17.5 12A5.5 5.5 0 1 1 6.5 12Z", width = 3.2f)
    val Follow by
        sheetIcon("board_follow", "M12 3.5L18.5 19.5L12 15.8L5.5 19.5Z", width = 1.9f, mirror = true, filled = true)
    val Offline by
        sheetIcon(
            "board_offline",
            "M4 4L20 20M3.5 9C6.2 6.8 9.2 5.8 12 5.8C15.2 5.8 18.2 7 20.5 9M6.8 12.5C8.3 11.3 10.1 10.6 12 10.6C13.9 10.6 15.7 11.3 17.2 12.5",
            detail = "M12 17.5H12.01",
        )
}
