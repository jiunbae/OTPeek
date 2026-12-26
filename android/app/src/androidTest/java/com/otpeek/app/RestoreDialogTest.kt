package com.otpeek.app

import android.content.Context
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.material3.MaterialTheme
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test

/** The restore dialog at the largest font size, where its content does not fit. Changes a system setting. */
class RestoreDialogTest {
    @get:Rule val rule = createEmptyComposeRule()
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private var scenario: ActivityScenario<ComponentActivity>? = null
    private var changedFont = false

    private fun fontScale(scale: Float) {
        val output = InstrumentationRegistry.getInstrumentation().uiAutomation
            .executeShellCommand("settings put system font_scale $scale")
        ParcelFileDescriptor.AutoCloseInputStream(output).use { it.readBytes() }
        val deadline = SystemClock.uptimeMillis() + 10000
        while (context.resources.configuration.fontScale != scale && SystemClock.uptimeMillis() < deadline) Thread.sleep(50)
        assertEquals(scale, context.resources.configuration.fontScale)
    }

    @Before fun largeFont() {
        assumeTrue("Emulator fixtures only", android.os.Build.HARDWARE == "ranchu")
        changedFont = true
        fontScale(2f)
    }

    @After fun cleanup() {
        scenario?.close()
        if (changedFont) fontScale(1f)
    }

    @Test fun replacingIsExplainedByTheCheckboxAndOnScreen() {
        var merged: Boolean? = null
        scenario = ActivityScenario.launch(ComponentActivity::class.java).onActivity { activity ->
            activity.setContent {
                MaterialTheme { BackupDialog(export = false, exists = true, onDismiss = {}) { _, _, merge, _ -> merged = merge } }
            }
        }
        val warning = context.getString(R.string.replace_warning)
        val list = rule.onNode(hasScrollToNodeAction())
        val merge = rule.onNode(isToggleable())

        list.performScrollToNode(hasText(context.getString(R.string.master_password)))
        rule.onNodeWithText(context.getString(R.string.master_password)).performTextInput("fixture-master")
        list.performScrollToNode(hasText(context.getString(R.string.backup_password)))
        rule.onNodeWithText(context.getString(R.string.backup_password)).performTextInput("fixture-backup")
        list.performScrollToNode(isToggleable())
        merge.assertIsOn().assert(hasText(context.getString(R.string.merge)))
        rule.onNodeWithText(warning).assertDoesNotExist()

        merge.performClick()
        merge.assertIsOff().assert(SemanticsMatcher.expectValue(
            SemanticsProperties.StateDescription, context.getString(R.string.merge_off, warning)))
        rule.onNodeWithText(warning).assertIsDisplayed()

        rule.onNode(hasText(context.getString(R.string.restore)) and hasClickAction()).performClick()
        rule.runOnIdle { assertEquals(false, merged) }
    }
}
