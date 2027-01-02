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
    // Immutable snapshot; the audio thread is the only TinyASR session owner.
    data class Bias(val text: String, val since: Long, val revision: Int = 0)
    data class Continuous(val enabled: Boolean, val since: Long)
    @Volatile var continuous = Continuous(false, 0L)
        private set
    private fun updateContinuous(enabled: Boolean) {
        continuous = Continuous(enabled, android.os.SystemClock.elapsedRealtime())
    }
    @Volatile var bias = Bias("", 0L)
        private set

    private fun updateBias(text: String, revision: Int = bias.revision) {
        if (text != bias.text || revision != bias.revision) {
            bias = Bias(text, android.os.SystemClock.elapsedRealtime(), revision)
        }
    }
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
                "question" -> {
                    ask(result)
                    return@setMethodCallHandler
                }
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
                "context" -> {
                    val args = call.arguments as? List<*>
                    val text = args?.getOrNull(1) as? String
                    val revision = args?.getOrNull(2) as? Int ?: bias.revision
                    if (args?.getOrNull(0) == active && active != null &&
                        text != null && text.length <= 1024 && !text.contains('\u0000') && revision >= bias.revision) {
                        updateBias(text, revision)
                    }
                }
                "continuous" -> {
                    val args = call.arguments as? List<*>
                    val enabled = args?.getOrNull(1) as? Boolean
                    val valid = active != null && args?.getOrNull(0) == active &&
                        resumed && enabled != null
                    if (valid) updateContinuous(enabled == true)
                    result.success(valid)
                    return@setMethodCallHandler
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
        updateBias("", 0)
        updateContinuous(false)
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

    private var player: android.media.MediaPlayer? = null
    private var reply: MethodChannel.Result? = null
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private val timeout = Runnable { completeQuestion(false) }

    private fun completeQuestion(success: Boolean) {
        val callback = reply ?: return
        handler.removeCallbacks(timeout)
        reply = null
        player?.release()
        player = null
        // Discard recognition from the speaker and the trailing audio buffer.
        foregroundSince = android.os.SystemClock.elapsedRealtime() + 180
        callback.success(success && resumed && active != null)
    }

    private fun ask(result: MethodChannel.Result) {
        if (!resumed || active == null || reply != null) {
            result.success(false)
            return
        }
        reply = result
        foregroundSince = Long.MAX_VALUE
        try {
            val audio = activity.getSystemService(android.media.AudioManager::class.java) ?: return completeQuestion(false)
            if (audio.getStreamVolume(android.media.AudioManager.STREAM_MUSIC) == 0) {
                completeQuestion(false)
                return
            }
            val sound = android.media.MediaPlayer.create(activity, R.raw.all_locations)
                ?: return completeQuestion(false)
            player = sound
            sound.setOnCompletionListener { if (player === it) completeQuestion(true) }
            sound.setOnErrorListener { failed, _, _ ->
                if (player === failed) completeQuestion(false)
                true
            }
            handler.postDelayed(timeout, 5000)
            sound.start()
        } catch (_: RuntimeException) {
            completeQuestion(false)
        }
    }

    fun pause() {
        resumed = false
        updateContinuous(false)
        updateBias("")
        completeQuestion(false)
    }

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
        channel.invokeMethod(event, listOf(id, seq, text, bias.revision))
    }

    fun end(event: String, id: Int) {
        if (active != id && waiting != id) return
        completeQuestion(false)
        updateBias("", 0)
        updateContinuous(false)
        active = null
        waiting = null
        granted = false
        if (VoiceService.owner?.get() === this) VoiceService.owner = null
        channel.invokeMethod(event, listOf(id, 0, ""))
    }
}
