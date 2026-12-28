package app.omniroute.santiago.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.storage.Library
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.RemovedRecent
import kotlinx.coroutines.delay

internal const val HISTORY_UNDO_TIMEOUT_MS = 5_000L

/** Time left on the Undo offer for [removed]; never more than the full timeout, even if the clock moved back. */
internal fun historyUndoRemainingMs(removed: RemovedRecent, now: Long): Long =
    (removed.removedAt + HISTORY_UNDO_TIMEOUT_MS - now).coerceIn(0L, HISTORY_UNDO_TIMEOUT_MS)

/**
 * The removal is already saved; this only ends the Undo offer. The token lives in [Library] (ViewModel scope), so
 * screen changes, rotation and resizing keep the same Undo with the time it has left.
 */
@Composable
internal fun HistoryUndoExpiry(library: Library, now: () -> Long = System::currentTimeMillis) {
    val removed = library.removedRecent
    LaunchedEffect(removed) {
        if (removed == null) return@LaunchedEffect
        delay(historyUndoRemainingMs(removed, now()))
        library.dismissForget(removed)
    }
}

/** Confirmation dialog shared by Search, Saved and matching Settings verbatim. */
@Composable
internal fun ClearHistoryDialog(
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
    accentColor: Color = santiagoColors.accentInk,
    alertColor: Color = santiagoColors.alert,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(tr("Clear search history?")) },
        text = { Text(tr("Your saved places and journeys will stay on this device.")) },
        confirmButton = {
            TextButton(onClick = onConfirm) {
                Text(
                    text = tr("Clear"),
                    color = alertColor,
                    fontWeight = FontWeight.SemiBold,
                )
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(text = tr("Cancel"), color = accentColor)
            }
        },
    )
}

/** Confirmation dialog for deleting a saved journey, shared consistently by Search and Saved. */
@Composable
internal fun RemoveJourneyDialog(
    routeLabel: String,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
    accentColor: Color = santiagoColors.accentInk,
    alertColor: Color = santiagoColors.alert,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(tr("Remove this journey?")) },
        text = { Text(routeLabel) },
        confirmButton = {
            TextButton(onClick = onConfirm) {
                Text(
                    text = tr("Remove"),
                    color = alertColor,
                    fontWeight = FontWeight.SemiBold,
                )
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(text = tr("Cancel"), color = accentColor)
            }
        },
    )
}

/** Transient undo pill for single history removals, with polite live-region announcement and 48dp targets. */
@Composable
internal fun HistoryUndoBar(
    pending: Recent?,
    onUndo: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
    containerColor: Color = santiagoColors.settingsCard,
    textColor: Color = santiagoColors.barText,
    secondaryColor: Color = santiagoColors.barSecondary,
    accentColor: Color = santiagoColors.accentInk,
    borderColor: Color = santiagoColors.hair,
    reducedMotion: Boolean = isReducedMotion,
) {
    val enter =
        if (reducedMotion) fadeIn(tween(0))
        else {
            fadeIn(tween(150)) + slideInVertically(tween(220, easing = SantiagoMotion.SpringEasing)) { it / 2 }
        }
    val exit =
        if (reducedMotion) fadeOut(tween(0))
        else {
            fadeOut(tween(120)) + slideOutVertically(tween(160)) { it / 2 }
        }
    AnimatedVisibility(
        visible = pending != null,
        enter = enter,
        exit = exit,
        modifier = modifier,
    ) {
        val message = tr("Removed from history")
        Surface(
            modifier = Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
            shape = RoundedCornerShape(16.dp),
            color = containerColor,
            shadowElevation = 8.dp,
            border = BorderStroke(0.75.dp, borderColor),
        ) {
            Row(
                modifier =
                    Modifier.fillMaxWidth()
                        .heightIn(min = 52.dp)
                        .padding(start = 16.dp, end = 4.dp, top = 2.dp, bottom = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text(
                    text = message,
                    modifier = Modifier.weight(1f),
                    style = MaterialTheme.typography.bodyMedium,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.Medium,
                    color = textColor,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Box(
                    modifier =
                        Modifier.heightIn(min = 48.dp)
                            .widthIn(min = 48.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .clickable(role = Role.Button, onClick = onUndo)
                            .padding(horizontal = 12.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = tr("Undo"),
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                        color = accentColor,
                        maxLines = 1,
                    )
                }
                val closeLabel = tr("Close")
                Box(
                    modifier =
                        Modifier.size(48.dp)
                            .clip(CircleShape)
                            .clickable(role = Role.Button, onClick = onDismiss)
                            .semantics { contentDescription = closeLabel },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Close,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                        tint = secondaryColor,
                    )
                }
            }
        }
    }
}
