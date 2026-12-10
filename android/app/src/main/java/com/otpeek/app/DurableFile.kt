package com.otpeek.app

import android.system.Os
import android.system.OsConstants
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * Small-file replacement that reports every failure. android.util.AtomicFile logs sync and
 * rename failures without throwing, so a caller could delete the previous vault while the
 * pointer still names it.
 */
object DurableFile {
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
        syncDirectory(dir)
        if (!file.readBytes().contentEquals(bytes)) throw IOException("Write verification failed")
    }

    fun read(file: File): ByteArray = file.readBytes()

    fun delete(file: File) {
        File(file.parentFile, file.name + ".tmp").delete()
        if (file.exists() && !file.delete()) throw IOException("Delete failed")
    }

    private fun syncDirectory(dir: File) {
        val fd = Os.open(dir.absolutePath, OsConstants.O_RDONLY, 0)
        try { Os.fsync(fd) } finally { Os.close(fd) }
    }
}
