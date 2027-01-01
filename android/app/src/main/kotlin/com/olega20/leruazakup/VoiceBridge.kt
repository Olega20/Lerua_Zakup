package com.olega20.leruazakup

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/** One explicit request, valid only for the lifetime of this Flutter activity. */
class VoiceBridge(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "lerua_zakup/voice")
    private var waiting: Int? = null
    private var granted = false
    private var active: Int? = null
    var resumed = false
        private set

    private val permissions = if (Build.VERSION.SDK_INT >= 33)
        arrayOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS)
    else arrayOf(Manifest.permission.RECORD_AUDIO)

    private fun allowed(name: String) =
        activity.checkSelfPermission(name) == PackageManager.PERMISSION_GRANTED

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    if (!resumed || active != null || waiting != null) {
                        result.error("busy", null, null)
                        return@setMethodCallHandler
                    }
                    waiting = call.arguments as Int
                    val missing = permissions.filterNot(::allowed)
                    if (missing.isEmpty()) permissionResult()
                    else activity.requestPermissions(missing.toTypedArray(), 4812)
                }
                "stop" -> stop()
                else -> return@setMethodCallHandler result.notImplemented()
            }
            result.success(null)
        }
    }

    fun permissionResult() {
        val id = waiting ?: return
        if (!allowed(Manifest.permission.RECORD_AUDIO)) return end("denied", id)
        if (!permissions.all(::allowed) ||
            !activity.getSystemService(NotificationManager::class.java).areNotificationsEnabled()
        ) return end("notifications", id)
        granted = true
        if (resumed) launch()
    }

    private fun launch() {
        val id = waiting ?: return
        if (!resumed || !granted) return
        waiting = null
        granted = false
        active = id
        VoiceService.owner = WeakReference(this)
        try {
            ContextCompat.startForegroundService(activity, Intent(activity, VoiceService::class.java)
                .putExtra("session", id))
        } catch (_: RuntimeException) {
            end("microphone", id)
        }
    }

    @Volatile var foregroundSince = 0L
        private set

    fun resume() {
        foregroundSince = android.os.SystemClock.elapsedRealtime()
        resumed = true
        launch()
    }

    fun pause() { resumed = false }

    fun cancelPrompt() {
        waiting?.let { end("off", it) }
    }

    fun stop() {
        cancelPrompt()
        val id = active ?: return
        end("off", id)
        activity.stopService(Intent(activity, VoiceService::class.java))
    }

    fun destroy() {
        stop()
        channel.setMethodCallHandler(null)
    }

    fun owns(id: Int) = active == id

    fun emit(event: String, id: Int, seq: Int = 0, text: String = "") {
        if (!owns(id) || (!resumed && event !in listOf("loading", "loaded", "ready"))) return
        channel.invokeMethod(event, listOf(id, seq, text))
    }

    fun end(event: String, id: Int) {
        if (active != id && waiting != id) return
        active = null
        waiting = null
        granted = false
        if (VoiceService.owner?.get() === this) VoiceService.owner = null
        channel.invokeMethod(event, listOf(id, 0, ""))
    }
}
