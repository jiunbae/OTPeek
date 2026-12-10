package com.otpeek.app

import android.system.Os
import android.system.OsConstants
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/** The rename may have happened: the file can hold either the old or the new bytes. */
class CommitUncertain(cause: Throwable) : java.io.IOException(cause)

/**
 * Small-file replacement that reports every failure. android.util.AtomicFile logs sync and
 * rename failures without throwing, so a caller could delete the previous vault while the
 * pointer still names it.
 */
object DurableFile {
    /** Test hook: runs before each directory fsync, to inject a failure. */
    @androidx.annotation.VisibleForTesting internal var beforeDirectorySync: (() -> Unit)? = null
    fun write(file: File, bytes: ByteArray) {
        val dir = requireNotNull(file.parentFile)
        val temp = File(dir, file.name + ".tmp")
        try {
            FileOutputStream(temp).use { out ->
                out.write(bytes)
                out.flush()
                out.fd.sync()
            }
            Files.move(temp.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } catch (e: Exception) {
            temp.delete()
            throw e
        }
        try {
            syncDirectory(dir)
            if (!file.readBytes().contentEquals(bytes)) throw IOException("Write verification failed")
        } catch (e: Exception) { throw CommitUncertain(e) }
    }

    fun read(file: File): ByteArray = file.readBytes()

    fun delete(file: File) {
        File(file.parentFile, file.name + ".tmp").delete()
        if (file.exists() && !file.delete()) throw IOException("Delete failed")
    }

    /** Makes renames in [dir] durable. Throws if the directory cannot be synced. */
    fun syncDirectory(dir: File) {
        beforeDirectorySync?.invoke()
        val fd = Os.open(dir.absolutePath, OsConstants.O_RDONLY, 0)
        try { Os.fsync(fd) } finally { Os.close(fd) }
    }
}
