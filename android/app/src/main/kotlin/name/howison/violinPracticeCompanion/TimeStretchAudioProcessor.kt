package name.howison.violinPracticeCompanion

import android.content.Context
import android.util.Log
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.AudioProcessor.AudioFormat
import androidx.media3.common.audio.AudioProcessorChain
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Util
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs

/**
 * Slows (or speeds) a recording with SoundTouch, in place of Media3's Sonic.
 *
 * Sonic finds one pitch period and overlaps by it, which suits a voice and
 * smears a piano: below 100% the Merry Christmas backing track came out
 * "stretched and fuzzy" on PaperT while the iPad (AVPlayer's `.timeDomain`)
 * sounded clean (2026-12-10). SoundTouch is WSOLA tuned for music, the same
 * family as AVPlayer's; at 75% and 50% it sounded as good as the iPad.
 *
 * This mirrors `SonicAudioProcessor`'s contract, so DefaultAudioSink treats it
 * the same way: a new speed is taken at the next flush (the sink drains and
 * flushes on every speed change), it is inactive at 1×, so 100% plays the
 * decoder's samples untouched, and [getMediaDuration] maps time played out to
 * media time by the frames actually consumed, which is what the transport's
 * clock, and so the score's cursor, reads.
 *
 * 16-bit or float PCM in, the same out. All calls come on the playback thread.
 */
@OptIn(UnstableApi::class)
class TimeStretchAudioProcessor : AudioProcessor {
    private var speed = 1f
    private var pendingRecreation = false
    private var pendingInput = AudioFormat.NOT_SET
    private var pendingOutput = AudioFormat.NOT_SET
    private var inputFormat = AudioFormat.NOT_SET

    private var handle = 0L
    private var inputFrames = 0L
    private var outputFrames = 0L
    private var inputEnded = false

    private var samples = FloatArray(0)
    private var buffer: ByteBuffer = AudioProcessor.EMPTY_BUFFER
    private var output: ByteBuffer = AudioProcessor.EMPTY_BUFFER

    /** Takes effect at the next flush, as Sonic's does. */
    fun setSpeed(value: Float) {
        require(value > 0f)
        if (value != speed) {
            speed = value
            pendingRecreation = true
        }
    }

    /** Media time for [playoutDurationUs] of output since the last flush. */
    fun getMediaDuration(playoutDurationUs: Long): Long =
        if (outputFrames >= MIN_FRAMES_FOR_SCALING && handle != 0L) {
            val consumed = inputFrames - SoundTouchNative.unprocessed(handle)
            Util.scaleLargeTimestamp(playoutDurationUs, consumed, outputFrames)
        } else {
            (speed.toDouble() * playoutDurationUs).toLong()
        }

    override fun configure(inputAudioFormat: AudioFormat): AudioFormat {
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT &&
            inputAudioFormat.encoding != C.ENCODING_PCM_FLOAT
        ) {
            throw AudioProcessor.UnhandledAudioFormatException(inputAudioFormat)
        }
        pendingInput = inputAudioFormat
        pendingOutput = inputAudioFormat
        pendingRecreation = true
        return inputAudioFormat
    }

    override fun isActive(): Boolean =
        pendingOutput.sampleRate != Format.NO_VALUE && abs(speed - 1f) >= CLOSE_THRESHOLD

    override fun queueInput(inputBuffer: ByteBuffer) {
        if (!inputBuffer.hasRemaining() || handle == 0L) return
        val channels = inputFormat.channelCount
        val frames = inputBuffer.remaining() / inputFormat.bytesPerFrame
        val count = frames * channels
        if (samples.size < count) samples = FloatArray(count)
        val src = inputBuffer.slice().order(ByteOrder.nativeOrder())
        if (inputFormat.encoding == C.ENCODING_PCM_16BIT) {
            for (i in 0 until count) samples[i] = src.getShort() / 32768f
        } else {
            for (i in 0 until count) samples[i] = src.getFloat()
        }
        inputBuffer.position(inputBuffer.limit())
        SoundTouchNative.put(handle, samples, frames)
        inputFrames += frames
    }

    override fun queueEndOfStream() {
        if (handle != 0L) SoundTouchNative.flush(handle)
        inputEnded = true
    }

    override fun getOutput(): ByteBuffer {
        if (handle != 0L) {
            val frames = SoundTouchNative.available(handle)
            if (frames > 0) {
                val channels = inputFormat.channelCount
                val count = frames * channels
                if (samples.size < count) samples = FloatArray(count)
                val got = SoundTouchNative.receive(handle, samples, frames)
                val bytes = got * inputFormat.bytesPerFrame
                if (buffer.capacity() < bytes) {
                    buffer = ByteBuffer.allocateDirect(bytes).order(ByteOrder.nativeOrder())
                } else {
                    buffer.clear()
                }
                if (inputFormat.encoding == C.ENCODING_PCM_16BIT) {
                    for (i in 0 until got * channels) {
                        val v = (samples[i] * 32768f).coerceIn(-32768f, 32767f)
                        buffer.putShort(v.toInt().toShort())
                    }
                } else {
                    for (i in 0 until got * channels) buffer.putFloat(samples[i])
                }
                buffer.flip()
                outputFrames += got
                output = buffer
            }
        }
        val out = output
        output = AudioProcessor.EMPTY_BUFFER
        return out
    }

    override fun isEnded(): Boolean =
        inputEnded && (handle == 0L || SoundTouchNative.available(handle) == 0)

    override fun flush() {
        if (isActive()) {
            inputFormat = pendingInput
            if (pendingRecreation || handle == 0L) {
                release()
                handle = SoundTouchNative.create(inputFormat.sampleRate, inputFormat.channelCount, speed)
                Log.i(TAG, "SoundTouch at ${speed}x, ${inputFormat.sampleRate} Hz x${inputFormat.channelCount}" +
                    if (handle == 0L) " FAILED" else "")
                pendingRecreation = false
            } else {
                SoundTouchNative.clear(handle)
            }
        }
        output = AudioProcessor.EMPTY_BUFFER
        inputFrames = 0
        outputFrames = 0
        inputEnded = false
    }

    override fun reset() {
        release()
        speed = 1f
        pendingInput = AudioFormat.NOT_SET
        pendingOutput = AudioFormat.NOT_SET
        inputFormat = AudioFormat.NOT_SET
        buffer = AudioProcessor.EMPTY_BUFFER
        output = AudioProcessor.EMPTY_BUFFER
        samples = FloatArray(0)
        inputFrames = 0
        outputFrames = 0
        inputEnded = false
        pendingRecreation = false
    }

    private fun release() {
        if (handle != 0L) SoundTouchNative.destroy(handle)
        handle = 0L
    }

    private companion object {
        const val TAG = "TimeStretch"
        const val CLOSE_THRESHOLD = 0.0001f
        /** Sonic waits for 1024 bytes; about the same in frames. */
        const val MIN_FRAMES_FOR_SCALING = 256L
    }
}

/**
 * DefaultAudioSink's processor chain with [TimeStretchAudioProcessor] where
 * Sonic would be. Pitch stays 1 (the app never asks for another) and silence
 * is never skipped, as before.
 */
@OptIn(UnstableApi::class)
class TimeStretchProcessorChain : AudioProcessorChain {
    private val stretch = TimeStretchAudioProcessor()

    override fun getAudioProcessors(): Array<AudioProcessor> = arrayOf(stretch)

    override fun applyPlaybackParameters(playbackParameters: PlaybackParameters): PlaybackParameters {
        stretch.setSpeed(playbackParameters.speed)
        return PlaybackParameters(playbackParameters.speed)
    }

    override fun applySkipSilenceEnabled(skipSilenceEnabled: Boolean) = false

    override fun getMediaDuration(playoutDuration: Long): Long =
        if (stretch.isActive) stretch.getMediaDuration(playoutDuration) else playoutDuration

    override fun getSkippedOutputFrameCount() = 0L
}

/** The default renderers, with an audio sink that stretches by SoundTouch. */
@OptIn(UnstableApi::class)
class TimeStretchRenderersFactory(context: Context) : DefaultRenderersFactory(context) {
    override fun buildAudioSink(
        context: Context,
        enableFloatOutput: Boolean,
        enableAudioOutputPlaybackParameters: Boolean,
    ): AudioSink = DefaultAudioSink.Builder(context)
        .setEnableFloatOutput(enableFloatOutput)
        .setEnableAudioOutputPlaybackParameters(enableAudioOutputPlaybackParameters)
        .setAudioProcessorChain(TimeStretchProcessorChain())
        .build()
}

/** soundtouch_jni.cpp. Handles are SoundTouch instances; 0 is none. */
object SoundTouchNative {
    init {
        System.loadLibrary("vpc_soundtouch")
    }

    external fun create(sampleRate: Int, channels: Int, tempo: Float): Long
    external fun destroy(handle: Long)
    external fun put(handle: Long, samples: FloatArray, frames: Int)
    external fun receive(handle: Long, out: FloatArray, maxFrames: Int): Int
    external fun available(handle: Long): Int
    external fun unprocessed(handle: Long): Int
    external fun flush(handle: Long)
    external fun clear(handle: Long)
}
