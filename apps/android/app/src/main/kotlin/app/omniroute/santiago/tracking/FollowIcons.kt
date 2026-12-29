package app.omniroute.santiago.tracking

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathBuilder
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.journeys.KIcons
import kante.v1.WalkStepKind

/**
 * 24x24 stroke-2 rounded-cap/join Follow guidance vector glyphs matching `apps/web/src/app/sheet.ts` (`KICON`),
 * extending [KIcons] with `refresh` and directional walk/level manoeuvre glyphs. Literal map turn glyphs (`TurnLeft`,
 * `TurnRight`, etc.) keep `autoMirror = false` so physical left/right directions never invert in RTL locales.
 */
internal object FollowIcons {
    private val ink = SolidColor(Color.Black)

    private fun strokeIcon(
        name: String,
        autoMirror: Boolean = false,
        build: ImageVector.Builder.() -> Unit,
    ): ImageVector =
        ImageVector.Builder(
                name = name,
                defaultWidth = 24.dp,
                defaultHeight = 24.dp,
                viewportWidth = 24f,
                viewportHeight = 24f,
                autoMirror = autoMirror,
            )
            .apply(build)
            .build()

    private fun ImageVector.Builder.strokePath(
        width: Float = 2f,
        block: PathBuilder.() -> Unit,
    ) {
        path(
            stroke = ink,
            strokeLineWidth = width,
            strokeLineCap = StrokeCap.Round,
            strokeLineJoin = StrokeJoin.Round,
            pathBuilder = block,
        )
    }

    /** Exact `KICON.refresh` (`apps/web/src/app/sheet.ts`: `M19.5 12a7.5 7.5 0 11-2.4-5.5M19.5 4.5v4h-4`). */
    val Refresh: ImageVector by lazy {
        strokeIcon("k_follow_refresh") {
            strokePath {
                moveTo(19.5f, 12f)
                arcTo(7.5f, 7.5f, 0f, true, true, 17.1f, 6.5f)
                moveTo(19.5f, 4.5f)
                verticalLineTo(8.5f)
                horizontalLineTo(15.5f)
            }
        }
    }

    val Lift: ImageVector by lazy {
        strokeIcon("k_follow_lift") {
            strokePath {
                moveTo(6f, 4f)
                horizontalLineTo(18f)
                arcTo(2f, 2f, 0f, false, true, 20f, 6f)
                verticalLineTo(18f)
                arcTo(2f, 2f, 0f, false, true, 18f, 20f)
                horizontalLineTo(6f)
                arcTo(2f, 2f, 0f, false, true, 4f, 18f)
                verticalLineTo(6f)
                arcTo(2f, 2f, 0f, false, true, 6f, 4f)
                close()
                moveTo(9.5f, 10f)
                lineTo(12f, 7.5f)
                lineTo(14.5f, 10f)
                moveTo(9.5f, 14f)
                lineTo(12f, 16.5f)
                lineTo(14.5f, 14f)
            }
        }
    }

    val EscalatorUp: ImageVector by lazy {
        strokeIcon("k_follow_escalator_up", autoMirror = true) {
            strokePath {
                moveTo(4f, 18f)
                horizontalLineTo(8.5f)
                lineTo(15.5f, 11f)
                horizontalLineTo(20f)
                moveTo(4f, 21f)
                horizontalLineTo(9.8f)
                lineTo(16.8f, 14f)
                horizontalLineTo(20f)
                moveTo(6f, 11f)
                lineTo(11f, 6f)
                moveTo(11f, 6f)
                horizontalLineTo(7.5f)
                moveTo(11f, 6f)
                verticalLineTo(9.5f)
            }
        }
    }

    val EscalatorDown: ImageVector by lazy {
        strokeIcon("k_follow_escalator_down", autoMirror = true) {
            strokePath {
                moveTo(4f, 18f)
                horizontalLineTo(8.5f)
                lineTo(15.5f, 11f)
                horizontalLineTo(20f)
                moveTo(4f, 21f)
                horizontalLineTo(9.8f)
                lineTo(16.8f, 14f)
                horizontalLineTo(20f)
                moveTo(6f, 5f)
                lineTo(11f, 10f)
                moveTo(11f, 10f)
                horizontalLineTo(7.5f)
                moveTo(11f, 10f)
                verticalLineTo(6.5f)
            }
        }
    }

    val RampUp: ImageVector by lazy {
        strokeIcon("k_follow_ramp_up", autoMirror = true) {
            strokePath {
                moveTo(4f, 19f)
                lineTo(20f, 11f)
                verticalLineTo(19f)
                close()
                moveTo(6f, 11f)
                lineTo(13f, 7.5f)
                moveTo(13f, 7.5f)
                lineTo(9.5f, 6.8f)
                moveTo(13f, 7.5f)
                lineTo(11.6f, 10.8f)
            }
        }
    }

    val RampDown: ImageVector by lazy {
        strokeIcon("k_follow_ramp_down", autoMirror = true) {
            strokePath {
                moveTo(4f, 11f)
                lineTo(20f, 19f)
                horizontalLineTo(4f)
                close()
                moveTo(7f, 7.5f)
                lineTo(14f, 11f)
                moveTo(14f, 11f)
                lineTo(12.6f, 7.7f)
                moveTo(14f, 11f)
                lineTo(10.5f, 11.7f)
            }
        }
    }

    val TurnLeft: ImageVector by lazy {
        strokeIcon("k_follow_turn_left") {
            strokePath {
                moveTo(16f, 20f)
                verticalLineTo(11f)
                arcTo(3f, 3f, 0f, false, false, 13f, 8f)
                horizontalLineTo(5f)
                moveTo(9f, 4f)
                lineTo(5f, 8f)
                lineTo(9f, 12f)
            }
        }
    }

    val TurnRight: ImageVector by lazy {
        strokeIcon("k_follow_turn_right") {
            strokePath {
                moveTo(8f, 20f)
                verticalLineTo(11f)
                arcTo(3f, 3f, 0f, false, true, 11f, 8f)
                horizontalLineTo(19f)
                moveTo(15f, 4f)
                lineTo(19f, 8f)
                lineTo(15f, 12f)
            }
        }
    }

    val BearLeft: ImageVector by lazy {
        strokeIcon("k_follow_bear_left") {
            strokePath {
                moveTo(15f, 20f)
                verticalLineTo(13f)
                lineTo(7f, 5f)
                moveTo(7f, 10.5f)
                verticalLineTo(5f)
                horizontalLineTo(12.5f)
            }
        }
    }

    val BearRight: ImageVector by lazy {
        strokeIcon("k_follow_bear_right") {
            strokePath {
                moveTo(9f, 20f)
                verticalLineTo(13f)
                lineTo(17f, 5f)
                moveTo(11.5f, 5f)
                horizontalLineTo(17f)
                verticalLineTo(10.5f)
            }
        }
    }

    val SharpLeft: ImageVector by lazy {
        strokeIcon("k_follow_sharp_left") {
            strokePath {
                moveTo(16f, 19f)
                verticalLineTo(7f)
                lineTo(6f, 17f)
                moveTo(6f, 11.5f)
                verticalLineTo(17f)
                horizontalLineTo(11.5f)
            }
        }
    }

    val SharpRight: ImageVector by lazy {
        strokeIcon("k_follow_sharp_right") {
            strokePath {
                moveTo(8f, 19f)
                verticalLineTo(7f)
                lineTo(18f, 17f)
                moveTo(12.5f, 17f)
                horizontalLineTo(18f)
                verticalLineTo(11.5f)
            }
        }
    }

    val UTurn: ImageVector by lazy {
        strokeIcon("k_follow_uturn") {
            strokePath {
                moveTo(17f, 20f)
                verticalLineTo(9f)
                arcTo(4.5f, 4.5f, 0f, false, false, 8f, 9f)
                verticalLineTo(17f)
                moveTo(4.5f, 13.5f)
                lineTo(8f, 17f)
                lineTo(11.5f, 13.5f)
            }
        }
    }

    val Cross: ImageVector by lazy {
        strokeIcon("k_follow_cross") {
            strokePath {
                moveTo(5f, 7f)
                horizontalLineTo(19f)
                moveTo(5f, 17f)
                horizontalLineTo(19f)
                moveTo(8f, 12f)
                horizontalLineTo(10f)
                moveTo(14f, 12f)
                horizontalLineTo(16f)
            }
        }
    }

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
