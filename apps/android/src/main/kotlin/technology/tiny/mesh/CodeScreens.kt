package technology.tiny.mesh

import android.Manifest
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.os.PowerManager
import android.view.ViewGroup
import androidx.annotation.OptIn
import androidx.camera.core.CameraSelector
import androidx.camera.core.ExperimentalGetImage
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Forum
import androidx.compose.material.icons.rounded.QrCode
import androidx.compose.material.icons.rounded.QrCodeScanner
import androidx.compose.material.icons.rounded.Verified
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.NotFoundException
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeWriter
import java.util.concurrent.Executors
import kotlinx.coroutines.delay
import technology.tiny.bluetoothmessaging.BluetoothState
import technology.tiny.bluetoothmessaging.Messenger
import technology.tiny.bluetoothmessaging.PeerId

/** Always dark on white, also in dark mode: many scanners need it. */
@Composable
fun QrCode(text: String, size: Dp, label: String = "Verification code") {
    val image = remember(text) {
        val m = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0)
        Bitmap.createBitmap(IntArray(m.width * m.height) { if (m[it % m.width, it / m.width]) 0xFF000000.toInt() else 0xFFFFFFFF.toInt() },
            m.width, m.height, Bitmap.Config.ARGB_8888).asImageBitmap()
    }
    Image(image, label, Modifier.background(Color.White, RoundedCornerShape(16.dp)).padding(8.dp).size(size), filterQuality = FilterQuality.None)
}

/** The app download, separate from the device verification code. */
@Composable
fun InviteScreen() {
    val context = LocalContext.current
    val colors = MaterialTheme.colorScheme
    Page("Invite a friend") { pad ->
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(pad).padding(24.dp),
            Arrangement.spacedBy(16.dp), Alignment.CenterHorizontally) {
            Text("Get Mesh on another phone", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
            Text("Ask a friend to scan this code with their camera. They’ll need internet for the download.",
                color = colors.onSurfaceVariant, textAlign = TextAlign.Center)
            QrCode(Safety.DOWNLOAD, 220.dp, "Mesh download link")
            Button({
                val share = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, Safety.DOWNLOAD)
                context.startActivity(Intent.createChooser(share, "Share download link"))
            }) { Text("Share download link") }
            HorizontalDivider()
            Text("Both have Mesh?", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            Text("Leave Bluetooth on and open Mesh on both phones. Tap your friend’s name in Chats to send a private message. No pairing or internet needed.",
                color = colors.onSurfaceVariant, textAlign = TextAlign.Center)
        }
    }
}

@Composable
fun StatusScreen() {
    val model = LocalModel.current
    val focus = LocalFocusManager.current
    var name by rememberSaveable { mutableStateOf(model.name) }
    var stats by remember { mutableStateOf<Messenger.Stats?>(null) }
    val context = LocalContext.current
    var limit by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { while (true) { stats = model.mesh?.stats; limit = limit(context, model); delay(1000) } }
    DisposableEffect(Unit) { onDispose { model.rename(name) } }
    Page("You and the mesh") { pad ->
        Column(Modifier.fillMaxSize().wrapContentWidth().widthIn(max = 600.dp).fillMaxWidth()
            .verticalScroll(rememberScrollState()).padding(pad).padding(24.dp, 8.dp),
            Arrangement.spacedBy(12.dp), Alignment.CenterHorizontally) {
            OutlinedTextField(name, { name = limited(it) }, Modifier.fillMaxWidth(), label = { Text("Your name") }, singleLine = true,
                supportingText = { Text("Others can see your name, device ID and who you message.") }, keyboardOptions = KeyboardOptions(KeyboardCapitalization.Words, imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions { model.rename(name); focus.clearFocus() })
            AppearancePicker(model.appearance) { focus.clearFocus(); model.chooseAppearance(it) }
            Column(Modifier.fillMaxWidth()) {
                TextButton({ model.go(Screen.Invite) }) {
                    Icon(Icons.Rounded.QrCode, null, Modifier.padding(end = 10.dp))
                    Text("Invite a friend")
                }
                TextButton({ model.go(Screen.Guide) }) {
                    Icon(Icons.Rounded.Forum, null, Modifier.padding(end = 10.dp))
                    Text("How Bluetooth messaging works")
                }
            }
            HorizontalDivider()
            model.id?.let { id ->
                Text("Your code", Modifier.fillMaxWidth(), style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
                QrCode("btm:" + id.hex, 220.dp)
                Digits(id)
                Caption("Others scan this to confirm that they are really talking to you.")
            }
            Text("Mesh", Modifier.fillMaxWidth().padding(top = 12.dp), style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
            limit?.let { Text(it, Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite }, color = Warning, style = MaterialTheme.typography.bodyMedium) }
            model.otherVersion()?.let { Text(if (it.newer) "A phone nearby has a newer Mesh. Update this one to reach it." else "A phone nearby needs an update of Mesh.",
                Modifier.fillMaxWidth(), color = Warning, style = MaterialTheme.typography.bodyMedium) }
            stats?.let { s ->
                Value("Bluetooth connections", s.links)
                Value("People in range", model.peers.size)
                Value("Packets received", s.received)
                Value("Packets passed on for others", s.forwarded)
            }
            HelpAndRules()
        }
    }
}
/** What keeps others from reaching us at the moment, the most important first. */
private fun limit(context: Context, model: AppModel): String? = when {
    !model.running -> "The mesh is turned off."
    model.bluetooth == BluetoothState.OFF -> "Bluetooth is off."
    model.bluetooth == BluetoothState.UNAUTHORIZED -> "Mesh may not use Bluetooth. Allow nearby devices in Settings."
    context.getSystemService(ActivityManager::class.java).isBackgroundRestricted -> "Android stops Mesh in the background. Allow background use in Settings to stay reachable."
    context.getSystemService(PowerManager::class.java).isPowerSaveMode -> "Battery saver is on. Android may limit Mesh while the screen is off."
    !NotificationManagerCompat.from(context).areNotificationsEnabled() -> "Notifications are off, so you may miss messages and calls for help."
    else -> null
}
@Composable private fun Value(label: String, v: Number) = Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), Arrangement.spacedBy(16.dp)) {
    Text(label, Modifier.weight(1f))
    Text("$v", softWrap = false, color = MaterialTheme.colorScheme.onSurfaceVariant)
}
@Composable private fun Caption(text: String) =
    Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
/** Four groups of four digits per row, matching the other device's verification screen. */
internal val PeerId.comparisonCode: String get() = grouped.chunked(20).joinToString("\n") { it.trim() }

@Composable private fun Digits(id: PeerId) = SelectionContainer {
    Limited(1.3f) { Text(id.comparisonCode, fontFamily = FontFamily.Monospace, textAlign = TextAlign.Center) }
}

@Composable
fun VerifyScreen(id: String) {
    val model = LocalModel.current
    val chat = model.conversation(id) ?: return
    var scanning by remember { mutableStateOf(false) }
    var mismatch by remember { mutableStateOf(false) }
    val camera = rememberPermission(Manifest.permission.CAMERA, "Allow the camera for Mesh in Settings to scan a code. You can also compare the digits by reading them aloud.")
    Page("Verify") { pad ->
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(pad).padding(24.dp), Arrangement.spacedBy(20.dp), Alignment.CenterHorizontally) {
            if (chat.verified) Row(Modifier, Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                Icon(Icons.Rounded.Verified, null, tint = MaterialTheme.colorScheme.primary)
                Text("You verified ${chat.name}", style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.primary)
            } else Text("Anyone can call themselves ${chat.name}. Scan the code on their phone to be sure it's them.", textAlign = TextAlign.Center)
            model.id?.let { QrCode("btm:" + it.hex, 220.dp); Caption("Your code, for ${chat.name} to scan") }
            if (!chat.verified) Button({ camera { scanning = true } }, Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                Icon(Icons.Rounded.QrCodeScanner, null, Modifier.padding(end = 8.dp))
                Text("Scan ${chat.name}'s code")
            }
            chat.peer?.let { Caption("${chat.name}'s digits"); Digits(it) }
        }
    }
    if (scanning) Scanner({ scanning = false }) { scanning = false; mismatch = !model.verify(it, id) }
    if (mismatch) AlertDialog({ mismatch = false }, { TextButton({ mismatch = false }) { Text("OK") } }, title = { Text("That code belongs to someone else") },
        text = { Text("This chat is not with the person whose code you scanned. Don't share anything private here.") })
}

/** The camera, until it sees a QR code of this app. */
@OptIn(ExperimentalGetImage::class)
@Composable
private fun Scanner(close: () -> Unit, found: (String) -> Unit) = MediaDialog(close) {
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    val worker = remember { Executors.newSingleThreadExecutor() }
    val view = remember { PreviewView(context).apply { layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT) } }
    DisposableEffect(Unit) {
        val main = ContextCompat.getMainExecutor(context)
        val provider = ProcessCameraProvider.getInstance(context)
        var done = false
        val reader = MultiFormatReader().apply { setHints(mapOf(DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE))) }
        val analysis = ImageAnalysis.Builder().build()
        analysis.setAnalyzer(worker) { image ->
            val text = image.use {
                val y = it.planes[0]
                val b = ByteArray(y.buffer.remaining()).also(y.buffer::get)
                try {
                    reader.decodeWithState(BinaryBitmap(HybridBinarizer(PlanarYUVLuminanceSource(b, y.rowStride, it.height, 0, 0, it.width, it.height, false)))).text
                } catch (_: NotFoundException) { null } catch (_: IllegalArgumentException) { null }
            }
            if (text != null) main.execute { if (!done) { done = true; found(text) } }
        }
        val preview = Preview.Builder().build().apply { surfaceProvider = view.surfaceProvider }
        provider.addListener({ if (!done) runCatching { provider.get().bindToLifecycle(owner, CameraSelector.DEFAULT_BACK_CAMERA, preview, analysis) }.onFailure { close() } }, main)
        onDispose {
            done = true
            if (provider.isDone) provider.get().unbind(preview, analysis)
            worker.shutdown()
        }
    }
    AndroidView({ view }, Modifier.fillMaxSize())
    MediaButton(Icons.Rounded.Close, "Close", Modifier.align(Alignment.TopStart).padding(8.dp), close)
}
