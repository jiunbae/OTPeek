package com.otpeek.app

import android.content.ClipboardManager
import android.content.Context
import android.view.WindowManager
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.text.AnnotatedString
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ApplicationProvider
import org.junit.After
import org.junit.Assert.*
import org.junit.Assume.assumeFalse
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import java.io.File

/** Run on fresh, disposable fixture emulators only; never overwrite an existing vault. */
class UiFlowTest {
    @get:Rule val rule = createAndroidComposeRule<MainActivity>()
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val root get() = File(context.noBackupFilesDir, "otpeek")
    private var createdFixture = false
    @Before fun freshOnly() { assumeFalse("Existing vault; skip fixture UI flow", File(root, "active").exists()) }
    @After fun cleanup() {
        if (createdFixture) {
            rule.runOnUiThread { ClipboardGuard.get(context).clear() }
            rule.activityRule.scenario.close()
            root.deleteRecursively()
        }
    }
    @Test fun manualHotpCopyAndBackgroundLock() {
        assertTrue(rule.activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
        rule.onNodeWithText(context.getString(R.string.master_password)).performScrollTo().performTextInput("fixture-master")
        rule.onNodeWithText(context.getString(R.string.confirm_password)).performScrollTo().performTextInput("fixture-master")
        rule.onNodeWithText(context.getString(R.string.create)).performScrollTo().performClick()
        rule.waitUntil(30000) { File(root, "active").exists() }
        createdFixture = true
        rule.waitUntil(30000) { rule.onAllNodesWithText(context.getString(R.string.add)).fetchSemanticsNodes().isNotEmpty() }
        rule.onNodeWithText(context.getString(R.string.add)).performClick()
        rule.onNodeWithText(context.getString(R.string.secret)).performTextInput("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")
        rule.onNodeWithText(context.getString(R.string.account)).performTextInput("RFC fixture")
        rule.onAllNodes(hasScrollToNodeAction()).onLast().performScrollToNode(hasText("HOTP"))
        rule.onNodeWithText("HOTP").performClick()
        rule.onAllNodesWithText(context.getString(R.string.add)).onLast().performClick()
        rule.waitUntil(30000) { rule.onAllNodesWithText(context.getString(R.string.generate)).fetchSemanticsNodes().isNotEmpty() }
        rule.onNodeWithText(context.getString(R.string.generate)).performScrollTo().performClick()
        rule.waitUntil(30000) { rule.onAllNodesWithText("755224").fetchSemanticsNodes().isNotEmpty() }
        // Screen readers have to tell the buttons of one account from those of another.
        rule.onNodeWithContentDescription(context.getString(R.string.copy_for, "RFC fixture")).assertExists()
        rule.onNodeWithContentDescription(context.getString(R.string.delete_for, "RFC fixture")).assertExists()
        rule.onNodeWithText(context.getString(R.string.copy)).performScrollTo().performClick()
        rule.runOnUiThread {
            val manager = context.getSystemService(ClipboardManager::class.java)
            assertTrue(manager.primaryClipDescription?.extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true)
        }
        rule.activityRule.scenario.moveToState(Lifecycle.State.CREATED)
        rule.activityRule.scenario.moveToState(Lifecycle.State.RESUMED)
        // Android returns no clipboard content until the window has focus, which can follow RESUMED.
        rule.waitUntil(10000) { rule.runOnUiThread { rule.activity.hasWindowFocus() } }
        rule.runOnUiThread { assertEquals("755224", context.getSystemService(ClipboardManager::class.java).primaryClip?.getItemAt(0)?.text?.toString()) }
        rule.onNodeWithText(context.getString(R.string.unlock_title)).assertIsDisplayed()
        rule.onNodeWithText("755224").assertDoesNotExist()
        rule.onNodeWithText(context.getString(R.string.master_password)).performScrollTo().performTextInput("fixture-master")
        rule.onNodeWithText(context.getString(R.string.unlock)).performScrollTo().performClick()
        rule.waitUntil(30000) { rule.onAllNodesWithText("HOTP · 1").fetchSemanticsNodes().isNotEmpty() }
        rule.onNodeWithText(context.getString(R.string.generate_first)).performScrollTo().assertIsDisplayed()
        rule.activityRule.scenario.recreate()
        rule.onNodeWithText(context.getString(R.string.unlock_title)).assertIsDisplayed()
        rule.onNodeWithText("755224").assertDoesNotExist()
        rule.onNodeWithText(context.getString(R.string.master_password)).performScrollTo().performTextInput("fixture-master")
        rule.onNodeWithText(context.getString(R.string.unlock)).performScrollTo().performClick()
        rule.waitUntil(30000) { rule.onAllNodesWithText("HOTP · 1").fetchSemanticsNodes().isNotEmpty() }
        rule.onNodeWithText(context.getString(R.string.generate_first)).performScrollTo().assertIsDisplayed()
        // The question names the account, and only confirming it deletes the account.
        val inDialog = hasAnyAncestor(isDialog())
        val delete = rule.onNodeWithContentDescription(context.getString(R.string.delete_for, "RFC fixture"))
        delete.performScrollTo().performClick()
        rule.onNode(hasText("RFC fixture") and inDialog).assertIsDisplayed()
        rule.onNode(hasText(context.getString(R.string.cancel)) and inDialog).performClick()
        rule.onNode(isDialog()).assertDoesNotExist()
        delete.performScrollTo().performClick()
        rule.onNode(hasText(context.getString(R.string.delete)) and hasClickAction() and inDialog).performClick()
        rule.waitUntil(30000) { rule.onAllNodesWithText(context.getString(R.string.empty)).fetchSemanticsNodes().isNotEmpty() }
        delete.assertDoesNotExist()
    }
    @Test fun manualTotpCopyMatchesRfcCode() {
        rule.onNodeWithText(context.getString(R.string.master_password)).performScrollTo().performTextInput("fixture-master")
        rule.onNodeWithText(context.getString(R.string.confirm_password)).performScrollTo().performTextInput("fixture-master")
        rule.onNodeWithText(context.getString(R.string.create)).performScrollTo().performClick()
        rule.waitUntil(30000) { File(root, "active").exists() }
        createdFixture = true
        rule.waitUntil(30000) { rule.onAllNodesWithText(context.getString(R.string.add)).fetchSemanticsNodes().isNotEmpty() }
        rule.onNodeWithText(context.getString(R.string.add)).performClick()
        rule.onNodeWithText(context.getString(R.string.secret)).performTextInput("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")
        rule.onNodeWithText(context.getString(R.string.account)).performTextInput("RFC TOTP fixture")
        rule.onAllNodesWithText(context.getString(R.string.add)).onLast().performClick()
        rule.waitUntil(30000) { rule.onAllNodesWithText("RFC TOTP fixture", substring = true).fetchSemanticsNodes().isNotEmpty() }
        val manager = context.getSystemService(ClipboardManager::class.java)
        // The app reads the real clock, so retry if a period boundary falls between the
        // expected value, the click and the clipboard read.
        var checked = false
        for (attempt in 0 until 3) {
            while (System.currentTimeMillis() / 1000 % 30 > 15) Thread.sleep(250)
            val period = System.currentTimeMillis() / 30000
            val expected = rfcTotp(period * 30)
            val shown = hasText(expected) or hasText(expected.substring(0, 3) + " " + expected.substring(3))
            rule.waitUntil(10000) {
                rule.onAllNodes(shown).fetchSemanticsNodes().isNotEmpty() || System.currentTimeMillis() / 30000 != period
            }
            if (System.currentTimeMillis() / 30000 != period) continue
            rule.onNodeWithText(context.getString(R.string.copy)).performScrollTo().performClick()
            var clip: String? = null
            var sensitive = false
            rule.runOnUiThread {
                sensitive = manager.primaryClipDescription?.extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true
                clip = manager.primaryClip?.getItemAt(0)?.text?.toString()
            }
            if (System.currentTimeMillis() / 30000 != period) continue
            assertTrue(sensitive)
            assertEquals(expected, clip)
            checked = true
            break
        }
        assertTrue("Clock crossed a TOTP period on every attempt", checked)
    }

    /** RFC 6238 SHA1 test key "12345678901234567890", computed independently of the Rust core. */
    private fun rfcTotp(epochSeconds: Long): String {
        val mac = javax.crypto.Mac.getInstance("HmacSHA1")
        mac.init(javax.crypto.spec.SecretKeySpec("12345678901234567890".toByteArray(), "HmacSHA1"))
        val h = mac.doFinal(java.nio.ByteBuffer.allocate(8).putLong(epochSeconds / 30).array())
        val o = h.last().toInt() and 15
        val v = ((h[o].toInt() and 0x7f) shl 24) or ((h[o + 1].toInt() and 0xff) shl 16) or
            ((h[o + 2].toInt() and 0xff) shl 8) or (h[o + 3].toInt() and 0xff)
        return String.format(java.util.Locale.ROOT, "%06d", v % 1_000_000)
    }

    @Test fun draftPasswordIsDiscardedOnRecreation() {
        rule.onNodeWithText(context.getString(R.string.master_password)).performScrollTo().performTextInput("fixture-draft")
        rule.activityRule.scenario.recreate()
        rule.onNodeWithText(context.getString(R.string.master_password))
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.EditableText, AnnotatedString("")))
        assertFalse(File(root, "active").exists())
    }
}
