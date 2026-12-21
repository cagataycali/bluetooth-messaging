package technology.tiny.mesh

import android.Manifest
import android.graphics.SurfaceTexture
import android.view.Surface
import android.view.TextureView
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Cameraswitch
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface as Panel
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import java.util.concurrent.Executors

@Composable
fun TalkScreen(id: String) {
    val model = LocalModel.current
    val talk = model.talk
    val chat = model.conversation(id) ?: return
    val view = LocalView.current
    DisposableEffect(id) {
        talk.open(id)
        view.keepScreenOn = true
        onDispose { view.keepScreenOn = false; talk.close(id) }
    }
    var live by rememberSaveable { mutableStateOf(false) }
    var draft by rememberSaveable { mutableStateOf("") }
    val camera = rememberPermission(Manifest.permission.CAMERA, "Allow the camera for Mesh in Settings to send live video.")
    val typed = talk.typed[id]
    Page(
        chat.name, if (chat.isPublic) "${model.peers.size} in range" else reach(chat.peer?.let { model.peers[it] }),
        bottom = {
            if (live && !chat.isPublic) Panel(color = MaterialTheme.colorScheme.surfaceContainerLow) {
                Row(Modifier.fillMaxWidth().navigationBarsPadding().imePadding().padding(8.dp), Arrangement.spacedBy(4.dp), Alignment.Bottom) {
                    TextField(draft, { draft = it; talk.type(it, id) }, Modifier.weight(1f), placeholder = { Text("They see this while you type") }, maxLines = 4,
                        shape = RoundedCornerShape(24.dp), keyboardOptions = KeyboardOptions(KeyboardCapitalization.Sentences), colors = plainField())
                    Round("Send", enabled = draft.isNotBlank()) { talk.stopTyping(); if (model.send(draft, id)) draft = "" }
                }
            }
        },
    ) { pad ->
        Column(Modifier.fillMaxSize().padding(pad).verticalScroll(rememberScrollState()).padding(24.dp, 8.dp), Arrangement.spacedBy(16.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) {
            if (!chat.isPublic) Pictures(talk.watching[id] == true, talk.camera)
            if (typed != null) Panel(shape = RoundedCornerShape(18.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh) {
                Text(typed.text + if (typed.live) " …" else "", Modifier.padding(16.dp, 10.dp), color = if (typed.live) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant)
            }
            TalkButton(id)
            Column(Modifier.fillMaxWidth()) {
                Option("Keep listening", if (chat.isPublic) "Plays what people say aloud, even when this screen is closed." else "Plays what ${chat.name} says aloud, even when this screen is closed.",
                    talk.listening[id] == true) { talk.listen(id, it) }
                if (!chat.isPublic) {
                    Option("Camera", "Adds small live video while you talk.", talk.camera) { on -> if (on) camera { talk.camera = true } else talk.camera = false }
                    Option("Live typing", "${chat.name} sees your words while you type them.", live) { live = it; if (!it) talk.stopTyping() else if (draft.isNotEmpty()) talk.type(draft, id) }
                }
            }
            Text(if (chat.isPublic) "Everyone in the mesh can hear what you say here. Live voice is not recorded or kept."
                else "Live voice is encrypted for ${chat.name}. It is not recorded or kept.",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun plainField() = androidx.compose.material3.TextFieldDefaults.colors(focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent,
    focusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHighest, unfocusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHighest)

@Composable
private fun Option(title: String, text: String, on: Boolean, change: (Boolean) -> Unit) =
    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).toggleable(on, role = Role.Switch, onValueChange = change).padding(vertical = 6.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title)
            Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Switch(on, null)
    }

/** Hold to talk, release to stop. Screen readers use it as a toggle. */
@Composable
private fun TalkButton(id: String) {
    val model = LocalModel.current
    val talk = model.talk
    val context = LocalContext.current
    val haptic = LocalHapticFeedback.current
    val microphone = rememberPermission(Manifest.permission.RECORD_AUDIO, "Allow the microphone for Mesh in Settings to talk.")
    val speaker = talk.speakers[id]
    val sending = talk.talkingTo == id
    val enabled = speaker == null || sending
    val words = if (sending) "You are talking" else if (speaker != null) "${speaker.name} is talking" else "Hold to talk"
    val size by animateFloatAsState(if (sending) 1.08f else 1f, label = "button")
    val start by rememberUpdatedState {
        // A dialog would swallow the release, so the first press only asks.
        if (context.granted(Manifest.permission.RECORD_AUDIO)) { haptic.performHapticFeedback(HapticFeedbackType.LongPress); Player.stop(); talk.start(id) } else microphone {}
    }
    val colors = MaterialTheme.colorScheme
    val fill = if (sending) colors.error else if (enabled) colors.primary else colors.surfaceContainerHighest
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(
            Modifier.size(200.dp).scale(size).clip(CircleShape).background(fill, CircleShape)
                .pointerInput(enabled, id) {
                    if (enabled) awaitEachGesture {
                        awaitFirstDown().consume()
                        start()
                        // Until the finger is up, wherever it moves meanwhile.
                        try { do { val e = awaitPointerEvent(); e.changes.forEach { it.consume() } } while (e.changes.any { it.pressed }) } finally { talk.stop() }
                    }
                }
                .semantics {
                    role = Role.Button
                    contentDescription = if (sending) "Stop talking" else if (enabled) "Talk" else words
                    if (!enabled) disabled()
                    onClick { if (talk.talkingTo != null) talk.stop() else if (enabled) start(); true }
                },
            Alignment.Center,
        ) {
            Icon(if (enabled) Icons.Rounded.Mic else Icons.AutoMirrored.Rounded.VolumeUp, null, Modifier.size(72.dp),
                if (sending) colors.onError else if (enabled) colors.onPrimary else colors.onSurfaceVariant)
        }
        Text(words, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
    }
}

/** Their video, if any, and what our camera sees. */
@Composable
private fun Pictures(theirs: Boolean, ours: Boolean) = Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp, Alignment.CenterHorizontally), Alignment.Bottom) {
    val talk = LocalModel.current.talk
    // Always there, because the first picture needs somewhere to go. One pixel wide until then.
    val shape = RoundedCornerShape(16.dp)
    AndroidView({ c ->
        TextureView(c).apply {
            isOpaque = false
            surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                override fun onSurfaceTextureAvailable(t: SurfaceTexture, w: Int, h: Int) { t.setDefaultBufferSize(Video.WIDTH, Video.HEIGHT); talk.surface = Surface(t) }
                override fun onSurfaceTextureSizeChanged(t: SurfaceTexture, w: Int, h: Int) {}
                override fun onSurfaceTextureDestroyed(t: SurfaceTexture): Boolean { talk.surface = null; return true }
                override fun onSurfaceTextureUpdated(t: SurfaceTexture) {}
            }
        }
    }, (if (theirs) Modifier.width(210.dp).aspectRatio(3f / 4).clip(shape) else Modifier.size(1.dp).alpha(0f)).semantics { if (theirs) contentDescription = "Live video" })
    if (ours) Camera(Modifier.width(if (theirs) 90.dp else 150.dp).aspectRatio(3f / 4).clip(shape))
}

@Composable
private fun Camera(modifier: Modifier) {
    val talk = LocalModel.current.talk
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    var front by rememberSaveable { mutableStateOf(true) }
    val preview = remember { PreviewView(context).apply { implementationMode = PreviewView.ImplementationMode.COMPATIBLE } }
    val worker = remember { Executors.newSingleThreadExecutor() }
    DisposableEffect(Unit) { onDispose { worker.shutdown() } }
    DisposableEffect(front) {
        val provider = ProcessCameraProvider.getInstance(context)
        val show = Preview.Builder().build().apply { surfaceProvider = preview.surfaceProvider }
        val small = ResolutionSelector.Builder().setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY)
            .setResolutionStrategy(ResolutionStrategy(android.util.Size(Video.HEIGHT, Video.WIDTH), ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER)).build()
        val pictures = ImageAnalysis.Builder().setResolutionSelector(small).setOutputImageRotationEnabled(true).build()
        pictures.setAnalyzer(worker) { it.use(talk::frame) }
        var gone = false
        provider.addListener({
            if (!gone) runCatching { provider.get().bindToLifecycle(owner, if (front) CameraSelector.DEFAULT_FRONT_CAMERA else CameraSelector.DEFAULT_BACK_CAMERA, show, pictures) }
                .onFailure { talk.camera = false }
        }, ContextCompat.getMainExecutor(context))
        onDispose { gone = true; if (provider.isDone) provider.get().unbind(show, pictures) }
    }
    Box(modifier) {
        AndroidView({ preview }, Modifier.fillMaxSize())
        MediaButton(Icons.Rounded.Cameraswitch, "Switch camera", Modifier.align(Alignment.BottomEnd)) { front = !front }
    }
}
