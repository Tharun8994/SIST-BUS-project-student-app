package com.example.bus_sistcap

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.provider.Settings
import android.util.Base64
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.max
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    private val settingsChannel = "com.sistcap.bus/settings"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, settingsChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openLocationSettings" -> {
                        startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS))
                        result.success(null)
                    }
                    "openAppSettings" -> {
                        val intent = Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.fromParts("package", packageName, null)
                        )
                        startActivity(intent)
                        result.success(null)
                    }
                    "setKeepScreenOn" -> {
                        val enable = call.argument<Boolean>("enable") ?: false
                        runOnUiThread {
                            if (enable) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(null)
                    }
                    "openPdfFile" -> {
                        val filePath = call.argument<String>("path")
                        if (filePath.isNullOrEmpty()) {
                            result.error("INVALID_PATH", "PDF path is missing", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val file = File(filePath)
                            val uri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                file
                            )
                            val viewIntent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/pdf")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(Intent.createChooser(viewIntent, "Open PDF"))
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("OPEN_PDF_FAILED", e.message, null)
                        }
                    }
                    "compressImageToBase64" -> {
                        val filePath = call.argument<String>("path")
                        val maxDim = call.argument<Int>("maxDim") ?: 1024
                        val maxBytes = call.argument<Int>("maxBytes") ?: 180000
                        if (filePath.isNullOrEmpty()) {
                            result.error("INVALID_PATH", "Image path is missing", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val compressed = compressImageFile(filePath, maxDim, maxBytes)
                            val encoded = Base64.encodeToString(compressed, Base64.NO_WRAP)
                            result.success(
                                mapOf(
                                    "base64" to encoded,
                                    "byteLength" to compressed.size
                                )
                            )
                        } catch (e: Exception) {
                            result.error("COMPRESS_FAILED", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun compressImageFile(path: String, maxDim: Int, maxBytes: Int): ByteArray {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            throw IllegalArgumentException("Unable to decode image dimensions")
        }

        var sampleSize = 1
        while ((bounds.outWidth / sampleSize) > maxDim * 2 || (bounds.outHeight / sampleSize) > maxDim * 2) {
            sampleSize *= 2
        }

        val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
        var bitmap = BitmapFactory.decodeFile(path, decodeOpts)
            ?: throw IllegalStateException("Bitmap decode returned null")

        // Apply EXIF orientation if present
        try {
            val exif = ExifInterface(path)
            val orientation = exif.getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL
            )
            val angle = when (orientation) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
            if (angle != 0f) {
                val matrix = Matrix().apply { postRotate(angle) }
                val rotated = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
                if (rotated !== bitmap) {
                    bitmap.recycle()
                    bitmap = rotated
                }
            }
        } catch (_: Exception) {
            // Ignore missing EXIF metadata
        }

        val longest = max(bitmap.width, bitmap.height)
        if (longest > maxDim) {
            val scale = maxDim.toFloat() / longest.toFloat()
            val targetW = max(1, (bitmap.width * scale).roundToInt())
            val targetH = max(1, (bitmap.height * scale).roundToInt())
            val scaled = Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
            if (scaled !== bitmap) {
                bitmap.recycle()
                bitmap = scaled
            }
        }

        val baos = ByteArrayOutputStream()
        var quality = 82
        while (true) {
            baos.reset()
            bitmap.compress(Bitmap.CompressFormat.JPEG, quality, baos)
            if (baos.size() <= maxBytes || quality <= 34) break
            quality -= 12
        }

        // Extra resize pass if still above maxBytes
        if (baos.size() > maxBytes) {
            val shrink = Bitmap.createScaledBitmap(
                bitmap,
                max(1, (bitmap.width * 0.72f).roundToInt()),
                max(1, (bitmap.height * 0.72f).roundToInt()),
                true
            )
            if (shrink !== bitmap) {
                bitmap.recycle()
                bitmap = shrink
            }
            baos.reset()
            bitmap.compress(Bitmap.CompressFormat.JPEG, 45, baos)
        }

        bitmap.recycle()
        return baos.toByteArray()
    }
}
