package com.olega20.leruazakup

import android.Manifest
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import androidx.annotation.Keep
import java.io.File
import kotlin.concurrent.thread
import org.json.JSONArray
import org.json.JSONObject

@Keep
class VoiceInput(
    private val context: android.content.Context,
    private val foregroundSince: () -> Long,
    private val contextBias: () -> VoiceBridge.Bias,
    private val continuousMode: () -> VoiceBridge.Continuous,
    private val emit: (String, Int, String) -> Unit
) {
    private val main = android.os.Handler(android.os.Looper.getMainLooper())
    @Volatile private var active = true
    fun stop() { active = false }
    private external fun openModel(model: String, vad: String): Long
    private external fun push(handle: Long, samples: ShortArray, count: Int): String?
    private external fun closeModel(handle: Long)
    private external fun setContext(handle: Long, text: ByteArray)

    private fun unpack(name: String): File {
        val file = File.createTempFile("tiny", ".model", context.cacheDir)
        try {
            // Android asset merger expands .gz files and strips the suffix during packaging.
            context.assets.open("tiny/$name").use { stream ->
                file.outputStream().use { stream.copyTo(it) }
            }
            return file
        } catch (error: Throwable) {
            file.delete()
            throw error
        }
    }

    private fun load(): Long {
        System.loadLibrary("commands")
        val model = unpack("en-ru-uk.tzf")
        try {
            val vad = unpack("silero_vad.onnx")
            try {
                return openModel(model.path, vad.path)
            } finally { vad.delete() }
        } finally { model.delete() }
    }

    // Only the explicit experimental mode forwards timed word hypotheses
    // inside this app. No audio, storage, network, or external logging.
    private fun navigationWords(started: Long, cutoff: Long, vararg groups: JSONArray?): String {
        val out = JSONArray()
        for (group in groups) {
            if (group == null) continue
            for (i in 0 until group.length()) {
                if (out.length() >= 128) return out.toString()
                val word = group.optJSONObject(i) ?: continue
                val text = word.optString("text", "")
                val from = word.optDouble("start", -1.0)
                val to = word.optDouble("end", -1.0)
                if (text.isEmpty() || text.length > 64 || !from.isFinite() || !to.isFinite() ||
                    from < 0 || to < from || to > 86400 ||
                    started + (from * 1000).toLong() < cutoff) continue
                out.put(JSONObject().put("text", text).put("start", from).put("end", to))
            }
        }
        return out.toString()
    }

    fun start() {
        emit("loading", 0, "")
        thread(name = "TinyASR") {
            var handle = 0L
            var recorder: AudioRecord? = null
            try {
                handle = load()
                check(handle != 0L)
                main.post { if (active) emit("loaded", 0, "") }
                if (!active || context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) return@thread
                val mono = AudioFormat.CHANNEL_IN_MONO
                val pcm = AudioFormat.ENCODING_PCM_16BIT
                val minimum = AudioRecord.getMinBufferSize(16000, mono, pcm)
                check(minimum > 0)
                val mic = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION,
                    16000, mono, pcm, maxOf(64000, minimum))
                recorder = mic
                if (!active) return@thread
                val started = android.os.SystemClock.elapsedRealtime()
                mic.startRecording()
                check(mic.recordingState == AudioRecord.RECORDSTATE_RECORDING)
                main.post { if (active) emit("ready", 0, "") }
                val buffer = ShortArray(1600)
                var sequence = 0
                var peak = 0
                var frames = 0L
                var lastMeter = 0L
                var applied: VoiceBridge.Bias? = null
                // Full-context open words and EOU pauses are independent observations.
                // Keep only transient local hypotheses in experimental mode.
                var settledOpen: JSONArray? = null
                var settledPause = -1.0
                var settledBias: VoiceBridge.Bias? = null
                var settledMode: VoiceBridge.Continuous? = null
                while (active) {
                    val n = mic.read(buffer, 0, buffer.size)
                    check(n > 0)
                    for (j in 0 until n) peak = maxOf(peak, kotlin.math.abs(buffer[j].toInt()))
                    frames += n
                    if (frames - lastMeter >= 8000) {
                        val level = peak
                        val ticks = (frames / 1600).toInt()
                        main.post { if (active) emit("meter", ticks, level.toString()) }
                        peak = 0
                        lastMeter = frames
                    }
                    if (!active) break
                    val snapshot = contextBias()
                    val navSnapshot = continuousMode()
                    if (applied !== snapshot) {
                        setContext(handle, snapshot.text.toByteArray(Charsets.UTF_8))
                        applied = snapshot
                    }
                    if (settledBias !== snapshot || settledMode !== navSnapshot || !navSnapshot.enabled) {
                        settledOpen = null
                        settledPause = -1.0
                        settledBias = snapshot
                        settledMode = navSnapshot
                    }
                    val events = JSONArray(checkNotNull(push(handle, buffer, n)))
                    val frameMillis = frames / 16L
                    var committedBatch = false
                    for (i in 0 until events.length()) {
                        val event = events.getJSONObject(i)
                        val kind = event.getString("type")
                        if (kind != "commit") {
                            if (navSnapshot.enabled) {
                                if (kind == "eou") {
                                    // A negative EOU score means the model expects more speech.
                                    // Do not fast-dispatch one open hypothesis in that case.
                                    settledPause = if (event.optDouble("p", 0.0) > 0.5)
                                        event.optDouble("at", -1.0) else -1.0
                                } else if (kind == "partial") {
                                    val open = event.optJSONArray("open")
                                    val tail = event.optJSONArray("tail")
                                    // No tail guesses, aliases, longer phrases or warehouse choices.
                                    val single = open?.optJSONObject(0)
                                    val word = single?.optString("text", "")?.trim()
                                        ?.lowercase(java.util.Locale.ROOT)?.trim('.', ',', '!', '?', '…')
                                    settledOpen = if (open?.length() == 1 && (tail?.length() ?: 0) == 0 &&
                                        (word == "далее" || word == "назад")) open else null
                                }
                            }
                            if (kind == "eou" || (kind == "partial" &&
                                (event.optJSONArray("open")?.length() ?: 0) +
                                (event.optJSONArray("tail")?.length() ?: 0) > 0)) {
                                val navWords = if (kind == "partial" && navSnapshot.enabled)
                                    navigationWords(started, maxOf(foregroundSince(), snapshot.since, navSnapshot.since),
                                        event.optJSONArray("open"), event.optJSONArray("tail"))
                                    else null
                                main.post {
                                    if (active) {
                                        emit(kind, 0, "")
                                        if (navWords != null && navSnapshot === continuousMode() &&
                                            snapshot === contextBias() && navSnapshot.enabled) {
                                            // Ignore all old words after foreground/prompt/screen transitions.
                                            val cutoff = maxOf(foregroundSince(), snapshot.since, navSnapshot.since)
                                            val current = navigationWords(started, cutoff, JSONArray(navWords))
                                            if (current != "[]") emit("partial_nav", 0, current)
                                        }
                                    }
                                }
                            }
                            continue
                        }
                        committedBatch = true
                        settledOpen = null
                        settledPause = -1.0
                        val words = event.getJSONArray("words")
                        // Session timestamps are relative to the first PCM frame. Reject
                        // buffered speech from a previous foreground interval as well.
                        val first = words.optJSONObject(0)?.optDouble("start", -1.0) ?: continue
                        if (first < 0) continue
                        val spoken = started + (first * 1000).toLong()
                        val phrase = (0 until words.length()).joinToString(" ") {
                            words.getJSONObject(it).getString("text")
                        }
                        val seq = ++sequence
                        // Approximate time from the model's last word timestamp to
                        // delivery on the UI thread. Only milliseconds are retained;
                        // no samples, transcripts or recordings are added to logs.
                        val last = words.optJSONObject(words.length() - 1)?.optDouble("end", -1.0) ?: -1.0
                        main.post {
                            if (!active) return@post
                            if (snapshot === contextBias() &&
                                spoken >= maxOf(foregroundSince(), snapshot.since, continuousMode().since)) {
                                val navNow = continuousMode()
                                if (navNow.enabled) {
                                    val navWords = navigationWords(started, maxOf(foregroundSince(), snapshot.since, navNow.since), words)
                                    emit("commit_nav", seq, navWords)
                                }
                                if (last.isFinite() && last >= first) {
                                    val approx = android.os.SystemClock.elapsedRealtime() - (started + (last * 1000).toLong())
                                    if (approx in 0L..60000L) emit("timing", seq, approx.toString())
                                    val endpoint = frameMillis - (last * 1000).toLong()
                                    val backlog = android.os.SystemClock.elapsedRealtime() - started - frameMillis
                                    if (endpoint in 0L..60000L && backlog in 0L..60000L) {
                                        emit("timing_detail", seq, "$endpoint,$backlog")
                                    }
                                }
                                emit("final", seq, phrase)
                            } else emit("stale", seq, "")
                        }
                    }
                    // A final correction/commit can follow EOU in this same push.
                    // In that case rely on final; the cached open is not authoritative.
                    if (navSnapshot.enabled && !committedBatch) {
                        val open = settledOpen
                        val end = open?.optJSONObject(0)?.optDouble("end", -1.0) ?: -1.0
                        // At least 400 ms of model-observed pause since the full-context
                        // word, from the current input buffer (never reuse an old EOU).
                        if (open != null && end >= 0.0 && settledPause.isFinite() &&
                            settledPause - end >= 0.4 &&
                            frameMillis / 1000.0 - settledPause in 0.0..0.24) {
                            val payload = navigationWords(started, maxOf(foregroundSince(), snapshot.since, navSnapshot.since), open)
                            settledOpen = null
                            settledPause = -1.0
                            main.post {
                                if (active && navSnapshot === continuousMode() && snapshot === contextBias() &&
                                    navSnapshot.enabled) {
                                    val current = navigationWords(started, maxOf(foregroundSince(), snapshot.since, navSnapshot.since), JSONArray(payload))
                                    if (current != "[]") emit("settled_nav", 0, current)
                                }
                            }
                        }
                    }
                }
            } catch (_: Exception) {
                // Report locally without logging audio or transcripts.
            } catch (_: LinkageError) {
                // Unsupported ABI or missing native library.
            } finally {
                recorder?.release()
                if (handle != 0L) {
                    setContext(handle, ByteArray(0))
                    closeModel(handle)
                }
                val error = if (handle == 0L) "model" else "microphone"
                main.post {

                    if (active) {
                        active = false
                        emit(error, 0, "")
                    }
                }
            }
        }
    }
}
