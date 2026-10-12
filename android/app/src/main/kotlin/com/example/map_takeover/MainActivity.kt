package com.example.map_takeover

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.GnssStatus
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Surface
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream

class MainActivity : FlutterActivity() {
    private val mapImportChannelName = "map_takeover/android_map_import"
    private val locationStatusChannelName = "map_takeover/location_status"
    private val locationStatusEventsChannelName = "map_takeover/location_status_events"
    private val mapFileRequestCode = 0x4D50
    private var pendingMapPickResult: MethodChannel.Result? = null
    private var locationStatusSink: EventChannel.EventSink? = null
    private var gnssStatusCallback: GnssStatus.Callback? = null
    private var rotationSensorListener: SensorEventListener? = null
    private var lastHeading: Double? = null
    private var satellitesUsed: Int? = null
    private var satellitesVisible: Int? = null
    private var averageCn0DbHz: Double? = null
    private var satellitesAvailable = false
    private var lastStatusEmissionMillis = 0L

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
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            locationStatusChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    startGnssStatusMonitoring()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            locationStatusEventsChannelName,
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                locationStatusSink = events
                startCompassMonitoring()
                emitLocationStatus(force = true)
            }

            override fun onCancel(arguments: Any?) {
                locationStatusSink = null
                stopCompassMonitoring()
                stopGnssStatusMonitoring()
            }
        })
    }

    private fun startCompassMonitoring() {
        if (rotationSensorListener != null) return
        val sensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        val rotationSensor = sensorManager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
        if (rotationSensor == null) {
            emitLocationStatus(force = true)
            return
        }
        val listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                val rotationMatrix = FloatArray(9)
                val orientation = FloatArray(3)
                SensorManager.getRotationMatrixFromVector(rotationMatrix, event.values)
                val displayRotation =
                    (getSystemService(Context.WINDOW_SERVICE) as WindowManager)
                        .defaultDisplay.rotation
                val axisX: Int
                val axisY: Int
                when (displayRotation) {
                    Surface.ROTATION_90 -> {
                        axisX = SensorManager.AXIS_Y
                        axisY = SensorManager.AXIS_MINUS_X
                    }
                    Surface.ROTATION_180 -> {
                        axisX = SensorManager.AXIS_MINUS_X
                        axisY = SensorManager.AXIS_MINUS_Y
                    }
                    Surface.ROTATION_270 -> {
                        axisX = SensorManager.AXIS_MINUS_Y
                        axisY = SensorManager.AXIS_X
                    }
                    else -> {
                        axisX = SensorManager.AXIS_X
                        axisY = SensorManager.AXIS_Y
                    }
                }
                val remapped = FloatArray(9)
                if (SensorManager.remapCoordinateSystem(
                        rotationMatrix,
                        axisX,
                        axisY,
                        remapped,
                    )
                ) {
                    SensorManager.getOrientation(remapped, orientation)
                    lastHeading = ((Math.toDegrees(orientation[0].toDouble()) + 360) % 360)
                    emitLocationStatus()
                }
            }

            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
        }
        rotationSensorListener = listener
        sensorManager.registerListener(
            listener,
            rotationSensor,
            SensorManager.SENSOR_DELAY_UI,
        )
    }

    private fun stopCompassMonitoring() {
        val listener = rotationSensorListener ?: return
        val sensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        sensorManager.unregisterListener(listener)
        rotationSensorListener = null
    }

    private fun startGnssStatusMonitoring() {
        if (gnssStatusCallback != null) {
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) {
            satellitesAvailable = false
            emitLocationStatus(force = true)
            return
        }
        if (checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION) !=
            android.content.pm.PackageManager.PERMISSION_GRANTED
        ) {
            satellitesAvailable = false
            emitLocationStatus(force = true)
            return
        }
        val locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val callback = object : GnssStatus.Callback() {
            override fun onSatelliteStatusChanged(status: GnssStatus) {
                var used = 0
                var cn0Total = 0.0
                var cn0Count = 0
                for (index in 0 until status.satelliteCount) {
                    if (status.usedInFix(index)) {
                        used += 1
                        val cn0 = status.getCn0DbHz(index)
                        if (cn0 > 0) {
                            cn0Total += cn0
                            cn0Count += 1
                        }
                    }
                }
                satellitesUsed = used
                satellitesVisible = status.satelliteCount
                averageCn0DbHz = if (cn0Count == 0) null else cn0Total / cn0Count
                emitLocationStatus()
            }
        }
        gnssStatusCallback = callback
        satellitesAvailable = locationManager.registerGnssStatusCallback(
            callback,
            Handler(Looper.getMainLooper()),
        )
        if (!satellitesAvailable) {
            gnssStatusCallback = null
        }
        emitLocationStatus(force = true)
    }

    private fun stopGnssStatusMonitoring() {
        val callback = gnssStatusCallback ?: return
        val locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        locationManager.unregisterGnssStatusCallback(callback)
        gnssStatusCallback = null
    }

    private fun emitLocationStatus(force: Boolean = false) {
        val now = SystemClock.elapsedRealtime()
        if (!force && now - lastStatusEmissionMillis < 150) return
        lastStatusEmissionMillis = now
        val status = mapOf(
            "headingDegrees" to lastHeading,
            "satellitesAvailable" to satellitesAvailable,
            "satellitesUsed" to satellitesUsed,
            "satellitesVisible" to satellitesVisible,
            "averageCn0DbHz" to averageCn0DbHz,
        )
        runOnUiThread { locationStatusSink?.success(status) }
    }

    override fun onDestroy() {
        stopCompassMonitoring()
        stopGnssStatusMonitoring()
        super.onDestroy()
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
