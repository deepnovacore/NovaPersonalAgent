package com.nova.nova_mobile

import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Things handed to NearSide from outside the app (the share sheet, the "发给 NearSide" launcher shortcut) wait in
 * `noBackupFilesDir/inbox/` until Dart takes them. Same item layout and limits as iOS (`ios/Runner/NovaInbox.swift`):
 * one folder per item named by an upper-case UUID, holding `manifest.json` ({id, note, files, created_at, text?, url?})
 * and the files as `<n>-<name>`. Written to a staging folder and moved in whole, so a half-copied item is never listed.
 *
 * Copies run on one worker thread, and `list` is answered on the same thread, so Dart always sees an item that was
 * shared before it asked, even when the copy outlives the activity's resume.
 */
object NovaShareInbox {
    const val ITEM_LIMIT = 20
    const val FILE_LIMIT = 4
    const val TEXT_LIMIT = 20_000
    const val FILE_BYTES = 25L * 1024 * 1024
    const val SEND_TO_NOVA = "com.nova.nova_mobile.action.SEND_TO_NOVA"
    private val idPattern = Regex("^[A-F0-9-]{36}$")
    private val urlPattern = Regex("^https?://\\S+$", RegexOption.IGNORE_CASE)
    val worker = Executors.newSingleThreadExecutor()

    fun root(context: Context) = File(context.noBackupFilesDir, "inbox")

    /** Takes a share-sheet intent; false when it is not one. The content is copied on [worker]. */
    fun accept(context: Context, intent: Intent?): Boolean {
        val action = intent?.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return false
        ingest(context.applicationContext, text(intent), intent.getStringExtra(Intent.EXTRA_SUBJECT), streams(intent))
        // Handled: the same intent must not be taken twice (a recreated activity re-delivers it).
        intent.action = null
        return true
    }

    /**
     * Only what a share carries, for handing on to MainActivity: never the sender's launch flags (the chooser's
     * NEW_DOCUMENT | MULTIPLE_TASK would open a second NearSide task) nor its other extras (a `nova_task` would pass for a
     * notification tap). The URIs ride in ClipData so the read grant goes with them.
     */
    @Suppress("DEPRECATION")
    fun forwarded(context: Context, intent: Intent): Intent? {
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return null
        val out = Intent(context, MainActivity::class.java).setAction(action).setType(intent.type)
        text(intent)?.let { out.putExtra(Intent.EXTRA_TEXT, it) }
        intent.getStringExtra(Intent.EXTRA_SUBJECT)?.let { out.putExtra(Intent.EXTRA_SUBJECT, it) }
        val uris = streams(intent)
        if (uris.isNotEmpty()) {
            val clip = android.content.ClipData.newRawUri("shared", uris.first())
            uris.drop(1).forEach { clip.addItem(android.content.ClipData.Item(it)) }
            out.clipData = clip
            out.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return out
    }

    /** The launcher shortcut: whatever is on the clipboard goes to NearSide. Needs window focus on Android 10+. */
    fun acceptClipboard(context: Context): Boolean {
        val clip = (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).primaryClip ?: return false
        var text: String? = null
        val uris = mutableListOf<Uri>()
        for (i in 0 until clip.itemCount) {
            val item = clip.getItemAt(i)
            item.uri?.takeIf { it.scheme == "content" && uris.size < FILE_LIMIT }?.let(uris::add)
            if (text == null) text = item.text?.toString()?.takeIf { it.isNotBlank() }
        }
        if (text == null && uris.isEmpty()) return false
        ingest(context.applicationContext, text, null, uris)
        return true
    }

    /** Copies the files to disk one at a time (never whole in memory), then files the item. */
    private fun ingest(app: Context, text: String?, subject: String?, uris: List<Uri>) {
        val root = root(app)
        worker.execute {
            val incoming = File(root, ".incoming-${UUID.randomUUID()}")
            runCatching {
                incoming.mkdirs()
                val files = uris.take(FILE_LIMIT).mapIndexedNotNull { index, uri ->
                    runCatching { read(app, uri, File(incoming, "$index")) }.onFailure { log(it) }.getOrNull()
                }
                add(root, text, subject, files)
            }.onFailure { log(it) }
            incoming.deleteRecursively()
        }
    }

    /** EXTRA_TEXT is one string for SEND and may be a list for SEND_MULTIPLE. */
    private fun text(intent: Intent): String? =
        intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
            ?: intent.getCharSequenceArrayListExtra(Intent.EXTRA_TEXT)?.joinToString("\n")?.takeIf { it.isNotBlank() }

    @Suppress("DEPRECATION")
    private fun streams(intent: Intent): List<Uri> {
        val found = linkedSetOf<Uri>()
        if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            val list = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            else intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
            list?.let(found::addAll)
        } else {
            val one = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            else intent.getParcelableExtra(Intent.EXTRA_STREAM)
            one?.let(found::add)
        }
        intent.clipData?.let { clip -> for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let(found::add) }
        // Only another app's content; never a path into NearSide's own files.
        return found.filter { it.scheme == "content" && it.authority?.startsWith(BuildConfig.APPLICATION_ID) != true }
            .take(FILE_LIMIT)
    }

    /** Streams a shared file to [target]; its name, or null when it is empty or larger than [FILE_BYTES]. */
    private fun read(context: Context, uri: Uri, target: File): Pair<String, File>? {
        val resolver = context.contentResolver
        var name: String? = null
        var size = -1L
        runCatching {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                if (it.moveToFirst()) {
                    name = it.getString(0)
                    if (!it.isNull(1)) size = it.getLong(1)
                }
            }
        }
        if (size > FILE_BYTES) return null
        var written = 0L
        resolver.openInputStream(uri)?.use { input ->
            target.outputStream().use { out ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    written += n
                    if (written > FILE_BYTES) return null
                    out.write(buffer, 0, n)
                }
            }
        } ?: return null
        if (written == 0L) return null
        return withExtension(name ?: uri.lastPathSegment ?: "file", resolver.getType(uri)) to target
    }

    /** Dart sorts a file by its extension, so a name without one gets it from the MIME type. */
    internal fun withExtension(name: String, mime: String?): String {
        if (name.substringAfterLast('/').contains('.')) return name
        val ext = mime?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) } ?: return name
        return "$name.$ext"
    }

    /** Writes one item completely or not at all, and returns its id. Mirrors `NovaInbox.add`. */
    internal fun add(root: File, sharedText: String?, subject: String?, input: List<Pair<String, File>>, now: Long = System.currentTimeMillis()): String {
        // A lone link is the item's url, as iOS gets it from the share sheet; anything else is text.
        val trimmed = sharedText?.trim().orEmpty()
        val url = trimmed.takeIf { urlPattern.matches(it) && it.length <= 4096 }
        val text = (if (url != null) "" else sharedText.orEmpty()).take(TEXT_LIMIT)
        val note = ""
        val files = input.take(FILE_LIMIT).filter { it.second.length() in 1..FILE_BYTES }
        require(files.isNotEmpty() || text.isNotEmpty() || url != null) { "nothing to share" }
        root.mkdirs()
        check(ids(root).size < ITEM_LIMIT) { "inbox full" }
        val id = UUID.randomUUID().toString().uppercase()
        val staging = File(root, ".staging-$id")
        check(staging.mkdir()) { "staging" }
        try {
            val names = JSONArray()
            files.forEachIndexed { index, (name, file) ->
                val stored = "${index + 1}-${safeName(name)}"
                val target = File(staging, stored)
                if (!file.renameTo(target)) file.copyTo(target)
                names.put(stored)
            }
            val manifest = JSONObject().put("id", id).put("note", note).put("files", names).put("created_at", now)
            // With a lone link, the sender's title for it (a browser's page title) is the text.
            if (text.isNotEmpty()) manifest.put("text", text)
            else if (url != null && !subject.isNullOrBlank()) manifest.put("text", subject.take(TEXT_LIMIT))
            if (url != null) manifest.put("url", url)
            File(staging, "manifest.json").writeText(manifest.toString())
            check(staging.renameTo(File(root, id))) { "move" }
        } catch (error: Throwable) {
            staging.deleteRecursively()
            throw error
        }
        return id
    }

    /** Waiting items, oldest first, with absolute file paths. Mirrors `NovaInbox.list`. */
    internal fun list(root: File): List<Map<String, Any>> {
        val items = mutableListOf<Map<String, Any>>()
        for (id in ids(root)) {
            val folder = File(root, id)
            val manifest = runCatching { JSONObject(File(folder, "manifest.json").readText()) }.getOrNull()
            val names = manifest?.optJSONArray("files")
            if (manifest == null || names == null) {
                remove(root, id)
                continue
            }
            val item = mutableMapOf<String, Any>()
            for (key in manifest.keys()) if (key != "files") item[key] = manifest.get(key)
            item["files"] = (0 until names.length()).map { names.optString(it) }
                .filter { it.isNotEmpty() && !it.contains('/') && it != "manifest.json" }
                .map { mapOf("name" to it.substringAfter('-', ""), "path" to File(folder, it).absolutePath) }
            items.add(item)
        }
        return items.sortedBy { (it["created_at"] as? Number)?.toLong() ?: 0L }
    }

    internal fun remove(root: File, id: String) {
        if (idPattern.matches(id)) File(root, id).deleteRecursively()
    }

    private fun ids(root: File) = root.list()?.filter { idPattern.matches(it) } ?: emptyList()

    internal fun safeName(name: String): String {
        val cleaned = buildString {
            name.forEach { c -> append(if (c.code < 0x20 || c.code == 0x7f || c in "/\\:") '_' else c) }
        }
        val text = cleaned.takeLast(120).trim()
        return if (text.isEmpty() || text.startsWith(".")) "file$text" else text
    }

    private fun log(error: Throwable) = android.util.Log.w("NovaShareInbox", "share not kept: ${error.message}")
}
