package com.chalf.notes

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val CLIPBOARD_CHANNEL = "com.chalf.notes/system_clipboard"
        private const val EXTERNAL_PDF_CHANNEL = "com.chalf.notes/external_pdf"
        private const val MAX_IMAGE_BYTES = 20 * 1024 * 1024
        private const val MAX_PDF_BYTES = 100L * 1024L * 1024L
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
    private val pdfExecutor: ExecutorService = Executors.newFixedThreadPool(2)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var externalPdfChannel: MethodChannel? = null

    private val pdfLock = Any()
    private var isDartReadyForExternalPdf = false
    private val pendingExternalPdfs = LinkedHashMap<String, Map<String, String>>()
    private val pendingExternalPdfErrors = ArrayList<String>()
    private val inFlightPdfSourceKeys = HashSet<String>()
    private val activePdfSourceKeys = HashSet<String>()
    private val activeTempPdfPaths = HashSet<String>()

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

        val pdfChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            EXTERNAL_PDF_CHANNEL,
        )
        pdfChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "markExternalPdfReady" -> {
                    val (snapshot, errors) = synchronized(pdfLock) {
                        isDartReadyForExternalPdf = true
                        val items = pendingExternalPdfs.values.toList()
                        val errs = pendingExternalPdfErrors.toList()
                        pendingExternalPdfErrors.clear()
                        Pair(items, errs)
                    }
                    result.success(snapshot)
                    for (code in errors) {
                        mainHandler.post {
                            externalPdfChannel?.invokeMethod(
                                "onExternalPdfError",
                                mapOf("code" to code),
                            )
                        }
                    }
                }
                "consumeInitialExternalPdf" -> {
                    val first = synchronized(pdfLock) {
                        isDartReadyForExternalPdf = true
                        val iterator = pendingExternalPdfs.entries.iterator()
                        if (iterator.hasNext()) {
                            val entry = iterator.next()
                            iterator.remove()
                            entry.value
                        } else {
                            null
                        }
                    }
                    result.success(first)
                }
                "ackExternalPdf" -> {
                    val requestId = call.argument<String>("requestId")
                    if (!requestId.isNullOrEmpty()) {
                        synchronized(pdfLock) {
                            pendingExternalPdfs.remove(requestId)
                        }
                    }
                    result.success(true)
                }
                "releaseExternalPdf" -> {
                    val sourceKey = call.argument<String>("sourceKey")
                    val path = call.argument<String>("path")
                    synchronized(pdfLock) {
                        if (!sourceKey.isNullOrEmpty()) {
                            activePdfSourceKeys.remove(sourceKey)
                        }
                        if (!path.isNullOrEmpty()) {
                            activeTempPdfPaths.remove(path)
                        }
                    }
                    if (!path.isNullOrEmpty()) {
                        deleteExternalTempFileAsync(path)
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        externalPdfChannel = pdfChannel
        cleanupStaleExternalPdfCacheAsync()
        handleIncomingPdfIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingPdfIntent(intent)
    }

    private fun cleanupStaleExternalPdfCacheAsync() {
        pdfExecutor.execute {
            val cacheFolder = File(applicationContext.cacheDir, "external_pdf")
            if (!cacheFolder.exists() || !cacheFolder.isDirectory) return@execute
            val activePaths = synchronized(pdfLock) { activeTempPdfPaths.toSet() }
            cacheFolder.listFiles()?.forEach { file ->
                if (file.isFile && !activePaths.contains(file.absolutePath)) {
                    try {
                        file.delete()
                    } catch (_: Exception) {
                        // Ignore cleanup errors.
                    }
                }
            }
        }
    }

    private fun deleteExternalTempFileAsync(path: String) {
        pdfExecutor.execute {
            try {
                val cacheFolder = File(applicationContext.cacheDir, "external_pdf").canonicalFile
                val target = File(path).canonicalFile
                if (target.parentFile == cacheFolder && target.exists()) {
                    target.delete()
                }
            } catch (_: Exception) {
                // Ignore cleanup errors.
            }
        }
    }

    private fun computeStableSourceKey(uri: Uri): String {
        val normalized = uri.normalizeScheme()
        if (normalized.scheme == "file") {
            val rawPath = normalized.path
            if (!rawPath.isNullOrBlank()) {
                return try {
                    "file:${File(rawPath).canonicalPath}"
                } catch (_: Exception) {
                    "file:$rawPath"
                }
            }
        }
        return normalized.toString()
    }

    private fun handleIncomingPdfIntent(intent: Intent?) {
        if (intent == null || intent.action != Intent.ACTION_VIEW) return
        val uri = intent.data ?: return
        val mime = intent.type?.lowercase(Locale.US)
        val looksLikePdf = mime == "application/pdf" ||
            uri.lastPathSegment?.lowercase(Locale.US)?.endsWith(".pdf") == true
        if (!looksLikePdf) return

        val sourceKey = computeStableSourceKey(uri)
        val alreadyTracked = synchronized(pdfLock) {
            if (activePdfSourceKeys.contains(sourceKey) ||
                inFlightPdfSourceKeys.contains(sourceKey)
            ) {
                true
            } else {
                inFlightPdfSourceKeys.add(sourceKey)
                false
            }
        }
        if (alreadyTracked) {
            val shouldNotify = synchronized(pdfLock) { isDartReadyForExternalPdf }
            if (shouldNotify) {
                mainHandler.post {
                    externalPdfChannel?.invokeMethod(
                        "onExternalPdfAlreadyOpen",
                        mapOf("sourceKey" to sourceKey),
                    )
                }
            }
            return
        }

        // Stream content:// or file:// off the main thread in 64 KB chunks with
        // 100 MB cap and %PDF- signature validation (P5c, BUG-77, BUG-80, PERF-9).
        pdfExecutor.execute {
            val outcome = copyExternalPdfToCache(uri, sourceKey)
            if (outcome.payload == null) {
                val shouldNotifyError = synchronized(pdfLock) {
                    inFlightPdfSourceKeys.remove(sourceKey)
                    if (!isDartReadyForExternalPdf && outcome.errorCode != null) {
                        pendingExternalPdfErrors.add(outcome.errorCode)
                        false
                    } else {
                        isDartReadyForExternalPdf
                    }
                }
                if (shouldNotifyError && outcome.errorCode != null) {
                    mainHandler.post {
                        externalPdfChannel?.invokeMethod(
                            "onExternalPdfError",
                            mapOf("code" to outcome.errorCode),
                        )
                    }
                }
                return@execute
            }

            val payload = outcome.payload
            val requestId = payload["requestId"]!!
            val shouldEmit = synchronized(pdfLock) {
                inFlightPdfSourceKeys.remove(sourceKey)
                activePdfSourceKeys.add(sourceKey)
                pendingExternalPdfs[requestId] = payload
                isDartReadyForExternalPdf
            }
            if (shouldEmit) {
                mainHandler.post {
                    externalPdfChannel?.invokeMethod("onExternalPdfOpened", payload)
                }
            }
        }
    }

    private data class CopyPdfOutcome(
        val payload: Map<String, String>? = null,
        val errorCode: String? = null,
    )

    private fun copyExternalPdfToCache(uri: Uri, sourceKey: String): CopyPdfOutcome {
        val resolver = applicationContext.contentResolver
        var fileName: String? = null
        var declaredSize = -1L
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
                        val candidate = cursor.getString(nameIdx)
                        if (!candidate.isNullOrBlank()) fileName = candidate
                    }
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                        declaredSize = cursor.getLong(sizeIdx)
                    }
                }
            }
        } catch (_: Exception) {
            // Optional metadata query; continue to fallback name & stream copy.
        }

        if (fileName.isNullOrBlank()) {
            val fromPath = if (uri.scheme == "file" && !uri.path.isNullOrBlank()) {
                File(uri.path!!).name
            } else {
                uri.lastPathSegment?.let { File(it).name }
            }
            if (!fromPath.isNullOrBlank()) {
                fileName = fromPath
            }
        }
        val resolvedName = fileName?.trim().takeUnless { it.isNullOrEmpty() } ?: "document.pdf"

        if (declaredSize > MAX_PDF_BYTES) {
            return CopyPdfOutcome(errorCode = "too_large")
        }

        val cacheFolder = File(applicationContext.cacheDir, "external_pdf")
        if (!cacheFolder.exists()) cacheFolder.mkdirs()
        val destFile = File(cacheFolder, "${UUID.randomUUID()}.pdf")
        synchronized(pdfLock) {
            activeTempPdfPaths.add(destFile.absolutePath)
        }

        return try {
            val input = resolver.openInputStream(uri)
            if (input == null) {
                synchronized(pdfLock) { activeTempPdfPaths.remove(destFile.absolutePath) }
                return CopyPdfOutcome(errorCode = "read_failed")
            }
            input.use { stream ->
                val buffer = ByteArray(64 * 1024)
                var total = 0L
                val headerProbe = ByteArrayOutputStream(1024)
                FileOutputStream(destFile).use { out ->
                    while (true) {
                        val read = stream.read(buffer)
                        if (read <= 0) break
                        total += read
                        if (total > MAX_PDF_BYTES) {
                            destFile.delete()
                            synchronized(pdfLock) { activeTempPdfPaths.remove(destFile.absolutePath) }
                            return CopyPdfOutcome(errorCode = "too_large")
                        }
                        if (headerProbe.size() < 1024) {
                            val take = minOf(read, 1024 - headerProbe.size())
                            headerProbe.write(buffer, 0, take)
                        }
                        out.write(buffer, 0, read)
                    }
                }
                if (total <= 0L || !hasPdfSignature(headerProbe.toByteArray())) {
                    destFile.delete()
                    synchronized(pdfLock) { activeTempPdfPaths.remove(destFile.absolutePath) }
                    return CopyPdfOutcome(errorCode = "invalid_pdf")
                }
                val requestId = UUID.randomUUID().toString()
                CopyPdfOutcome(
                    payload = mapOf(
                        "requestId" to requestId,
                        "sourceKey" to sourceKey,
                        "path" to destFile.absolutePath,
                        "fileName" to resolvedName,
                    ),
                )
            }
        } catch (_: Exception) {
            destFile.delete()
            synchronized(pdfLock) { activeTempPdfPaths.remove(destFile.absolutePath) }
            CopyPdfOutcome(errorCode = "read_failed")
        }
    }

    private fun hasPdfSignature(bytes: ByteArray): Boolean {
        if (bytes.size < 5) return false
        for (i in 0..(bytes.size - 5)) {
            if (bytes[i] == 0x25.toByte() &&
                bytes[i + 1] == 0x50.toByte() &&
                bytes[i + 2] == 0x44.toByte() &&
                bytes[i + 3] == 0x46.toByte() &&
                bytes[i + 4] == 0x2D.toByte()
            ) {
                return true
            }
        }
        return false
    }

    override fun onDestroy() {
        clipboardExecutor.shutdownNow()
        pdfExecutor.shutdownNow()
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
