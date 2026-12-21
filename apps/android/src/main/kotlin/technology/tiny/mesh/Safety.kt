package technology.tiny.mesh

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import technology.tiny.bluetoothmessaging.PeerId

/** Blocking and reporting. There is no server that could remove somebody, so every phone decides for itself whom it ignores. */
object Safety {
    const val CONTACT = "cagatay.developer@gmail.com"
    private const val SITE = "https://cagataycali.github.io/bluetooth-messaging/docs/"
    const val DOWNLOAD = SITE + "download.html"
    const val TERMS = SITE + "terms.html"
    const val PRIVACY = SITE + "privacy.html"

    /** An email that the person sees and can change before they send it. */
    fun report(name: String, id: String, text: String?): Uri = Uri.parse("mailto:$CONTACT?subject=" + Uri.encode("Report from Mesh") +
        "&body=" + Uri.encode("What happened:\n\n\nPerson: $name\nCode: $id" + (text?.let { "\nMessage: $it" } ?: "")))
}

private fun Context.visit(u: Uri): Boolean = try {
    startActivity(Intent(if (u.scheme == "mailto") Intent.ACTION_SENDTO else Intent.ACTION_VIEW, u)); true
} catch (_: ActivityNotFoundException) { false }

/** The two entries for the menus at a message and in a chat. */
@Composable
fun SafetyItems(person: PeerId, name: String, text: String? = null, close: () -> Unit) {
    val model = LocalModel.current
    val context = LocalContext.current
    DropdownMenuItem({ Text("Report") }, {
        close()
        if (!context.visit(Safety.report(name, person.hex, text))) model.alert = "No email app is set up. Write to ${Safety.CONTACT} and say what happened."
    })
    DropdownMenuItem({ Text("Block $name", color = MaterialTheme.colorScheme.error) }, { close(); model.blocking = person to name })
}

/** Asks before somebody is blocked. Shown above every screen. */
@Composable
fun BlockQuestion() {
    val model = LocalModel.current
    val (person, name) = model.blocking ?: return
    AlertDialog({ model.blocking = null }, title = { Text("Block $name?") },
        text = { Text("You will no longer see anything from them, not even a call for help. Your chat with them is deleted. They are not told.") },
        confirmButton = { TextButton({ model.blocking = null; model.block(person, name) }) { Text("Block", color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton({ model.blocking = null }) { Text("Cancel") } })
}

@Composable
fun Agreement() {
    val context = LocalContext.current
    val model = LocalModel.current
    Column {
        Text("By starting you accept the terms. No threats, harassment or illegal content. You can block and report people.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Row {
            for ((name, url) in listOf("Terms" to Safety.TERMS, "Privacy" to Safety.PRIVACY)) {
                TextButton({ if (!context.visit(Uri.parse(url))) model.alert = url }) { Text(name) }
            }
        }
    }
}

@Composable
fun HelpAndRules() {
    val model = LocalModel.current
    val context = LocalContext.current
    @Composable fun title(t: String) = Text(t, Modifier.fillMaxWidth().padding(top = 12.dp), style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
    Column(Modifier.fillMaxWidth()) {
        if (model.blocked.isNotEmpty()) {
            title("Blocked people")
            for ((id, name) in model.blocked.entries.sortedBy { it.value }) Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
                Text(name, Modifier.weight(1f))
                TextButton({ model.unblock(id) }) { Text("Unblock") }
            }
        }
        title("Help and rules")
        for ((words, to) in listOf("Contact and reports" to "mailto:${Safety.CONTACT}", "Terms" to Safety.TERMS, "Privacy" to Safety.PRIVACY))
            TextButton({ if (!context.visit(Uri.parse(to))) model.alert = to.removePrefix("mailto:") }) { Text(words) }
    }
}
