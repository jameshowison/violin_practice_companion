package name.howison.violinPracticeCompanion

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTimestamp
import android.media.MediaRecorder
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

/**
 * The microphone half of the speaker calibration: the Android port of
 * `ios/Runner/AudioCalibrationPlugin.swift`, for `lib/services/sync_calibrator.dart`.
 * Dart plays the click clip through the recording player (just_audio here) and
 * notes, by that player's clock, when each click went out. This listens, and
 * hands back the mic's click envelope placed on the same wall clock, so Dart
 * can measure the delay between the two.
 *
 * The envelope matches iOS exactly: the squared first difference of the
 * signal, averaged over 1 ms hops, so the clicks' attacks stand out. The
 * first hop is placed on the wall clock by AudioRecord's own capture
 * timestamp (when that frame reached the microphone), the counterpart of
 * iOS's host time; failing that, by the time it was read, less its length.
 *
 * Source: UNPROCESSED where the device has it, else MIC, with the built-in
 * microphone preferred, so a Bluetooth speaker isn't asked for its own mic
 * (which would drop it into its call profile). Android has no app-wide
 * session to put back, so `sessionChanged` is always false. The trace calls
 * (traceStart/mark/traceStop) are iOS diagnostics and do nothing here.
 *
 * Registered by hand from [MainActivity], which forwards the permission result.
 */
class AudioCalibrationPlugin(
    messenger: BinaryMessenger,
    private val context: Context,
) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, CHANNEL_NAME).apply {
        setMethodCallHandler(this@AudioCalibrationPlugin)
    }

    /** Set by [MainActivity]: needed to ask for the microphone. */
    var activity: Activity? = null
    private var pendingStart: MethodChannel.Result? = null

    private val lock = Object()
    private var record: AudioRecord? = null
    private var reader: Thread? = null
    @Volatile private var running = false

    // Guarded by [lock].
    private var envelope = FloatArray(0)
    private var count = 0
    private var startWall: Double? = null
    private var timestampValid = false
    private var sampleRate = 48000
    private var hopFrames = 48
    private var framesSeen = 0L
    private var drift = 0.0

    fun dispose() {
        teardown()
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> requestThenStart(result)
            "stop" -> result.success(stop())
            "traceStart", "mark" -> result.success(null)
            "traceStop" -> result.success(emptyList<Any>())
            else -> result.notImplemented()
        }
    }

    private fun requestThenStart(result: MethodChannel.Result) {
        if (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            startAndReply(result)
            return
        }
        val a = activity
        if (a == null || pendingStart != null) {
            result.error("permission", "Microphone access is off", null)
            return
        }
        pendingStart = result
        a.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQUEST_CODE)
    }

    /** From [MainActivity.onRequestPermissionsResult]; true if it was ours. */
    fun onPermissionResult(requestCode: Int, grants: IntArray): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val result = pendingStart ?: return true
        pendingStart = null
        if (grants.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            startAndReply(result)
        } else {
            result.error("permission", "Microphone access is off", null)
        }
        return true
    }

    private fun startAndReply(result: MethodChannel.Result) {
        try {
            result.success(start())
        } catch (e: Exception) {
            teardown()
            result.error("start", e.message ?: "$e", null)
        }
    }

    @SuppressLint("MissingPermission") // checked in requestThenStart
    private fun start(): Map<String, Any> {
        teardown()
        val before = AudioRoutePlugin.portType(AudioRoutePlugin.mediaOutput(context))
        val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val rate = audio.getProperty(AudioManager.PROPERTY_OUTPUT_SAMPLE_RATE)
            ?.toIntOrNull()?.takeIf { it > 0 } ?: 48000
        val unprocessed =
            audio.getProperty(AudioManager.PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED) == "true"
        val source =
            if (unprocessed) MediaRecorder.AudioSource.UNPROCESSED else MediaRecorder.AudioSource.MIC
        val format = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
            .setSampleRate(rate)
            .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
            .build()
        val minBuf = AudioRecord.getMinBufferSize(
            rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_FLOAT
        )
        val r = AudioRecord.Builder()
            .setAudioSource(source)
            .setAudioFormat(format)
            .setBufferSizeInBytes(maxOf(minBuf, rate * 4 / 5)) // ≥ 200 ms
            .build()
        if (r.state != AudioRecord.STATE_INITIALIZED) {
            r.release()
            throw IllegalStateException("No microphone input")
        }
        audio.getDevices(AudioManager.GET_DEVICES_INPUTS)
            .firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_MIC }
            ?.let { r.setPreferredDevice(it) }

        synchronized(lock) {
            envelope = FloatArray(12000)
            count = 0
            startWall = null
            timestampValid = false
            sampleRate = rate
            hopFrames = maxOf(1, Math.round(rate / 1000.0).toInt())
            framesSeen = 0
            drift = 0.0
        }
        r.startRecording()
        record = r
        running = true
        reader = thread(name = "calibration-mic") { readLoop(r) }

        val after = AudioRoutePlugin.mediaOutput(context)
        return mapOf(
            "outputBefore" to before,
            "outputAfter" to AudioRoutePlugin.portType(after),
            "outputName" to (after?.productName?.toString() ?: ""),
            "input" to (r.routedDevice?.productName?.toString() ?: ""),
            "sampleRate" to rate.toDouble(),
            "inputLatency" to 0.0,
            "outputLatency" to 0.0,
            "source" to if (unprocessed) "unprocessed" else "mic",
        )
    }

    private fun readLoop(r: AudioRecord) {
        val buf = FloatArray(1024)
        var prev = 0f
        var acc = 0f
        var accN = 0
        val ts = AudioTimestamp()
        var firstTs: Pair<Long, Long>? = null // (framePosition, nanoTime) of the first good stamp
        while (running) {
            val n = r.read(buf, 0, buf.size, AudioRecord.READ_BLOCKING)
            if (n <= 0) continue
            val readWall = System.currentTimeMillis() / 1000.0
            val readMono = System.nanoTime()
            val stamped = r.getTimestamp(ts, AudioTimestamp.TIMEBASE_MONOTONIC) ==
                AudioRecord.SUCCESS && ts.nanoTime > 0
            synchronized(lock) {
                if (stamped) {
                    // When frame 0 was captured, on the monotonic clock, then
                    // moved onto the wall clock by the offset between the two.
                    val frame0Mono = ts.nanoTime - ts.framePosition * 1_000_000_000L / sampleRate
                    if (startWall == null || !timestampValid) {
                        startWall = readWall - (readMono - frame0Mono) / 1e9
                        timestampValid = true
                        firstTs = ts.framePosition to ts.nanoTime
                    } else firstTs?.let { (f0, t0) ->
                        // Sample count against capture clock: the timing
                        // error at the end, as iOS reports it.
                        drift = (ts.nanoTime - t0) / 1e9 - (ts.framePosition - f0).toDouble() / sampleRate
                    }
                } else if (startWall == null) {
                    startWall = readWall - (framesSeen + n).toDouble() / sampleRate
                }
                for (i in 0 until n) {
                    val x = buf[i]
                    val d = x - prev
                    prev = x
                    acc += d * d
                    accN++
                    if (accN == hopFrames) {
                        if (count == envelope.size) envelope = envelope.copyOf(envelope.size * 2)
                        envelope[count++] = acc / hopFrames
                        acc = 0f
                        accN = 0
                    }
                }
                framesSeen += n
            }
        }
    }

    private fun stop(): Map<String, Any> {
        teardown()
        synchronized(lock) {
            return mapOf(
                "startWall" to (startWall ?: 0.0),
                "hop" to hopFrames.toDouble() / sampleRate,
                "energy" to envelope.copyOf(count),
                "hostTimeValid" to timestampValid,
                "driftSeconds" to drift,
                "inputLatency" to 0.0,
                "sessionChanged" to false,
            )
        }
    }

    private fun teardown() {
        running = false
        record?.let {
            try {
                it.stop()
            } catch (_: IllegalStateException) {
            }
        }
        reader?.join(500)
        reader = null
        record?.release()
        record = null
    }

    companion object {
        const val CHANNEL_NAME = "violin_practice_companion/audio_calibration"
        private const val REQUEST_CODE = 4711
    }
}
