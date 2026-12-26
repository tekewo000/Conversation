package jp.tekewo.conversation

import androidx.activity.ComponentActivity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.hasScrollToIndexAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.sp
import android.view.View
import android.view.InputDevice
import android.view.MotionEvent
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inspector.WindowInspector
import androidx.lifecycle.Lifecycle
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ComposeUiTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    private lateinit var ui: ComposeUi
    private var menus = 0
    private var sends = 0
    private val pages = mutableListOf<Int>()

    private fun install() {
        ui = ComposeUi(compose.activity, { menus++ }, { sends++ }, { pages.add(it) })
    }

    private fun messageLayout(message: String): TextLayoutResult {
        val layouts = mutableListOf<TextLayoutResult>()
        compose.onNodeWithText(message).performSemanticsAction(SemanticsActions.GetTextLayoutResult) {
            assertTrue(it(layouts))
        }
        return layouts.single()
    }

    private fun assertFontSize(message: String, size: Int) {
        assertEquals(size.sp, messageLayout(message).layoutInput.style.fontSize)
    }

    @Test fun japaneseReplyKeepsItsLineStartsAndFontAcrossDialogueAndHistory() {
        val reply = "今日は駅前の本屋まで歩いてみない？\n帰りはカフェに寄ろう。"
        compose.runOnUiThread {
            install()
            ui.personName = "小春"
            ui.setMessages("""{"first":0,"total":1,"messages":[{"id":1,"role":"assistant","text":${org.json.JSONObject.quote(reply)}}]}""")
        }
        val dialogue = messageLayout(reply)
        assertEquals(16.sp, dialogue.layoutInput.style.fontSize)
        assertTrue(dialogue.lineCount >= 2)
        assertEquals(dialogue.getLineLeft(0), dialogue.getLineLeft(dialogue.lineCount - 1), 1f)
        val portrait = compose.onNodeWithContentDescription("小春のプロフィールを見る")
        val originalHeight = portrait.fetchSemanticsNode().boundsInRoot.height
        compose.runOnIdle { ui.fullscreenTextSize = 28 }
        assertFontSize(reply, 28)
        assertTrue(portrait.fetchSemanticsNode().boundsInRoot.height < originalHeight)
        compose.runOnIdle { ui.fullscreenTextSize = 12; ui.textSize = 22 }
        assertFontSize(reply, 12)
        compose.onNodeWithContentDescription("チャットに切り替え").performClick()
        val history = messageLayout(reply)
        assertEquals(22.sp, history.layoutInput.style.fontSize)
        assertEquals(dialogue.layoutInput.style.fontFamily, history.layoutInput.style.fontFamily)
        assertTrue(!history.hasVisualOverflow)
        compose.onNodeWithContentDescription("全画面に切り替え").performClick()
        assertFontSize(reply, 12)
    }

    @Test fun displayPreviewShowsBothSidesOfTheConversation() {
        compose.runOnUiThread {
            install()
            ui.showRoot(ComposeUi.Panel("表示設定").apply {
                key = "display"
                displaySettings = ComposeUi.DisplaySettings(
                    ComposeUi.Setting("全画面の文字サイズ", 12, 28, 16) {},
                    ComposeUi.Setting("チャットの文字サイズ", 16, 28, 16) {},
                    ComposeUi.Setting("メッセージの間隔", 8, 24, 12) {})
            })
        }
        compose.onNodeWithText("おかえり。今日どうだった？").assertIsDisplayed()
        compose.onNodeWithText("聞いてほしいことがあるよ。").assertIsDisplayed()
        assertFontSize("おかえり。今日どうだった？", 16)
        compose.onNodeWithContentDescription("全画面の文字サイズ")
            .performSemanticsAction(SemanticsActions.SetProgress) { it(13f) }
        assertFontSize("雨が上がったら、少し歩いてみない？", 13)
        assertFontSize("おかえり。今日どうだった？", 16)
        compose.onNodeWithContentDescription("チャットの文字サイズ")
            .performSemanticsAction(SemanticsActions.SetProgress) { it(24f) }
        assertFontSize("聞いてほしいことがあるよ。", 24)
        assertFontSize("雨が上がったら、少し歩いてみない？", 13)
    }

    @Test fun returningFromPagePreservesParentScrollAndTheChatDraft() {
        compose.runOnUiThread {
            install(); ui.enabled = true; ui.draft = "保存しておく下書き"
            val root = ComposeUi.Panel("管理")
            root.key = "management"
            repeat(40) { index -> root.rows.add(ComposeUi.Row("項目$index", {})) }
            root.rows.add(ComposeUi.Row("体験を開く", {
                ui.showPage(ComposeUi.Panel("体験の詳細").apply { key = "detail"; message = "体験の本文" })
            }))
            ui.showRoot(root)
        }
        compose.onNodeWithContentDescription("メッセージ入力").assertDoesNotExist()
        compose.onNodeWithText("体験を開く").performScrollTo().performClick()
        compose.onNodeWithText("体験の本文").assertIsDisplayed()
        compose.onNodeWithContentDescription("戻る").performClick()
        compose.onNodeWithText("体験を開く").assertIsDisplayed()
        compose.onNodeWithContentDescription("戻る").performClick()
        compose.onNodeWithContentDescription("メッセージ入力").assertTextEquals("保存しておく下書き")
    }

    @Test fun cancelledSecretPanelClearsItsDraftAndKeepsTheParentPage() {
        lateinit var token: ComposeUi.Field
        compose.runOnUiThread {
            install()
            ui.showRoot(ComposeUi.Panel("設定").apply { key = "settings" })
            val secret = ComposeUi.Panel("秘密の入力").apply { secure = true }
            token = ComposeUi.Field("トークン", true)
            secret.fields.add(token)
            ui.show(secret)
        }
        compose.onNodeWithContentDescription("トークン").performTextInput("synthetic-secret")
        compose.onNodeWithText("閉じる").performClick()
        compose.onNodeWithText("設定").assertIsDisplayed()
        compose.runOnIdle { assertEquals("", token.value) }
    }

    @Test fun sendHasNoSeparateLongPressAction() {
        compose.runOnUiThread {
            install(); ui.enabled = true; ui.draft = "おはよう\n（眠たそう）"
        }
        val send = compose.onNodeWithContentDescription("送信")
        send.assert(SemanticsMatcher.keyNotDefined(SemanticsActions.OnLongClick))
        send.performClick()
        compose.runOnIdle { assertEquals(1, sends); ui.sending = true }
        compose.onNodeWithContentDescription("送信").assertIsNotEnabled()
    }

    @Test fun dialogueShowsTheLatestTurnAndHistoryPreservesTheDraft() {
        compose.runOnUiThread {
            install()
            ui.enabled = true
            ui.personName = "紬"
            ui.draft = "雨の音"
            ui.setMessages("""{"first":0,"total":3,"messages":[{"id":1,"role":"assistant","text":"窓ぎわでいい？"},{"id":2,"role":"user","text":"うん、ここがいい。"},{"id":3,"role":"assistant","text":"もう少しだけ、ここにいない？"}]}""")
        }
        compose.onNodeWithText("窓ぎわでいい？").assertDoesNotExist()
        compose.onNodeWithText("もう少しだけ、ここにいない？").assertIsDisplayed()
        compose.onNodeWithContentDescription("チャットに切り替え").performClick()
        compose.onNodeWithText("窓ぎわでいい？").assertIsDisplayed()
        compose.onNodeWithText("うん、ここがいい。").assertIsDisplayed()
        compose.onNodeWithContentDescription("全画面に切り替え").performClick()
        compose.onNodeWithText("窓ぎわでいい？").assertDoesNotExist()
        compose.onNodeWithContentDescription("メッセージ入力").assertTextEquals("雨の音")
        compose.runOnIdle { assertEquals(listOf(-1), pages) }
    }

    @Test fun sceneAndMetaNotesAreShownWithoutAnAssistantReplyOrTyping() {
        compose.runOnUiThread {
            install()
            ui.setMessages("""{"first":0,"total":2,"messages":[{"id":1,"role":"user","text":"雨が降り始めた","annotation":"scene"},{"id":2,"role":"user","text":"静かな雰囲気で進める","annotation":"meta"}]}""")
        }
        compose.onNodeWithText("メタ · 返信なし").assertIsDisplayed()
        compose.onNodeWithContentDescription("チャットに切り替え").performClick()
        compose.onNodeWithText("情景 · 返信なし").assertIsDisplayed()
        compose.onNodeWithText("メタ · 返信なし").assertIsDisplayed()
        compose.onNodeWithText("雨が降り始めた").assertIsDisplayed()
        compose.onNodeWithContentDescription("返答を入力中").assertDoesNotExist()
    }

    @Test fun typingKeepsTheReplyThroughSaveAndEmotionUpdate() {
        fun page(emotion: String, reply: Boolean) = """{"first":0,"total":${if (reply) 2 else 1},"assistant_emotion":"$emotion","messages":[{"id":1,"role":"user","text":"こんにちは"}${if (reply) ",{\"id\":2,\"role\":\"assistant\",\"text\":\"返答です\"}" else ""}]}"""
        compose.runOnUiThread {
            install()
            ui.personName = "小春"
            ui.onIcon = Runnable {}
            ui.setMessages(page("穏やか", false))
            ui.beginReply()
        }
        compose.onNodeWithContentDescription("返答を入力中").assertIsDisplayed()
        val avatar = compose.onNodeWithContentDescription("小春のプロフィールを見る")
        val avatarId = avatar.assertIsDisplayed().fetchSemanticsNode().id
        compose.onNodeWithText("穏やか").assertDoesNotExist()
        compose.runOnUiThread { ui.streaming = "返答です" }
        compose.waitUntil(5_000) { compose.onAllNodes(hasText("返答です")).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithContentDescription("返答を入力中").assertDoesNotExist()
        val body = compose.onNodeWithText("返答です").fetchSemanticsNode().id
        compose.runOnUiThread { ui.setMessages(page("嬉しい", true), true) }
        compose.onNodeWithText("返答です").assertIsDisplayed()
        compose.runOnIdle { assertEquals("", ui.streaming) }
        assertEquals(body, compose.onNodeWithText("返答です").fetchSemanticsNode().id)
        assertEquals(avatarId, avatar.fetchSemanticsNode().id)
        compose.onNodeWithText("嬉しい").assertIsDisplayed()
        compose.runOnUiThread { ui.setMessages(page("ほっとした", true)) }
        compose.onNodeWithText("ほっとした").assertIsDisplayed()
        compose.onNodeWithText("嬉しい").assertDoesNotExist()
        assertEquals(body, compose.onNodeWithText("返答です").fetchSemanticsNode().id)
    }

    @Test fun cancellingAnEmptyReplyRemovesTypingAndLeavesTheConversation() {
        compose.runOnUiThread {
            install()
            ui.setMessages("""{"first":0,"total":1,"messages":[{"id":1,"role":"user","text":"こんにちは"}]}""")
            ui.beginReply()
        }
        compose.onNodeWithContentDescription("返答を入力中").assertIsDisplayed()
        compose.runOnUiThread { ui.cancelReply() }
        compose.onNodeWithContentDescription("返答を入力中").assertDoesNotExist()
        compose.onNodeWithText("こんにちは").assertIsDisplayed()
    }

    @Test fun chatStaysOpenFromSendThroughStreamingAndSave() {
        compose.runOnUiThread {
            ui = ComposeUi(compose.activity, {}, { ui.beginReply() }, {})
            ui.personName = "小春"
            ui.enabled = true
            ui.draft = "おはよう"
        }
        compose.onNodeWithText("チャット").performClick()
        compose.onNodeWithText("最初のひとことをどうぞ").assertIsDisplayed()
        compose.onNodeWithContentDescription("送信").performClick()
        compose.onNodeWithContentDescription("返答を入力中").assertIsDisplayed()
        compose.runOnIdle {
            ui.draft = ""
            ui.setMessages("""{"first":0,"total":1,"messages":[{"id":1,"role":"user","text":"おはよう"}]}""")
            ui.scrollToLatest()
            ui.streaming = "今日は"
        }
        compose.onNodeWithText("おはよう").assertIsDisplayed()
        compose.onNodeWithText("今日は").assertIsDisplayed()
        compose.runOnIdle {
            ui.setMessages("""{"first":0,"total":2,"messages":[{"id":1,"role":"user","text":"おはよう"},{"id":2,"role":"assistant","text":"今日はいい天気だね。"}]}""", replySaved = true)
        }
        compose.onNodeWithText("今日はいい天気だね。").assertIsDisplayed()
        compose.onNodeWithText("おはよう").assertIsDisplayed()
        compose.onNodeWithText("全画面").assertIsDisplayed()
        compose.runOnIdle { assertTrue(ui.initiativeAvailable) }
    }

    @Test fun streamingDoesNotPullTheReaderBackToTheBottom() {
        val messages = (1..20).joinToString(",") { """{"id":$it,"role":"user","text":"過去の会話 $it"}""" }
        compose.runOnUiThread {
            install()
            ui.setMessages("""{"first":0,"total":20,"messages":[$messages]}""")
            ui.beginReply()
            ui.streaming = "受信中"
        }
        compose.onNodeWithContentDescription("チャットに切り替え").performClick()
        val list = compose.onNode(hasScrollToIndexAction())
        list.performScrollToIndex(1)
        compose.runOnIdle { assertTrue(!ui.initiativeAvailable) }
        val before = list.fetchSemanticsNode().config[SemanticsProperties.VerticalScrollAxisRange].value()
        assertTrue(before >= 1f)
        compose.runOnUiThread { ui.streaming = "受信中の続き" }
        assertEquals(before, list.fetchSemanticsNode().config[SemanticsProperties.VerticalScrollAxisRange].value(), 0.01f)
    }

    @Test fun menuIsAtTopRightAndAttachmentButtonIsAtBottomLeft() {
        compose.runOnUiThread { install(); ui.enabled = true }
        val menuControl = compose.onNodeWithContentDescription("メニュー")
        val menu = menuControl.fetchSemanticsNode().boundsInRoot
        val root = compose.onRoot().fetchSemanticsNode().boundsInRoot
        assertTrue(menu.center.x > root.center.x && menu.center.y < root.center.y)
        val attach = compose.onNodeWithContentDescription("メッセージに追加").fetchSemanticsNode().boundsInRoot
        assertTrue(attach.center.x < root.center.x && attach.center.y > root.center.y)
        compose.runOnIdle { ui.personName = "長い会話相手の名前".repeat(6) }
        assertEquals(menu.top, menuControl.fetchSemanticsNode().boundsInRoot.top, 0.5f)
        menuControl.performClick()
        compose.runOnIdle { assertEquals(1, menus) }
    }

    @Test fun chatHeaderShowsThePersonAndOpensMemoryBeforeAnyReplies() {
        var memoryOpens = 0
        compose.runOnUiThread {
            install()
            ui.personName = "小春"
            ui.enabled = true
            ui.onIcon = Runnable { memoryOpens++ }
        }
        compose.onNode(hasText("小春") and hasContentDescription("会話相手のプロフィールを開く"))
            .assertIsDisplayed().performClick()
        compose.onNodeWithText("記憶").assertDoesNotExist()
        compose.runOnIdle { assertEquals(1, memoryOpens) }
    }

    @Test fun markdownRendersForUserAssistantAndStreamingReply() {
        compose.runOnUiThread {
            install()
            ui.setMessages("""{"first":0,"total":2,"messages":[{"id":1,"role":"user","text":"**ユーザーの太字** と `code`"},{"id":2,"role":"assistant","text":"## AIの見出し\n\n- 項目\n\n> 引用\n\n[リンク](https://example.com)\n\n```text\n**コードは原文**\n```"}]}""")
        }
        compose.onNodeWithContentDescription("チャットに切り替え").performClick()
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText("ユーザーの太字", substring = true)).fetchSemanticsNodes()
                .any { it.config[SemanticsProperties.Text].any { text -> !text.text.contains("**") } }
        }
        compose.onNodeWithText("ユーザーの太字", substring = true).assertIsDisplayed()
        val user = compose.onNodeWithText("ユーザーの太字", substring = true).fetchSemanticsNode()
            .config[SemanticsProperties.Text].single()
        assertTrue(user.text.contains("code") && !user.text.contains('`'))
        assertTrue(user.spanStyles.any { it.item.fontWeight == androidx.compose.ui.text.font.FontWeight.Bold })
        compose.onNodeWithText("AIの見出し").assertIsDisplayed()
        compose.onNodeWithText("項目").assertIsDisplayed()
        compose.onNodeWithText("引用").assertIsDisplayed()
        compose.onNodeWithText("リンク").assertIsDisplayed()
        compose.onNodeWithText("**コードは原文**", substring = true).assertIsDisplayed()
        compose.runOnUiThread { ui.streaming = "**途中の返答**" }
        compose.waitUntil(5_000) { compose.onAllNodes(hasText("途中の返答")).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("途中の返答").assertIsDisplayed()
        compose.runOnUiThread { ui.streaming = "**途中の返答が更新**" }
        compose.waitUntil(5_000) { compose.onAllNodes(hasText("途中の返答が更新")).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("途中の返答が更新").assertIsDisplayed()
    }

    @Test fun markdownTableAndEscapedSyntaxAreReadable() {
        compose.runOnUiThread {
            install()
            ui.setMessages("""{"first":0,"total":1,"messages":[{"id":1,"role":"user","text":"| 項目 | 値 |\n| --- | --- |\n| 名前 | 小春 |\n\n1. 番号付き\n\n~~取り消し~~ と \\*そのまま\\*"}]}""")
        }
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText("小春", substring = true)).fetchSemanticsNodes()
                .any { it.config[SemanticsProperties.Text].any { text -> text.text.trim() == "小春" } }
        }
        compose.onNodeWithText("小春", substring = true).assertIsDisplayed()
        compose.onNodeWithText("番号付き").assertIsDisplayed()
        compose.onNodeWithText("取り消し と *そのまま*").assertIsDisplayed()
        val text = compose.onNodeWithText("取り消し と *そのまま*").fetchSemanticsNode()
            .config[SemanticsProperties.Text].single()
        assertTrue(text.spanStyles.any { it.item.textDecoration == androidx.compose.ui.text.style.TextDecoration.LineThrough })
        InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(
            "screencap -p /data/local/tmp/conversation-markdown.png").use {
            java.io.FileInputStream(it.fileDescriptor).readBytes()
        }
    }

    @Test fun chatShowsPortraitsAndKeepsTheFeelingWithTheLatestSavedReply() {
        var memoryOpens = 0
        compose.runOnUiThread {
            install()
            ui.enabled = true
            ui.personName = "小春"
            ui.onIcon = Runnable { memoryOpens++ }
            ui.setMessages("""{"first":0,"total":4,"assistant_emotion":"ほっとして嬉しい","messages":[{"id":1,"role":"user","text":"試合が終わったよ"},{"id":2,"role":"assistant","text":"お疲れさま"},{"id":3,"role":"user","text":"ありがとう"},{"id":4,"role":"assistant","text":"一緒に喜べて嬉しいよ"}]}""")
        }
        compose.onNodeWithContentDescription("チャットに切り替え").performClick()
        val portraits = compose.onAllNodes(hasContentDescription("小春のプロフィールを見る"))
        assertEquals(2, portraits.fetchSemanticsNodes().size)
        portraits[0].assertIsDisplayed().performClick()
        compose.runOnIdle { assertEquals(1, memoryOpens) }
        compose.onNodeWithContentDescription("会話相手のプロフィールを開く").assertIsDisplayed()
        val reply = compose.onNodeWithText("一緒に喜べて嬉しいよ").assertIsDisplayed()
        val sent = compose.onNodeWithText("ありがとう").assertIsDisplayed()
        val feeling = compose.onNodeWithText("ほっとして嬉しい").assertIsDisplayed()
        assertEquals(1, compose.onAllNodes(hasText("ほっとして嬉しい")).fetchSemanticsNodes().size)
        val latestPortrait = portraits.fetchSemanticsNodes().maxBy { it.boundsInRoot.top }.boundsInRoot
        val feelingBounds = feeling.fetchSemanticsNode().boundsInRoot
        assertTrue(feelingBounds.top >= latestPortrait.bottom)
        assertEquals(latestPortrait.center.x, feelingBounds.center.x, 1f)
        val rootCenter = compose.onRoot().fetchSemanticsNode().boundsInRoot.center.x
        assertTrue(reply.fetchSemanticsNode().boundsInRoot.center.x < rootCenter)
        assertTrue(sent.fetchSemanticsNode().boundsInRoot.center.x > rootCenter)
        assertFontSize("一緒に喜べて嬉しいよ", 16)
        InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(
            "screencap -p /data/local/tmp/conversation-avatar-chat.png").use {
            java.io.FileInputStream(it.fileDescriptor).readBytes()
        }
        compose.runOnUiThread { ui.beginReply() }
        compose.onNodeWithContentDescription("全画面に切り替え").assertIsDisplayed()
        val typing = compose.onNodeWithContentDescription("返答を入力中").assertIsDisplayed()
        assertTrue(feeling.fetchSemanticsNode().boundsInRoot.bottom <= typing.fetchSemanticsNode().boundsInRoot.top)
        compose.runOnUiThread {
            ui.cancelReply()
            ui.setMessages("""{"first":0,"total":2,"assistant_emotion":"ほっとして嬉しい","messages":[{"id":2,"role":"assistant","text":"お疲れさま"}]}""")
        }
        compose.onNodeWithText("お疲れさま").assertIsDisplayed()
        feeling.assertDoesNotExist()
    }

    @Test fun noPersonDisablesComposerButLeavesMenuAvailable() {
        compose.runOnUiThread { install() }
        compose.onNodeWithContentDescription("メッセージ入力").assertIsNotEnabled()
        compose.onNodeWithContentDescription("送信").assertIsNotEnabled()
        compose.onNodeWithContentDescription("メニュー").performClick()
        compose.runOnIdle {
            assertEquals(1, menus)
            assertEquals(0, sends)
        }
    }

    @Test fun busyReplyAllowsDraftEditingAndPreventsAnotherSend() {
        compose.runOnUiThread {
            install()
            ui.enabled = true
            ui.sending = true
        }
        compose.onNodeWithContentDescription("メッセージ入力")
            .assertIsEnabled().performTextInput("次に聞くこと 😀")
        compose.onNodeWithContentDescription("送信").assertIsNotEnabled()
        compose.runOnIdle {
            assertEquals("次に聞くこと 😀", ui.draft)
            assertEquals(0, sends)
            ui.sending = false
        }
        compose.onNodeWithContentDescription("送信").assertIsEnabled().performClick()
        compose.runOnIdle { assertEquals(1, sends) }
    }

    @Test fun rapidJapaneseImeEditsUseTheClearedDraftBeforeTheNextFrame() {
        compose.runOnUiThread { install(); ui.enabled = true }
        val input = compose.onNodeWithContentDescription("メッセージ入力")
        input.performClick().assertIsFocused().performTextInput("送信済み")
        compose.runOnIdle {
            val connection = checkNotNull(compose.activity.currentFocus?.onCreateInputConnection(EditorInfo()))
            ui.draft = ""
            assertTrue(connection.setComposingText("へ", 1))
            assertTrue(connection.setComposingText("へん", 1))
            assertTrue(connection.setComposingText("へんかん", 1))
            assertTrue(connection.commitText("変換", 1))
            assertTrue(connection.commitText("できた", 1))
            assertEquals("変換できた", ui.draft)
        }
    }

    @OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)
    @Test fun undoCannotRestoreAPreviousDraftAfterItIsReplaced() {
        compose.runOnUiThread { install(); ui.enabled = true }
        val input = compose.onNodeWithContentDescription("メッセージ入力")
        input.performClick().performTextInput("前の人物の下書き")
        compose.runOnIdle { ui.draft = "次の人物の下書き" }
        input.performKeyInput {
            keyDown(Key.CtrlLeft)
            pressKey(Key.Z)
            keyUp(Key.CtrlLeft)
        }
        compose.runOnIdle { assertEquals("次の人物の下書き", ui.draft) }
    }

    @Test fun whitespaceDraftCannotBeSent() {
        compose.runOnUiThread {
            install()
            ui.enabled = true
            ui.draft = " \n　"
        }
        compose.onNodeWithContentDescription("送信").assertIsNotEnabled()
        compose.runOnIdle { assertEquals(0, sends) }
    }

    @Test fun panelActionRunsOnceAndDismissesItsPanel() {
        var actions = 0
        compose.runOnUiThread {
            install()
            val panel = ComposeUi.Panel("操作の確認")
            panel.rows.add(ComposeUi.Row("人物を追加", { actions++ }))
            ui.show(panel)
        }
        compose.onNodeWithText("人物を追加").performClick()
        compose.onNodeWithText("操作の確認").assertDoesNotExist()
        compose.runOnIdle { assertEquals(1, actions) }
    }

    @Test fun sheetConfirmationIsVisibleAndRunsOnlyWhenConfirmed() {
        var confirmed = 0
        compose.runOnUiThread {
            install()
            val panel = ComposeUi.Panel("過去の記憶を階層に整理")
            panel.sheet = true
            panel.message = "保存済みの会話を整理します。"
            panel.confirmLabel = "整理する"
            panel.confirm = Runnable { confirmed++; ui.hide() }
            ui.show(panel)
        }
        compose.onNodeWithText("整理する").assertIsDisplayed().assertIsEnabled()
        compose.runOnIdle { assertEquals(0, confirmed) }
        compose.onNodeWithText("整理する").performClick()
        compose.runOnIdle { assertEquals(1, confirmed) }
        compose.onNodeWithText("過去の記憶を階層に整理").assertDoesNotExist()
    }

    @Test fun sheetCloseButtonDismissesAndNotifiesItsOwner() {
        var dismissals = 0
        compose.runOnUiThread {
            install()
            val panel = ComposeUi.Panel("人物のメニュー")
            panel.sheet = true
            panel.onDismiss = Runnable { dismissals++ }
            panel.rows.add(ComposeUi.Row("人物を追加", {}))
            ui.show(panel)
        }
        compose.onNodeWithContentDescription("閉じる").performClick()
        compose.onNodeWithText("人物のメニュー").assertDoesNotExist()
        compose.runOnIdle { assertEquals(1, dismissals) }
    }

    @Test fun backDismissesSheetOnceAndComposerRemainsUsable() {
        var dismissals = 0
        compose.runOnUiThread {
            install()
            ui.enabled = true
            val panel = ComposeUi.Panel("戻る操作の確認")
            panel.sheet = true
            panel.onDismiss = Runnable { dismissals++ }
            panel.rows.add(ComposeUi.Row("会話", {}))
            ui.show(panel)
        }
        compose.onNodeWithText("戻る操作の確認").assertIsDisplayed()
        assertTrue(InstrumentationRegistry.getInstrumentation().uiAutomation.performGlobalAction(
            android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText("戻る操作の確認")).fetchSemanticsNodes().isEmpty()
        }
        compose.onNodeWithText("戻る操作の確認").assertDoesNotExist()
        compose.runOnIdle {
            assertEquals(1, dismissals)
            assertEquals(Lifecycle.State.RESUMED, compose.activity.lifecycle.currentState)
        }
        compose.onNodeWithContentDescription("メッセージ入力")
            .assertIsEnabled().performClick().assertIsFocused().performTextInput("戻ったあとも入力できる")
        compose.runOnIdle { assertEquals("戻ったあとも入力できる", ui.draft) }
    }

    @Test fun pureSheetDoesNotCreateAnotherNativeWindow() {
        compose.runOnUiThread {
            install()
            val panel = ComposeUi.Panel("小さなメニュー")
            panel.sheet = true
            panel.rows.add(ComposeUi.Row("会話", {}))
            ui.show(panel)
        }
        compose.onNodeWithText("小さなメニュー").assertIsDisplayed()
        compose.runOnIdle {
            val roots = WindowInspector.getGlobalWindowViews().filter {
                it.visibility == View.VISIBLE && it.isAttachedToWindow
            }
            android.util.Log.i("ComposeUiProbe", "Pure menu native window count=${roots.size}")
            assertEquals("Pure menu must share the activity window", 1, roots.size)
        }
    }

    @Test fun openSheetHidesBackgroundComposerFromAccessibility() {
        compose.runOnUiThread {
            install()
            ui.enabled = true
        }
        compose.onNodeWithContentDescription("メッセージ入力").assertIsEnabled()
        compose.runOnIdle {
            val panel = ComposeUi.Panel("人物の選択")
            panel.sheet = true
            panel.rows.add(ComposeUi.Row("合成の人物", {}))
            ui.show(panel)
        }
        compose.onNodeWithText("人物の選択").assertIsDisplayed()
        compose.onNodeWithContentDescription("メッセージ入力").assertDoesNotExist()
        compose.onNodeWithContentDescription("送信").assertDoesNotExist()
        compose.onNodeWithContentDescription("メニュー").assertDoesNotExist()
        compose.onNodeWithContentDescription("閉じる").performClick()
        compose.onNodeWithContentDescription("メニュー").assertIsDisplayed()
    }

    @OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)
    @Test fun tabAndDpadFocusStayInsideOpenSheet() {
        compose.runOnUiThread {
            install()
            ui.enabled = true
            val panel = ComposeUi.Panel("キー操作のメニュー")
            panel.sheet = true
            panel.rows.add(ComposeUi.Row("会話", {}))
            panel.rows.add(ComposeUi.Row("人物", {}))
            ui.show(panel)
        }
        compose.onNodeWithContentDescription("閉じる").assertIsFocused()
        val menuControl = hasContentDescription("閉じる") or hasText("会話") or hasText("人物")
        for (key in listOf(Key.Tab, Key.DirectionDown)) {
            repeat(8) {
                compose.onRoot().performKeyInput { pressKey(key) }
                compose.onNode(isFocused() and menuControl).assertIsDisplayed()
            }
        }
        compose.onNodeWithContentDescription("メッセージ入力").assertDoesNotExist()
    }

    @Test fun secureSheetRetainsProtectedNativeWindowAndMaskedInput() {
        compose.runOnUiThread {
            install()
            val panel = ComposeUi.Panel("秘密の接続情報")
            panel.sheet = true
            panel.secure = true
            panel.fields.add(ComposeUi.Field("GitHubトークン", true))
            ui.show(panel)
        }
        compose.onNodeWithContentDescription("GitHubトークン")
            .assert(SemanticsMatcher.keyIsDefined(SemanticsProperties.Password))
        compose.runOnIdle {
            val activityRoot = compose.activity.window.decorView.rootView
            val roots = WindowInspector.getGlobalWindowViews().filter {
                it.visibility == View.VISIBLE && it.isAttachedToWindow
            }
            assertEquals("Secure panel retains its native modal window", 2, roots.size)
            val dialog = roots.single { it !== activityRoot }
            val attributes = dialog.layoutParams as WindowManager.LayoutParams
            assertTrue("Secure panel must prevent screenshots", attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
        }
    }

    @Test fun sheetHeaderKeepsPanelOpenButBackdropDismissesExactlyOnce() {
        var dismissals = 0
        compose.runOnUiThread {
            install()
            val panel = ComposeUi.Panel("内側のメニュー")
            panel.sheet = true
            panel.onDismiss = Runnable { dismissals++ }
            panel.rows.add(ComposeUi.Row("会話", {}))
            ui.show(panel)
        }
        compose.onNodeWithText("内側のメニュー").performClick().assertIsDisplayed()
        compose.runOnIdle { assertEquals(0, dismissals) }
        val metrics = compose.activity.resources.displayMetrics
        val downTime = android.os.SystemClock.uptimeMillis()
        val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
        for (action in intArrayOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP)) {
            val event = MotionEvent.obtain(downTime, android.os.SystemClock.uptimeMillis(), action,
                metrics.widthPixels / 2f, metrics.heightPixels / 4f, 0)
            event.source = InputDevice.SOURCE_TOUCHSCREEN
            try { assertTrue(automation.injectInputEvent(event, true)) } finally { event.recycle() }
        }
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText("内側のメニュー")).fetchSemanticsNodes().isEmpty()
        }
        compose.runOnIdle { assertEquals(1, dismissals) }
    }

    @Test fun secretInputIsMaskedAndDoesNotRestoreAfterActivityRecreation() {
        lateinit var tokenField: ComposeUi.Field
        fun showTokenPanel() {
            install()
            val panel = ComposeUi.Panel("接続情報")
            panel.secure = true
            tokenField = ComposeUi.Field("GitHubトークン", true)
            panel.fields.add(tokenField)
            ui.show(panel)
        }
        compose.runOnUiThread { showTokenPanel() }
        compose.onNodeWithContentDescription("GitHubトークン")
            .assert(SemanticsMatcher.keyIsDefined(SemanticsProperties.Password))
            .performTextInput("synthetic-test-secret")
        compose.runOnIdle { assertEquals("synthetic-test-secret", tokenField.value) }
        compose.activityRule.scenario.recreate()
        compose.runOnUiThread { showTokenPanel() }
        compose.onNodeWithContentDescription("GitHubトークン")
            .assert(SemanticsMatcher.keyIsDefined(SemanticsProperties.Password))
        compose.runOnIdle { assertEquals("", tokenField.value) }
    }

    @Test fun japaneseEmojiAndProvisionalReplyAreReadableAsText() {
        compose.runOnUiThread {
            install()
            ui.enabled = true
            ui.setMessages("""{"first":0,"total":1,"messages":[{"id":1,"role":"assistant","text":"こんにちは 😀\n二行目です。"}]}""")
            ui.streaming = "続きを考えています 🐈"
        }
        compose.onNodeWithText("続きを考えています 🐈").assertIsDisplayed()
        compose.onNodeWithContentDescription("チャットに切り替え").performClick()
        compose.onNodeWithText("こんにちは 😀\n二行目です。")
            .assertIsDisplayed().assertTextEquals("こんにちは 😀\n二行目です。")
        compose.onNodeWithText("続きを考えています 🐈").assertIsDisplayed()
        compose.runOnIdle { ui.streaming = "" }
        compose.onNodeWithText("続きを考えています 🐈").assertDoesNotExist()
        compose.onNodeWithText("こんにちは 😀\n二行目です。").assertIsDisplayed()
    }

    @Test fun historyNavigationUsesPageOffsetsAndHidesLatestPartialOnOlderPage() {
        fun page(first: Int): String {
            val records = (first + 1..first + 80).joinToString(",") {
                """{"id":$it,"role":"user","text":"過去の会話 $it"}"""
            }
            return """{"first":$first,"total":160,"messages":[$records]}"""
        }
        compose.runOnUiThread {
            install()
            ui.setMessages(page(80))
        }
        compose.onNodeWithContentDescription("チャットに切り替え").performClick()
        compose.onNode(hasScrollToIndexAction())
            .performScrollToNode(hasText("以前の会話を読む"))
        compose.onNodeWithText("以前の会話を読む").performClick()
        compose.runOnIdle {
            assertEquals(listOf(0), pages)
            ui.setMessages(page(0))
            ui.streaming = "最新ページだけに表示する途中の返答"
        }
        compose.onNodeWithText("最新ページだけに表示する途中の返答").assertDoesNotExist()
        compose.onNodeWithText("過去の会話 80").assertIsDisplayed()
        compose.onNodeWithText("新しい会話へ").performClick()
        compose.runOnIdle {
            assertEquals(listOf(0, 80), pages)
            ui.streaming = ""
            ui.setMessages(page(80))
        }
        compose.onNodeWithText("過去の会話 81").assertIsDisplayed()
    }
}
