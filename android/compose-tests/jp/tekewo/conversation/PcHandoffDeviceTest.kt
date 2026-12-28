package jp.tekewo.conversation

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.ByteArrayInputStream
import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Runs only on a disposable Debug emulator with adb reverse to an offline PC fixture. */
@RunWith(AndroidJUnit4::class)
class PcHandoffDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun handoffKeepsDataAndSendsFromThePhoneUi() {
        val args = InstrumentationRegistry.getArguments()
        val port = args.getString("pcPort")?.toIntOrNull()
        val token = args.getString("pcToken")
        assumeTrue("Requires an offline PC fixture and disposable emulator", port != null && !token.isNullOrBlank())
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val endpoint = PcEndpoint.debugLoopback(context, port!!, token!!)
        endpoint.save(context)
        System.loadLibrary("conversation")
        val registry = PersonRegistry(context.filesDir)
        val document = PersonDocument.named("引き継ぎ試験の人物")
        val person = registry.stage(document, null)
        val contents = ByteArray(145_000) { ('a'.code + it % 26).toByte() }
        val originalDraft = "引き継ぎ前の下書き"
        val ref: AttachmentFiles.Ref
        synchronized(MainActivity.storeGate) {
            assertEquals("", MainActivity.nativeSwitchPerson(person.directory.absolutePath.toByteArray(),
                document.importPayload(person.id).toString().toByteArray()))
            registry.commit(person)
            ref = AttachmentFiles.save(person.directory, "引き継いだ添付.txt", "txt", ByteArrayInputStream(contents))
            assertTrue(MainActivity.nativeAddMessage("user".toByteArray(), "雨の日は家にいたい\n${ref.markdown()}".toByteArray()) > 0)
            assertTrue(MainActivity.nativeAddMessage("assistant".toByteArray(), "移行前の返信".toByteArray()) > 0)
            PersonState.save(person.directory, JSONObject().put("draft", originalDraft).put("attachments", ""))
        }
        ActivityScenario.launch(MainActivity::class.java).use { activity ->
            compose.onNodeWithContentDescription("メニュー").performClick()
            compose.onNodeWithText("設定").performClick()
            compose.onNodeWithText("PC 接続").performClick()
            compose.onNodeWithText("この人物を PC に引き継ぐ").performClick()
            compose.onNodeWithText("引き継ぎを開始").performClick()
            compose.waitUntil(90_000) { PcHandoff(context).get(person.id)?.active() == true }
            compose.waitUntil(20_000) { compose.onAllNodesWithText("移行前の返信", substring = true).fetchSemanticsNodes().isNotEmpty() }
            val input = compose.onNodeWithContentDescription("メッセージ入力")
            input.assertTextContains(originalDraft, substring = true)
            PcClient(endpoint).use { client ->
                val status = client.call(person.id, "profile_status")
                assertEquals(2, status.getInt("message_count"))
                assertTrue(status.getBoolean("selected"))
                val encrypted = client.download(person.id, "media/${ref.fileName}")
                val key = ImageVault.keys.get(person.directory, false)
                try { assertArrayEquals(contents, DataVault.open(key, person.id, "file", "media/${ref.fileName}", encrypted)) }
                finally { key.fill(0) }
            }
            input.performTextClearance()
            val newMessage = "引き継いだ後のスマートフォンからの会話"
            input.performTextInput(newMessage)
            compose.onNodeWithContentDescription("送信").performClick()
            compose.waitUntil(25_000) { compose.onAllNodes(hasText("覚えておくよ。", substring = true)).fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithText("そうだね。覚えておくよ。", substring = true).assertIsDisplayed()
            PcClient(endpoint).use { client ->
                val remote = client.history(person.id, -1).getJSONArray("messages")
                assertEquals(newMessage, remote.getJSONObject(remote.length() - 2).getString("text"))
                assertEquals(4, remote.length())
            }
            activity.recreate()
            compose.waitUntil(20_000) { compose.onAllNodes(hasText("覚えておくよ。", substring = true)).fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithText("そうだね。覚えておくよ。", substring = true).assertIsDisplayed()
            assertEquals(originalDraft, PersonState.load(person.directory).getString("draft"))
            assertTrue(File(person.directory, "conversation.sqlite3").isFile)
        }
    }
}
