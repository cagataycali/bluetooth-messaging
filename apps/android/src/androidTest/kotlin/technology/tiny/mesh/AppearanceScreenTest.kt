package technology.tiny.mesh

import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import technology.tiny.bluetoothmessaging.LoopbackTransport

/** Uses a private virtual display and demo preferences, leaving the user's phone settings alone. */
class AppearanceScreenTest : DisplayTest(displaySize("width", 390f), displaySize("height", 844f), scale = 2f, font = displaySize("font", 1f)) {
    override fun people() = AppModel(context, LoopbackTransport()).also {
        it.rename("Demo")
        it.chooseAppearance(Appearance.SYSTEM)
    }

    private var shown: List<Color> = emptyList()

    @Composable override fun frame(app: @Composable () -> Unit) {
        val palette = listOf(MaterialTheme.colorScheme.surface, Warning, InRange)
        SideEffect { shown = palette }
        app()
    }

    private fun verify(choice: Appearance, night: Boolean) {
        until("applied ${choice.label}") {
            model.appearance == choice && shown.firstOrNull() == meshPalette(night).surface &&
                nodes().any { it.words() == choice.label && it.config.getOrNull(SemanticsProperties.Selected) == true }
        }
        main {
            val choices = nodes().filter { it.config.getOrNull(SemanticsProperties.Role) == Role.RadioButton }
            assertEquals(Appearance.entries.map { it.label }, choices.map { it.words() })
            assertEquals(1, choices.count { it.config[SemanticsProperties.Selected] })
            for (n in choices) assertTrue("48 dp touch target", n.size.height >= 96 && n.size.width >= 96)
            val paper = shown.first().luminance() + .05f
            for (color in shown.drop(1)) {
                val ink = color.luminance() + .05f
                assertTrue("Status text legible on the selected surface", maxOf(paper, ink) / minOf(paper, ink) >= 4.5f)
            }
        }
    }

    @Test fun chooseAppearanceAndFollowSystemAgain() = onDisplay {
        try {
            until("profile") { nodes().any { "You and the mesh" in it.words() } }
            press("You and the mesh")
            verify(Appearance.SYSTEM, night = false)
            press("Dark")
            verify(Appearance.DARK, night = true)
            main {
                val reopened = AppModel(context, LoopbackTransport())
                try { assertEquals(Appearance.DARK, reopened.appearance) } finally { reopened.mesh?.close() }
            }
            onePicture("dark-override")
            press("Light")
            verify(Appearance.LIGHT, night = false)
            onePicture("light-override")
            verify(Appearance.LIGHT, night = false)
            press("System")
            verify(Appearance.SYSTEM, night = true)
            main { dark = false }
            verify(Appearance.SYSTEM, night = false)
            onePicture("follow-system")
        } finally {
            main { model.chooseAppearance(Appearance.SYSTEM) }
        }
    }
}
