package technology.tiny.bluetoothmessaging

import kotlinx.coroutines.flow.filterIsInstance
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The example in README.md, so that it stays true. */
class ReadmeTest {
    fun device(name: String): Pair<Messenger, LoopbackTransport> {
        val transport = LoopbackTransport()
        val mesh = Messenger(Identity.random(), name, transport)
        mesh.start()
        return mesh to transport
    }

    @Test fun helloThroughAnotherDevice() = runBlocking {
        val (ada, a) = device("Ada")
        val (relay, r) = device("Relay")
        val (ben, b) = device("Ben")
        LoopbackTransport.connect(a, r)
        LoopbackTransport.connect(r, b)

        withTimeout(20_000) {
            ada.send("Hello through somebody else's device", ben.localId)
            val text = ben.events.filterIsInstance<MeshEvent.Message>().first().message.text
            ada.events.filterIsInstance<MeshEvent.Delivered>().first() // Ben's device has confirmed it
            assertEquals("Hello through somebody else's device", text)
        }
        assertTrue(relay.stats.forwarded > 0)
        listOf(ada, relay, ben).forEach { it.close() }
    }
}
