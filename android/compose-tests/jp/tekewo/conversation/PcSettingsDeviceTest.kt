package jp.tekewo.conversation

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Runs against a dedicated offline PC fixture reached through adb reverse. */
@RunWith(AndroidJUnit4::class)
class PcSettingsDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun pairedPhoneEditsBothRolesAndRejectsStaleSettings() {
        val args = InstrumentationRegistry.getArguments()
        val port = args.getString("pcPort")?.toIntOrNull()
        val token = args.getString("pcToken")
        assumeTrue("Requires an offline PC fixture and disposable emulator", port != null && !token.isNullOrBlank())
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val endpoint = PcEndpoint.debugLoopback(context, port!!, token!!)
        endpoint.save(context)

        PcClient(endpoint).use { client ->
            val original = client.settings()
            val main = "offline-test"
            val secondary = "offline-test-secondary"
            val standard = "offline-test-standard"
            val mainLabel = original.model(main).label()
            val standardLabel = original.model(standard).label()
            client.saveSettings(original
                .withSelection(false, PcSettings.Selection(secondary, "low", false))
                .withSelection(true, PcSettings.Selection(main, "medium", true)))

            ActivityScenario.launch(MainActivity::class.java).use {
                compose.onNodeWithContentDescription("メニュー").performClick()
                tap("設定")
                tap("PC 接続")
                tap("PC のモデルと応答")
                waitFor("会話用モデル")

                choose("会話用モデル", mainLabel)
                choose("会話用Effort", "high")
                choose("記憶整理用Effort", "既定（モデルに任せる）")
                tap("会話用Fast")
                tap("記憶整理用Fast")
                tap("PC に保存")
                waitFor("PC に保存しました")

                val expectedReply = PcSettings.Selection(main, "high", true)
                val expectedMemory = PcSettings.Selection(main, "", false)
                val saved = client.settings()
                assertEquals(expectedReply, saved.reply())
                assertEquals(expectedMemory, saved.memory())
                compose.onNodeWithText("会話用Fast").assertIsOn()
                compose.onNodeWithText("記憶整理用Fast").assertIsOff()

                choose("記憶整理用モデル", standardLabel)
                compose.onNodeWithText("記憶整理用Effort").assertIsNotEnabled()
                compose.onNodeWithText("記憶整理用Fast").assertIsNotEnabled()
                choose("記憶整理用モデル", mainLabel)

                choose("会話用Effort", "medium")
                val updatedMemory = PcSettings.Selection(main, "low", false)
                client.saveSettings(saved.withSelection(true, updatedMemory))
                tap("PC に保存")
                waitFor("PC の設定が更新されました。", substring = true)
                compose.onNodeWithText("会話用Effort").assertTextContains("medium")
                assertEquals(expectedReply, client.settings().reply())
                assertEquals(updatedMemory, client.settings().memory())

                tap("変更を取り消して再読み込み")
                waitFor("PC から再読み込み")
                compose.onNodeWithText("会話用Effort").assertTextContains("high")
                compose.onNodeWithText("記憶整理用Effort").assertTextContains("low")

                client.saveSettings(client.settings().withSelection(false, PcSettings.Selection(main, "xhigh", true)))
                compose.waitUntil(25_000) {
                    compose.onAllNodes(hasText("会話用Effort") and hasText("xhigh")).fetchSemanticsNodes().isNotEmpty()
                }
                compose.onNodeWithText("会話用Effort").performScrollTo().assertIsDisplayed()

                val agy = PcSettings.Selection("agy:test-low", "", false)
                val agyLabel = original.model(agy.model()).label()
                tap("記憶整理用モデル")
                compose.onNodeWithText(agyLabel).assertDoesNotExist()
                tap(mainLabel)
                choose("会話用モデル", agyLabel)
                compose.onNodeWithText("会話用Effort").assertDoesNotExist()
                compose.onNodeWithText("会話用Fast").assertDoesNotExist()
                tap("PC に保存")
                waitFor("PC に保存しました")
                assertEquals(agy, client.settings().reply())
                assertEquals(updatedMemory, client.settings().memory())
                choose("会話用モデル", mainLabel)
                tap("PC に保存")
                waitFor("PC に保存しました")
                assertEquals(main, client.settings().reply().model())
            }
        }
    }

    private fun waitFor(text: String, substring: Boolean = false) {
        compose.waitUntil(20_000) { compose.onAllNodesWithText(text, substring = substring).fetchSemanticsNodes().isNotEmpty() }
    }

    private fun tap(text: String) = compose.onNodeWithText(text).performScrollTo().performClick()

    private fun choose(label: String, option: String) {
        tap(label)
        tap(option)
    }
}
