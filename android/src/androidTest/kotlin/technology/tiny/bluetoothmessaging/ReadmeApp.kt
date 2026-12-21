package technology.tiny.bluetoothmessaging

import android.app.Activity
import android.app.Application
import android.os.Bundle
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch

// The small app in README.md. It is compiled with the tests on a phone, so that it stays correct.

class ChatApp : Application() {
    val mesh by lazy { Messenger(Identity.keystore(this), "Ada", BleTransport(this)) }
    val lines = MutableStateFlow("")

    override fun onCreate() {
        super.onCreate()
        mesh.subscribe("chat/public")
        MainScope().launch {
            mesh.events.collect { event ->
                when (event) {
                    is MeshEvent.PeerUp -> lines.value += "${event.peer.name} is in range\n"
                    is MeshEvent.Published -> lines.value += "${event.name}: ${event.data.decodeToString()}\n"
                    else -> {}
                }
            }
        }
    }
}

class ChatActivity : Activity() {
    private val app get() = application as ChatApp
    private val scope = MainScope()

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val lines = TextView(this)
        val hello = Button(this)
        hello.text = "Say hello"
        hello.setOnClickListener { app.mesh.publish("Hello".encodeToByteArray(), "chat/public") }
        setContentView(LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; fitsSystemWindows = true; addView(hello); addView(lines) })
        scope.launch { app.lines.collect { lines.text = it } }
        requestPermissions(BleTransport.permissions.toTypedArray(), 1)
    }
    override fun onRequestPermissionsResult(request: Int, permissions: Array<out String>, results: IntArray) = app.mesh.start()
    override fun onDestroy() { super.onDestroy(); scope.cancel() }
}
