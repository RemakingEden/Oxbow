package com.oxbowapp.oxbow

import android.content.ClipData
import android.content.ClipboardManager
import android.content.pm.PackageManager
import android.os.Build
import android.os.PersistableBundle
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private var pendingSensorsRequest: MethodChannel.Result? = null
    private var captureGallery: CaptureGallery? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.oxbowapp.oxbow/administrator")
            .setMethodCallHandler { call, result ->
                if (call.method != "copyPassword") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val password = call.arguments as? String
                if (password.isNullOrEmpty() || !hasWindowFocus()) {
                    result.success(false)
                    return@setMethodCallHandler
                }
                val clip = ClipData.newPlainText("Administrator password", password)
                if (Build.VERSION.SDK_INT >= 24) {
                    clip.description.extras = PersistableBundle().apply {
                        putBoolean("android.content.extra.IS_SENSITIVE", true)
                    }
                }
                getSystemService(ClipboardManager::class.java)?.let {
                    it.setPrimaryClip(clip)
                    result.success(true)
                } ?: result.success(false)
            }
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
        private const val SENSORS_CHANNEL = "com.oxbowapp.oxbow/orientation_sensors"
        private const val SENSORS_PERMISSION = "android.permission.OTHER_SENSORS"
        private const val SENSORS_REQUEST_CODE = 6001
    }
}
