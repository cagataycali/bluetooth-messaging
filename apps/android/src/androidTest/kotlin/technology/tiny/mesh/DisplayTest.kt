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
 * Shows the app with pretended people on a display that exists only in this process, so it works while the phone is
 * locked and shows nothing to anybody. [width] and [height] are in dp, [scale] is pixels per dp.
 */
@OptIn(ExperimentalComposeUiApi::class)
abstract class DisplayTest(private val width: Float, private val height: Float, private val scale: Float, private val font: Float = 1f) {
    protected abstract fun people(): AppModel
    /** Around the whole app. */
    @Composable
    protected open fun frame(app: @Composable () -> Unit) = app()

    protected val instrumentation = InstrumentationRegistry.getInstrumentation()
    protected val context = instrumentation.targetContext
    protected val folder by lazy { File(context.cacheDir, "screens-${System.currentTimeMillis()}").apply { mkdirs() } }
    protected var dark by mutableStateOf(false)
    /** Shown instead of the app, to try out one part alone. */
    protected var part by mutableStateOf<(@Composable () -> Unit)?>(null)
    protected lateinit var view: View
    protected lateinit var model: AppModel
    protected var number = 0
    protected val arguments = InstrumentationRegistry.getArguments()
    protected fun argument(name: String, usual: Float) = arguments.getString(name)?.toFloat() ?: usual

    protected fun <T> main(f: () -> T): T { var r: T? = null; instrumentation.runOnMainSync { r = f() }; @Suppress("UNCHECKED_CAST") return r as T }
    protected fun until(what: String, seconds: Int = 20, f: () -> Boolean) {
        repeat(seconds * 10) { if (main(f)) return; Thread.sleep(100) }
        throw AssertionError("waited in vain: $what")
    }
    protected fun draw(file: File) {
        Thread.sleep(900) // animations and map pictures
        val b = main { Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888).also { view.draw(Canvas(it)) } }
        file.outputStream().use { b.compress(Bitmap.CompressFormat.PNG, 90, it) }
    }
    /** One picture of the screen, and more of what is below. */
    protected fun picture(name: String) {
        onePicture(name)
        for (i in 2..9) if (scrollDown()) onePicture("$name-$i") else break
    }
    protected fun scrollDown(): Boolean {
        val more = main {
            val n = nodes().firstOrNull { n ->
                n.config.contains(SemanticsActions.ScrollBy) && n.config.getOrNull(SemanticsProperties.VerticalScrollAxisRange)?.let { !it.reverseScrolling && it.value() < it.maxValue() } == true
            }
            n?.config?.get(SemanticsActions.ScrollBy)?.action?.invoke(0f, n.size.height * 0.8f) == true
        }
        if (more) Thread.sleep(800)
        return more
    }
    protected fun onePicture(name: String) {
        for (d in listOf(false, true)) {
            main { dark = d }
            draw(File(folder, "%02d-%s-%s.png".format(number, name, if (d) "dark" else "light")))
        }
        check(name)
        number++
    }
    protected fun nodes(merged: Boolean = true): List<SemanticsNode> {
        val owner = ((view as ComposeView).getChildAt(0) as RootForTest).semanticsOwner
        fun all(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::all)
        return all(if (merged) owner.rootSemanticsNode else owner.unmergedRootSemanticsNode)
    }
    protected fun SemanticsNode.words(): String {
        val own = config.getOrNull(SemanticsProperties.ContentDescription).orEmpty() + config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text } +
            listOfNotNull(config.getOrNull(SemanticsProperties.EditableText)?.text)
        return own.filter { it.isNotBlank() }.joinToString(" ")
    }
    /** What a screen reader would say, what is too small to hit, and what is cut off. */
    protected fun check(screen: String) = main {
        fun say(s: String) { Log.i("ScreensTest", "$screen: $s") }
        for (n in nodes()) if (n.config.contains(SemanticsActions.OnClick)) {
            val box = n.touchBoundsInRoot
            if (n.words().isEmpty()) say("no words at ${n.boundsInRoot}")
            val whole = n.boundsInRoot.height >= n.size.height - 1 // not half outside the screen
            if (whole && (box.width < 48 * scale - 1 || box.height < 48 * scale - 1)) say("small, ${(box.width / scale).toInt()} x ${(box.height / scale).toInt()} dp: ${n.words().take(60)}")
        }
        for (n in nodes(merged = false)) {
            val layout = mutableListOf<TextLayoutResult>().also { n.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(it) }.firstOrNull() ?: continue
            val text = layout.multiParagraph
            val short = text.didExceedMaxLines || text.lineCount > 0 && layout.isLineEllipsized(text.lineCount - 1)
            if (short || text.height > n.size.height + 2 || (0 until text.lineCount).any { text.getLineWidth(it) > n.size.width + 2 }) say("cut off, ${layout.lineCount} lines: ${n.words().take(80)}")
        }
    }
    /** Calling OnClick alone also works for a control pushed off the edge by a long label. */
    protected fun assertVisibleButton(label: String) = main {
        val button = nodes().single { it.config.contains(SemanticsActions.OnClick) && it.words() == label }
        val visible = button.boundsInRoot
        val touch = button.touchBoundsInRoot
        assertTrue("$label is clipped: $visible", visible.width > 0 && visible.width >= button.size.width - 1 &&
            visible.height > 0 && visible.height >= button.size.height - 1)
        assertTrue("$label needs a 48 dp touch target: $touch", minOf(touch.width, touch.height) >= 48 * scale - 1)
    }

    /** Touches the button with these words, wherever it is. */
    protected fun press(words: String) {
        main {
            val n = nodes().firstOrNull { it.config.contains(SemanticsActions.OnClick) && words in it.words() } ?: error("no button: $words")
            n.config[SemanticsActions.OnClick].action!!.invoke()
        }
        Thread.sleep(800)
    }
    protected fun show(s: Screen) = main { while (model.stack.size > 1) model.back(); if (s != Screen.Chats) model.go(s) }

    protected fun onDisplay(motion: MotionDurationScale? = null, test: () -> Unit) {
        val reader = ImageReader.newInstance((width * scale).toInt(), (height * scale).toInt(), PixelFormat.RGBA_8888, 2)
        val display = context.getSystemService(DisplayManager::class.java).createVirtualDisplay("screens", (width * scale).toInt(), (height * scale).toInt(), (160 * scale).toInt(), reader.surface, DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY)
        val nobodyAsks = object : ActivityResultRegistryOwner {
            override val activityResultRegistry = object : ActivityResultRegistry() {
                override fun <I, O> onLaunch(requestCode: Int, contract: ActivityResultContract<I, O>, input: I, options: ActivityOptionsCompat?) {}
            }
        }
        val dialog = main {
            model = people()
            model.active = true // no notifications
            val window = context.createDisplayContext(display.display).createWindowContext(WindowManager.LayoutParams.TYPE_PRIVATE_PRESENTATION, null)
            ComponentDialog(ContextThemeWrapper(window, R.style.Theme_Mesh), R.style.Theme_Mesh).apply {
                getWindow()!!.setType(WindowManager.LayoutParams.TYPE_PRIVATE_PRESENTATION)
                getWindow()!!.setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT)
                val v = ComposeView(getContext())
                if (motion != null) v.setParentCompositionContext(v.createLifecycleAwareWindowRecomposer(motion, lifecycle))
                v.setContent {
                    val night = if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
                    val c = Configuration(LocalConfiguration.current).apply { uiMode = uiMode and Configuration.UI_MODE_NIGHT_MASK.inv() or night; fontScale = font }
                    val density = Density(scale, font)
                    CompositionLocalProvider(LocalConfiguration provides c, LocalDensity provides density, LocalActivityResultRegistryOwner provides nobodyAsks, LocalModel provides model) { MeshTheme { part?.invoke() ?: frame { App() } } }
                }
                setContentView(v)
                show()
                view = v
            }
        }
        try { test() } finally { main { dialog.dismiss(); model.stop() }; display.release(); reader.close() }
    }
}
