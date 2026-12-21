package technology.tiny.mesh

import android.graphics.BitmapFactory
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.outlined.Language
import androidx.compose.material.icons.outlined.PanTool
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import technology.tiny.bluetoothmessaging.PeerId

internal enum class ProgramAction { ASK, NOTE, VOICE }

/** Only the action, recipient and content the sender reviewed can proceed. */
internal class ProgramRequest(val peer: PeerId, val info: ProgramInfo, val action: ProgramAction, val draft: String, photo: ByteArray?) {
    val photo = photo?.copyOf()
    val button get() = when (action) {
        ProgramAction.ASK -> if (photo == null) "Allow and ask" else "Allow and send photo"
        ProgramAction.NOTE -> "Allow and send note"
        ProgramAction.VOICE -> "Allow and open Voice"
    }

    fun matches(peer: PeerId, info: ProgramInfo?, draft: String, photo: ByteArray?) =
        this.peer == peer && info != null && this.info == info && this.draft == draft && this.photo.contentEquals(photo) &&
            (photo == null || info.photos) && when (action) {
                ProgramAction.ASK -> draft.isNotBlank() || photo != null
                ProgramAction.NOTE -> draft.isNotBlank() && photo == null
                ProgramAction.VOICE -> info.openAIVoice && (photo == null || info.liveVoice)
            }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable private fun ProgramPanel(title: String, close: () -> Unit, cancel: Boolean = false, content: @Composable ColumnScope.() -> Unit) {
    BackHandler(onBack = close)
    Scaffold(modifier = Modifier.semantics { paneTitle = title }, topBar = {
        Limited(1.3f) {
            CenterAlignedTopAppBar(title = { Text(title, style = MaterialTheme.typography.titleMedium) },
                navigationIcon = { if (cancel) TextButton(close) { Text("Cancel") } },
                actions = { if (!cancel) TextButton(close) { Text("Done") } })
        }
    }) { padding ->
        Box(Modifier.fillMaxSize().padding(padding), Alignment.TopCenter) {
            Column(Modifier.widthIn(max = 520.dp).fillMaxHeight().verticalScroll(rememberScrollState()).padding(22.dp, 12.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp, Alignment.CenterVertically),
                horizontalAlignment = Alignment.CenterHorizontally, content = content)
        }
    }
}

@Composable private fun ProgramAddress(peer: PeerId) {
    val address = "btm:" + peer.hex
    Row(verticalAlignment = Alignment.CenterVertically) {
        // Reserve the button's space before wrapping. Read and copy the unformatted address.
        Text(peer.comparisonCode, Modifier.weight(1f, fill = false).clearAndSetSemantics { contentDescription = address },
            fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodyMedium.copy(lineBreak = LineBreak.Heading),
            color = MaterialTheme.colorScheme.onSurface)
        ProgramCopy(address, "Copy program ID")
    }
}

@Composable internal fun ProgramPermission(request: ProgramRequest, cancel: () -> Unit, allow: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val info = request.info
    ProgramPanel("Sharing", cancel, cancel = true) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            request.photo?.let { photo ->
                val image = remember(photo) { BitmapFactory.decodeByteArray(photo, 0, photo.size)?.asImageBitmap() }
                if (image != null) {
                    Image(image, "One attached photo", Modifier.size(64.dp).clip(RoundedCornerShape(16.dp)), contentScale = ContentScale.Crop)
                    Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, tint = colors.onSurfaceVariant)
                }
            }
            ProgramMark(64.dp)
        }
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("Share with this program?", Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
            Text(info.name, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis,
                textAlign = TextAlign.Center)
            ProgramAddress(request.peer)
            Text("Check the ID with the operator.", style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
        }
        Disclosure(Icons.AutoMirrored.Rounded.Send, "What the program receives", buildString {
            append("Your questions and notes. Personal chats stay separate.")
            if (info.photos) append(" It gets photos you attach. The camera preview stays on this device.")
            if (info.openAIVoice) append(" In Voice, hold the microphone to send speech.")
        })
        Disclosure(Icons.Outlined.Language, "Where it can go",
            "Bluetooth encryption ends at the program. It can save requests, take actions or use online AI. Tin · OpenAI sends requests to OpenAI.")
        Text("For this connection only. Change this anytime in Program details.", textAlign = TextAlign.Center,
            style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
        Button(allow, Modifier.fillMaxWidth().heightIn(min = 54.dp)) {
            Text(request.button, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
        }
    }
}

@Composable private fun Disclosure(icon: ImageVector, title: String, body: String) {
    val colors = MaterialTheme.colorScheme
    Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        Icon(icon, null, Modifier.background(colors.primaryContainer, CircleShape).padding(10.dp).size(20.dp),
            tint = colors.onPrimaryContainer)
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            Text(body, style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant)
        }
    }
}

@Composable internal fun ProgramDetails(peer: PeerId, info: ProgramInfo, close: () -> Unit) {
    val model = LocalModel.current
    val sharing = model.programs.sharing
    val colors = MaterialTheme.colorScheme
    ProgramPanel("Program details", close) {
        Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
            ProgramMark(54.dp)
            Column {
                Text(info.name, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                Text(reach(model.peers[peer]), color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
            }
        }
        if (info.does.isNotBlank()) Text(info.does, Modifier.fillMaxWidth())
        Surface(shape = RoundedCornerShape(20.dp), color = colors.surfaceContainerLow) {
            Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("Program ID", Modifier.semantics { heading() }, style = MaterialTheme.typography.titleSmall, color = colors.primary)
                ProgramAddress(peer)
                Text("Compare the full ID with the operator. A name and description can be copied.",
                    style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant)
            }
        }
        Column(Modifier.fillMaxWidth()) {
            Text("Sharing on this device", Modifier.semantics { heading() }, style = MaterialTheme.typography.titleSmall, color = colors.primary)
            if (sharing.allows(peer, info)) {
                TextButton({ sharing.revoke(peer) }) {
                    Icon(Icons.Outlined.PanTool, null, Modifier.size(18.dp))
                    Text("Ask before sharing again", Modifier.padding(start = 8.dp))
                }
            } else Text("Ask before sharing", Modifier.padding(vertical = 12.dp))
            Text("Permission lasts for this connection. The program can use online services or take actions.",
                style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant)
        }
        HorizontalDivider()
        Column(Modifier.fillMaxWidth()) { SafetyItems(peer, info.name, close = close) }
    }
}
