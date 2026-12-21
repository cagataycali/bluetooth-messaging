package technology.tiny.mesh

import android.app.Application
import android.location.Location
import android.os.SystemClock
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.junit.Assume.assumeTrue
import org.junit.Test
import technology.tiny.bluetoothmessaging.Identity
import technology.tiny.bluetoothmessaging.LoopbackTransport
import technology.tiny.bluetoothmessaging.MessageKind
import technology.tiny.bluetoothmessaging.MeshException
import technology.tiny.bluetoothmessaging.Messenger
import technology.tiny.bluetoothmessaging.MessengerOptions
import technology.tiny.bluetoothmessaging.Place
import technology.tiny.bluetoothmessaging.Position
import java.io.File
import java.util.Calendar

/**
 * Pictures for the website: a neighbourhood on the evening of a power cut. Twelve pretended people in this process, dark, 1080
 * pixels wide, under cache/story-<time>. The iPhone app tells the same story. `photo` is a picture that Ben sends:
 *
 *     adb shell am instrument -w -e photo /data/local/tmp/photo.jpg -e class technology.tiny.mesh.StoryTest \\
 *         technology.tiny.mesh.test/androidx.test.runner.AndroidJUnitRunner
 */
class StoryTest : DisplayTest(width = 1080 / 2.625f, height = 2340 / 2.625f, scale = 2.625f) {
    private val others = HashMap<String, Messenger>()
    private val transports = HashMap<String, LoopbackTransport>()
    private val scope = CoroutineScope(Dispatchers.Default)
    private val school = Position.Fix(41.01106, 28.98219, 8.0)

    override fun people(): AppModel {
        val app = context.applicationContext as Application
        val me = LoopbackTransport()
        val model = AppModel(app, me)
        model.rename("Ada")
        model.start()
        model.finder.me = Location("story").apply { latitude = 41.0082; longitude = 28.9784; accuracy = 6f; time = System.currentTimeMillis(); elapsedRealtimeNanos = SystemClock.elapsedRealtimeNanos() }
        transports["Ada"] = me
        val links = listOf(
            "Ada" to "Ben", "Ada" to "Grace", "Ada" to "Nora", "Ada" to "Omar", "Ben" to "Emma", "Ben" to "Hugo", "Grace" to "Ines", "Grace" to "Jonas",
            "Nora" to "Kim", "Nora" to "Lena", "Omar" to "Milo", "Hugo" to "Rosa",
        )
        for (name in links.flatMap { listOf(it.first, it.second) }.toSet() - "Ada") {
            val t = LoopbackTransport()
            transports[name] = t
            others[name] = Messenger(identity(others.size), name, t, MessengerOptions(announceIntervalMs = 5000, downloads = File(app.cacheDir, "demo"))).also { it.start() }
        }
        for ((a, b) in links) LoopbackTransport.connect(transports.getValue(a), transports.getValue(b))
        val places = mapOf("Ben" to school, "Omar" to Position.Fix(41.0097, 28.9771, 9.0), "Nora" to Position.Fix(41.0049, 28.9752, 12.0))
        for ((name, fix) in places) scope.launch {
            val m = others.getValue(name)
            while (true) {
                for (p in m.peers) if (p.name == "Ada") try { m.send(Position(fix, -62), p.id) } catch (_: MeshException) {}
                delay(1000)
            }
        }
        return model
    }

    /** A new identity whose colour in the app is far from that of its neighbours: the first four digits of the ID choose it. */
    private fun identity(n: Int): Identity {
        val wanted = (n * 5 % 12 + .5f) / 12
        while (true) Identity.random().let { if (kotlin.math.abs(it.id.hex.take(4).toInt(16) / 65536f - wanted) < .02f) return it }
    }

    @Composable
    override fun frame(app: @Composable () -> Unit) = Column(Modifier.background(MaterialTheme.colorScheme.surface)) {
        Box(Modifier.fillMaxWidth().height(40.dp).padding(horizontal = 24.dp), Alignment.CenterStart) { Text("9:41", color = MaterialTheme.colorScheme.onSurface, fontWeight = FontWeight.Medium) }
        app()
    }

    @Test fun powerCut() {
        val photo = arguments.getString("photo")
        assumeTrue("not asked for", photo != null)
        val folder = File(context.cacheDir, "story-${System.currentTimeMillis()}").apply { mkdirs() }
        onDisplay {
            main { dark = true }
            try { tell(File(photo!!), folder) } finally { scope.cancel(); others.values.forEach { it.close() } }
        }
    }

    private fun tell(photo: File, folder: File) {
        until("the short ways") { model.peers.size == 12 && model.peers.values.all { it.hops == when (it.name) { "Ben", "Grace", "Nora", "Omar" -> 0; "Rosa" -> 2; else -> 1 } } }
        // Only now, because the mesh keeps a way that works, also when there is a shorter one.
        for ((a, b) in listOf("Emma" to "Ines", "Ben" to "Omar", "Lena" to "Jonas")) LoopbackTransport.connect(transports.getValue(a), transports.getValue(b))
        val id = main { model.peers.values.associate { it.name to it.id.hex } }
        val me = main { model.id!! }
        val ben = id.getValue("Ben")
        fun said(chat: String, n: Int) = until("message $n") { model.conversation(chat)?.messages?.size == n && model.conversation(chat)!!.messages.last().state.let { it == ChatMessage.State.RECEIVED || it == ChatMessage.State.DELIVERED } }
        main { model.open(model.peers.values.first { it.name == "Ben" }) }
        others.getValue("Ben").send("Are you all right?", me); said(ben, 1)
        main { model.send("Yes. Power is out here too.", ben) }; said(ben, 2)
        others.getValue("Ben").send("We have water at the school", me); said(ben, 3)
        others.getValue("Ben").send(photo, me, MessageKind.IMAGE, "image/jpeg", "photo.jpg"); said(ben, 4)
        others.getValue("Ben").send(Place(school.latitude, school.longitude, 8.0, "School gate").uri, me); said(ben, 5)
        main { model.send("On my way", ben) }; said(ben, 6)
        others.getValue("Nora").send("Can you bring batteries?", me); said(id.getValue("Nora"), 1)
        for ((n, who) in listOf("Jonas" to "Does anybody have a camping stove?", "Grace" to "The pharmacy on the corner is open").withIndex()) {
            others.getValue(who.first).publish(who.second.encodeToByteArray(), AppModel.PUBLIC_TOPIC)
            until("${who.first} to everybody") { model.conversation(Conversation.PUBLIC)!!.messages.size == n + 1 }
        }
        evening()
        show(Screen.Chat(ben)); Thread.sleep(3000); draw(File(folder, "chat.png"))
        show(Screen.Chats); draw(File(folder, "chats.png"))
        show(Screen.Find(model.peers.keys.first { it.hex == ben }))
        Thread.sleep(1000) // the screen switches the compass on, and only then can we take its place
        until("places") { model.finder.theirs.values.count { it.fix != null } == 3 }
        main { model.finder.watch(false); model.finder.heading = 38f } // Ben is almost straight ahead
        draw(File(folder, "compass.png"))
        press("Network"); Thread.sleep(7000) // everybody has announced the new neighbours
        draw(File(folder, "network.png"))
        show(Screen.Talk(ben))
        main { model.talk.speakers[ben] = Talk.Speaker(model.peers.keys.first { it.hex == ben }, "Ben") } // without any sound
        draw(File(folder, "talk.png"))
    }

    /** The messages came in the last minutes before 9:41 in the evening. */
    private fun evening() = main {
        val now = Calendar.getInstance().apply { set(Calendar.HOUR_OF_DAY, 21); set(Calendar.MINUTE, 41); set(Calendar.SECOND, 0) }.timeInMillis
        val list = model.conversations
        for (i in list.indices) {
            val all = list[i].messages
            val last = when (list[i].name) { "Ben" -> 3; "Nora" -> 8; else -> 1 } // minutes ago
            list[i] = list[i].copy(messages = all.mapIndexed { k, m -> m.copy(date = now - (last + all.size - 1 - k) * 60_000L) })
        }
    }
}
