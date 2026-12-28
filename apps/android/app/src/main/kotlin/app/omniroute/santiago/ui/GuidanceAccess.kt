package app.omniroute.santiago.ui

import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import app.omniroute.santiago.canNotify
import app.omniroute.santiago.journeys.kjColors
import app.omniroute.santiago.system.hasLocation
import app.omniroute.santiago.tracking.FollowNotifications

/** Android can block the entire app or only one of the two public notification channels. */
internal data class GuidanceAccessState(
    val location: Boolean,
    val notifications: Boolean,
    val live: Boolean,
    val alerts: Boolean,
) {
    fun blocked(tripNotice: Boolean, alightBuzz: Boolean): Boolean =
        (tripNotice || alightBuzz) && (!notifications || !alerts || (tripNotice && location && !live))

    companion object {
        fun read(context: Context): GuidanceAccessState {
            val manager = context.getSystemService(NotificationManager::class.java)
            fun enabled(id: String) =
                manager?.getNotificationChannel(id)?.importance != NotificationManager.IMPORTANCE_NONE
            return GuidanceAccessState(
                context.hasLocation(),
                context.canNotify(),
                enabled(FollowNotifications.CHANNEL_LIVE),
                enabled(FollowNotifications.CHANNEL_ALERT),
            )
        }
    }
}

internal fun guidanceSettings(context: Context, notifications: Boolean): Intent =
    if (notifications)
        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
    else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))

/** A denial must not turn silent alerts into an apparent promise. No permission prompt on resume. */
@Composable
internal fun GuidanceAccess(tripNotice: Boolean, alightBuzz: Boolean) {
    val context = LocalContext.current
    var access by remember(context) { mutableStateOf(GuidanceAccessState.read(context)) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { access = GuidanceAccessState.read(context) }
    val blocked = access.blocked(tripNotice, alightBuzz)
    if (access.location && !blocked) return

    val notificationsOnly = access.location && blocked
    val message =
        when {
            !access.location && blocked -> tr("Location and trip notifications are off. Guidance uses the timetable.")
            !access.location -> tr("Location is off. Guidance uses the timetable.")
            else -> tr("Android is blocking trip notifications.")
        }
    val palette = kjColors()
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(14.dp),
        color = palette.warnBg,
        contentColor = palette.ink,
    ) {
        Row(
            Modifier.padding(start = 12.dp, end = 6.dp, top = 4.dp, bottom = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                message,
                Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                style = MaterialTheme.typography.bodyMedium,
            )
            TextButton(
                onClick = {
                    val opened = runCatching {
                        context.startActivity(guidanceSettings(context, notificationsOnly))
                    }
                        .isSuccess
                    if (!opened && notificationsOnly)
                        runCatching { context.startActivity(guidanceSettings(context, false)) }
                },
                modifier = Modifier.weight(0.6f, fill = false),
                colors = ButtonDefaults.textButtonColors(contentColor = palette.warn),
            ) {
                Text(tr("Open settings"))
            }
        }
    }
}
