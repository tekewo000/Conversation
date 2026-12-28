package jp.tekewo.conversation

import android.graphics.Bitmap
import android.view.Gravity
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.setTextAndPlaceCursorAtEnd
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.horizontalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.error
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.compose.ui.window.SecureFlagPolicy
import org.json.JSONObject
import com.mikepenz.markdown.m3.Markdown
import com.mikepenz.markdown.m3.markdownColor
import com.mikepenz.markdown.m3.markdownTypography
import com.mikepenz.markdown.model.rememberMarkdownState
import com.mikepenz.markdown.model.markdownAnnotator
import com.mikepenz.markdown.model.markdownAnnotatorConfig
import java.util.function.IntConsumer
import java.util.function.Consumer
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private val historyPortraitWidth = 60.dp

/** Observable UI only; the activity retains storage, authentication and network work. */
class ComposeUi(activity: ComponentActivity, private val onMenu: Runnable,
                private val onSend: Runnable, private val onPage: IntConsumer,
                initialChatMode: Boolean = false, private val onChatModeChanged: Consumer<Boolean>? = null) {
    var enabled by mutableStateOf(false)
    var sending by mutableStateOf(false)
    private val draftField = TextFieldState()
    private val hasDraft by derivedStateOf(structuralEqualityPolicy()) { draftField.text.isNotBlank() }
    var draft: String
        get() = draftField.text.toString()
        @OptIn(ExperimentalFoundationApi::class)
        set(value) {
            draftField.setTextAndPlaceCursorAtEnd(value)
            // Draft replacement also occurs when switching people.
            draftField.undoState.clearHistory()
        }
    var attachments by mutableStateOf("")
    var generateImages by mutableStateOf(false)
    var mediaDirectory by mutableStateOf<File?>(null)
    var materializeAssistantMedia by mutableStateOf(true)
    var onAttach by mutableStateOf<Runnable?>(null)
    var streaming by mutableStateOf("")
    private var replying by mutableStateOf(false)
    private var replyKey = 0L
    var textSize by mutableIntStateOf(16)
    var fullscreenTextSize by mutableIntStateOf(16)
    var messageGap by mutableIntStateOf(12)
    var failure by mutableStateOf("")
    var personName by mutableStateOf("")
    var personIcon by mutableStateOf<Bitmap?>(null)
    var onIcon by mutableStateOf<Runnable?>(null)
    var onChoosePerson by mutableStateOf<Runnable?>(null)
    private var chatMode by mutableStateOf(initialChatMode)
    private val chatList = LazyListState()
    private var currentEmotion by mutableStateOf("")
    private var messages by mutableStateOf(emptyList<Message>())
    private var first by mutableIntStateOf(0)
    private var total by mutableIntStateOf(0)
    private var panel by mutableStateOf<Panel?>(null)
    private val pages = mutableStateListOf<Panel>()
    var onPageChanged: Consumer<String>? = null
    var onInitiativeAvailabilityChanged: Consumer<Boolean>? = null
    val initiativeAvailable: Boolean
        get() = (!chatMode || (!chatList.canScrollBackward && !chatList.isScrollInProgress && first + messages.size >= total))
            && !hasDraft && attachments.isBlank() && !generateImages && pages.isEmpty() && panel == null
    val pageKey: String get() = pages.lastOrNull()?.key ?: ""
    var pageVersion = 0
        private set
    private var scrollRequest by mutableIntStateOf(0)
    private var scrollTarget = 0
    private var pageDirection = 0
    private val menuFocus = FocusRequester()
    private val attachmentFocus = FocusRequester()
    private val draftFocus = FocusRequester()
    private var attachmentMenu = false
    private var returnToDraft = false

    class Panel(@JvmField val title: String) {
        @JvmField var key = title
        @JvmField var subtitle = ""
        @JvmField var loading = false
        @JvmField var onResume: Runnable? = null
        @JvmField val blocks = mutableListOf<Block>()
        @JvmField var memoryState: MemoryState? = null
        @JvmField val featuredRows = mutableListOf<Row>()
        internal var scroll = ScrollState(0)
        @JvmField var sheet = false
        @JvmField var choices = false
        @JvmField var message = ""
        @JvmField var secure = false
        @JvmField var dismissOnClickOutside = true
        @JvmField var confirmLabel = ""
        @JvmField var destructiveConfirm = false
        @JvmField var confirm: Runnable? = null
        @JvmField var onDismiss: Runnable? = null
        @JvmField val rows = mutableListOf<Row>()
        @JvmField val fields = mutableListOf<Field>()
        @JvmField var displaySettings: DisplaySettings? = null
    }
    class Block @JvmOverloads constructor(@JvmField val title: String, @JvmField val text: String,
        @JvmField val markdown: Boolean = false, @JvmField val action: Runnable? = null)
    class MemoryState(val emotion: String, val reason: String, val situation: String)
    class Row @JvmOverloads constructor(@JvmField val label: String, @JvmField val action: Runnable,
                                       @JvmField val icon: Int = -1) {
        @JvmField var enabled = true
        @JvmField var checked = false
        @JvmField var toggle = false
        @JvmField var dismiss = true
        @JvmField var description = ""
        @JvmField var section = ""
        @JvmField var destructive = false
    }
    class Field @JvmOverloads constructor(@JvmField val label: String, @JvmField val secret: Boolean,
        @JvmField val multiline: Boolean = false) {
        // No rememberSaveable: secrets and large drafts must not enter activity saved state.
        var value by mutableStateOf("")
        var error by mutableStateOf("")
    }
    class Setting(@JvmField val label: String, @JvmField val min: Int, @JvmField val max: Int,
                  value: Int, @JvmField val change: IntConsumer) {
        var value by mutableIntStateOf(value)
    }
    class DisplaySettings(val fullscreen: Setting, val chat: Setting, val gap: Setting)
    private data class Message(val id: Long, val role: String, val text: String, val key: Long = id, val annotation: String = "")

    init {
        activity.setContent {
            LaunchedEffect(Unit) {
                snapshotFlow { initiativeAvailable }.collect { onInitiativeAvailabilityChanged?.accept(it) }
            }
            MaterialTheme(colorScheme = conversationColors, typography = conversationTypography) { Content() }
        }
    }

    fun show(value: Panel) { hide(); panel = value; pageVersion++ }
    fun insertNotation(label: String) {
        val notation = "（${label}）"
        draftField.edit {
            val cursor = selection.min
            replace(cursor, cursor, notation)
            selection = TextRange(cursor + if (label.isEmpty()) 1 else notation.length)
        }
        returnToDraft = true
    }
    fun hide() {
        panel?.let { value -> value.fields.filter { it.secret }.forEach { it.value = "" }; pageVersion++ }
        panel = null
    }
    fun showPage(value: Panel) {
        require(!value.secure && value.fields.none { it.secret })
        hide()
        if (pages.lastOrNull()?.key == value.key) {
            value.scroll = pages.last().scroll
            pages[pages.lastIndex] = value
        } else {
            pages.add(value); pageVersion++
            onPageChanged?.accept(pageKey)
        }
    }
    fun showRoot(value: Panel) {
        if (pages.size == 1 && pageKey == value.key) { showPage(value); return }
        closePages(); showPage(value)
    }
    fun closePages() {
        hide(); pages.clear(); pageVersion++; onPageChanged?.accept("")
    }
    fun isPageVisible(key: String, version: Int) = pageKey == key && pageVersion == version && panel == null
    fun back() {
        if (panel != null) { dismiss(); return }
        if (pages.isEmpty()) return
        pages.removeAt(pages.lastIndex); pageVersion++; onPageChanged?.accept(pageKey)
        pages.lastOrNull()?.onResume?.run()
    }
    fun scrollToLatest() { pageDirection = 0; scrollTarget = 0; scrollRequest++ }

    private fun switchMode(chat: Boolean) {
        if (chatMode == chat) return
        chatMode = chat
        onChatModeChanged?.accept(chat)
        if (chat) return
        scrollToLatest()
        // A page request can still be in flight even if the last snapshot was current.
        onPage.accept(-1)
    }
    private fun dismiss() {
        val old = panel
        hide()
        if (old?.onDismiss != null) old.onDismiss?.run() else pages.lastOrNull()?.onResume?.run()
    }

    fun beginReply() { replyKey--; streaming = ""; replying = true; scrollToLatest() }
    fun cancelReply() { replying = false; streaming = "" }

    @JvmOverloads fun setMessages(json: String, replySaved: Boolean = false) {
        val page = JSONObject(json)
        val array = page.getJSONArray("messages")
        val keys = messages.associate { it.id to it.key }
        val latest = page.getInt("first") + array.length() >= page.getInt("total")
        val next = List(array.length()) { index ->
            val item = array.getJSONObject(index)
            val id = item.getLong("id")
            val role = item.getString("role")
            val key = if (replySaved && replying && latest && index == array.length() - 1 && role == "assistant") replyKey else keys[id] ?: id
            Message(id, role, item.getString("text"), key, item.optString("annotation"))
        }
        first = page.getInt("first")
        total = page.getInt("total")
        currentEmotion = page.optString("assistant_emotion")
        messages = next
        if (replySaved) cancelReply()
        if (pageDirection != 0) {
            scrollTarget = if (pageDirection < 0) 0 else
                (next.size - 1 + if (first + next.size < total) 1 else 0).coerceAtLeast(0)
            pageDirection = 0
            scrollRequest++
        }
    }

    private fun isInlineSheet(value: Panel?) = value != null && value.sheet && !value.secure && value.fields.isEmpty()

    @Composable private fun Content() {
        LaunchedEffect(pages.isEmpty()) { if (pages.isEmpty()) menuFocus.requestFocus() }
        Box(Modifier.fillMaxSize()) {
            ChatHost()
            PageHost()
            PanelHost()
        }
    }

    @Composable private fun ChatHost() {
        Box(Modifier.fillMaxSize().then(if (pages.isNotEmpty() || isInlineSheet(panel)) Modifier.clearAndSetSemantics { } else Modifier)) {
            ChatContent()
        }
    }

    @Composable private fun PageHost() {
        val value = pages.lastOrNull() ?: return
        val backFocus = remember { FocusRequester() }
        val keyboard = LocalSoftwareKeyboardController.current
        val focus = LocalFocusManager.current
        LaunchedEffect(value.key, panel == null) {
            if (panel == null) { keyboard?.hide(); focus.clearFocus(); backFocus.requestFocus() }
        }
        BackHandler(enabled = panel == null, onBack = ::back)
        ManagementPage(value, backFocus, ::back, personIcon.takeIf { value.subtitle == personName || value.key == "profile" },
            Modifier.then(if (panel != null) Modifier.clearAndSetSemantics { } else Modifier)) {
            PanelFields(value.fields)
        }
    }

    @Composable private fun ChatContent() {
        val list = chatList
        LaunchedEffect(scrollRequest, chatMode) {
            if (chatMode && scrollRequest > 0) list.scrollToItem(scrollTarget)
        }
        // A reply follows the bottom only while the reader is already there.
        LaunchedEffect(messages.lastOrNull()?.id, replying) {
            if (chatMode && list.firstVisibleItemIndex <= 1) list.scrollToItem(0)
        }
        Surface(Modifier.fillMaxSize(), color = Color(0xff102729)) {
            Column(Modifier.fillMaxSize().then(if (chatMode) Modifier.background(MaterialTheme.colorScheme.background)
                else Modifier.dialogueBackground()).safeDrawingPadding().imePadding()) {
                ChatHeader()
                if (failure.isNotEmpty()) {
                    Surface(Modifier.widthIn(max = 680.dp).fillMaxWidth().align(Alignment.CenterHorizontally)
                        .padding(horizontal = 20.dp, vertical = 8.dp).semantics { liveRegion = LiveRegionMode.Polite },
                        color = MaterialTheme.colorScheme.errorContainer, shape = RoundedCornerShape(12.dp)) {
                        Text(failure, Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                            color = MaterialTheme.colorScheme.onErrorContainer, style = MaterialTheme.typography.bodyMedium)
                    }
                }
                BoxWithConstraints(Modifier.weight(1f).widthIn(max = 680.dp).fillMaxWidth().align(Alignment.CenterHorizontally)) {
                    if (!chatMode) {
                        CurrentTurn()
                        return@BoxWithConstraints
                    }
                    val messageWidth = (maxWidth - 32.dp).coerceAtLeast(0.dp)
                    val latest = first + messages.size >= total
                    val latestAssistant = if (latest) messages.lastOrNull { it.role == "assistant" }?.id else null
                    val pending = latest && (replying || streaming.isNotEmpty())
                    val visible = if (pending) {
                        listOf(Message(-1, "assistant", streaming, if (replying) replyKey else Long.MIN_VALUE)) + messages.asReversed()
                    } else messages.asReversed()
                    if (visible.isEmpty() && total == 0) {
                        Column(Modifier.fillMaxSize().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterVertically)) {
                            EmptyConversation()
                        }
                        return@BoxWithConstraints
                    }
                    LazyColumn(Modifier.fillMaxSize(), state = list, reverseLayout = true,
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                        verticalArrangement = Arrangement.spacedBy(messageGap.dp)) {
                        if (!latest) item("newer") {
                            TextButton(onClick = {
                                pageDirection = 1
                                onPage.accept((first + 80).coerceAtMost((total - 80).coerceAtLeast(0)))
                            }) { Text("新しい会話へ") }
                        }
                        items(visible, key = { it.key }) { message ->
                            val user = message.role == "user"
                            val bubbleWidth = if (user) messageWidth * 0.8f else (messageWidth - historyPortraitWidth).coerceAtLeast(0.dp)
                            MessageText(message.text, user, bubbleWidth,
                                emotion = if (message.id == latestAssistant) currentEmotion else "",
                                typing = message.id == -1L && message.text.isEmpty(), annotation = message.annotation)
                        }
                        if (first > 0) item("older") {
                            TextButton(onClick = {
                                pageDirection = -1
                                onPage.accept((first - 80).coerceAtLeast(0))
                            }) { Text("以前の会話を読む") }
                        }
                    }
                }
                ComposerDock()
            }
        }
    }

    @Composable private fun EmptyConversation() {
        if (personName.isBlank()) {
            Text("会話相手を選びましょう", style = MaterialTheme.typography.titleMedium)
            onChoosePerson?.let { action ->
                FilledTonalButton(onClick = { action.run() }) { Text("人物を選ぶ・追加する") }
            }
        } else Text("最初のひとことをどうぞ", color = MaterialTheme.colorScheme.onSurfaceVariant)
    }

    @Composable private fun CurrentTurn() {
        if (first + messages.size < total) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            return
        }
        val pending = replying || streaming.isNotEmpty()
        val last = messages.lastOrNull()
        val turn = if (pending) Message(-1, "assistant", streaming, replyKey) else last
        val assistant = turn?.role == "assistant"
        DialogueStage(personName, personIcon, onIcon, pending, turn?.key, fullscreenTextSize.sp,
            if (assistant && !pending) currentEmotion else "",
            onChat = { switchMode(true) }) {
            when {
                turn == null -> EmptyConversation()
                pending && turn.text.isEmpty() -> {
                    TypingIndicator()
                    if (last?.role == "user") {
                        val prompt = remember(last) { AttachmentFiles.withoutReferences(last.text) }
                        if (prompt.isNotBlank()) Text(prompt, color = Color(0xffc7d6d1), maxLines = 2,
                            style = chatTextStyle(fullscreenTextSize),
                            overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center)
                    }
                }
                else -> {
                    if (!assistant) Text(when (turn.annotation) {
                        "scene" -> "情景 · 返信なし"
                        "meta" -> "メタ · 返信なし"
                        else -> "あなた"
                    }, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelLarge)
                    SelectionContainer {
                        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            MessageBody(turn.text, fullscreenTextSize)
                        }
                    }
                }
            }
        }
    }

    @Composable private fun ChatHeader() {
        val keyboard = LocalSoftwareKeyboardController.current
        val focus = LocalFocusManager.current
        val colors = MaterialTheme.colorScheme
        val profileAction = onIcon.takeIf { enabled && personName.isNotBlank() }
        Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.TopCenter) {
            Row(Modifier.widthIn(max = 680.dp).fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp)) {
                Row(Modifier.weight(1f).heightIn(min = 48.dp)
                    .then(if (profileAction == null) Modifier else Modifier
                        .clickable(role = Role.Button) { profileAction.run() }
                        .semantics { contentDescription = "会話相手のプロフィールを開く" })
                    .padding(horizontal = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (chatMode && personName.isNotBlank()) {
                        PersonPortrait(Modifier.size(36.dp))
                    }
                    Text(personName.ifBlank { "会話" }, Modifier.semantics { heading() },
                        color = colors.onSurface, style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
                val destination = if (chatMode) "全画面" else "チャット"
                TextButton(onClick = {
                    keyboard?.hide(); focus.clearFocus()
                    switchMode(!chatMode)
                }, modifier = Modifier.heightIn(min = 48.dp).semantics { contentDescription = "${destination}に切り替え" }) {
                    Icon(if (chatMode) ConversationIcons.Fullscreen else ConversationIcons.menu(0),
                        contentDescription = null, modifier = Modifier.size(19.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(destination, maxLines = 1)
                }
                IconButton(
                    onClick = { keyboard?.hide(); focus.clearFocus(); attachmentMenu = false; onMenu.run() },
                    modifier = Modifier.size(48.dp).focusRequester(menuFocus),
                    colors = IconButtonDefaults.iconButtonColors(contentColor = colors.onSurface),
                ) {
                    Icon(ConversationIcons.Menu, contentDescription = "メニュー")
                }
            }
        }
    }

    @Composable private fun PersonPortrait(modifier: Modifier) {
        val colors = MaterialTheme.colorScheme
        Box(modifier.background(colors.surfaceVariant, CircleShape), contentAlignment = Alignment.Center) {
            val bitmap = personIcon
            when {
                bitmap != null -> Image(remember(bitmap) { bitmap.asImageBitmap() }, contentDescription = null,
                    contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize().clip(CircleShape))
                personName.isNotBlank() -> Text(personName.substring(0, personName.offsetByCodePoints(0, 1)),
                    modifier = Modifier.clearAndSetSemantics { }, color = colors.primary,
                    style = MaterialTheme.typography.titleMedium)
                else -> Icon(ConversationIcons.Person, contentDescription = null, tint = colors.onSurfaceVariant)
            }
        }
    }

    @Composable private fun ComposerDock() {
        val keyboard = LocalSoftwareKeyboardController.current
        val focus = LocalFocusManager.current
        val colors = MaterialTheme.colorScheme
        val fieldInteractions = remember { MutableInteractionSource() }
        val focused by fieldInteractions.collectIsFocusedAsState()
        val canSend = enabled && !sending && (hasDraft || attachments.isNotBlank())
        val composerShape = RoundedCornerShape(28.dp)
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
            if (attachments.isNotBlank()) {
                Row(Modifier.widthIn(max = 680.dp).fillMaxWidth().heightIn(max = 180.dp)
                    .horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    AttachmentFiles.references(attachments).forEach { ref ->
                        AttachmentPreview(mediaDirectory, ref, Modifier.width(160.dp), remove = {
                            attachments = AttachmentFiles.references(attachments)
                                .filter { it.fileName != ref.fileName }.joinToString("\n") { it.markdown() }
                        })
                    }
                }
            }
            if (generateImages) {
                Row(Modifier.widthIn(max = 680.dp).fillMaxWidth().padding(horizontal = 16.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Text("画像生成・有料API（説明文から1枚）", Modifier.weight(1f), color = colors.primary)
                    TextButton(onClick = { generateImages = false }) { Text("解除") }
                }
            }
            Row(Modifier.widthIn(max = 680.dp).fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp)
                .background(if (chatMode) colors.surfaceContainer else Color(0xff203537), composerShape)
                .border(if (focused) 2.dp else 1.dp, if (focused) colors.primary else Color(0xff637877), composerShape)
                .padding(3.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.Bottom) {
                IconButton(
                    onClick = { keyboard?.hide(); focus.clearFocus(); attachmentMenu = true; onAttach?.run() },
                    enabled = enabled && !sending, modifier = Modifier.size(48.dp).focusRequester(attachmentFocus),
                    colors = IconButtonDefaults.iconButtonColors(contentColor = colors.onSurfaceVariant)) {
                    Icon(ConversationIcons.Add, contentDescription = "メッセージに追加")
                }
                BasicTextField(state = draftField, enabled = enabled, interactionSource = fieldInteractions,
                    modifier = Modifier.weight(1f).heightIn(min = 48.dp)
                        .focusRequester(draftFocus)
                        .semantics { contentDescription = "メッセージ入力" }.padding(horizontal = 4.dp, vertical = 11.dp),
                    textStyle = MaterialTheme.typography.bodyLarge.copy(color = colors.onSurface),
                    cursorBrush = SolidColor(colors.primary), lineLimits = TextFieldLineLimits.MultiLine(maxHeightInLines = 5),
                    decorator = { inner ->
                        Box(contentAlignment = Alignment.CenterStart) {
                            val empty by remember { derivedStateOf(structuralEqualityPolicy()) { draftField.text.isEmpty() } }
                            if (empty) Text(if (chatMode) "メッセージ" else "返事を書く…", Modifier.clearAndSetSemantics { },
                                color = colors.onSurfaceVariant,
                                style = MaterialTheme.typography.bodyLarge,
                                maxLines = 1, overflow = TextOverflow.Ellipsis)
                            inner()
                        }
                    })
                FilledIconButton(onClick = { onSend.run() }, enabled = canSend, modifier = Modifier.size(48.dp),
                    colors = IconButtonDefaults.filledIconButtonColors(
                        containerColor = colors.primary, contentColor = colors.onPrimary,
                        disabledContainerColor = colors.surfaceContainerHighest,
                        disabledContentColor = colors.onSurfaceVariant.copy(alpha = 0.6f))) {
                    Icon(ConversationIcons.Send, contentDescription = "送信")
                }
            }
        }
    }

    @Composable private fun PanelHost() {
        val value = panel
        val inline = isInlineSheet(value)
        val closeFocus = remember { FocusRequester() }
        val keyboard = LocalSoftwareKeyboardController.current
        var returnFocus by remember { mutableStateOf(false) }
        LaunchedEffect(value) {
            if (inline) {
                closeFocus.requestFocus()
                returnFocus = true
            } else if (returnFocus) {
                if (returnToDraft) {
                    returnToDraft = false
                    draftFocus.requestFocus()
                    keyboard?.show()
                } else if (attachmentMenu) attachmentFocus.requestFocus() else menuFocus.requestFocus()
                returnFocus = false
            }
        }
        if (value == null) return
        if (!inline) { PanelContent(value); return }
        BackHandler(onBack = ::dismiss)
        Box(Modifier.fillMaxSize().imePadding()
            .semantics { paneTitle = value.title }) {
            Box(Modifier.matchParentSize().background(Color.Black.copy(alpha = 0.55f))
                .semantics { contentDescription = "メニューを閉じる" }
                .clickable(enabled = value.dismissOnClickOutside,
                    interactionSource = remember { MutableInteractionSource() }, indication = null, onClick = ::dismiss))
            PanelSurface(value, Modifier.align(Alignment.BottomCenter)
                .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))
                .focusProperties { onExit = { cancelFocusChange() } }.focusGroup(), closeFocus)
        }
    }

    @Composable private fun MessageText(text: String, user: Boolean, messageWidth: Dp, emotion: String = "",
                                       typing: Boolean = false, annotation: String = "") {
        if (annotation.isNotEmpty()) {
            Column(Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(if (annotation == "scene") "情景 · 返信なし" else "メタ · 返信なし", style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(bottom = 4.dp))
                SelectionContainer { MessageBody(text) }
            }
            return
        }
        Box(Modifier.fillMaxWidth(), contentAlignment = if (user) Alignment.TopEnd else Alignment.TopStart) {
            Row {
                if (!user) {
                    Column(Modifier.width(historyPortraitWidth).padding(end = 6.dp),
                        horizontalAlignment = Alignment.CenterHorizontally) {
                        PersonPortrait(Modifier.size(48.dp).clip(CircleShape)
                            .clickable(enabled = onIcon != null, role = Role.Button) { onIcon?.run() }
                            .semantics { contentDescription = "${personName.ifBlank { "会話相手" }}のプロフィールを見る" }
                            .padding(6.dp))
                        if (emotion.isNotBlank()) {
                            Text(emotion, Modifier.fillMaxWidth().padding(top = 2.dp),
                                color = MaterialTheme.colorScheme.primary,
                                style = MaterialTheme.typography.labelSmall,
                                textAlign = TextAlign.Center, maxLines = 4, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
                SelectionContainer(Modifier.widthIn(max = messageWidth).messageBubble(user)) {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (typing) TypingIndicator()
                        MessageBody(text)
                    }
                }
            }
        }
    }

    @Composable private fun TypingIndicator() {
        val transition = rememberInfiniteTransition(label = "typing")
        val pulse = List(3) { index ->
            transition.animateFloat(0.7f, 1f,
                infiniteRepeatable(tween(450, delayMillis = index * 150, easing = LinearEasing), RepeatMode.Reverse),
                label = "dot-$index")
        }
        Canvas(Modifier.size(36.dp, 20.dp).semantics { contentDescription = "返答を入力中" }) {
            pulse.forEachIndexed { index, alpha ->
                drawCircle(Color.White.copy(alpha = alpha.value), 2.5.dp.toPx(), Offset((6 + index * 12).dp.toPx(), size.height / 2))
            }
        }
    }

    @Composable private fun MessageBody(text: String, size: Int = textSize) {
        val style = chatTextStyle(size)
        val directory = mediaDirectory
        val rendered by produceState(text, text, directory, materializeAssistantMedia) {
            value = if (materializeAssistantMedia && directory != null && text.contains("![") && text.contains("(https://"))
                withContext(Dispatchers.IO) { try { AttachmentMedia.response(directory, text) } catch (_: Exception) { text } }
            else text
        }
        val body = remember(rendered) { AttachmentFiles.withoutReferences(rendered) }
        if (body.isNotEmpty()) Markdown(
            markdownState = rememberMarkdownState(body, retainState = true),
            modifier = Modifier,
            colors = markdownColor(text = style.color),
            annotator = markdownAnnotator(markdownAnnotatorConfig(eolAsNewLine = true)),
            typography = markdownTypography(
                h1 = style.copy(fontSize = style.fontSize * 1.6f, lineHeight = style.lineHeight * 1.6f, fontWeight = FontWeight.Bold),
                h2 = style.copy(fontSize = style.fontSize * 1.4f, lineHeight = style.lineHeight * 1.4f, fontWeight = FontWeight.Bold),
                h3 = style.copy(fontSize = style.fontSize * 1.2f, lineHeight = style.lineHeight * 1.2f, fontWeight = FontWeight.Bold),
                h4 = style.copy(fontWeight = FontWeight.Bold),
                h5 = style.copy(fontWeight = FontWeight.Bold),
                h6 = style.copy(fontWeight = FontWeight.Bold),
                text = style, paragraph = style, quote = style,
                ordered = style, bullet = style, list = style, table = style,
                textLink = TextLinkStyles(style.copy(color = MaterialTheme.colorScheme.primary,
                    textDecoration = TextDecoration.Underline).toSpanStyle()),
                code = style.copy(fontFamily = FontFamily.Monospace),
                inlineCode = style.copy(fontFamily = FontFamily.Monospace)),
            loading = { Text(body, style = style) },
            error = { Text(body, style = style) })
        remember(rendered) { AttachmentFiles.references(rendered) }.forEach { ref ->
            AttachmentPreview(mediaDirectory, ref)
        }
    }

    @OptIn(ExperimentalMaterial3Api::class)
    @Composable private fun PanelContent(value: Panel) {
        Dialog(onDismissRequest = ::dismiss, properties = DialogProperties(
            securePolicy = if (value.secure) SecureFlagPolicy.SecureOn else SecureFlagPolicy.Inherit,
            dismissOnClickOutside = value.dismissOnClickOutside, usePlatformDefaultWidth = false,
            decorFitsSystemWindows = false)) {
            val window = (LocalView.current.parent as? DialogWindowProvider)?.window
            SideEffect {
                window?.apply {
                    if (attributes.dimAmount != 0.55f) setDimAmount(0.55f)
                    val gravity = if (value.sheet) Gravity.BOTTOM else Gravity.CENTER
                    if (attributes.gravity != gravity) setGravity(gravity)
                    val height = if (value.sheet) WRAP_CONTENT else MATCH_PARENT
                    if (attributes.width != MATCH_PARENT || attributes.height != height) setLayout(MATCH_PARENT, height)
                }
            }
            Box(Modifier.fillMaxWidth().then(if (value.sheet) Modifier else Modifier.fillMaxHeight())
                .windowInsetsPadding(WindowInsets.safeDrawing.only(
                WindowInsetsSides.Top + WindowInsetsSides.Horizontal)).imePadding(),
                contentAlignment = if (value.sheet) Alignment.BottomCenter else Alignment.Center) {
                // Keep the platform modal window, but allocate only the sheet's height.
                if (value.dismissOnClickOutside) {
                    Box(Modifier.matchParentSize().semantics { contentDescription = "ダイアログを閉じる" }
                        .clickable(interactionSource = remember { MutableInteractionSource() },
                            indication = null, role = Role.Button, onClick = ::dismiss))
                }
                PanelSurface(value)

            }
        }
    }

    @OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
    @Composable private fun PanelSurface(value: Panel, modifier: Modifier = Modifier, closeFocus: FocusRequester? = null) {
        val maxHeight = LocalConfiguration.current.screenHeightDp.dp * 0.85f
        val colors = MaterialTheme.colorScheme
        Surface(modifier.widthIn(max = 560.dp).fillMaxWidth(if (value.sheet) 1f else 0.9f).heightIn(max = maxHeight)
            .pointerInput(Unit) { detectTapGestures { } },
            shape = if (value.sheet) RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)
                    else RoundedCornerShape(28.dp), color = colors.surface) {
        Column(Modifier.then(if (value.sheet) Modifier.navigationBarsPadding() else Modifier)
            .padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 20.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(value.title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f).padding(start = 12.dp, end = 8.dp, top = 8.dp, bottom = 8.dp)
                        .semantics { heading() })
                if (value.sheet) IconButton(onClick = ::dismiss, modifier = Modifier.size(48.dp)
                    .then(if (closeFocus == null) Modifier else Modifier
                        .focusProperties { canFocus = true }.focusRequester(closeFocus))) {
                    Icon(ConversationIcons.menu(6), contentDescription = "閉じる", tint = colors.onSurfaceVariant,
                        modifier = Modifier.size(20.dp))
                }
            }
            Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState())) {
                PanelBody(value)
            }
            if (!value.sheet || value.confirmLabel.isNotEmpty()) FlowRow(Modifier.fillMaxWidth().padding(top = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End)) {
                TextButton(onClick = ::dismiss) {
                    Text(if (value.confirmLabel.isEmpty()) "閉じる" else "キャンセル")
                }
                if (value.confirmLabel.isNotEmpty()) Button(onClick = { value.confirm?.run() },
                    colors = if (value.destructiveConfirm) ButtonDefaults.buttonColors(
                        containerColor = colors.error, contentColor = colors.onError) else ButtonDefaults.buttonColors()) {
                    Text(value.confirmLabel)
                }
            }
        }
    }
    }
    @Composable private fun PanelBody(value: Panel) {
        val rowStyle = MaterialTheme.typography.bodyLarge.let { body ->
            if (!value.sheet) body else {
                val size = maxOf(18, textSize - 2)
                body.copy(fontSize = size.sp, lineHeight = (size * 1.5f).sp)
            }
        }
        if (value.loading) {
            LinearProgressIndicator(Modifier.fillMaxWidth().padding(vertical = 12.dp)
                .semantics { contentDescription = "読み込み中" })
        }
        if (value.message.isNotEmpty()) SelectionContainer {
            Text(value.message, Modifier.padding(start = 12.dp, end = 12.dp, top = 12.dp, bottom = 20.dp),
                fontSize = 17.sp, letterSpacing = 0.sp, color = MaterialTheme.colorScheme.onSurface)
        }
        value.blocks.forEach { block ->
            Column(Modifier.fillMaxWidth().padding(top = 12.dp, bottom = 12.dp)) {
                Text(block.title, color = MaterialTheme.colorScheme.primary, fontSize = 14.sp,
                    modifier = Modifier.padding(bottom = 6.dp).semantics { heading() })
                SelectionContainer {
                    Text(block.text, fontSize = 16.sp, lineHeight = 26.sp, color = MaterialTheme.colorScheme.onSurface)
                }
            }
        }
        PanelFields(value.fields)
        value.rows.forEachIndexed { index, row ->
            if (row.section.isNotEmpty() && (index == 0 || row.section != value.rows[index - 1].section)) {
                Text(row.section, color = MaterialTheme.colorScheme.primary, fontSize = 14.sp,
                    modifier = Modifier.padding(start = 12.dp, top = 24.dp, bottom = 8.dp).semantics { heading() })
            }
            Row(Modifier.fillMaxWidth().semantics {
                    if (value.choices) selected = row.checked
                }.clickable(enabled = row.enabled, role = if (value.choices) Role.RadioButton else Role.Button) {
                    if (row.dismiss) hide()
                    row.action.run()
                }.heightIn(min = 56.dp).padding(horizontal = 12.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically) {
                if (value.sheet && row.icon >= 0) {
                    Icon(ConversationIcons.menu(row.icon), contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(22.dp))
                    Spacer(Modifier.width(12.dp))
                }
                if (value.choices) {
                    RadioButton(selected = row.checked, onClick = null)
                    Spacer(Modifier.width(16.dp))
                }
                Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
                    Text(row.label + (if (row.checked && !value.choices) "  ✓" else ""),
                        color = if (row.destructive) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface,
                        style = rowStyle)
                    if (row.description.isNotEmpty()) Text(row.description, style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 4.dp))
                }
            }
        }
    }

    @Composable private fun PanelFields(fields: List<Field>) {
        val colors = MaterialTheme.colorScheme
        fields.forEach { field ->
            key(field) {
                Text(field.label, fontSize = 14.sp, color = colors.onSurfaceVariant,
                    modifier = Modifier.padding(start = 4.dp, top = 12.dp, bottom = 4.dp))
                val interactions = remember { MutableInteractionSource() }
                val focused by interactions.collectIsFocusedAsState()
                val errorMessage = field.error
                val borderColor = when {
                    errorMessage.isNotEmpty() -> colors.error
                    focused -> colors.primary
                    else -> colors.outline
                }
                val shape = RoundedCornerShape(14.dp)
                BasicTextField(field.value, onValueChange = { field.value = it; field.error = "" },
                    singleLine = !field.multiline, maxLines = if (field.multiline) 8 else 1, interactionSource = interactions,
                    modifier = Modifier.fillMaxWidth().padding(vertical = 6.dp)
                        .background(colors.background, shape)
                        .border(if (focused) 2.dp else 1.dp, borderColor, shape)
                        .heightIn(min = if (field.multiline) 92.dp else 52.dp).semantics {
                            contentDescription = field.label
                            if (errorMessage.isNotEmpty()) error(errorMessage)
                        }
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                    textStyle = MaterialTheme.typography.bodyLarge.copy(color = colors.onSurface),
                    cursorBrush = SolidColor(colors.primary),
                    decorationBox = { inner -> Box(contentAlignment = Alignment.CenterStart) {
                        if (field.value.isEmpty() && field.secret) Text("入力してください",
                            Modifier.clearAndSetSemantics { }, color = colors.onSurfaceVariant,
                            style = MaterialTheme.typography.bodyLarge)
                        inner()
                    } },
                    visualTransformation = if (field.secret) PasswordVisualTransformation() else VisualTransformation.None,
                    keyboardOptions = KeyboardOptions(keyboardType = if (field.secret) KeyboardType.Password else KeyboardType.Text))
                if (errorMessage.isNotEmpty()) Text(errorMessage, color = colors.error,
                    modifier = Modifier.padding(horizontal = 8.dp).semantics { liveRegion = LiveRegionMode.Polite },
                    style = MaterialTheme.typography.bodyMedium)
            }
        }
    }

}
