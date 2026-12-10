package name.howison.violinPracticeCompanion

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

/**
 * Hands a file opened in the app (Quick Share, Files, Drive, a mail
 * attachment, the Photos share sheet) to Dart — a shared piece
 * (`.stringlings`), MusicXML, or a PDF or image to scan. The Android half of
 * `ios/Runner/IncomingSharePlugin.swift`; see `lib/services/incoming_share.dart`.
 *
 * Each copy is named with the extension Dart routes on, worked out from the
 * name and the MIME type. Images other than JPEG and PNG (HEIC, WebP) are
 * made JPEG here, since Dart can't decode them. A SEND_MULTIPLE's files are
 * queued together, so several photos become one scan.
 *
 * What arrives is a `content://` URI, readable only while this app holds the
 * grant, so it is copied into the cache folder first and Dart gets a plain
 * path. Paths are queued, never pushed: a file that launches the app arrives
 * before Dart is listening, so Dart drains the queue with `takePending` at
 * startup and whenever this sends `pending`.
 *
 * Registered by hand from [MainActivity], like [MediaToolsPlugin].
 */
class IncomingSharePlugin(
    messenger: BinaryMessenger,
    private val context: Context,
) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, CHANNEL_NAME).apply {
        setMethodCallHandler(this@IncomingSharePlugin)
    }
    private val pending = mutableListOf<String>()

    fun dispose() = channel.setMethodCallHandler(null)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "takePending") {
            result.notImplemented()
            return
        }
        val paths = synchronized(pending) { pending.toList().also { pending.clear() } }
        result.success(paths)
    }

    /** Takes a VIEW, SEND or SEND_MULTIPLE intent; ignores anything else. */
    fun receive(intent: Intent?) {
        val uris: List<Uri> = when (intent?.action) {
            Intent.ACTION_VIEW -> listOfNotNull(intent.data)
            Intent.ACTION_SEND -> listOfNotNull(
                if (Build.VERSION.SDK_INT >= 33)
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                else
                    @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_STREAM)
            )
            Intent.ACTION_SEND_MULTIPLE -> (
                if (Build.VERSION.SDK_INT >= 33)
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                else
                    @Suppress("DEPRECATION") intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            ).orEmpty()
            else -> emptyList()
        }
        if (uris.isEmpty()) return
        val type = intent?.type
        // Off the platform thread: a share with video is tens of MB.
        thread(name = "incoming-share") {
            val paths = uris.mapIndexedNotNull { i, uri ->
                try { copyToCache(uri, type, i) } catch (e: Exception) { null }
            }
            if (paths.isEmpty()) return@thread
            synchronized(pending) { pending.addAll(paths) }
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                channel.invokeMethod("pending", null)
            }
        }
    }

    private fun copyToCache(uri: Uri, intentType: String?, index: Int): String? {
        var name = "shared"
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { c -> if (c.moveToFirst() && !c.isNull(0)) name = c.getString(0) }
        name = name.replace(Regex("[/\\\\]"), "_")
        val mime = (context.contentResolver.getType(uri) ?: intentType ?: "").lowercase()
        val ext = extensionFor(name, mime)
        if (!name.endsWith(".$ext", ignoreCase = true)) name += ".$ext"
        val dir = File(context.cacheDir, "incoming_share/${System.currentTimeMillis()}")
        dir.mkdirs()
        // Numbered, so pages shared together keep their order.
        val out = File(dir, String.format("%03d-%s", index, name))
        val input = context.contentResolver.openInputStream(uri) ?: return null
        input.use { i -> out.outputStream().use { o -> i.copyTo(o) } }
        return if (ext == CONVERT) toJpeg(out) else out.absolutePath
    }

    /**
     * The extension Dart routes on: the name's own when it is one Dart
     * knows, else one from the MIME type. Mail and chat apps often drop the
     * extension or the type, so anything unknown is taken for a shared
     * piece, which the share import refuses if it isn't one.
     */
    private fun extensionFor(name: String, mime: String): String {
        val own = name.substringAfterLast('.', "").lowercase()
        if (own in KNOWN) return own
        if (own in IMAGES_TO_CONVERT) return CONVERT
        return when {
            mime == "application/pdf" -> "pdf"
            mime == "image/jpeg" -> "jpg"
            mime == "image/png" -> "png"
            mime.startsWith("image/") -> CONVERT
            mime == "application/vnd.recordare.musicxml" -> "mxl"
            mime == "application/vnd.recordare.musicxml+xml" -> "musicxml"
            mime == "application/xml" || mime == "text/xml" -> "xml"
            mime == "application/json" -> "json"
            else -> "stringlings"
        }
    }

    /**
     * Re-encodes [file] as a JPEG beside it and deletes it. Halved until its
     * longer side is under 8000 px, so a 48 MP photo doesn't fill the heap;
     * the scan crops to at most 4000 anyway.
     */
    private fun toJpeg(file: File): String? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 8000) sample *= 2
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        val bitmap = BitmapFactory.decodeFile(file.absolutePath, options) ?: run {
            file.delete()
            return null
        }
        val out = File(file.parentFile, file.nameWithoutExtension + ".jpg")
        out.outputStream().use { bitmap.compress(Bitmap.CompressFormat.JPEG, 95, it) }
        bitmap.recycle()
        file.delete()
        return out.absolutePath
    }

    companion object {
        const val CHANNEL_NAME = "stringlings/incoming_share"

        /** Extensions Dart's `IncomingFileKind` knows. */
        private val KNOWN = setOf("stringlings", "musicxml", "mxl", "xml", "pdf", "jpg", "jpeg", "png", "json")
        private val IMAGES_TO_CONVERT = setOf("heic", "heif", "webp", "gif", "bmp", "tif", "tiff")

        /** A marker extension: the copy is an image to make JPEG. */
        private const val CONVERT = "convert"
    }
}
