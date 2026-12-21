package technology.tiny.mesh

import androidx.compose.material3.Surface
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.MotionDurationScale
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.style.ResolvedTextDirection
import androidx.compose.ui.unit.LayoutDirection
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import technology.tiny.bluetoothmessaging.Identity
import technology.tiny.bluetoothmessaging.LoopbackTransport
import technology.tiny.bluetoothmessaging.MeshEvent
import technology.tiny.bluetoothmessaging.Messenger

/** The first few minutes of using Mesh. No Bluetooth radio or real contacts. */
class MessagingTest : DisplayTest(displaySize("width", 390f), displaySize("height", 844f), scale = 2f, font = displaySize("font", 1f)) {
    private val local = LoopbackTransport()
    override fun people() = AppModel(context, local).also { it.rename("Demo") }

    private fun see(text: String) = until(text, 10) { nodes().any { text in it.words() } }
    private fun type(text: String) = main {
        val field = nodes().first { it.config.contains(SemanticsActions.SetText) }
        assertTrue(field.config[SemanticsActions.SetText].action!!.invoke(AnnotatedString(text)))
    }

    @Test fun firstRun() = onDisplay {
        var started = false
        main { part = { Surface { Setup { started = true } } } }
        see("Send demo message")
        onePicture("welcome")
        press("Send demo message")
        see(RelayDemo.REPLY)
        see("Delivered through Sam")
        onePicture("demo")
        main {
            assertFalse(model.running)
            assertTrue(model.peers.isEmpty())
            assertTrue(model.conversations.all { it.messages.isEmpty() })
        }
        press("Get started")
        see("Choose a name")
        type("  ")
        until("disabled start") { nodes().any { "Start messaging" in it.words() && it.config.contains(SemanticsProperties.Disabled) } }
        type("Demo")
        onePicture("name")
        press("Start messaging")
        assertTrue(started)
    }

    @Test fun replayWithAnimationsOff() = onDisplay(object : MotionDurationScale { override val scaleFactor = 0f }) {
        main { model.go(Screen.Guide) }
        see("Send demo message")
        press("Send demo message")
        see("Delivered through Sam")
        press("Try again")
        see(RelayDemo.REPLY)
        press("Done")
        see("Everyone nearby")
        main {
            assertFalse(model.running)
            assertTrue(model.peers.isEmpty())
            assertTrue(model.conversations.all { it.messages.isEmpty() })
        }
    }

    /** The network must line up with its canvas even on a right-to-left phone. */
    @Test fun openChatFromNetwork() = onDisplay {
        val air = LoopbackTransport()
        Messenger(Identity.random(), "Sam", air).use { sam ->
            main {
                model.start()
                model.go(Screen.Find(network = true))
                part = { CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Rtl) { App() } }
            }
            sam.start()
            LoopbackTransport.connect(local, air)
            see("Sam, Nearby")
            see("1 person, 1 in your own range")
            main {
                val title = nodes(merged = false).first { "1 person, 1 in your own range" in it.words() }
                val lines = mutableListOf<TextLayoutResult>()
                assertTrue(title.config[SemanticsActions.GetTextLayoutResult].action!!.invoke(lines))
                assertEquals(ResolvedTextDirection.Ltr, lines.first().getParagraphDirection(0))
                val node = nodes().first { "Sam, Nearby" in it.words() }
                val box = node.boundsInRoot
                assertTrue("Sam is visible on the diagram", box.width > 0 && box.height > 0)
            }
            press("Sam, Nearby")
            see("Open chat")
            onePicture("network-rtl")
            press("Open chat")
            see("End-to-end encrypted")
            assertEquals(Screen.Chat(sam.localId.hex), main { model.stack.last() })
        }
    }

    @Test fun firstConnection() = onDisplay {
        main { model.start() }
        see("Looking for people")
        onePicture("alone")
        press("Everyone nearby")
        see("Your message will wait")
        onePicture("public")
        type("Anyone at the main stage?")
        see("Anyone at the main stage?")
        press("Send")
        see("Waiting for someone to connect")
        val air = LoopbackTransport()
        Messenger(Identity.random(), "Sam", air).use { sam ->
            sam.start()
            LoopbackTransport.connect(local, air)
            see("Passed to 1 phone")
            press("Back")
            main {
                repeat(80) { index ->
                    model.handle(MeshEvent.Published(sam.localId, "Sam", AppModel.PUBLIC_TOPIC,
                        "Message $index".encodeToByteArray(), encrypted = false, urgent = false))
                }
            }
            see("Message 79")
            press("Everyone nearby")
            see("Message 79")
            main { assertFalse(nodes().any { it.words() == "Message 0" }) }
        }
    }

    @Test fun waitsForTheWholePath() = onDisplay {
        val via = LoopbackTransport()
        val other = LoopbackTransport()
        Messenger(Identity.random(), "Sam", via).use { sam ->
            Messenger(Identity.random(), "Mia", other).use { mia ->
                val id = mia.localId.hex
                main {
                    model.start()
                    assertTrue(model.send(RelayDemo.QUESTION, id))
                    model.openChat(id)
                }
                see("Sends when back in range")
                sam.start()
                mia.start()
                LoopbackTransport.connect(local, via)
                until("only Sam is connected") { model.peers.size == 1 && sam.localId in model.peers }
                main { assertEquals(ChatMessage.State.WAITING, model.conversation(id)!!.messages.single().state) }
                LoopbackTransport.connect(via, other)
                see("Delivered")
                see("Via 1 device")
                main {
                    val message = model.conversation(id)!!.messages.single()
                    assertEquals(RelayDemo.QUESTION, message.text)
                    assertEquals(ChatMessage.State.DELIVERED, message.state)
                }
                assertTrue(sam.stats.forwarded > 0)
            }
        }
    }

    @Test fun everydayChat() = onDisplay {
        val via = LoopbackTransport()
        val other = LoopbackTransport()
        Messenger(Identity.random(), "Sam", via).use { sam ->
            Messenger(Identity.random(), "Mia", other).use { mia ->
                main { model.start() }
                sam.start()
                mia.start()
                see("Invite a friend")
                press("You and the mesh")
                see("How Bluetooth messaging works")
                press("How Bluetooth messaging works")
                see("Send demo message")
                press("Done")
                press("Invite a friend")
                see("Share download link")
                onePicture("invite")
                press("Back")
                press("Back")
                LoopbackTransport.connect(local, via)
                LoopbackTransport.connect(via, other)
                see("2 reachable")
                see("1 nearby · 1 through others")
                press("2 reachable")
                see("2 people, 1 in your own range")
                see("Mia, Via Sam")
                press("Mia, Via Sam")
                see("Open chat")
                onePicture("network")
                press("Back")
                see("Via 1 device")
                press("Mia")
                assertEquals(Screen.Chat(mia.localId.hex), main { model.stack.last() })
                see("End-to-end encrypted")
                onePicture("private")
                press("Verify device")
                see("Mia's digits")
                main {
                    assertFalse(model.verify("btm:${sam.localId.hex}", mia.localId.hex))
                    assertTrue(model.verify("btm:${mia.localId.hex}", mia.localId.hex))
                }
                see("You verified Mia")
                press("Back")
                press("Back")
                see("Verified")
                press("Mia")
                see("End-to-end encrypted")
                type(RelayDemo.QUESTION)
                until("private draft") { model.drafts[mia.localId.hex] == RelayDemo.QUESTION }
                press("Back")
                see("Draft")
                press("Everyone nearby")
                see("Public chat")
                type("👋".repeat(81))
                see("324/320 bytes")
                main {
                    assertTrue(nodes().any { "Send" in it.words() && it.config.contains(SemanticsProperties.Disabled) })
                    assertTrue(model.conversation(Conversation.PUBLIC)!!.messages.isEmpty())
                }
                type("What time does the music start?")
                see("What time does the music start?")
                press("Send")
                see("Passed to 1 phone")
                press("Back")
                see("Draft")
                press("Mia")
                see(RelayDemo.QUESTION)
                press("Send")
                see("Delivered")
                mia.send(text = RelayDemo.REPLY, to = model.id!!)
                see(RelayDemo.REPLY)
                onePicture("reply")
                main {
                    assertTrue(model.drafts.isEmpty())
                    assertEquals(RelayDemo.QUESTION, model.conversation(mia.localId.hex)!!.messages.first().text)
                    assertEquals("What time does the music start?", model.conversation(Conversation.PUBLIC)!!.messages.single().text)
                }
                press("Back")
                see("2 reachable")
                onePicture("chats")
                press("Search")
                type("Sam")
                until("only Sam matches") { nodes().any { "Sam" in it.words() } && nodes().none { "Mia" in it.words() } }
                press("Sam")
                see("End-to-end encrypted")
                type("Unsent")
                until("different draft") { model.drafts[sam.localId.hex] == "Unsent" }
                main { model.back(); model.delete(sam.localId.hex); assertTrue(model.drafts.isEmpty()) }
            }
        }
    }
}
