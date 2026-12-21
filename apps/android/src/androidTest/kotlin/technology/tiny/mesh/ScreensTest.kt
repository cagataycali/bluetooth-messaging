package technology.tiny.mesh

import android.app.Application
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.media.ImageReader
import android.os.SystemClock
import android.util.Log
import android.view.ContextThemeWrapper
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import androidx.activity.ComponentDialog
import androidx.activity.compose.LocalActivityResultRegistryOwner
import androidx.activity.result.ActivityResultRegistry
import androidx.activity.result.ActivityResultRegistryOwner
import androidx.activity.result.contract.ActivityResultContract
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.MotionDurationScale
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.node.RootForTest
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.createLifecycleAwareWindowRecomposer
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.core.app.ActivityOptionsCompat
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import technology.tiny.bluetoothmessaging.Codec
import technology.tiny.bluetoothmessaging.HelpAnswer
import technology.tiny.bluetoothmessaging.PeerId
import technology.tiny.bluetoothmessaging.Place
import technology.tiny.bluetoothmessaging.StreamPacket

/**
 * Goes through the app with the pretended people of the demo and draws every screen, light and dark, into
 * pictures under cache/screens-<time>. Everything stays inside the process; calls are practice.
 *
 * `-e font 2` draws all text twice as large, `-e width 320 -e height 568` pretends a small phone (in dp). For every
 * picture the log (tag ScreensTest) names what a person may stumble over: buttons without words for a screen reader,
 * buttons smaller than 48 dp, and text that is cut off.
 */
class ScreensTest : DisplayTest(displaySize("width", 411f), displaySize("height", 900f), scale = 2f, font = displaySize("font", 1f)) {
    override fun people() = demoModel(context.applicationContext as Application)

    @Test fun everyScreen() = onDisplay { walk() }

    /** The button that calls for help must not start by accident, and must not fail who holds it. */
    @Test fun holdToCall() = onDisplay { holding() }

    /** As with "Remove animations" in the settings, which ends every animation at once. */
    @Test fun holdToCallWithoutAnimations() = onDisplay(object : MotionDurationScale { override val scaleFactor = 0f }) { holding() }

    private fun walk() {
        until("everybody found") { model.peers.size == 7 && model.emergency.calls.isNotEmpty() }
        val ids = main { model.peers.values.associate { it.name to it.id.hex } }
        val ada = ids.getValue("Ada")
        main { model.open(model.peers.values.first { it.name == "Ada" }) }
        main { model.send("Hello Ada, are you at the station?", ada); model.send(Place(41.00824, 28.97836, 8.0, "Meeting point").uri, ada) }
        until("answers") { model.conversation(ada)!!.messages.count { !it.mine } >= 2 }
        picture("chat")
        talking(ada)
        main { model.open(model.peers.values.first { it.name == "Eda" }); model.send("Good morning", ids.getValue("Eda")) }
        until("Eda's answer") { model.conversation(ids.getValue("Eda"))!!.messages.size >= 2 }
        show(Screen.Chat(Conversation.PUBLIC))
        main { model.send("Is anybody at the north gate?", Conversation.PUBLIC) }
        until("passed on") { model.conversation(Conversation.PUBLIC)!!.messages.last().state == ChatMessage.State.PASSED }
        assertEquals("three direct neighbours", 3, main { model.conversation(Conversation.PUBLIC)!!.messages.last().passedTo })
        picture("public")
        show(Screen.Chats); picture("chats")
        show(Screen.Find(model.peers.keys.first { it.hex == ada })); picture("compass")
        show(Screen.Find(place = Place(41.0121, 28.9830, 12.0, "Meeting point"))); picture("compass-place")
        press("Network"); picture("network")
        show(Screen.Talk(ada)); picture("talk")
        show(Screen.Talk(Conversation.PUBLIC)); picture("talk-public")
        show(Screen.PickPlace(Conversation.PUBLIC)); Thread.sleep(3000); picture("pick-place")
        show(Screen.ShowPlace(Place(41.0121, 28.9830, 12.0, "Meeting point"))); Thread.sleep(3000); picture("place")
        show(Screen.Status); picture("status")
        show(Screen.Verify(ada)); picture("verify")
        emergency()
    }

    /** Nobody has opened the walkie-talkie, so the phone stays silent, but the chat says who is talking. */
    private fun talking(ada: String) {
        var speaking = true
        val from = PeerId.parse(ada)!!
        val voice = Thread {
            var seq = 0
            while (speaking) { model.talk.received(StreamPacket(Codec.OPUS, if (seq == 0) StreamPacket.START else 0, 7, seq++, ByteArray(40)), from, ada, "Ada"); Thread.sleep(60) }
            model.talk.received(StreamPacket(Codec.OPUS, StreamPacket.END, 7, seq, ByteArray(0)), from, ada, "Ada")
        }.apply { start() }
        until("Ada is talking") { model.talk.speakers[ada]?.name == "Ada" }
        picture("chat-talking")
        speaking = false
        voice.join()
        until("Ada has finished") { ada !in model.talk.speakers }
        assertEquals("one line about it", 1, main { model.conversation(ada)!!.messages.count { it.note } })
    }

    /** On its own and always as practice, so that a mistake here calls nobody. */
    private fun holding() {
        var calls = 0
        fun hold(ms: Long): Int {
            calls = 0
            val down = SystemClock.uptimeMillis()
            fun event(action: Int) = main { MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, 400f, 150f, 0).let { view.dispatchTouchEvent(it); it.recycle() } }
            event(MotionEvent.ACTION_DOWN); Thread.sleep(ms); event(MotionEvent.ACTION_UP); Thread.sleep(500)
            return calls
        }
        main { part = { HoldToCall(practice = true) { calls++ } } }
        Thread.sleep(500)
        assertEquals("a touch", 0, hold(100))
        assertEquals("2.5 seconds", 0, hold(2500))
        assertEquals("again, not added up", 0, hold(2500))
        assertEquals("3.5 seconds", 1, hold(3500))
        assertEquals("held on", 1, hold(7000))
        main { part = null }
    }

    private fun emergency() {
        val e = model.emergency
        show(Screen.Emergency); picture("emergency")
        assertTrue("Dilek only practises", main { e.calls.single().let { it.practice && it.name == "Dilek" } })
        main { e.answer(e.calls.single(), HelpAnswer.Kind.ON_THE_WAY, 5) }
        main { e.call(practice = true) }
        until("passed on") { e.state.mine?.passedTo == 3 }
        until("two answers") { e.answers.size == 2 }
        main { e.edit { it.copy(needs = setOf(technology.tiny.bluetoothmessaging.HelpCall.Need.TRAPPED), people = 2) }; e.sayIAmSafe(practice = true, withPlace = false) }
        until("sent again") { e.mySafe?.second?.passedTo == 3 }
        picture("my-call")
        main { e.end() }
        assertEquals(null, main { e.state.mine })
        // It is all in the file, so a call goes on after the app was ended.
        val again = main { Emergency(context, model, Notifier(context), model.files.emergency).state }
        assertEquals(main { e.state.counter }, again.counter)
        assertTrue(again.calls.values.any { it.name == "Dilek" })
        show(Screen.Chats); picture("chats-emergency")
    }
}

internal fun displaySize(name: String, usual: Float) = InstrumentationRegistry.getArguments().getString(name)?.toFloat() ?: usual
