package app.omniroute.santiago

import android.Manifest
import android.annotation.SuppressLint
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color as AndroidColor
import android.location.Location
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import androidx.lifecycle.ViewModelProvider
import app.omniroute.santiago.api.IncomingLink
import app.omniroute.santiago.api.LatLon
import app.omniroute.santiago.api.ShareLink
import app.omniroute.santiago.ui.AppViewModel
import app.omniroute.santiago.ui.SantiagoApp

/** Single-activity Compose host for Santiago (deep links, share intents, permissions). */
class MainActivity : AppCompatActivity() {
    private lateinit var viewModel: AppViewModel
    private var pendingLocationCallback: ((LatLon?) -> Unit)? = null

    private val locationPermissionLauncher =
        registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { grants ->
            val granted = grants.values.any { it }
            val callback = pendingLocationCallback
            pendingLocationCallback = null
            if (granted) {
                callback?.invoke(readLastKnownLocation())
            } else {
                callback?.invoke(null)
            }
        }

    private val notificationPermissionLauncher =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { _ ->
            // FollowService already starts safely even if notifications are denied.
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge(statusBarStyle = SystemBarStyle.light(AndroidColor.TRANSPARENT, AndroidColor.TRANSPARENT))
        super.onCreate(savedInstanceState)

        viewModel = ViewModelProvider(this)[AppViewModel::class.java]
        if (savedInstanceState == null) {
            handleIntent(intent)
        }

        setContent {
            SantiagoApp(
                viewModel = viewModel,
                onShareText = ::launchShareSheet,
                onRequestLocation = ::requestCurrentLocation,
                onRequestNotificationPermission = ::requestNotificationPermissionIfNeeded,
            )
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(intent: Intent?) {
        val link = parseIntent(intent) ?: return
        viewModel.handleIncomingLink(link)
    }

    private fun launchShareSheet(title: String, text: String) {
        val sendIntent =
            Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_SUBJECT, title)
                putExtra(Intent.EXTRA_TEXT, text)
            }
        startActivity(Intent.createChooser(sendIntent, title))
    }

    private fun requestCurrentLocation(onResult: (LatLon?) -> Unit) {
        if (hasLocationPermission()) {
            onResult(readLastKnownLocation())
            return
        }
        pendingLocationCallback = onResult
        locationPermissionLauncher.launch(
            arrayOf(
                Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.ACCESS_COARSE_LOCATION,
            ),
        )
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val granted =
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
        if (!granted) {
            notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    private fun hasLocationPermission(): Boolean {
        val fine =
            ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED
        val coarse =
            ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED
        return fine || coarse
    }

    @SuppressLint("MissingPermission")
    private fun readLastKnownLocation(): LatLon? {
        if (!hasLocationPermission()) return null
        val manager = getSystemService(LocationManager::class.java) ?: return null
        val providers = manager.getProviders(true)
        var best: Location? = null
        for (provider in providers) {
            val candidate =
                try {
                    manager.getLastKnownLocation(provider)
                } catch (_: SecurityException) {
                    null
                }
            if (candidate != null && (best == null || candidate.time > best.time)) {
                best = candidate
            }
        }
        return best?.let { LatLon(it.latitude, it.longitude) }
    }

    companion object {
        internal fun parseIntent(intent: Intent?): IncomingLink? {
            if (intent == null) return null
            return when (intent.action) {
                Intent.ACTION_VIEW -> {
                    val data = intent.data ?: return null
                    ShareLink.parseUri(data)
                }
                Intent.ACTION_SEND -> {
                    val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT)
                    ShareLink.parseSharedText(sharedText)
                }
                else -> null
            }
        }
    }
}
