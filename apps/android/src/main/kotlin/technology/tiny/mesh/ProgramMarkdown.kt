package technology.tiny.mesh

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.UriHandler
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import org.commonmark.ext.gfm.strikethrough.Strikethrough
import org.commonmark.ext.gfm.strikethrough.StrikethroughExtension
import org.commonmark.ext.gfm.tables.TableBlock
import org.commonmark.ext.gfm.tables.TablesExtension
import org.commonmark.node.*
import org.commonmark.node.Text as Literal
import org.commonmark.parser.Parser
import java.net.URI

/** Render the current prefix as native text. Never load an image, embed HTML or start a program from a link. */
internal data class ProgramBlock(
    val text: AnnotatedString, val heading: Int = 0, val code: String? = null,
    val divider: Boolean = false, val marker: String? = null, val indent: Int = 0, val quote: Boolean = false,
    val rows: List<List<AnnotatedString>> = emptyList(),
)

private val markdown = Parser.builder().extensions(listOf(TablesExtension.create(), StrikethroughExtension.create())).build()
private fun Node.children() = generateSequence(firstChild) { it.next }
private fun webLink(value: String): Boolean = runCatching {
    val uri = URI(value)
    uri.scheme?.lowercase() in listOf("https", "http") && !uri.host.isNullOrBlank()
}.getOrDefault(false)

private fun inline(root: Node) = buildAnnotatedString {
    fun add(node: Node, depth: Int) {
        if (depth > 32) return
        fun nested() = node.children().forEach { add(it, depth + 1) }
        when (node) {
            is Literal -> append(node.literal)
            is Code -> withStyle(SpanStyle(fontFamily = FontFamily.Monospace)) { append(node.literal) }
            is Emphasis -> withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { nested() }
            is StrongEmphasis -> withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { nested() }
            is Strikethrough -> withStyle(SpanStyle(textDecoration = TextDecoration.LineThrough)) { nested() }
            is Link -> if (webLink(node.destination)) {
                withLink(LinkAnnotation.Url(node.destination)) { nested() }
            } else nested()
            is SoftLineBreak -> append(' ')
            is HardLineBreak -> append('\n')
            is HtmlInline -> append(node.literal)
            else -> nested() // images contribute only their alt text
        }
    }
    add(root, 0)
}

internal fun programBlocks(source: String): List<ProgramBlock> {
    val blocks = mutableListOf<ProgramBlock>()
    val plain = listOf(ProgramBlock(AnnotatedString(source)))
    fun visit(node: Node, marker: String? = null, indent: Int = 0, quote: Boolean = false, depth: Int = 0) {
        if (depth > 32 || blocks.size >= 256) return
        fun text(value: AnnotatedString, level: Int = 0, language: String? = null) {
            blocks.add(ProgramBlock(value, level, language, marker = marker, indent = indent, quote = quote))
        }
        when (node) {
            is Paragraph -> text(inline(node))
            is Heading -> text(inline(node), node.level)
            is ThematicBreak -> blocks.add(ProgramBlock(AnnotatedString(""), divider = true))
            is FencedCodeBlock -> text(AnnotatedString(node.literal.trimEnd('\n')), language = node.info.orEmpty().take(32))
            is IndentedCodeBlock -> text(AnnotatedString(node.literal.trimEnd('\n')), language = "")
            is HtmlBlock -> text(AnnotatedString(node.literal))
            is TableBlock -> {
                val rows = node.children().flatMap { it.children() }.map { row -> row.children().map(::inline).toList() }.toList()
                blocks.add(ProgramBlock(AnnotatedString(""), rows = rows))
            }
            is ListBlock -> {
                val first = (node as? OrderedList)?.markerStartNumber
                node.children().forEachIndexed { i, item ->
                    val bullet = if (first != null) (first + i).toString() + "." else "•"
                    item.children().forEachIndexed { j, block ->
                        visit(block, if (j == 0) bullet else null, indent + if (block is ListBlock) 1 else 0, quote, depth + 1)
                    }
                }
            }
            else -> node.children().forEach { visit(it, marker, indent, quote || node is BlockQuote, depth + 1) }
        }
    }
    visit(markdown.parse(source))
    return if (blocks.isEmpty() || blocks.size >= 256 || blocks.any { it.rows.size > 128 || it.rows.any { r -> r.size > 24 } }) plain else blocks
}

@Composable internal fun ProgramCopy(value: String, label: String) {
    val clipboard = LocalClipboardManager.current
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(copied) { if (copied) { delay(1600); copied = false } }
    IconButton({ clipboard.setText(AnnotatedString(value)); copied = true }) {
        Icon(if (copied) Icons.Rounded.Check else Icons.Rounded.ContentCopy, if (copied) "Copied" else label,
            Modifier.size(18.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable internal fun ProgramMarkdown(source: String) {
    val blocks = remember(source) { programBlocks(source) }
    val browser = LocalUriHandler.current
    val model = LocalModel.current
    var destination by remember { mutableStateOf<String?>(null) }
    val links = remember { object : UriHandler {
        override fun openUri(uri: String) { if (webLink(uri)) destination = uri }
    } }
    CompositionLocalProvider(LocalUriHandler provides links) {
        SelectionContainer {
            Column(verticalArrangement = Arrangement.spacedBy(9.dp)) {
                for (b in blocks) Row(Modifier.fillMaxWidth().padding(start = (minOf(3, b.indent) * 16).dp)
                    .then(if (b.quote) Modifier.height(IntrinsicSize.Min) else Modifier), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (b.quote) Box(Modifier.width(3.dp).fillMaxHeight().background(MaterialTheme.colorScheme.primary.copy(alpha = .55f)))
                    if (b.marker != null) Text(b.marker, color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.Bold)
                    when {
                        b.divider -> HorizontalDivider()
                        b.heading > 0 -> Text(b.text, Modifier.semantics { heading() }, fontWeight = FontWeight.Bold, style = when (b.heading) {
                            1 -> MaterialTheme.typography.headlineSmall
                            2 -> MaterialTheme.typography.titleLarge
                            else -> MaterialTheme.typography.titleMedium
                        })
                        b.code != null -> Surface(shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
                            Column(Modifier.fillMaxWidth().padding(start = 12.dp, end = 8.dp, bottom = 12.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(b.code.ifEmpty { "Code" }, Modifier.weight(1f), fontFamily = FontFamily.Monospace,
                                        style = MaterialTheme.typography.labelMedium)
                                    ProgramCopy(b.text.text, "Copy code")
                                }
                                Text(b.text, Modifier.horizontalScroll(rememberScrollState()), fontFamily = FontFamily.Monospace,
                                    style = MaterialTheme.typography.bodyMedium)
                            }
                        }
                        b.rows.isNotEmpty() -> Column(Modifier.horizontalScroll(rememberScrollState())) {
                            b.rows.forEachIndexed { r, cells ->
                                Row(if (r % 2 == 0) Modifier.background(MaterialTheme.colorScheme.surfaceContainer) else Modifier) {
                                    cells.forEach { cell ->
                                        Text(cell, Modifier.width(144.dp).padding(8.dp), style = MaterialTheme.typography.bodyMedium,
                                            fontWeight = if (r == 0) FontWeight.Bold else FontWeight.Normal)
                                    }
                                }
                            }
                        }
                        else -> Text(b.text, style = MaterialTheme.typography.bodyLarge)
                    }
                }
            }
        }
    }
    destination?.let { url ->
        AlertDialog(onDismissRequest = { destination = null }, title = { Text("Open this link?") },
            text = { Text(url) }, confirmButton = {
                TextButton({ destination = null; runCatching { browser.openUri(url) }.onFailure { model.alert = "Couldn’t open this link." } }) { Text("Open in browser") }
            }, dismissButton = { TextButton({ destination = null }) { Text("Cancel") } })
    }
}
