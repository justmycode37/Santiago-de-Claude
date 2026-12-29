package app.omniroute.santiago.search

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.tr

/** The fill of a chip or a badge in [shape]: quieter than a press by day, outlined on dark glass ([chipEdge]). */
internal fun Modifier.chipWash(palette: SearchPalette, shape: Shape, pressed: Boolean = false): Modifier {
    val washed = background(if (pressed) palette.pressed else palette.chip)
    val edge = palette.chipEdge ?: return washed
    return washed.border(1.dp, if (pressed) NightGlassPressEdge else edge, shape)
}

@Composable
internal fun SearchIconButton(
    contentDescription: String,
    reducedMotion: Boolean,
    onClick: () -> Unit,
    content: @Composable () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.90f else 1f,
            animationSpec = SantiagoMotion.springTween(160, reducedMotion),
            label = "searchIconScale",
        )
    Box(
        modifier =
            Modifier.size(48.dp)
                .scale(scale)
                .clip(CircleShape)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .semantics { this.contentDescription = contentDescription },
        contentAlignment = Alignment.Center,
    ) {
        content()
    }
}

@Composable
internal fun HeaderActionLink(
    label: String,
    color: Color,
    onClick: () -> Unit,
    contentDescription: String? = null,
) {
    Box(
        modifier =
            Modifier.widthIn(min = 48.dp)
                .heightIn(min = 48.dp)
                .clip(RoundedCornerShape(10.dp))
                .clickable(role = Role.Button, onClick = onClick)
                .then(
                    if (contentDescription != null) Modifier.semantics { this.contentDescription = contentDescription }
                    else Modifier,
                )
                .padding(horizontal = 10.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            fontSize = 13.sp,
            lineHeight = 16.sp,
            fontWeight = FontWeight.SemiBold,
            color = color,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
internal fun OutageBanner(
    message: String,
    palette: SearchPalette,
    onRetry: () -> Unit,
) {
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 6.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(palette.alertWash)
                .border(
                    0.75.dp,
                    palette.alert.copy(alpha = if (palette.dark) 0.42f else 0.25f),
                    RoundedCornerShape(14.dp),
                )
                .padding(start = 12.dp, end = 6.dp, top = 8.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            modifier = Modifier.size(30.dp).clip(CircleShape).background(palette.alertDiscWash),
            contentAlignment = Alignment.Center,
        ) {
            StrokedGlyph(
                path = SearchGlyphs.SHIELD,
                tint = palette.alert,
                modifier = Modifier.size(16.dp),
                strokeWidth = 2.1f,
            )
        }
        Text(
            text = message,
            modifier = Modifier.weight(1f),
            fontSize = 13.sp,
            lineHeight = 17.sp,
            color = palette.barText,
        )
        HeaderActionLink(label = tr("Retry"), color = palette.accentInk, onClick = onRetry)
    }
}

@Composable
internal fun OsmCreditFooter(color: Color) {
    Text(
        text = tr("Places © OpenStreetMap contributors"),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
        fontSize = 11.sp,
        lineHeight = 15.sp,
        color = color,
        textAlign = TextAlign.Center,
    )
}
