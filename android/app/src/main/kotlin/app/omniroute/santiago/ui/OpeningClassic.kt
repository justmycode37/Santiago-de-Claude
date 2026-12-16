package app.omniroute.santiago.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.unit.dp

@Composable
internal fun OpeningClassic(cancel: () -> Unit) {
    AlertDialog(
        onDismissRequest = cancel,
        text = {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                CircularProgressIndicator()
                Text(tr("Opening the classic map…"))
            }
        },
        confirmButton = { TextButton(onClick = cancel) { Text(tr("Cancel")) } },
    )
}
