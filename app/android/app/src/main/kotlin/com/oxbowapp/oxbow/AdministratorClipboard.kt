package com.oxbowapp.oxbow

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.os.SystemClock
import java.util.UUID

internal class AdministratorClipboard(private val activity: MainActivity) {
    private val clipboard = activity.getSystemService(ClipboardManager::class.java)
    // Persist only a random clip marker and deadline so cleanup survives a restart.
    private val pending = activity.getSharedPreferences("admin_clipboard", Context.MODE_PRIVATE)
    private val handler = Handler(Looper.getMainLooper())
    private val cleanup = Runnable { checkExpiry() }

    fun copy(password: String, lifetimeMillis: Long): Boolean {
        val manager = clipboard ?: return false
        if (password.isEmpty() || !activity.hasWindowFocus()) return false
        val marker = UUID.randomUUID().toString()
        val clip = ClipData.newPlainText("Administrator password", password)
        clip.description.extras = PersistableBundle().apply {
            putBoolean("android.content.extra.IS_SENSITIVE", true)
            putString(MARKER, marker)
        }
        manager.setPrimaryClip(clip)
        pending.edit()
            .putString(MARKER, marker)
            .putLong(DEADLINE, SystemClock.elapsedRealtime() + lifetimeMillis)
            .apply()
        checkExpiry()
        return true
    }

    fun checkExpiry() {
        handler.removeCallbacks(cleanup)
        val marker = pending.getString(MARKER, null) ?: return
        val remaining = pending.getLong(DEADLINE, 0) - SystemClock.elapsedRealtime()
        if (remaining in 1L..MAX_LIFETIME_MS) {
            handler.postDelayed(cleanup, remaining)
            return
        }

        // Android 10+ restricts background reads. Retry when the window regains focus.
        if (Build.VERSION.SDK_INT >= 29 && !activity.hasWindowFocus()) return
        val manager = clipboard ?: return
        try {
            if (manager.primaryClipDescription?.extras?.getString(MARKER) == marker) {
                if (Build.VERSION.SDK_INT >= 28) {
                    manager.clearPrimaryClip()
                } else {
                    manager.setPrimaryClip(ClipData.newPlainText("", ""))
                }
            }
            pending.edit().clear().apply()
        } catch (_: SecurityException) {
            // Focus may have changed during the check. Leave the marker for the next resume.
        }
    }

    fun close() {
        handler.removeCallbacks(cleanup)
    }

    private companion object {
        const val MAX_LIFETIME_MS = 300_000L
        const val MARKER = "com.oxbowapp.oxbow.clip_id"
        const val DEADLINE = "deadline"
    }
}
