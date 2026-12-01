package com.nova.nova_local_ai

import android.app.ActivityManager
import android.content.Context
import android.os.StatFs
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.system.StructStat
import java.io.FileDescriptor
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.security.MessageDigest
import org.apache.commons.compress.archivers.tar.TarArchiveInputStream
import org.apache.commons.compress.archivers.tar.TarConstants
import org.apache.commons.compress.compressors.bzip2.BZip2CompressorInputStream

/** Failure reported to Dart as `PlatformException(code, message)`; the codes match the iOS plugin. */
class LocalAiError(val code: String, override val message: String) : Exception(message) {
    companion object {
        fun archive(message: String) = LocalAiError("archive_invalid", message)
    }
}

/** Port of the iOS `ModelFiles`: hashing, archives and device facts. */
object ModelFiles {
    fun sha256(path: String): String {
        val input = try {
            FileInputStream(path)
        } catch (error: IOException) {
            throw LocalAiError("io_error", "Cannot open $path")
        }
        val digest = MessageDigest.getInstance("SHA-256")
        input.use {
            val buffer = ByteArray(1 shl 20)
            while (true) {
                val count = it.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    /** Port of desktop `selectArchiveEntry`: strips the single top-level directory and applies the rules. */
    fun selectArchiveEntry(name: String, rules: List<String>): String? {
        val trimmed = if (name.startsWith("./")) name.substring(2) else name
        val parts = trimmed.split("/").filter { it.isNotEmpty() }
        val relative = parts.drop(1).joinToString("/")
        if (relative.isEmpty() || parts.any { it == ".." || it == "." } || name.startsWith("/")) return null
        for (rule in rules) {
            if (rule == "*") return relative
            if (if (rule.endsWith("/")) relative.startsWith(rule) else relative == rule) return relative
        }
        return null
    }

    /** C path calls stop at a NUL, so a name holding one (or any control character) is refused outright. */
    fun validName(name: String): String {
        if (name.any { it.code < 0x20 || it.code == 0x7f }) throw LocalAiError.archive("Control character in tar entry name")
        return name
    }

    /** Streams a .tar.bz2 into `directory`, writing only regular files selected by `rules`. Returns written relative paths. */
    fun extractTarBz2(archive: String, directory: String, rules: List<String>): List<String> = try {
        extract(archive, directory, rules)
    } catch (error: LocalAiError) {
        throw error
    } catch (error: Exception) {
        throw LocalAiError.archive(error.message ?: error.javaClass.simpleName)
    }

    /** What one extraction created below its root, so a failure removes exactly that and nothing that pre-existed. */
    private class Created(val root: String) {
        val files = mutableListOf<String>()
        val directories = mutableListOf<String>()
        fun remove() {
            files.asReversed().forEach { File(root, it).delete() }
            directories.asReversed().forEach { File(root, it).delete() }
        }
    }

    private fun lstat(path: String): StructStat? = try {
        Os.lstat(path)
    } catch (error: ErrnoException) {
        if (error.errno == OsConstants.ENOENT) null else throw error
    }

    private fun isDirectory(stat: StructStat) = OsConstants.S_ISDIR(stat.st_mode)

    private fun extract(archive: String, path: String, rules: List<String>): List<String> {
        var directory = path
        while (directory.length > 1 && directory.endsWith("/")) directory = directory.dropLast(1) // "link/" would follow the link
        // The Dart manager passes a staging directory it has just created, so a symlink there is never legitimate. Only
        // the last component is checked: its parents are the app's own storage.
        val existing = lstat(directory)
        val existed = existing != null
        if (existing != null && !isDirectory(existing)) throw LocalAiError.archive("Cannot open $directory: not a directory")
        if (!existed && !File(directory).mkdirs()) throw LocalAiError.archive("Cannot create $directory")
        if (!existed) Os.chmod(directory, "700".toInt(8))
        val created = Created(directory)
        try {
            val written = mutableListOf<String>()
            // The file is owned outside the decoder, so a header the decoder refuses still closes it.
            FileInputStream(archive).use { raw ->
                // decompressConcatenated: pbzip2 archives are several bzip2 streams back to back.
                TarArchiveInputStream(BZip2CompressorInputStream(BufferedInputStream(raw, 1 shl 16), true), "UTF-8").use { tar ->
                    while (true) {
                        val entry = tar.nextEntry ?: break
                        if (!entry.isCheckSumOK) throw LocalAiError.archive("Tar checksum mismatch")
                        val name = validName(entry.name)
                        // Regular files only, by the same type test as iOS: '0', or NUL for a name without a trailing '/'.
                        val flag = entry.linkFlag
                        val isFile = flag == TarConstants.LF_NORMAL || (flag == TarConstants.LF_OLDNORM && !name.endsWith("/"))
                        val relative = if (isFile) selectArchiveEntry(name, rules) else null
                        if (relative == null) continue // TarArchiveInputStream skips the unread data
                        val fd = create(directory, relative, created)
                        written.add(relative)
                        // A stream over a descriptor does not own it: the descriptor is closed here.
                        try {
                            FileOutputStream(fd).use { tar.copyTo(it, 1 shl 16) }
                        } finally {
                            Os.close(fd)
                        }
                        if (File(directory, relative).length() != entry.size) throw LocalAiError.archive("Truncated tar data")
                    }
                }
            }
            for (rule in rules) {
                if (rule != "*" && !rule.endsWith("/") && rule !in written) throw LocalAiError.archive("Archive is missing $rule")
            }
            if (written.isEmpty()) throw LocalAiError.archive("Archive is empty")
            return written
        } catch (error: Throwable) {
            created.remove()
            if (!existed) File(directory).delete()
            throw error
        }
    }

    /**
     * Creates `relative` below `root` without following symlinks: every parent must be a real directory (checked with
     * lstat, created here when missing) and the file itself is opened with O_EXCL | O_NOFOLLOW, so a link planted inside
     * the destination cannot redirect the write.
     */
    private fun create(root: String, relative: String, created: Created): FileDescriptor {
        val parts = relative.split("/")
        var path = ""
        for (part in parts.dropLast(1)) {
            path = if (path.isEmpty()) part else "$path/$part"
            val absolute = "$root/$path"
            val stat = lstat(absolute)
            if (stat == null) {
                try {
                    Os.mkdir(absolute, "700".toInt(8))
                    created.directories.add(path)
                } catch (error: ErrnoException) {
                    if (error.errno != OsConstants.EEXIST) throw LocalAiError.archive("Cannot create $relative: ${error.message}")
                }
                val again = lstat(absolute)
                if (again == null || !isDirectory(again)) throw LocalAiError.archive("Unsafe path in archive: $relative")
            } else if (!isDirectory(stat)) {
                throw LocalAiError.archive("Unsafe path in archive: $relative")
            }
        }
        val fd = try {
            Os.open("$root/$relative", OsConstants.O_WRONLY or OsConstants.O_CREAT or OsConstants.O_EXCL or OsConstants.O_NOFOLLOW, "600".toInt(8))
        } catch (error: ErrnoException) {
            throw LocalAiError.archive("Cannot create $relative: ${error.message}")
        }
        created.files.add(relative)
        return fd
    }

    fun freeDiskBytes(path: String): Long? {
        var file: File? = File(path).absoluteFile
        while (file != null && !file.exists()) file = file.parentFile
        return try {
            file?.let { StatFs(it.path).availableBytes }
        } catch (error: IllegalArgumentException) {
            null
        }
    }

    fun physicalMemoryBytes(context: Context): Long {
        val info = ActivityManager.MemoryInfo()
        (context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(info)
        return info.totalMem
    }
}
