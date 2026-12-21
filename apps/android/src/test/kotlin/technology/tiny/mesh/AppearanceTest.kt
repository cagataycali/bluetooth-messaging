package technology.tiny.mesh

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AppearanceTest {
    @Test fun remembersTheChoiceRatherThanTheCurrentPalette() {
        assertEquals(Appearance.SYSTEM, Appearance.stored(null))
        assertEquals(Appearance.SYSTEM, Appearance.stored("unknown"))
        for (choice in Appearance.entries) assertEquals(choice, Appearance.stored(choice.name))
        for (night in listOf(false, true)) {
            assertEquals(night, Appearance.SYSTEM.dark(night))
            assertFalse(Appearance.LIGHT.dark(night))
            assertTrue(Appearance.DARK.dark(night))
        }
    }

    @Test fun chatTextAndControlsHaveContrastInBothPalettes() {
        fun check(ink: Color, paper: Color) {
            val a = ink.luminance() + .05f
            val b = paper.luminance() + .05f
            assertTrue("Low contrast for $ink on $paper", maxOf(a, b) / minOf(a, b) >= 4.5f)
        }
        for (dark in listOf(false, true)) with(meshPalette(dark)) {
            check(onPrimary, primary)
            check(onSurface, surfaceContainerHigh)
            check(onSurfaceVariant, surfaceContainerHighest)
            check(primary, primary.copy(alpha = .12f).compositeOver(surface))
            check(onPrimaryContainer, primaryContainer)
            check(onError, error)
        }
    }
}
