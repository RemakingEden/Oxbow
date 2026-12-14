package org.rewilding.rewilding_app

import android.Manifest
import android.content.ContentValues
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.InputStream
import java.security.MessageDigest
import java.util.concurrent.Executors

internal class CaptureGallery(
    private val activity: MainActivity,
    messenger: BinaryMessenger,
) {
    private val channel = MethodChannel(messenger, CHANNEL)
    private val executor = Executors.newSingleThreadExecutor()
    private var pendingPermission: Pair<GalleryImage, MethodChannel.Result>? = null

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "publish") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val image = try {
                GalleryImage.from(call.arguments, activity.applicationInfo.dataDir)
            } catch (error: IllegalArgumentException) {
                Log.e("CaptureGallery", "Invalid gallery request", error)
                result.error("invalid_capture", "Invalid gallery image", null)
                return@setMethodCallHandler
            }
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
                activity.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
                    PackageManager.PERMISSION_GRANTED
            ) {
                if (pendingPermission != null) {
                    result.error("permission_pending", "Gallery permission request is open", null)
                } else {
                    pendingPermission = image to result
                    activity.requestPermissions(
                        arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                        PERMISSION_REQUEST_CODE,
                    )
                }
                return@setMethodCallHandler
            }
            publish(image, result)
        }
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray) {
        if (requestCode != PERMISSION_REQUEST_CODE) return
        val pending = pendingPermission ?: return
        pendingPermission = null
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            publish(pending.first, pending.second)
        } else {
            pending.second.error("permission_denied", "Gallery access was denied", null)
        }
    }

    private fun publish(image: GalleryImage, result: MethodChannel.Result) {
        executor.execute {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    publishWithMediaStore(image)
                } else {
                    publishLegacy(image)
                }
                result.success(null)
            } catch (error: Exception) {
                Log.e("CaptureGallery", "Gallery publication failed", error)
                result.error("gallery_unavailable", "Could not publish gallery image", null)
            }
        }
    }

    private fun publishWithMediaStore(image: GalleryImage) {
        val resolver = activity.contentResolver
        val collection = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val name = image.id + image.extension
        resolver.query(
            collection,
            arrayOf(MediaStore.Images.Media._ID),
            "${MediaStore.Images.Media.DISPLAY_NAME}=? AND ${MediaStore.Images.Media.RELATIVE_PATH}=?",
            arrayOf(name, GALLERY_PATH),
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                val existing = android.content.ContentUris.withAppendedId(collection, cursor.getLong(0))
                val matches = try {
                    resolver.openInputStream(existing)?.use { image.matches(it) } == true
                } catch (_: Exception) {
                    false
                }
                if (matches) return
            }
        }

        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, image.mediaType)
            put(MediaStore.Images.Media.RELATIVE_PATH, GALLERY_PATH)
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        val uri = resolver.insert(collection, values)
            ?: throw IllegalStateException("Could not create gallery entry")
        try {
            resolver.openOutputStream(uri, "w")?.use { output ->
                image.source.inputStream().use { input -> input.copyTo(output) }
            } ?: throw IllegalStateException("Could not write gallery entry")
            if (resolver.openInputStream(uri)?.use { image.matches(it) } != true) {
                throw IllegalStateException("Gallery copy did not match original")
            }
            val updated = resolver.update(uri, ContentValues().apply {
                put(MediaStore.Images.Media.IS_PENDING, 0)
            }, null, null)
            if (updated != 1) throw IllegalStateException("Could not finish gallery entry")
        } catch (error: Exception) {
            resolver.delete(uri, null, null)
            throw error
        }
    }

    @Suppress("DEPRECATION")
    private fun publishLegacy(image: GalleryImage) {
        val directory = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
            "Oxbow",
        )
        if (!directory.isDirectory && !directory.mkdirs()) {
            throw IllegalStateException("Could not create gallery folder")
        }
        val destination = File(directory, image.id + image.extension)
        if (destination.exists() && destination.inputStream().use { image.matches(it) }) return
        if (destination.exists()) throw IllegalStateException("Conflicting gallery image")
        val staging = File(directory, ".${image.id}.part")
        try {
            image.source.inputStream().use { input ->
                staging.outputStream().use { output -> input.copyTo(output) }
            }
            if (!staging.inputStream().use { image.matches(it) }) {
                throw IllegalStateException("Gallery copy did not match original")
            }
            if (!staging.renameTo(destination)) {
                throw IllegalStateException("Could not finish gallery copy")
            }
            MediaScannerConnection.scanFile(activity, arrayOf(destination.path),
                arrayOf(image.mediaType), null)
        } finally {
            if (staging.exists()) staging.delete()
        }
    }

    fun close() {
        channel.setMethodCallHandler(null)
        executor.shutdown()
    }

    companion object {
        private const val CHANNEL = "org.rewilding.rewilding_app/capture_gallery"
        private const val PERMISSION_REQUEST_CODE = 6002
        private const val GALLERY_PATH = "Pictures/Oxbow/"
    }
}

private data class GalleryImage(
    val id: String,
    val source: File,
    val checksum: String,
    val length: Long,
    val mediaType: String,
) {
    val extension: String get() = if (mediaType == "image/png") ".png" else ".jpg"

    fun matches(input: InputStream): Boolean {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(64 * 1024)
        var bytesRead = 0L
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
            bytesRead += count
        }
        return bytesRead == length && digest.digest().joinToString("") { "%02x".format(it) } == checksum
    }

    companion object {
        fun from(arguments: Any?, dataDir: String): GalleryImage {
            val values = arguments as? Map<*, *> ?: throw IllegalArgumentException()
            val id = values["id"] as? String ?: throw IllegalArgumentException()
            val path = values["path"] as? String ?: throw IllegalArgumentException()
            val checksum = values["checksum"] as? String ?: throw IllegalArgumentException()
            val length = (values["length"] as? Number)?.toLong() ?: throw IllegalArgumentException()
            val mediaType = values["mediaType"] as? String ?: throw IllegalArgumentException()
            val source = File(path).canonicalFile
            val canonicalDataDir = File(dataDir).canonicalPath
            if (!id.matches(Regex("[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}")) ||
                !source.path.startsWith("$canonicalDataDir/") ||
                source.name != "$id.original" ||
                !source.isFile ||
                !checksum.matches(Regex("[a-f0-9]{64}")) ||
                length < 0 ||
                source.length() != length ||
                mediaType !in listOf("image/jpeg", "image/png")
            ) throw IllegalArgumentException()
            return GalleryImage(id, source, checksum, length, mediaType)
        }
    }
}
