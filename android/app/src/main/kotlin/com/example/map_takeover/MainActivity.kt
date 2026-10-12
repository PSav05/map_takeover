package com.example.map_takeover

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream

class MainActivity : FlutterActivity() {
    private val mapImportChannelName = "map_takeover/android_map_import"
    private val mapFileRequestCode = 0x4D50
    private var pendingMapPickResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            mapImportChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "pickMapFile" -> pickMapFile(result)
                "copyMapFile" -> copyMapFile(call, result)
                "availableStorageBytes" -> result.success(filesDir.usableSpace)
                else -> result.notImplemented()
            }
        }
    }

    private fun pickMapFile(result: MethodChannel.Result) {
        if (pendingMapPickResult != null) {
            result.error("picker_busy", "A map file selection is already active.", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, false)
        }
        try {
            pendingMapPickResult = result
            startActivityForResult(intent, mapFileRequestCode)
        } catch (error: Exception) {
            pendingMapPickResult = null
            result.error("picker_unavailable", error.message, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != mapFileRequestCode) return

        val result = pendingMapPickResult ?: return
        pendingMapPickResult = null
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            result.success(null)
            return
        }

        val uri = data.data!!
        val metadata = queryFileMetadata(uri)
        val name = metadata.first ?: uri.lastPathSegment?.substringAfterLast('/')
        if (name.isNullOrBlank()) {
            result.error("map_name_unavailable", "Could not read the selected file name.", null)
            return
        }
        result.success(
            mapOf(
                "uri" to uri.toString(),
                "name" to name,
                "sizeBytes" to metadata.second,
            ),
        )
    }

    private fun queryFileMetadata(uri: Uri): Pair<String?, Long?> {
        return contentResolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
            null,
            null,
            null,
        )?.use { cursor ->
            if (!cursor.moveToFirst()) {
                Pair(null, null)
            } else {
                val nameColumn = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeColumn = cursor.getColumnIndex(OpenableColumns.SIZE)
                val size = if (sizeColumn < 0 || cursor.isNull(sizeColumn)) {
                    null
                } else {
                    cursor.getLong(sizeColumn).takeIf { it > 0 }
                }
                Pair(
                    if (nameColumn < 0) null else cursor.getString(nameColumn),
                    size,
                )
            }
        } ?: Pair(null, null)
    }

    private fun copyMapFile(call: MethodCall, result: MethodChannel.Result) {
        val uriValue = call.argument<String>("uri")
        val destinationPath = call.argument<String>("destination")
        if (uriValue.isNullOrBlank() || destinationPath.isNullOrBlank()) {
            result.error("invalid_copy_request", "A source URI and destination are required.", null)
            return
        }

        Thread {
            val destination = File(destinationPath)
            try {
                val source =
                    contentResolver.openInputStream(Uri.parse(uriValue))
                        ?: throw IOException(
                            "The selected map provider returned no file stream.",
                        )
                source.use { input ->
                    val parent = destination.parentFile
                    if (parent != null && !parent.exists() && !parent.mkdirs()) {
                        throw IOException("Could not create the map storage directory.")
                    }
                    FileOutputStream(destination).use { output ->
                        input.copyTo(output, bufferSize = 1024 * 1024)
                        output.fd.sync()
                    }
                }
                runOnUiThread { result.success(null) }
            } catch (error: Exception) {
                destination.delete()
                runOnUiThread {
                    val isOutOfSpace =
                        error is java.io.IOException &&
                            error.message?.contains("ENOSPC", ignoreCase = true) == true
                    result.error(
                        if (isOutOfSpace) "insufficient_storage" else "map_copy_failed",
                        if (isOutOfSpace) {
                            "The device ran out of free storage while copying the map. " +
                                "Free internal storage and retry. A GeoPackage also needs " +
                                "extra space for its search and spatial index."
                        } else {
                            error.message ?: "Could not copy the selected map."
                        },
                        null,
                    )
                }
            }
        }.start()
    }
}
