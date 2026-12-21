package technology.tiny.mesh

import android.Manifest
import android.os.SystemClock
import androidx.compose.animation.core.*
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.PhotoCamera
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import kotlinx.coroutines.delay
import technology.tiny.bluetoothmessaging.PeerId
import kotlin.math.*

@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun ProgramVoiceScreen(peer: PeerId, info: ProgramInfo, photo: ByteArray?, camera: () -> Unit,
                                             clearPhoto: () -> Unit, done: () -> Unit) {
    val model = LocalModel.current
    val call = model.programs.exchanges[peer]
    val talk = model.talk
    val view = LocalView.current
    val id = peer.hex
    val sending = talk.talkingTo == id
    val context = LocalContext.current
    var microphone by remember { mutableStateOf(context.granted(Manifest.permission.RECORD_AUDIO)) }
    LifecycleEventEffect(Lifecycle.Event.ON_PAUSE) { if (talk.talkingTo == id) talk.stop() }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { microphone = context.granted(Manifest.permission.RECORD_AUDIO) }
    val ask = rememberPermission(Manifest.permission.RECORD_AUDIO, "Allow the microphone for Mesh in Settings to talk.")
    val requestMicrophone: () -> Unit = { ask { microphone = true } }
    DisposableEffect(id, info.liveVoice) {
        talk.open(id, program = true, captions = info.liveVoice)
        val wasOn = view.keepScreenOn
        view.keepScreenOn = true
        onDispose { view.keepScreenOn = wasOn; talk.close(id) }
    }
    LaunchedEffect(call?.stage) { if (call?.stage == Stage.FAILED && sending) talk.stop() }
    Scaffold(topBar = {
        CenterAlignedTopAppBar(title = { Text("Voice", style = MaterialTheme.typography.titleMedium) },
            actions = { TextButton(done, enabled = !sending) { Text("Done") } })
    }) { padding ->
        BoxWithConstraints(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.Center) {
            val compact = maxHeight < 600.dp || LocalDensity.current.fontScale > 1.35f
            val split = maxWidth >= 600.dp && (maxHeight < 500.dp || maxWidth >= 850.dp)

            @Composable fun transcript(modifier: Modifier) {
                if (call?.voice == true) {
                    ProgramFeed(call, modifier) { ProgramTurn(call, info.name) }
                } else {
                    Column(modifier.widthIn(max = 410.dp).fillMaxWidth().verticalScroll(rememberScrollState()).padding(if (compact) 12.dp else 24.dp),
                        verticalArrangement = Arrangement.spacedBy(14.dp, Alignment.CenterVertically), horizontalAlignment = Alignment.CenterHorizontally) {
                        if (!compact) ProgramMark(70.dp)
                        Text(info.name, style = if (compact) MaterialTheme.typography.titleLarge else MaterialTheme.typography.headlineMedium,
                            fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
                        Text(if (microphone) "Hold to speak for up to 30 seconds. Release to hear the reply."
                            else "Enable your microphone, then hold to speak. Turning it on here sends nothing.",
                            textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            @Composable fun controls(modifier: Modifier) {
                VoiceControls(peer, info, photo, camera, clearPhoto, microphone, requestMicrophone, compact, modifier)
            }
            if (split) {
                Row(Modifier.widthIn(max = 1120.dp).fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                    transcript(Modifier.weight(1f).fillMaxHeight())
                    VerticalDivider(Modifier.padding(vertical = 18.dp))
                    controls(Modifier.weight(1f))
                }
            } else Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
                transcript(Modifier.weight(1f))
                // Leave a readable part of the transcript even at the largest text sizes.
                controls(Modifier.heightIn(max = this@BoxWithConstraints.maxHeight * .70f))
            }
        }
    }
}

@Composable private fun VoiceControls(peer: PeerId, info: ProgramInfo, photo: ByteArray?, camera: () -> Unit,
                                      clearPhoto: () -> Unit, microphone: Boolean, requestMicrophone: () -> Unit,
                                      compact: Boolean, modifier: Modifier) {
    val model = LocalModel.current
    val talk = model.talk
    val call = model.programs.exchanges[peer]
    val sending = talk.talkingTo == peer.hex
    val speaking = peer.hex in talk.speakers
    val enabled = peer in model.peers && !speaking && call?.active != true
    Column(modifier.widthIn(max = 520.dp).verticalScroll(rememberScrollState())
        .padding(horizontal = if (compact) 12.dp else 20.dp, vertical = if (compact) 8.dp else 16.dp),
        verticalArrangement = Arrangement.spacedBy(if (compact) 6.dp else 14.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        VoiceWave(talk.level, sending, talk.onAir || speaking, compact)
        Row(Modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
            horizontalArrangement = Arrangement.spacedBy(9.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically) {
            Text(when {
                sending -> if (talk.onAir) "Listening" else "Starting microphone…"
                speaking -> "Speaking"
                call?.sendingPhoto == true -> "Sending photo…"
                call?.active == true -> if (call.stage == Stage.STREAMING) "Answering…" else "Waiting for a reply…"
                peer !in model.peers -> "Out of reach"
                !microphone -> "Microphone is off"
                else -> "Ready to talk"
            }, Modifier.weight(1f, fill = false), style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
            if (sending) {
                var seconds by remember { mutableIntStateOf(30) }
                LaunchedEffect(Unit) {
                    val end = SystemClock.elapsedRealtime() + 30000
                    while (seconds > 0) {
                        delay(1000)
                        seconds = ((end - SystemClock.elapsedRealtime() + 999) / 1000).toInt().coerceAtLeast(0)
                    }
                }
                Text(seconds.toString() + "s", style = MaterialTheme.typography.bodySmall)
            }
        }
        Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
            if (photo != null) ProgramAttachment(photo) {
                // The thumbnail stays visible through microphone and connection setup.
                if (talk.talkingTo == peer.hex) talk.stop()
                clearPhoto()
            }
            else if (info.photos && info.liveVoice) {
                FilledTonalIconButton(camera, Modifier.size(62.dp), enabled = enabled && !sending) {
                    Icon(Icons.Rounded.PhotoCamera, "Camera")
                }
            }
            if (!microphone) {
                // Requesting permission never begins recording or sends a waiting attachment.
                Button(requestMicrophone, Modifier.weight(1f).heightIn(min = 62.dp), enabled = enabled, contentPadding = PaddingValues(10.dp)) {
                    Text("Enable microphone", style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
                }
            } else ProgramMicrophone(peer, info, enabled, sending, photo, clearPhoto, requestMicrophone, Modifier.weight(1f))
        }
        Text(if (info.photos && info.liveVoice)
            "Voice and photos go to OpenAI. Bluetooth encryption ends at the program."
        else "Voice goes to OpenAI. Bluetooth encryption ends at the program.",
            textAlign = TextAlign.Center, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable private fun ProgramMicrophone(peer: PeerId, info: ProgramInfo, enabled: Boolean, sending: Boolean, photo: ByteArray?,
                                         clearPhoto: () -> Unit, requestMicrophone: () -> Unit, modifier: Modifier) {
    val id = peer.hex
    val context = LocalContext.current
    val talk = LocalModel.current.talk
    val haptic = LocalHapticFeedback.current
    val start by rememberUpdatedState {
        if (enabled) {
            if (context.granted(Manifest.permission.RECORD_AUDIO)) {
                Player.stop()
                if (talk.startProgram(peer, info, photo, photoSent = clearPhoto)) {
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                }
            } else requestMicrophone()
        }
    }
    val colors = MaterialTheme.colorScheme
    val fill = when { sending -> colors.error; enabled -> colors.primary; else -> colors.surfaceContainerHighest }
    val ink = when { sending -> colors.onError; enabled -> colors.onPrimary; else -> colors.onSurfaceVariant }
    Row(modifier.heightIn(min = 62.dp).clip(CircleShape).background(fill)
        .pointerInput(id, info.session) {
            awaitEachGesture {
                val down = awaitFirstDown()
                down.consume()
                start()
                try {
                    do { val event = awaitPointerEvent(); event.changes.forEach { it.consume() } }
                    while (event.changes.any { it.id == down.id && it.pressed })
                } finally { if (talk.talkingTo == id) talk.stop() }
            }
        }
        .clearAndSetSemantics {
            role = Role.Button
            contentDescription = if (sending) "Stop talking" else "Hold to talk"
            if (!enabled && !sending) disabled()
            else onClick(label = if (sending) "Stop speaking" else "Start speaking") {
                // Two quick accessibility actions may arrive before recomposition.
                if (talk.talkingTo == id) talk.stop() else if (!sending) start()
                true
            }
        }.padding(8.dp), Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), Alignment.CenterVertically) {
        Icon(if (sending) Icons.Rounded.GraphicEq else Icons.Rounded.Mic, null, tint = ink)
        Text(if (sending) "Release to finish" else "Hold to talk", color = ink, style = MaterialTheme.typography.titleMedium,
            fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
    }
}

@Composable private fun VoiceWave(level: Float, input: Boolean, active: Boolean, compact: Boolean) {
    val phase = if (active) rememberInfiniteTransition(label = "Voice").animateFloat(
        0f, (Math.PI * 2).toFloat(), animationSpec = infiniteRepeatable(tween(900, easing = LinearEasing)), label = "Level")
    else null
    val color = if (input) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary
    Canvas(Modifier.fillMaxWidth().height(if (compact) 28.dp else 78.dp)) {
        val step = size.width / 39
        val t = phase?.value ?: 0f
        for (i in 0 until 39) {
            val x = i + .5f
            val envelope = sin(PI.toFloat() * x / 39)
            val wave = abs(sin(x * .61f + t) * cos(x * .14f - t * .5f))
            val energy = if (active) .12f + level * .88f else .52f
            val height = 5.dp.toPx() + (size.height - 5.dp.toPx()) * envelope * (.2f + .8f * wave) * energy
            drawLine(color.copy(alpha = .25f + .75f * envelope), Offset(step * x, (size.height - height) / 2),
                Offset(step * x, (size.height + height) / 2), step * .52f, StrokeCap.Round)
        }
    }
}
