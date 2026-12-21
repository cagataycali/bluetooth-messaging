package technology.tiny.mesh

import android.Manifest
import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import technology.tiny.bluetoothmessaging.BleTransport

open class MainActivity : ComponentActivity() {
    private val model get() = (application as MeshApplication).model

    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        enableEdgeToEdge()
        if (saved == null) follow(intent)
        setContent {
            CompositionLocalProvider(LocalModel provides model) {
                val dark = meshDark
                SideEffect { window.meshBars(dark) }
                MeshTheme { App() }
            }
        }
    }
    override fun onNewIntent(i: Intent) { super.onNewIntent(i); follow(i) }
    /** A notification was touched. */
    private fun follow(i: Intent) {
        val to = i.getStringExtra(CHAT) ?: return
        if (to == EMERGENCY) {
            model.go(if (model.emergency.state.mine != null) Screen.Emergency else Screen.Incoming())
        } else if (model.conversation(to) != null) model.openChat(to)
    }

    override fun onStart() {
        super.onStart()
        model.active = true
        if (bluetoothAllowed || model.mesh == null) model.start()
    }
    override fun onStop() { super.onStop(); model.active = false }

    companion object { const val CHAT = "chat"; const val EMERGENCY = "emergency" }
}

@Composable
internal fun App() {
    val model = LocalModel.current
    val connect = rememberConnect {}
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        when {
            model.startupError != null -> Box(Modifier.fillMaxSize().padding(32.dp), Alignment.Center) { Text("Mesh can't start. ${model.startupError}") }
            model.name.isEmpty() -> Setup(connect)
            else -> Screens()
        }
        model.alert?.let { text ->
            AlertDialog(onDismissRequest = { model.alert = null }, title = { Text("Not sent") }, text = { Text(text) },
                confirmButton = { TextButton({ model.alert = null }) { Text("OK") } })
        }
    }
}

@Composable
private fun Screens() {
    val model = LocalModel.current
    val saved = rememberSaveableStateHolder()
    BackHandler(model.stack.size > 1) { model.back() }
    BlockQuestion()
    AnimatedContent(
        model.stack.size to model.stack.last(), label = "screen",
        transitionSpec = {
            val forward = targetState.first > initialState.first
            (slideInHorizontally { if (forward) it / 5 else -it / 5 } + fadeIn()) togetherWith (slideOutHorizontally { if (forward) -it / 5 else it / 5 } + fadeOut())
        },
    ) { (depth, screen) ->
        Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
            saved.SaveableStateProvider("$depth $screen") {
                when (screen) {
                    Screen.Chats -> ChatsScreen()
                    is Screen.Program -> ProgramScreen(screen.peer)
                    is Screen.Chat -> ChatScreen(screen.id)
                    is Screen.Verify -> VerifyScreen(screen.id)
                    is Screen.Find -> FindScreen(screen.selected, screen.place, screen.network)
                    is Screen.Talk -> TalkScreen(screen.id)
                    is Screen.PickPlace -> PickPlaceScreen(screen.conversation)
                    is Screen.ShowPlace -> PlaceScreen(screen.place)
                    Screen.Status -> StatusScreen()
                    Screen.Invite -> InviteScreen()
                    Screen.Guide -> Welcome(onContinue = model::back, replay = true)
                    Screen.Emergency -> EmergencyScreen()
                    is Screen.Incoming -> EmergencyScreen(screen)
                }
            }
        }
    }
}

/** Ask on the user's Start or Allow action. A refusal leaves the inbox
 * usable, with an explicit way to try again instead of a prompt on launch. */
@Composable
internal fun rememberConnect(denied: () -> Unit): () -> Unit {
    val model = LocalModel.current
    val context = LocalContext.current
    val notifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}
    fun connect() {
        model.start()
        if (Build.VERSION.SDK_INT >= 33 && !context.granted(Manifest.permission.POST_NOTIFICATIONS)) {
            notifications.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }
    val bluetooth = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        if (context.bluetoothAllowed) connect() else denied()
    }
    return {
        if (context.bluetoothAllowed) connect() else bluetooth.launch(BleTransport.permissions.toTypedArray())
    }
}

/** The mesh carries 32 bytes of a name. */
fun limited(name: String): String {
    var used = 0
    return buildString {
        var i = 0
        while (i < name.length && used < 32) {
            val code = name.codePointAt(i)
            i += Character.charCount(code)
            if (code == '\n'.code || code == '\r'.code) continue
            used += when {
                code < 0x80 -> 1
                code < 0x800 -> 2
                code < 0x10000 -> 3
                else -> 4
            }
            if (used <= 32) appendCodePoint(code)
        }
    }
}
