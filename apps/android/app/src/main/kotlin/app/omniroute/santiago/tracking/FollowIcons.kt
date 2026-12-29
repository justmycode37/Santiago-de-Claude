package app.omniroute.santiago.tracking

import androidx.compose.ui.graphics.vector.ImageVector
import app.omniroute.santiago.journeys.KIcons
import app.omniroute.santiago.ui.SheetPaths
import app.omniroute.santiago.ui.sheetIcon
import kante.v1.WalkStepKind

/**
 * 24x24 stroke-2 rounded-cap/join Follow guidance vector glyphs matching `apps/web/src/app/sheet.ts` (`KICON`),
 * extending [KIcons] with `refresh` and directional walk/level manoeuvre glyphs. Literal map turn glyphs (`TurnLeft`,
 * `TurnRight`, etc.) keep `autoMirror = false` so physical left/right directions never invert in RTL locales.
 */
internal object FollowIcons {
    val Refresh by sheetIcon("k_follow_refresh", SheetPaths.Refresh)
    val Lift by
        sheetIcon(
            "k_follow_lift",
            "M6 4H18A2 2 0 0 1 20 6V18A2 2 0 0 1 18 20H6A2 2 0 0 1 4 18V6A2 2 0 0 1 6 4ZM9.5 10L12 7.5L14.5 10M9.5 14L12 16.5L14.5 14",
        )
    val EscalatorUp by
        sheetIcon(
            "k_follow_escalator_up",
            "M4 18H8.5L15.5 11H20M4 21H9.8L16.8 14H20M6 11L11 6M11 6H7.5M11 6V9.5",
            mirror = true,
        )
    val EscalatorDown by
        sheetIcon(
            "k_follow_escalator_down",
            "M4 18H8.5L15.5 11H20M4 21H9.8L16.8 14H20M6 5L11 10M11 10H7.5M11 10V6.5",
            mirror = true,
        )
    val RampUp by
        sheetIcon("k_follow_ramp_up", "M4 19L20 11V19ZM6 11L13 7.5M13 7.5L9.5 6.8M13 7.5L11.6 10.8", mirror = true)
    val RampDown by
        sheetIcon("k_follow_ramp_down", "M4 11L20 19H4ZM7 7.5L14 11M14 11L12.6 7.7M14 11L10.5 11.7", mirror = true)
    val TurnLeft by sheetIcon("k_follow_turn_left", "M16 20V11A3 3 0 0 0 13 8H5M9 4L5 8L9 12")
    val TurnRight by sheetIcon("k_follow_turn_right", "M8 20V11A3 3 0 0 1 11 8H19M15 4L19 8L15 12")
    val BearLeft by sheetIcon("k_follow_bear_left", "M15 20V13L7 5M7 10.5V5H12.5")
    val BearRight by sheetIcon("k_follow_bear_right", "M9 20V13L17 5M11.5 5H17V10.5")
    val SharpLeft by sheetIcon("k_follow_sharp_left", "M16 19V7L6 17M6 11.5V17H11.5")
    val SharpRight by sheetIcon("k_follow_sharp_right", "M8 19V7L18 17M12.5 17H18V11.5")
    val UTurn by sheetIcon("k_follow_uturn", "M17 20V9A4.5 4.5 0 0 0 8 9V17M4.5 13.5L8 17L11.5 13.5")
    val Cross by sheetIcon("k_follow_cross", "M5 7H19M5 17H19M8 12H10M14 12H16")

    fun stepVector(kind: WalkStepKind, rawText: String = ""): ImageVector =
        when (kind) {
            WalkStepKind.WALK_STEP_KIND_LIFT -> Lift
            WalkStepKind.WALK_STEP_KIND_ESCALATOR_UP -> EscalatorUp
            WalkStepKind.WALK_STEP_KIND_ESCALATOR_DOWN -> EscalatorDown
            WalkStepKind.WALK_STEP_KIND_STAIRS_UP -> KIcons.StairsUp
            WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN -> KIcons.StairsDown
            WalkStepKind.WALK_STEP_KIND_RAMP_UP -> RampUp
            WalkStepKind.WALK_STEP_KIND_RAMP_DOWN -> RampDown
            WalkStepKind.WALK_STEP_KIND_ARRIVE -> KIcons.Flag
            WalkStepKind.WALK_STEP_KIND_PLATFORM -> KIcons.Rail
            WalkStepKind.WALK_STEP_KIND_DEPART -> KIcons.Nav
            else ->
                when {
                    rawText.startsWith("Turn sharp left", ignoreCase = true) -> SharpLeft
                    rawText.startsWith("Turn sharp right", ignoreCase = true) -> SharpRight
                    rawText.startsWith("Turn left", ignoreCase = true) -> TurnLeft
                    rawText.startsWith("Turn right", ignoreCase = true) -> TurnRight
                    rawText.startsWith("Bear left", ignoreCase = true) -> BearLeft
                    rawText.startsWith("Bear right", ignoreCase = true) -> BearRight
                    rawText.startsWith("Turn around", ignoreCase = true) -> UTurn
                    kind == WalkStepKind.WALK_STEP_KIND_CROSS -> Cross
                    else -> KIcons.Walk
                }
        }
}
