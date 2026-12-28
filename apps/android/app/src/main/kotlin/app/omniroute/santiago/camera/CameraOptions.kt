package app.omniroute.santiago.camera

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowForward
import androidx.compose.material.icons.outlined.CameraAlt
import androidx.compose.material.icons.outlined.LocationOn
import androidx.compose.material.icons.outlined.OpenInBrowser
import androidx.compose.material.icons.outlined.PhotoLibrary
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.tr
import kante.v1.Place

@Composable
internal fun CameraUnavailable(
    problem: FrameFault?,
    retry: () -> Unit,
    pick: (() -> Unit)?,
    settings: () -> Unit,
    onWeb: () -> Unit,
    modifier: Modifier = Modifier,
    onClose: (() -> Unit)? = null,
) {
    Surface(modifier = modifier.padding(top = 56.dp).widthIn(max = 460.dp), shape = RoundedCornerShape(28.dp)) {
        Column(
            Modifier.verticalScroll(rememberScrollState()).padding(22.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Icon(Icons.Outlined.CameraAlt, null, Modifier.size(32.dp), tint = MaterialTheme.colorScheme.primary)
            Text(
                tr(
                    when (problem) {
                        null -> "Allow camera access"
                        FrameFault.CAMERA -> "Camera unavailable"
                        FrameFault.PHOTO -> "Could not open this photo"
                        FrameFault.MODELS -> "Scan could not be loaded."
                        FrameFault.MEMORY -> "Not enough memory to scan"
                    },
                ),
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
            )
            Text(
                tr(
                    when (problem) {
                        null -> "Point the camera at a stop sign or vehicle display. Pictures stay on your phone."
                        FrameFault.CAMERA -> "Close any other app using the camera and try again."
                        FrameFault.PHOTO -> "Choose another photo or return to the camera."
                        FrameFault.MODELS,
                        FrameFault.MEMORY -> "Try again or open Scan in the web version."
                    },
                ),
                style = MaterialTheme.typography.bodyMedium,
            )
            Button(retry, Modifier.fillMaxWidth()) {
                Text(tr(if (problem == null) "Allow camera access" else "Try again"))
            }
            if (problem == null) OutlinedButton(settings, Modifier.fillMaxWidth()) { Text(tr("Open settings")) }
            if (problem != FrameFault.PHOTO && pick != null)
                TextButton(pick, Modifier.fillMaxWidth()) {
                    Text(tr("Use a photo instead"))
                }
            TextButton(onWeb, Modifier.fillMaxWidth()) { Text(tr("Open web version")) }
            // Without a gallery there is no photo fallback, so the way out must be on the card itself.
            if (onClose != null) TextButton(onClose, Modifier.fillMaxWidth()) { Text(tr("Close")) }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CameraOptions(
    hasJourney: Boolean,
    guidanceOn: Boolean,
    onGuidance: (Boolean) -> Unit,
    standalone: Boolean,
    vehicles: Boolean,
    onVehicles: (Boolean) -> Unit,
    contrast: Boolean,
    onContrast: (Boolean) -> Unit,
    reduceMotion: Boolean,
    onReduceMotion: (Boolean) -> Unit,
    diagnostic: Boolean,
    onDiagnostic: (Boolean) -> Unit,
    onSave: () -> Unit,
    onWeb: () -> Unit,
    pick: (() -> Unit)?,
    onClose: () -> Unit,
) {
    ModalBottomSheet(onDismissRequest = onClose) {
        Column(
            Modifier.fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 20.dp),
        ) {
            Text(tr("Camera"), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            Text(
                tr("Pictures stay on your phone."),
                Modifier.padding(top = 4.dp, bottom = 12.dp),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            if (hasJourney) Option(tr("AR camera"), guidanceOn, onGuidance)
            if (standalone) Option(tr("Read vehicle displays"), vehicles, onVehicles)
            Option(tr("High contrast"), contrast, onContrast)
            Option(tr("Reduce motion"), reduceMotion, onReduceMotion)
            Option(tr("Camera diagnostics"), diagnostic, onDiagnostic)
            if (diagnostic) {
                Text(
                    tr("Timings, boxes and label decisions only. Pictures, text and locations stay out of the file."),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                OutlinedButton(onSave, Modifier.fillMaxWidth().padding(top = 6.dp)) {
                    Text(tr("Save last 10 s"))
                }
            }
            HorizontalDivider(Modifier.padding(vertical = 8.dp))
            if (pick != null)
                TextButton(pick) {
                    Icon(Icons.Outlined.PhotoLibrary, null)
                    Text(tr("Use a photo instead"), Modifier.padding(start = 10.dp))
                }
            TextButton(onWeb) {
                Icon(Icons.Outlined.OpenInBrowser, null)
                Text(tr("Open web version"), Modifier.padding(start = 10.dp))
            }
            Button(onClose, Modifier.fillMaxWidth().padding(vertical = 12.dp)) { Text(tr("Done")) }
        }
    }
}

@Composable
private fun Option(label: String, on: Boolean, change: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth()
            .heightIn(min = 54.dp)
            .toggleable(value = on, role = Role.Switch, onValueChange = change),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
        Switch(checked = on, onCheckedChange = null)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun NearbySheet(sign: StopReading?, onClose: () -> Unit, onStop: (Place) -> Unit) {
    ModalBottomSheet(onDismissRequest = onClose) {
        Column(
            Modifier.fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 20.dp),
        ) {
            Text(tr("Nearby"), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            if (sign == null) Text(tr("No stops within a few hundred metres."), Modifier.padding(vertical = 20.dp))
            if (sign != null)
                for (place in listOf(sign.place) + sign.alternatives) {
                    Row(
                        Modifier.fillMaxWidth()
                            .heightIn(min = 60.dp)
                            .clickable(role = Role.Button) { onStop(place) }
                            .padding(vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(Icons.Outlined.LocationOn, null, tint = MaterialTheme.colorScheme.primary)
                        Text(
                            place.name,
                            Modifier.weight(1f).padding(horizontal = 10.dp),
                            fontWeight = FontWeight.SemiBold,
                        )
                        if (place.hasDistM())
                            Text(
                                cameraDistance(place.distM.toDouble()),
                                style = MaterialTheme.typography.labelMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        Icon(Icons.AutoMirrored.Outlined.ArrowForward, null, Modifier.padding(start = 8.dp))
                    }
                    HorizontalDivider()
                }
            TextButton(onClose, Modifier.fillMaxWidth().padding(vertical = 12.dp)) { Text(tr("Close")) }
        }
    }
}
