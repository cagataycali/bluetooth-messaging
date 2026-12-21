package technology.tiny.mesh

import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.rounded.Bluetooth
import androidx.compose.material.icons.rounded.ChatBubble
import androidx.compose.material.icons.rounded.Forum
import androidx.compose.material.icons.rounded.LaptopMac
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Mail
import androidx.compose.material.icons.rounded.NotificationsNone
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material.icons.rounded.SettingsVoice
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.async
import kotlinx.coroutines.ensureActive

@Composable
internal fun Setup(connect: () -> Unit) {
    var choosingName by rememberSaveable { mutableStateOf(false) }
    var name by rememberSaveable { mutableStateOf("") }
    BackHandler(choosingName) { choosingName = false }
    if (choosingName) ChooseName(name, { name = limited(it) }, { choosingName = false }, connect)
    else Welcome(onContinue = { choosingName = true })
}

@Composable
private fun SetupPage(
    action: String, onContinue: () -> Unit, enabled: Boolean = true,
    back: (() -> Unit)? = null, content: @Composable (compact: Boolean) -> Unit,
) {
    BoxWithConstraints(Modifier.fillMaxSize().safeDrawingPadding().imePadding(), contentAlignment = Alignment.TopCenter) {
        val compact = back == null && maxHeight < 720.dp
        Column(Modifier.widthIn(max = 508.dp).fillMaxSize()) {
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
                if (back != null) IconButton(back, Modifier.padding(start = 8.dp)) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Back") }
                Column(Modifier.fillMaxWidth().padding(24.dp, if (compact) 12.dp else 24.dp),
                    verticalArrangement = Arrangement.spacedBy(if (compact) 12.dp else 20.dp)) { content(compact) }
            }
            Button(onContinue, Modifier.fillMaxWidth().padding(24.dp, 12.dp).heightIn(min = 54.dp), enabled = enabled) {
                Text(action, style = MaterialTheme.typography.titleMedium)
            }
        }
    }
}

@Composable
internal fun Welcome(onContinue: () -> Unit, replay: Boolean = false) {
    val colors = MaterialTheme.colorScheme
    SetupPage(if (replay) "Done" else "Get started", onContinue) { compact ->
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            MeshMark(Modifier.size(30.dp))
            Text("Mesh", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, color = colors.primary)
        }
        Column(verticalArrangement = Arrangement.spacedBy(if (compact) 8.dp else 12.dp)) {
            Text(buildAnnotatedString {
                append("Chat over\n")
                withStyle(SpanStyle(color = colors.primary)) { append("Bluetooth") }
            }, Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold)
            Text("Open Mesh on two nearby phones. They connect automatically, even without internet or cell service.",
                color = colors.onSurfaceVariant)
        }
        RelayExample(compact)
        if (!replay) {
            Text("No pairing, account or phone number needed.", Modifier.fillMaxWidth(),
                style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant, textAlign = TextAlign.Center)
        } else {
            HorizontalDivider()
            Detail(Icons.Rounded.Forum, "Start a private chat", "Tap a name in Chats. You can send photos, files and voice notes. Everyone nearby is a public room.")
            Detail(Icons.Rounded.SettingsVoice, "Talk live", "Open the walkie-talkie in a chat. Hold to talk and release to listen.")
            Detail(Icons.Rounded.Schedule, "When you lose contact", "A private message waits on your phone until there’s a connection again. Delivered means it reached the other device.")
            Detail(Icons.Rounded.LaptopMac, "Chat with a local service", "A computer can join Mesh too. If a venue runs the offline library, send “list” in its chat to see available files.")
        }
    }
}

private enum class Phase { READY, SENDING, ANSWERED, FAILED }

@Composable
private fun RelayExample(compact: Boolean) {
    val colors = MaterialTheme.colorScheme
    var phase by remember { mutableStateOf(Phase.READY) }
    val progress = remember { Animatable(0f) }
    val answered = phase == Phase.ANSWERED
    LaunchedEffect(phase) {
        if (phase != Phase.SENDING) return@LaunchedEffect
        progress.snapTo(0f)
        val motion = async { progress.animateTo(1f, tween(1200)) }
        try {
            RelayDemo.exchange()
            motion.await()
            phase = Phase.ANSWERED
        } catch (_: Exception) {
            ensureActive()
            progress.snapTo(0f)
            phase = Phase.FAILED
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(if (compact) 10.dp else 16.dp)) {
        val tint = Brush.linearGradient(listOf(colors.primary.copy(alpha = .06f), colors.primary.copy(alpha = .15f)))
        Column(Modifier.fillMaxWidth().background(tint, RoundedCornerShape(28.dp)).padding(16.dp, if (compact) 10.dp else 16.dp),
            verticalArrangement = Arrangement.spacedBy(if (compact) 8.dp else 14.dp)) {
            Text(if (answered) "Mia · " + RelayDemo.REPLY else RelayDemo.QUESTION,
                Modifier.align(if (answered) Alignment.End else Alignment.Start)
                    .background(colors.primary, RoundedCornerShape(18.dp)).padding(14.dp, 10.dp)
                    .semantics { liveRegion = LiveRegionMode.Polite },
                color = colors.onPrimary, style = MaterialTheme.typography.titleSmall)
            RelayPhones(progress.value, compact)
            Button({ phase = Phase.SENDING }, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled = phase != Phase.SENDING,
                colors = ButtonDefaults.buttonColors(colors.surface, colors.primary)) {
                Icon(if (answered) Icons.Rounded.Refresh else Icons.AutoMirrored.Rounded.Send, null, Modifier.padding(end = 8.dp).size(18.dp))
                Text(if (answered) "Try again" else if (phase == Phase.SENDING) "Sending via Sam…" else "Send demo message",
                    fontWeight = FontWeight.Bold)
            }
        }
        Text(when (phase) {
            Phase.READY, Phase.SENDING -> "At a concert, Mia is too far away to connect. Sam’s phone can pass your message along."
            Phase.ANSWERED -> "Delivered through Sam. Phones running Mesh can extend your range without reading your private messages."
            Phase.FAILED -> "The demo couldn’t finish. You can try again or continue to Mesh."
        }, color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
    }
}

/** The shape of the Mesh mark, drawn with the three phones in the example. */
@Composable
private fun RelayPhones(progress: Float, compact: Boolean) {
    val colors = MaterialTheme.colorScheme
    BoxWithConstraints(Modifier.fillMaxWidth().aspectRatio(if (compact) 2.55f else 2.25f).clearAndSetSemantics {}) {
        val you = Offset(.16f, .58f)
        val sam = Offset(.50f, .28f)
        val mia = Offset(.84f, .58f)
        Canvas(Modifier.fillMaxSize()) {
            fun point(p: Offset) = Offset(p.x * size.width, p.y * size.height)
            val dots = PathEffect.dashPathEffect(floatArrayOf(2.dp.toPx(), 6.dp.toPx()))
            for (to in listOf(you, mia)) drawLine(colors.primary.copy(alpha = .55f), point(sam), point(to),
                2.dp.toPx(), StrokeCap.Round, dots)
        }
        val width = maxWidth
        val height = maxHeight
        fun at(point: Offset) = Modifier.align(Alignment.Center).offset(width * (point.x - .5f), height * (point.y - .5f))
        Phone("You", Icons.AutoMirrored.Rounded.Send, colors.primary, at(you), width * .12f, colors.onPrimary)
        Phone("Sam", Icons.Rounded.Lock, Color(0xFFB06314), at(sam), width * .12f)
        Phone("Mia", Icons.Rounded.ChatBubble, Color(0xFF7559BF), at(mia), width * .12f)
        if (progress > 0f && progress < 1f) {
            val packet = if (progress < .5f) you + (sam - you) * (2 * progress) else sam + (mia - sam) * (2 * progress - 1)
            Icon(Icons.Rounded.Mail, null, at(packet).size(30.dp).background(colors.primary, CircleShape).padding(6.dp), colors.onPrimary)
        }
    }
}

@Composable
private fun Phone(name: String, icon: ImageVector, color: Color, modifier: Modifier, width: Dp, ink: Color = Color.White) {
    Box(modifier.size(width * 2.55f), Alignment.Center) {
        Canvas(Modifier.fillMaxSize()) {
            for (r in listOf(size.width / 2, size.width * .385f)) {
                drawCircle(color.copy(alpha = .05f), r)
                drawCircle(color.copy(alpha = .16f), r, style = Stroke(1.dp.toPx()))
            }
        }
        Box(Modifier.size(width, width * 1.55f).background(color, RoundedCornerShape(width * .23f)), Alignment.Center) {
            Icon(icon, null, Modifier.size(width * .46f), ink)
            Box(Modifier.align(Alignment.BottomCenter).padding(bottom = 4.dp).size(width * .35f, 2.dp).background(ink, CircleShape))
        }
        Limited(1f) { Text(name, Modifier.offset(y = width * 1.13f), style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.Bold) }
    }
}

@Composable
private fun ChooseName(name: String, change: (String) -> Unit, back: () -> Unit, connect: () -> Unit) {
    val model = LocalModel.current
    fun start() { if (name.isNotBlank()) { model.rename(name); connect() } }
    SetupPage("Start messaging", ::start, enabled = name.isNotBlank(), back = back) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("Choose a name", Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold)
            Text("A nickname is fine. Others can see your name, device ID and who you message.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        OutlinedTextField(name, change, Modifier.fillMaxWidth(), label = { Text("Your name") }, singleLine = true,
            shape = RoundedCornerShape(16.dp), keyboardOptions = KeyboardOptions(KeyboardCapitalization.Words, imeAction = ImeAction.Done),
            keyboardActions = KeyboardActions { start() })
        if (Build.VERSION.SDK_INT >= 31) {
            Detail(Icons.Rounded.Bluetooth, "Allow nearby devices", "Use Bluetooth to find people, send messages and relay them for others.")
        } else {
            Detail(Icons.Rounded.Bluetooth, "Allow location for Bluetooth", "This version of Android needs location access to find nearby phones. It doesn’t share your position.")
        }
        Detail(Icons.Rounded.Forum, "Pick a chat", "Tap a name for a private chat. Everyone nearby is a public room.")
        Detail(Icons.Rounded.NotificationsNone, "Notifications are optional", "Get an alert when a message arrives.")
        Agreement()
    }
}

@Composable
private fun Detail(icon: ImageVector, title: String, body: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        Icon(icon, null, Modifier.size(26.dp), MaterialTheme.colorScheme.primary)
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(body, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
