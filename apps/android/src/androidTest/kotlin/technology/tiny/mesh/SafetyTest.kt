package technology.tiny.mesh

import android.app.Application
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import technology.tiny.bluetoothmessaging.MeshEvent

/** Blocked people stay silent. Uses the pretended people of the demo. */
class SafetyTest {
    @Test fun blocked() {
        val i = InstrumentationRegistry.getInstrumentation()
        lateinit var model: AppModel
        i.runOnMainSync { model = demoModel(i.targetContext.applicationContext as Application) }
        val end = System.currentTimeMillis() + 15_000
        while (model.peers.isEmpty() && System.currentTimeMillis() < end) Thread.sleep(100)
        i.runOnMainSync {
            val p = model.peers.values.first()
            val say = MeshEvent.Published(p.id, p.name, AppModel.PUBLIC_TOPIC, "Rude words".encodeToByteArray(), encrypted = false, urgent = false)
            fun rude() = model.conversation(Conversation.PUBLIC)!!.messages.count { it.text == "Rude words" }
            model.handle(say)
            assertEquals(1, rude())
            model.open(p)
            model.block(p.id, p.name)
            assertEquals(0, rude()); assertFalse(p.id in model.peers); assertNull(model.conversation(p.id.hex)); assertEquals(listOf(Screen.Chats), model.stack.toList())
            model.handle(say); model.handle(MeshEvent.PeerUpdated(p))
            assertEquals(0, rude()); assertFalse(p.id in model.peers)
            assertEquals("stays blocked after a restart", p.name, AppModel(i.targetContext, technology.tiny.bluetoothmessaging.LoopbackTransport()).blocked[p.id.hex])
            model.unblock(p.id.hex)
            assertTrue(p.id in model.peers)
            model.handle(say)
            assertEquals(1, rude())
            model.stop()
        }
    }
}
