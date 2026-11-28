package com.nova.nova_mobile

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.os.Handler
import android.os.Looper
import android.media.ExifInterface
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

/**
 * The app's side of the share inbox on `nova/inbox/v1`, the same contract as iOS (`NovaInboxBridge.swift`): `list`
 * what is waiting, `remove` an item once it is in a conversation, and `jpeg`, the encoder Dart itself lacks (without
 * it a picked screenshot went out as a PNG several times larger; null when the bytes are not a picture).
 * Inbox calls run on the inbox's own worker, behind any share still being copied in.
 */
object NovaImageBridge {
    private const val MAX_EDGE = 1280
    private const val QUALITY = 70
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun register(context: android.content.Context, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "nova/inbox/v1").setMethodCallHandler { call, result ->
            when (call.method) {
                "jpeg" -> {
                    val bytes = call.arguments as? ByteArray ?: return@setMethodCallHandler result.success(null)
                    worker.execute {
                        val out = runCatching { jpeg(bytes) }.getOrNull()
                        main.post { result.success(out) }
                    }
                }
                "list" -> NovaShareInbox.worker.execute {
                    val items = runCatching { NovaShareInbox.list(NovaShareInbox.root(context)) }.getOrDefault(emptyList())
                    main.post { result.success(items) }
                }
                "remove" -> {
                    val id = (call.arguments as? Map<*, *>)?.get("id") as? String
                    NovaShareInbox.worker.execute {
                        if (id != null) runCatching { NovaShareInbox.remove(NovaShareInbox.root(context), id) }
                        main.post { result.success(null) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    internal fun jpeg(bytes: ByteArray): ByteArray? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        // Decode at most twice the target size, so a large photo never needs its full bitmap.
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= MAX_EDGE) sample *= 2
        val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
            ?: return null
        val longest = maxOf(decoded.width, decoded.height)
        val scale = if (longest > MAX_EDGE) MAX_EDGE.toFloat() / longest else 1f
        val matrix = Matrix().apply {
            if (scale < 1f) postScale(scale, scale)
            when (runCatching { ExifInterface(ByteArrayInputStream(bytes)).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL) }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)) {
                ExifInterface.ORIENTATION_ROTATE_90 -> postRotate(90f)
                ExifInterface.ORIENTATION_ROTATE_180 -> postRotate(180f)
                ExifInterface.ORIENTATION_ROTATE_270 -> postRotate(270f)
            }
        }
        val drawn = if (matrix.isIdentity) decoded else Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
        val out = ByteArrayOutputStream()
        val ok = drawn.compress(Bitmap.CompressFormat.JPEG, QUALITY, out)
        if (drawn !== decoded) drawn.recycle()
        decoded.recycle()
        return if (ok) out.toByteArray() else null
    }
}
