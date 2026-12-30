package com.chalf.notes

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.Locale
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val CLIPBOARD_CHANNEL = "com.chalf.notes/system_clipboard"
        private const val MAX_IMAGE_BYTES = 20 * 1024 * 1024
        private val SUPPORTED_IMAGE_MIMES = setOf(
            "image/png",
            "image/jpeg",
            "image/jpg",
            "image/webp",
            "image/gif",
            "image/heic",
            "image/heif",
        )
    }

    private val clipboardExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CLIPBOARD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasClipboardImage" -> {
                        hasClipboardImageAsync(result)
                    }
                    "readClipboardImage" -> {
                        readClipboardImageAsync(result)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        clipboardExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun hasClipboardImageAsync(result: MethodChannel.Result) {
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        if (cm == null || !cm.hasPrimaryClip()) {
            result.success(false)
            return
        }
        val desc = cm.primaryClipDescription
        if (desc == null) {
            result.success(false)
            return
        }
        if (desc.hasMimeType("image/*")) {
            result.success(true)
            return
        }
        val clip = try {
            cm.primaryClip
        } catch (_: SecurityException) {
            result.success(false)
            return
        }
        if (clip == null) {
            result.success(false)
            return
        }
        val itemUris = ArrayList<Uri>(clip.itemCount)
        for (i in 0 until clip.itemCount) {
            clip.getItemAt(i)?.uri?.let { itemUris.add(it) }
        }
        if (itemUris.isEmpty()) {
            result.success(false)
            return
        }
        clipboardExecutor.execute {
            val found = findFirstImageUriFromList(itemUris, false, null) != null
            mainHandler.post {
                result.success(found)
            }
        }
    }

    private fun readClipboardImageAsync(result: MethodChannel.Result) {
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        if (cm == null || !cm.hasPrimaryClip()) {
            result.success(mapOf("status" to "none"))
            return
        }

        val desc = cm.primaryClipDescription
        val clip = try {
            cm.primaryClip
        } catch (_: SecurityException) {
            result.success(mapOf("status" to "error", "code" to "read_failed"))
            return
        }

        if (clip == null || desc == null) {
            result.success(mapOf("status" to "none"))
            return
        }

        val hasImageMimeInDesc = desc.hasMimeType("image/*")
        val itemUris = ArrayList<Uri>(clip.itemCount)
        for (i in 0 until clip.itemCount) {
            clip.getItemAt(i)?.uri?.let { itemUris.add(it) }
        }
        if (itemUris.isEmpty()) {
            if (hasImageMimeInDesc) {
                result.success(mapOf("status" to "error", "code" to "read_failed"))
            } else {
                result.success(mapOf("status" to "none"))
            }
            return
        }

        val descImageMime = firstImageMime(desc)
        clipboardExecutor.execute {
            val candidate = findFirstImageUriFromList(itemUris, hasImageMimeInDesc, descImageMime)
            val payload = if (candidate == null) {
                if (hasImageMimeInDesc) {
                    mapOf("status" to "error", "code" to "read_failed")
                } else {
                    mapOf("status" to "none")
                }
            } else {
                readImageFromUri(candidate.first, candidate.second)
            }
            mainHandler.post {
                result.success(payload)
            }
        }
    }

    private fun findFirstImageUriFromList(
        uris: List<Uri>,
        hasImageMimeInDesc: Boolean,
        descImageMime: String?,
    ): Pair<Uri, String?>? {
        val resolver = applicationContext.contentResolver
        for (uri in uris) {
            val mime = try {
                resolver.getType(uri)?.lowercase(Locale.US)
            } catch (_: Exception) {
                null
            }
            if (mime != null && mime.startsWith("image/")) {
                return Pair(uri, mime)
            }
            if (hasImageMimeInDesc) {
                return Pair(uri, mime ?: descImageMime)
            }
        }
        return null
    }

    private fun findFirstImageUri(clip: ClipData, desc: ClipDescription): Pair<Uri, String?>? {
        val hasImageMimeInDesc = desc.hasMimeType("image/*")
        val resolver = applicationContext.contentResolver
        for (i in 0 until clip.itemCount) {
            val uri = clip.getItemAt(i)?.uri ?: continue
            val mime = try {
                resolver.getType(uri)?.lowercase(Locale.US)
            } catch (_: Exception) {
                null
            }
            if (mime != null && mime.startsWith("image/")) {
                return Pair(uri, mime)
            }
            if (hasImageMimeInDesc) {
                val descMime = firstImageMime(desc)
                return Pair(uri, mime ?: descMime)
            }
        }
        return null
    }

    private fun firstImageMime(desc: ClipDescription): String? {
        for (i in 0 until desc.mimeTypeCount) {
            val m = desc.getMimeType(i)?.lowercase(Locale.US) ?: continue
            if (m.startsWith("image/")) return m
        }
        return null
    }

    private fun readImageFromUri(uri: Uri, mimeType: String?): Map<String, Any?> {
        val normalizedMime = mimeType?.lowercase(Locale.US)
        if (normalizedMime != null &&
            normalizedMime.startsWith("image/") &&
            normalizedMime != "image/*" &&
            !SUPPORTED_IMAGE_MIMES.contains(normalizedMime)
        ) {
            return mapOf("status" to "error", "code" to "unsupported")
        }

        val resolver = applicationContext.contentResolver
        var fileName: String? = null
        var declaredSize: Long = -1L

        try {
            resolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIdx >= 0 && !cursor.isNull(nameIdx)) {
                        fileName = cursor.getString(nameIdx)
                    }
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                        declaredSize = cursor.getLong(sizeIdx)
                    }
                }
            }
        } catch (_: Exception) {
            // Optional metadata query failed; fall through to streaming read.
        }

        if (fileName?.lowercase(Locale.US)?.endsWith(".dcf") == true) {
            return mapOf("status" to "error", "code" to "unsupported")
        }

        if (declaredSize > MAX_IMAGE_BYTES) {
            return mapOf("status" to "error", "code" to "too_large")
        }

        return try {
            val input = resolver.openInputStream(uri)
                ?: return mapOf("status" to "error", "code" to "read_failed")
            input.use { stream ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(16 * 1024)
                var total = 0
                while (true) {
                    val read = stream.read(buffer)
                    if (read <= 0) break
                    total += read
                    if (total > MAX_IMAGE_BYTES) {
                        return mapOf("status" to "error", "code" to "too_large")
                    }
                    out.write(buffer, 0, read)
                }
                if (total == 0) {
                    return mapOf("status" to "error", "code" to "read_failed")
                }
                mapOf(
                    "status" to "image",
                    "bytes" to out.toByteArray(),
                    "mimeType" to normalizedMime,
                    "fileName" to fileName,
                )
            }
        } catch (_: SecurityException) {
            mapOf("status" to "error", "code" to "read_failed")
        } catch (_: OutOfMemoryError) {
            mapOf("status" to "error", "code" to "too_large")
        } catch (_: Exception) {
            mapOf("status" to "error", "code" to "read_failed")
        }
    }
}
