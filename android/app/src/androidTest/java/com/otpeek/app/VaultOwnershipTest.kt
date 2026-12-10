package com.otpeek.app

import android.content.ComponentName
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ActivityInfo
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.otpeek.HashAlgorithm
import java.io.File
import java.util.UUID

/** Review fixes for PR #68: durable pointer commits and a single vault owner. */
@RunWith(AndroidJUnit4::class)
class VaultOwnershipTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private fun fixtureContext(dir: File) = object : ContextWrapper(context) {
        override fun getNoBackupFilesDir() = dir
    }

    @Test fun failedPointerCommitKeepsPreviousVault() {
        val dir = File(context.noBackupFilesDir, "fixture-${UUID.randomUUID()}").apply { mkdirs() }
        val repo = VaultRepository(fixtureContext(dir))
        try {
            repo.create("fixture-master")
            repo.addManual("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ", "RFC", "kept", false, HashAlgorithm.SHA1, 6u, 30u, 0uL)
            val pointer = File(dir, "otpeek/active").readText()
            // A directory in the temp file's place makes the pointer write fail.
            File(dir, "otpeek/active.tmp/blocker").mkdirs()
            assertThrows(Exception::class.java) {
                repo.addUri("otpauth://totp/RFC:added?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=RFC")
            }
            assertEquals(pointer, File(dir, "otpeek/active").readText())
            assertTrue(File(dir, "otpeek/$pointer/vault.otpvault").isFile)
            // Only the previous vault remains; the staged directory was discarded.
            assertEquals(listOf(pointer), File(dir, "otpeek").listFiles()!!.filter { it.isDirectory && it.name != "active.tmp" }.map { it.name })
            repo.lock()
            val reopened = VaultRepository(fixtureContext(dir))
            try {
                reopened.open("fixture-master")
                assertEquals(listOf("kept"), reopened.rows(0).map { it.name })
            } finally { reopened.lock() }
        } finally { repo.lock(); dir.deleteRecursively() }
    }

    @Test fun failureAfterPointerRenameLocksAndKeepsBothVaults() {
        val dir = File(context.noBackupFilesDir, "fixture-${UUID.randomUUID()}").apply { mkdirs() }
        val repo = VaultRepository(fixtureContext(dir))
        try {
            repo.create("fixture-master")
            repo.addManual("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ", "RFC", "kept", false, HashAlgorithm.SHA1, 6u, 30u, 0uL)
            val before = File(dir, "otpeek/active").readText()
            DurableFile.beforeDirectorySync = { throw java.io.IOException("injected directory fsync failure") }
            try {
                assertThrows(CommitUncertain::class.java) {
                    repo.addUri("otpauth://totp/RFC:added?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=RFC")
                }
                // While the pointer cannot be made durable, unlocking (writable access) is refused.
                assertThrows(java.io.IOException::class.java) { repo.open("fixture-master") }
                assertFalse(repo.unlocked)
            } finally { DurableFile.beforeDirectorySync = null }
            // No further writes through the old client.
            assertFalse(repo.unlocked)
            val after = File(dir, "otpeek/active").readText()
            assertNotEquals(before, after)
            assertTrue(File(dir, "otpeek/$before/vault.otpvault").isFile)
            assertTrue(File(dir, "otpeek/$after/vault.otpvault").isFile)
            repo.open("fixture-master")
            assertEquals(listOf("added", "kept"), repo.rows(0).map { it.name }.sorted())
        } finally { DurableFile.beforeDirectorySync = null; repo.lock(); dir.deleteRecursively() }
    }

    @Test fun durableWriteReplacesAndVerifies() {
        val dir = File(context.cacheDir, "durable-${UUID.randomUUID()}").apply { mkdirs() }
        try {
            val file = File(dir, "pointer")
            DurableFile.write(file, "first".toByteArray())
            DurableFile.write(file, "second".toByteArray())
            assertEquals("second", file.readText())
            assertFalse(File(dir, "pointer.tmp").exists())
            DurableFile.delete(file)
            assertFalse(file.exists())
        } finally { dir.deleteRecursively() }
    }

    @Test fun mainActivityIsSingleTask() {
        val info = context.packageManager.getActivityInfo(ComponentName(context, MainActivity::class.java), 0)
        assertEquals(ActivityInfo.LAUNCH_SINGLE_TASK, info.launchMode)
    }
}
