package com.nova.nova_local_ai

import android.content.Context
import android.net.Network
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import org.json.JSONObject

/** What one `fetch` asks for (iOS `DownloadJob`). */
data class DownloadJob(
    val key: String,
    val url: String,
    val partPath: String,
    val expectedBytes: Long,
    /** False: never use cellular or a metered network; the download waits for Wi-Fi and pauses when only those remain. */
    val allowsExpensive: Boolean,
)

/**
 * The `.download` file a transfer writes while it runs and the `.resume` record (URL and size) beside `partPath`.
 * `partPath` itself appears only once the whole file has arrived, as on iOS, so the Dart manager can trust its size.
 */
class DownloadSidecars(private val partPath: String) {
    val bytes = File("$partPath.download")
    private val resume = File("$partPath.resume")

    fun matches(job: DownloadJob): Boolean = try {
        val record = JSONObject(resume.readText())
        record.getString("url") == job.url && record.getLong("expectedBytes") == job.expectedBytes
    } catch (error: Exception) {
        false
    }

    fun save(job: DownloadJob) {
        val temporary = File("$partPath.resume.tmp")
        temporary.writeText(JSONObject().put("url", job.url).put("expectedBytes", job.expectedBytes).toString())
        if (!temporary.renameTo(resume)) throw IOException("Cannot write ${resume.path}")
    }

    /** Bytes kept by a paused download, whatever URL they came from (as iOS reports them). */
    fun storedBytes(): Long? = if (bytes.isFile) bytes.length() else null

    fun clear() {
        resume.delete()
        bytes.delete()
    }

    companion object {
        fun fileSize(path: String): Long? = File(path).let { if (it.isFile) it.length() else null }
    }
}

/**
 * The process's model downloads: one worker thread per part file, resumed with HTTP ranges. Concurrent fetches of the
 * same part file share one transfer and are answered together; `cancelFetch` keeps the bytes for a later resume. A
 * foreground service ([ModelDownloadService]) keeps the process alive while any transfer runs, so leaving the app does
 * not stop a download. Waiters live only in memory: after the process dies the next fetch resumes from the kept bytes.
 */
object ModelDownloads {
    private const val CHUNK = 1 shl 16
    private const val PROGRESS_INTERVAL_MS = 200L
    private const val MAX_FAILURES = 3

    private class Transfer(val job: DownloadJob) {
        val waiters = mutableListOf<(LocalAiError?) -> Unit>()
        @Volatile var cancelled = false
        @Volatile var connection: HttpURLConnection? = null
        @Volatile var written = 0L
        var lastEmit = 0L
        val ended = CountDownLatch(1)
    }

    /** Resume at once without counting a failure: the network left the policy's bounds, or a range ended early. */
    private class NetworkPause : Exception()

    private val main = Handler(Looper.getMainLooper())
    private val executor = Executors.newCachedThreadPool { runnable -> Thread(runnable, "nova-model-download").apply { isDaemon = true } }
    private val lock = Any()
    private val transfers = HashMap<String, Transfer>() // by partPath
    private val keys = HashMap<String, String>() // key -> partPath, for cancels
    private val observers = HashMap<String, (String, Long) -> Unit>() // main thread only; one per listening engine
    private lateinit var context: Context
    private val cancelled get() = LocalAiError("cancelled", "Download cancelled")

    fun attach(context: Context) {
        this.context = context.applicationContext
    }

    /** Adds (or with null removes) the progress observer of one plugin instance. Main thread. */
    fun observeProgress(token: String, observer: ((String, Long) -> Unit)?) {
        if (observer == null) observers.remove(token) else observers[token] = observer
    }

    /** Received and expected bytes over every running transfer, for the notification. */
    fun totals(): Pair<Long, Long> = synchronized(lock) {
        transfers.values.fold(0L to 0L) { (received, expected), t -> (received + t.written) to (expected + t.job.expectedBytes) }
    }

    fun active(): Boolean = synchronized(lock) { transfers.isNotEmpty() }

    /** Main thread; `completion` runs on the main thread once `partPath` holds exactly `expectedBytes`, or with the failure. */
    fun fetch(job: DownloadJob, completion: (LocalAiError?) -> Unit) {
        if (DownloadSidecars.fileSize(job.partPath) == job.expectedBytes) {
            completion(null)
            return
        }
        val transfer = synchronized(lock) {
            keys[job.key] = job.partPath
            transfers[job.partPath]?.let {
                // Joins the running transfer under the policy it started with, as a pending iOS fetch does (the Dart
                // contract: a policy change is a cancelFetch, then a fetch under the new one).
                it.waiters.add(completion)
                return
            }
            Transfer(job).also {
                it.waiters.add(completion)
                // Until the first attempt reads the file, report the kept bytes, as iOS does for a paused task.
                it.written = DownloadSidecars(job.partPath).storedBytes() ?: 0L
                transfers[job.partPath] = it
            }
        }
        ModelDownloadService.update(context)
        executor.execute { run(transfer) }
    }

    /** Main thread; `done` runs on the main thread after the transfer for `key` (if any) stopped and was answered. */
    fun cancel(key: String, done: () -> Unit) {
        // Marked under the lock that also settles a transfer: either this cancel is seen by the result, or the
        // transfer was already settled and its answer is queued on the main thread ahead of `done`.
        val transfer = synchronized(lock) { keys[key]?.let { transfers[it] }?.also { it.cancelled = true } }
        if (transfer == null) {
            main.post(done)
            return
        }
        executor.execute {
            transfer.connection?.disconnect() // unblocks a read; off the main thread, a disconnect may touch the socket
            transfer.ended.await()
            main.post(done)
        }
    }

    fun receivedBytes(partPath: String): Long =
        DownloadSidecars.fileSize(partPath)
            ?: synchronized(lock) { transfers[partPath]?.written }
            ?: DownloadSidecars(partPath).storedBytes()
            ?: 0L

    private fun run(transfer: Transfer) {
        val failure: LocalAiError? = try {
            download(transfer)
            null
        } catch (error: LocalAiError) {
            error
        } catch (error: Exception) {
            LocalAiError("download_failed", error.message ?: error.javaClass.simpleName)
        }
        synchronized(lock) {
            // A cancel that found this transfer marked it under this lock, so the result and the removal agree with it.
            val result = if (transfer.cancelled) cancelled else failure
            if (transfers[transfer.job.partPath] === transfer) transfers.remove(transfer.job.partPath)
            // Every key that joined this transfer, so a later cancel of one of them cannot reach a newer transfer.
            if (transfers[transfer.job.partPath] == null) keys.values.removeAll { it == transfer.job.partPath }
            val waiters = transfer.waiters.toList()
            // Queued before `ended` and inside the lock, so any cancel's `done` runs after the fetch it paused is answered.
            main.post { waiters.forEach { it(result) } }
        }
        transfer.ended.countDown()
    }

    /** Sleeps up to `millis`, returning early once cancelled. */
    private fun pause(transfer: Transfer, millis: Long) {
        val until = SystemClock.elapsedRealtime() + millis
        while (!transfer.cancelled && SystemClock.elapsedRealtime() < until) Thread.sleep(200)
    }

    private fun networkReady(job: DownloadJob): Boolean = NetworkPath.usable(context, job.allowsExpensive) != null

    private fun download(transfer: Transfer) {
        val job = transfer.job
        val sidecars = DownloadSidecars(job.partPath)
        var failures = 0
        while (!transfer.cancelled) {
            if (DownloadSidecars.fileSize(job.partPath) == job.expectedBytes) {
                sidecars.clear()
                return
            }
            // Like a background URLSession, a transfer waits for a usable network instead of failing without one.
            val network = NetworkPath.usable(context, job.allowsExpensive)
            if (network == null) {
                pause(transfer, 2000)
                continue
            }
            try {
                attempt(transfer, sidecars, network)
                return
            } catch (error: NetworkPause) {
                continue
            } catch (error: IOException) {
                if (transfer.cancelled) return
                if (!networkReady(job)) continue // the network went away: wait for it, keeping the bytes
                failures += 1
                if (failures >= MAX_FAILURES) throw LocalAiError("download_failed", error.message ?: "Network error")
                pause(transfer, 1000L * failures)
            }
        }
    }

    /** One request on `network`, which the connection is bound to: losing it pauses rather than moving to another. */
    private fun attempt(transfer: Transfer, sidecars: DownloadSidecars, network: Network) {
        val job = transfer.job
        val file = sidecars.bytes
        var declaredLength = -1L
        var partial = false
        var segmentStart = 0L
        var segmentLength = 0L
        // Kept bytes only count for the same URL and size; a mirror switch starts over, as iOS resume data does.
        var offset = if (file.isFile && sidecars.matches(job)) file.length() else 0L
        if (offset == 0L || offset > job.expectedBytes) {
            file.delete()
            offset = 0L
        }
        sidecars.save(job)
        transfer.written = offset
        if (offset < job.expectedBytes) {
            val connection = (network.openConnection(URL(job.url)) as HttpURLConnection).apply {
                connectTimeout = 30_000
                readTimeout = 60_000
                instanceFollowRedirects = true
                setRequestProperty("Accept-Encoding", "identity")
                if (offset > 0) setRequestProperty("Range", "bytes=$offset-")
            }
            transfer.connection = connection
            try {
                if (transfer.cancelled) return
                val status = connection.responseCode
                when {
                    status == 206 -> {
                        // "bytes <start>-<end>/<total>": a segment from our offset, possibly short of the end, of a
                        // file whose total is known and ours. Anything else is answered by starting over with a
                        // whole-file request; a different total is the wrong file.
                        val range = Regex("""^bytes (\d+)-(\d+)/(\d+|\*)$""").find(connection.getHeaderField("Content-Range")?.trim() ?: "")?.groupValues
                        val start = range?.get(1)?.toLongOrNull()
                        val end = range?.get(2)?.toLongOrNull()
                        val total = range?.get(3)?.toLongOrNull()
                        if (start != offset || end == null || total == null || end < start || end >= total) {
                            file.delete()
                            throw IOException("Unexpected Content-Range")
                        }
                        if (total != job.expectedBytes) {
                            sidecars.clear()
                            throw LocalAiError("size_mismatch", "Expected ${job.expectedBytes} bytes, got $total")
                        }
                        partial = true
                        segmentStart = offset
                        segmentLength = end - start + 1
                    }
                    status == 200 -> offset = 0L
                    status == 416 && offset > 0 -> {
                        file.delete()
                        throw IOException("Range not satisfiable")
                    }
                    else -> throw LocalAiError("download_failed", "HTTP $status")
                }
                transfer.written = offset
                // A response that cannot add up to the catalog size is the wrong file, not a network hiccup.
                val length = connection.contentLengthLong
                declaredLength = length
                // A whole-file response must be the catalog size; a range is checked against Content-Range above.
                if (!partial && length >= 0 && offset + length != job.expectedBytes) {
                    sidecars.clear()
                    throw LocalAiError("size_mismatch", "Expected ${job.expectedBytes} bytes, got ${offset + length}")
                }
                var checkedNetwork = SystemClock.elapsedRealtime()
                FileOutputStream(file, offset > 0).use { out ->
                    connection.inputStream.use { input ->
                        val buffer = ByteArray(CHUNK)
                        while (true) {
                            if (transfer.cancelled) return
                            val count = input.read(buffer)
                            if (count < 0) break
                            if (partial && transfer.written + count > segmentStart + segmentLength) {
                                // More than the stated range: keep only the bytes inside it, then ask again from there.
                                val inside = (segmentStart + segmentLength - transfer.written).toInt()
                                out.write(buffer, 0, inside)
                                transfer.written += inside
                                throw IOException("Response overran its Content-Range")
                            }
                            if (transfer.written + count > job.expectedBytes) {
                                sidecars.clear()
                                throw LocalAiError("size_mismatch", "Expected ${job.expectedBytes} bytes, got more")
                            }
                            out.write(buffer, 0, count)
                            transfer.written += count
                            emit(transfer)
                            val now = SystemClock.elapsedRealtime()
                            if (now - checkedNetwork >= 1000) {
                                checkedNetwork = now
                                if (!NetworkPath.stillUsable(context, network, job.allowsExpensive)) throw NetworkPause()
                            }
                        }
                    }
                }
            } finally {
                connection.disconnect()
                transfer.connection = null
            }
            if (transfer.cancelled) return
        }
        val size = file.length()
        if (size < job.expectedBytes) {
            // With a declared length that added up, a short file means the connection broke: resume. Without one, the
            // stream ended normally, so the server sent the whole (wrong) file, as iOS reports it.
            // A range, whose extent Content-Range states: whole but short of the end, ask for the rest at once;
            // otherwise the connection broke, so resume.
            if (partial) {
                if (size == segmentStart + segmentLength) throw NetworkPause()
                throw IOException("Connection closed after $size of ${job.expectedBytes} bytes")
            }
            if (declaredLength >= 0) throw IOException("Connection closed after $size of ${job.expectedBytes} bytes")
            sidecars.clear()
            throw LocalAiError("size_mismatch", "Expected ${job.expectedBytes} bytes, got $size")
        }
        if (DownloadSidecars.fileSize(job.partPath) != job.expectedBytes) {
            File(job.partPath).delete()
            if (!file.renameTo(File(job.partPath))) throw LocalAiError("download_failed", "Cannot move the download into place")
        }
        sidecars.clear()
        transfer.written = job.expectedBytes
        emit(transfer, force = true)
    }

    /** At most five progress events per second per transfer, to every listening engine. */
    private fun emit(transfer: Transfer, force: Boolean = false) {
        val now = SystemClock.elapsedRealtime()
        if (!force && now - transfer.lastEmit < PROGRESS_INTERVAL_MS) return
        transfer.lastEmit = now
        val key = transfer.job.key
        val bytes = transfer.written
        main.post { observers.values.toList().forEach { it(key, bytes) } }
    }
}
