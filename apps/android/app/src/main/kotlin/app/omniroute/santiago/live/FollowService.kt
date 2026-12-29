package app.omniroute.santiago.live

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import app.omniroute.santiago.MainActivity
import app.omniroute.santiago.R
import app.omniroute.santiago.api.SwissFormat
import kante.v1.Journey
import kante.v1.Leg
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** Snapshot of the currently followed journey shown in the foreground notification and UI banner. */
data class FollowSnapshot(
    val journeyId: String,
    val legTitle: String,
    val nextStop: String,
    val nextTimeEpochSec: Long,
    val platform: String,
    val delayMinutes: Int,
    val destination: String,
    val cancelled: Boolean,
) {
    fun notificationTitle(): String = if (cancelled) "$legTitle · Cancelled" else legTitle

    fun notificationText(): String = buildString {
        if (nextStop.isNotBlank()) {
            append("Next stop: ").append(nextStop)
        } else if (destination.isNotBlank()) {
            append(destination)
        }
        if (nextTimeEpochSec > 0L) {
            if (isNotEmpty()) append(" · ")
            append(SwissFormat.formatTime(nextTimeEpochSec))
        }
        if (delayMinutes != 0) {
            append(" (").append(SwissFormat.formatDelay(delayMinutes)).append(")")
        }
        if (platform.isNotBlank()) {
            if (isNotEmpty()) append(" · ")
            append(platform)
        }
    }

    companion object {
        fun fromJourney(journey: Journey, nowEpochSec: Long): FollowSnapshot {
            val activeLeg = selectCurrentLeg(journey, nowEpochSec)
            val destinationName =
                journey.legsList
                    .lastOrNull()
                    ?.let { last ->
                        when (last.kindCase) {
                            Leg.KindCase.RIDE -> last.ride.to.quay.stationName
                            Leg.KindCase.WALK -> last.walk.to.name
                            else -> ""
                        }
                    }
                    .orEmpty()

            return when (activeLeg?.kindCase) {
                Leg.KindCase.RIDE -> {
                    val ride = activeLeg.ride
                    val line = SwissFormat.displayLineName(ride.line)
                    val title = if (ride.headsign.isNotBlank()) "$line → ${ride.headsign}" else line
                    val nextCall = findNextStopCall(ride, nowEpochSec) ?: ride.to
                    val preferDep =
                        nextCall.hasDep() &&
                            (nextCall == ride.from ||
                                !nextCall.hasArr() ||
                                (nextCall.arr.toLong() and 0xFFFFFFFFL) < nowEpochSec)
                    val nextTime =
                        when {
                            preferDep -> nextCall.dep.toLong() and 0xFFFFFFFFL
                            nextCall.hasArr() -> nextCall.arr.toLong() and 0xFFFFFFFFL
                            nextCall.hasDep() -> nextCall.dep.toLong() and 0xFFFFFFFFL
                            else -> 0L
                        }
                    val aimedTime =
                        when {
                            preferDep && nextCall.hasAimedDep() -> nextCall.aimedDep.toLong() and 0xFFFFFFFFL
                            nextCall.hasAimedArr() -> nextCall.aimedArr.toLong() and 0xFFFFFFFFL
                            nextCall.hasAimedDep() -> nextCall.aimedDep.toLong() and 0xFFFFFFFFL
                            else -> 0L
                        }
                    val platform = SwissFormat.formatPlatform(nextCall.quay)?.text.orEmpty()
                    FollowSnapshot(
                        journeyId = journey.id,
                        legTitle = title,
                        nextStop = nextCall.quay.stationName,
                        nextTimeEpochSec = nextTime,
                        platform = platform,
                        delayMinutes = SwissFormat.delayMinutes(nextTime, aimedTime),
                        destination = destinationName,
                        cancelled = ride.cancelled,
                    )
                }
                Leg.KindCase.WALK -> {
                    val walk = activeLeg.walk
                    val walkTo = walk.to.name.ifBlank { destinationName }
                    val dur = SwissFormat.formatDuration(walk.durationS)
                    FollowSnapshot(
                        journeyId = journey.id,
                        legTitle = "Walk ($dur)",
                        nextStop = walkTo,
                        nextTimeEpochSec = walk.arr.toLong() and 0xFFFFFFFFL,
                        platform = SwissFormat.formatPlatform(walk.to.quay)?.text.orEmpty(),
                        delayMinutes = 0,
                        destination = destinationName,
                        cancelled = false,
                    )
                }
                else -> {
                    FollowSnapshot(
                        journeyId = journey.id,
                        legTitle = "Journey",
                        nextStop = destinationName,
                        nextTimeEpochSec = journey.arr.toLong() and 0xFFFFFFFFL,
                        platform = "",
                        delayMinutes = 0,
                        destination = destinationName,
                        cancelled = false,
                    )
                }
            }
        }

        private fun selectCurrentLeg(journey: Journey, nowEpochSec: Long): Leg? {
            if (journey.legsList.isEmpty()) return null
            for (leg in journey.legsList) {
                val endSec =
                    when (leg.kindCase) {
                        Leg.KindCase.RIDE -> {
                            val to = leg.ride.to
                            when {
                                to.hasArr() -> to.arr.toLong() and 0xFFFFFFFFL
                                to.hasDep() -> to.dep.toLong() and 0xFFFFFFFFL
                                else -> 0L
                            }
                        }
                        Leg.KindCase.WALK -> leg.walk.arr.toLong() and 0xFFFFFFFFL
                        else -> 0L
                    }
                if (endSec == 0L || endSec >= nowEpochSec) {
                    return leg
                }
            }
            return journey.legsList.last()
        }

        private fun findNextStopCall(ride: kante.v1.RideLeg, nowEpochSec: Long): kante.v1.StopCall? {
            val allStops = buildList {
                add(ride.from)
                addAll(ride.intermediateList)
                add(ride.to)
            }
            return allStops.firstOrNull { call ->
                val t =
                    when {
                        call.hasDep() -> call.dep.toLong() and 0xFFFFFFFFL
                        call.hasArr() -> call.arr.toLong() and 0xFFFFFFFFL
                        else -> 0L
                    }
                t >= nowEpochSec
            }
        }
    }
}

/** Shared in-process state bridge between [FollowService] and the UI ViewModel. */
object FollowController {
    private val _active = MutableStateFlow<FollowSnapshot?>(null)
    val active: StateFlow<FollowSnapshot?> = _active.asStateFlow()

    fun update(snapshot: FollowSnapshot?) {
        _active.value = snapshot
    }

    fun start(context: Context, snapshot: FollowSnapshot) {
        _active.value = snapshot
        val intent =
            Intent(context, FollowService::class.java).apply {
                action = FollowService.ACTION_UPDATE
                putExtra(FollowService.EXTRA_JOURNEY_ID, snapshot.journeyId)
                putExtra(FollowService.EXTRA_LEG_TITLE, snapshot.legTitle)
                putExtra(FollowService.EXTRA_NEXT_STOP, snapshot.nextStop)
                putExtra(FollowService.EXTRA_NEXT_TIME, snapshot.nextTimeEpochSec)
                putExtra(FollowService.EXTRA_PLATFORM, snapshot.platform)
                putExtra(FollowService.EXTRA_DELAY_MIN, snapshot.delayMinutes)
                putExtra(FollowService.EXTRA_DESTINATION, snapshot.destination)
                putExtra(FollowService.EXTRA_CANCELLED, snapshot.cancelled)
            }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        } catch (_: Exception) {}
    }

    fun stop(context: Context) {
        _active.value = null
        val intent = Intent(context, FollowService::class.java).apply { action = FollowService.ACTION_STOP }
        try {
            context.startService(intent)
        } catch (_: Exception) {}
    }
}

/** Foreground notification service showing live progress for a followed journey. */
class FollowService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                FollowController.update(null)
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_UPDATE -> {
                val snapshot = snapshotFromIntent(intent)
                FollowController.update(snapshot)
                ensureChannel()
                val notification = buildNotification(snapshot)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                    )
                } else {
                    startForeground(NOTIFICATION_ID, notification)
                }
            }
        }
        return START_NOT_STICKY
    }

    private fun snapshotFromIntent(intent: Intent): FollowSnapshot =
        FollowSnapshot(
            journeyId = intent.getStringExtra(EXTRA_JOURNEY_ID).orEmpty(),
            legTitle = intent.getStringExtra(EXTRA_LEG_TITLE).orEmpty().ifBlank { "Journey" },
            nextStop = intent.getStringExtra(EXTRA_NEXT_STOP).orEmpty(),
            nextTimeEpochSec = intent.getLongExtra(EXTRA_NEXT_TIME, 0L),
            platform = intent.getStringExtra(EXTRA_PLATFORM).orEmpty(),
            delayMinutes = intent.getIntExtra(EXTRA_DELAY_MIN, 0),
            destination = intent.getStringExtra(EXTRA_DESTINATION).orEmpty(),
            cancelled = intent.getBooleanExtra(EXTRA_CANCELLED, false),
        )

    private fun ensureChannel() {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        val existing = manager.getNotificationChannel(CHANNEL_ID)
        if (existing != null) return
        val channel =
            NotificationChannel(
                    CHANNEL_ID,
                    "Live journey",
                    NotificationManager.IMPORTANCE_LOW,
                )
                .apply {
                    description = "Shows the current leg, next stop, platform, and delay while following a journey."
                    setShowBadge(false)
                }
        manager.createNotificationChannel(channel)
    }

    internal fun buildNotification(snapshot: FollowSnapshot): Notification {
        val openIntent =
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
        val openPending =
            PendingIntent.getActivity(
                this,
                0,
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )

        val stopIntent =
            Intent(this, FollowService::class.java).apply {
                action = ACTION_STOP
            }
        val stopPending =
            PendingIntent.getService(
                this,
                1,
                stopIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_trip)
            .setContentTitle(snapshot.notificationTitle())
            .setContentText(snapshot.notificationText())
            .setSubText(snapshot.destination.takeIf { it.isNotBlank() })
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_NAVIGATION)
            .setContentIntent(openPending)
            .addAction(0, "Stop", stopPending)
            .build()
    }

    companion object {
        const val CHANNEL_ID = "santiago_follow"
        const val NOTIFICATION_ID = 4101
        const val ACTION_UPDATE = "app.omniroute.santiago.live.UPDATE"
        const val ACTION_STOP = "app.omniroute.santiago.live.STOP"
        const val EXTRA_JOURNEY_ID = "journey_id"
        const val EXTRA_LEG_TITLE = "leg_title"
        const val EXTRA_NEXT_STOP = "next_stop"
        const val EXTRA_NEXT_TIME = "next_time"
        const val EXTRA_PLATFORM = "platform"
        const val EXTRA_DELAY_MIN = "delay_min"
        const val EXTRA_DESTINATION = "destination"
        const val EXTRA_CANCELLED = "cancelled"
    }
}
