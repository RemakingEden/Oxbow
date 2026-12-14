package org.rewilding.rewilding_app

import android.content.pm.PackageManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pendingSensorsRequest: MethodChannel.Result? = null
    private var captureGallery: CaptureGallery? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        captureGallery = CaptureGallery(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SENSORS_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "request") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val permissionExists = try {
                    packageManager.getPermissionInfo(SENSORS_PERMISSION, 0)
                    true
                } catch (_: PackageManager.NameNotFoundException) {
                    false
                }
                if (!permissionExists ||
                    checkSelfPermission(SENSORS_PERMISSION) == PackageManager.PERMISSION_GRANTED
                ) {
                    result.success(true)
                } else if (pendingSensorsRequest != null) {
                    result.error("request_in_progress", "Sensors permission request is already open.", null)
                } else {
                    pendingSensorsRequest = result
                    requestPermissions(arrayOf(SENSORS_PERMISSION), SENSORS_REQUEST_CODE)
                }
            }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        captureGallery?.onRequestPermissionsResult(requestCode, grantResults)
        if (requestCode == SENSORS_REQUEST_CODE) {
            pendingSensorsRequest?.success(
                checkSelfPermission(SENSORS_PERMISSION) == PackageManager.PERMISSION_GRANTED,
            )
            pendingSensorsRequest = null
        }
    }

    override fun onDestroy() {
        captureGallery?.close()
        super.onDestroy()
    }

    companion object {
        private const val SENSORS_CHANNEL = "org.rewilding.rewilding_app/orientation_sensors"
        private const val SENSORS_PERMISSION = "android.permission.OTHER_SENSORS"
        private const val SENSORS_REQUEST_CODE = 6001
    }
}
