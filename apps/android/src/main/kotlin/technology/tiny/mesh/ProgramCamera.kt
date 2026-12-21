package technology.tiny.mesh

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.camera.core.CameraSelector
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Cameraswitch
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.Observer
import androidx.lifecycle.compose.LocalLifecycleOwner
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import kotlin.math.max

// Compress preview pixels, without EXIF or camera roll access. Leave space for base64 and the question.
internal fun programJpeg(frame: Bitmap): ByteArray? {
    val out = ByteArrayOutputStream()
    val edge = max(frame.width, frame.height)
    for (target in listOf(448, 352, 256, 192, 144)) {
        val scale = minOf(1f, target.toFloat() / edge)
        val small = Bitmap.createScaledBitmap(frame, max(1, (frame.width * scale).toInt()), max(1, (frame.height * scale).toInt()), true)
        for (quality in listOf(78, 58, 38)) {
            out.reset()
            if (small.compress(Bitmap.CompressFormat.JPEG, quality, out) && out.size() <= PHOTO_LIMIT) return out.toByteArray()
        }
    }
    return null
}

@Composable internal fun ProgramAttachment(photo: ByteArray, remove: (() -> Unit)? = null) {
    val bitmap = remember(photo) { BitmapFactory.decodeByteArray(photo, 0, photo.size)?.asImageBitmap() } ?: return
    var reviewing by remember(photo) { mutableStateOf(false) }
    Box {
        Image(bitmap, "View photo", (if (remove == null) Modifier.size(112.dp, 144.dp) else Modifier.size(64.dp, 78.dp))
            .clip(RoundedCornerShape(14.dp)).clickable(role = Role.Button) { reviewing = true }, contentScale = ContentScale.Crop)
        if (remove != null) IconButton(remove, Modifier.align(Alignment.TopEnd).offset(8.dp, (-8).dp)) {
            Icon(Icons.Rounded.Close, "Remove photo", Modifier.background(Color.Black.copy(alpha = .72f), CircleShape).padding(4.dp).size(18.dp),
                tint = Color.White)
        }
    }
    if (reviewing) AlertDialog(onDismissRequest = { reviewing = false },
        text = {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Image(bitmap, "Full photo", Modifier.weight(1f, fill = false).fillMaxWidth().clip(RoundedCornerShape(18.dp)),
                    contentScale = ContentScale.Fit)
                if (remove != null) Text("This is the photo that will go with your next question.", textAlign = TextAlign.Center)
            }
        },
        confirmButton = { TextButton({ reviewing = false }) { Text("Close photo") } })
}

/** Local preview only. The parent can use the selected still for one Ask or one microphone press. */
@Composable internal fun ProgramCamera(close: () -> Unit, capture: (ByteArray) -> Unit) {
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    val scope = rememberCoroutineScope()
    var front by remember { mutableStateOf(false) }
    var ready by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf(false) }
    val preview = remember { PreviewView(context).apply { implementationMode = PreviewView.ImplementationMode.COMPATIBLE } }
    DisposableEffect(owner, front) {
        val provider = ProcessCameraProvider.getInstance(context)
        val show = Preview.Builder().build().apply { surfaceProvider = preview.surfaceProvider }
        var gone = false
        ready = false
        error = false
        val observer = Observer<PreviewView.StreamState> {
            ready = it == PreviewView.StreamState.STREAMING
            if (ready) error = false
        }
        preview.previewStreamState.observe(owner, observer)
        provider.addListener({
            if (!gone) runCatching {
                provider.get().bindToLifecycle(owner, if (front) CameraSelector.DEFAULT_FRONT_CAMERA else CameraSelector.DEFAULT_BACK_CAMERA, show)
            }.onFailure { error = true }
        }, ContextCompat.getMainExecutor(context))
        onDispose {
            gone = true
            preview.previewStreamState.removeObserver(observer)
            if (provider.isDone) runCatching { provider.get().unbind(show) }
        }
    }
    LaunchedEffect(front) { delay(5000); if (!ready) error = true }
    val colors = MaterialTheme.colorScheme
    @Composable fun shutter() {
        IconButton({
            val bitmap = preview.bitmap
            if (bitmap == null) error = true else {
                saving = true
                scope.launch {
                    val photo = withContext(Dispatchers.Default) { programJpeg(bitmap) }
                    saving = false
                    if (photo != null) capture(photo) else error = true
                }
            }
        }, Modifier.size(72.dp).border(3.dp, colors.onSurface, CircleShape).semantics { contentDescription = "Take photo" }, enabled = ready && !saving) {
            Box(Modifier.size(60.dp).background(if (ready) colors.primary else colors.outline, CircleShape))
        }
    }
    BoxWithConstraints(Modifier.fillMaxSize().background(colors.surface).safeDrawingPadding()) {
        val wide = maxWidth > maxHeight
        val compact = maxHeight < 480.dp || LocalDensity.current.fontScale > 1.5f
        val gap = if (compact) 8.dp else 16.dp
        Column(Modifier.fillMaxSize().padding(gap), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(gap)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                TextButton(close) { Text("Cancel") }
                Text("Preview", Modifier.weight(1f), color = colors.onSurface, textAlign = TextAlign.Center,
                    style = MaterialTheme.typography.titleMedium)
                IconButton({ front = !front }, enabled = !saving) { Icon(Icons.Rounded.Cameraswitch, "Switch camera") }
            }
            Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                AndroidView({ preview }, Modifier.aspectRatio(if (wide) 4f / 3 else 3f / 4)
                    .clip(RoundedCornerShape(22.dp)).background(Color.Black))
                if (error) Text("Camera unavailable. Switch cameras or close the preview and try again.",
                    Modifier.background(Color.Black.copy(alpha = .75f), RoundedCornerShape(16.dp))
                        .verticalScroll(rememberScrollState()).padding(12.dp), color = Color.White, textAlign = TextAlign.Center)
                else if (!ready || saving) CircularProgressIndicator(color = Color.White)
            }
            val caption = "One photo goes with your next question."
            if (compact) Row(Modifier.widthIn(max = 480.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
                Text(caption, Modifier.weight(1f), color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                shutter()
            } else {
                Text(caption, color = colors.onSurfaceVariant, textAlign = TextAlign.Center)
                shutter()
            }
        }
    }
}
