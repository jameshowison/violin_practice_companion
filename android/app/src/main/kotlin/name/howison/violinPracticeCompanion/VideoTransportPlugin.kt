package name.howison.violinPracticeCompanion

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.SurfaceView
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.SeekParameters
import androidx.media3.exoplayer.source.ClippingMediaSource
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File

/**
 * One ExoPlayer for a recording's sound AND its picture: Android's half of
 * `NativeTransport` (lib/services/media_transport.dart), the same channel as
 * iOS's VideoTransportPlugin.swift, whose class note says why one player.
 *
 * On Android the reason is a TV reached by Miracast. The sender stamps the
 * sound it captures and the frames it captures on one clock, and the TV plays
 * each by its stamp, so a picture and a sound that leave ONE player together
 * arrive together. A second, muted player for the picture had to be steered
 * after the sound by speed, plus a "TV picture" offset set by eye, and still
 * lagged on a Roku (PaperT, 2026-11-30).
 *
 * The picture goes into a Flutter texture (a SurfaceProducer), or, while a
 * second screen is connected and the whole screen isn't being mirrored, onto
 * that screen ([SecondScreenPlugin.offer]); events then carry `external`, and
 * the video window says where the picture went.
 *
 * Audio-only recordings and the calibration's click clip play through it too
 * (`picture: false`), so every recording, and the calibration that measures
 * its delay, reads the same clock. ExoPlayer's position follows the
 * AudioTrack's timestamp: the sound actually played out — on Miracast, the
 * sound the sender has taken from the remote submix.
 *
 * Channel `vpc/video_transport` — create {path, picture} → {id, textureId
 * (-1 without a picture), durationMs, width, height, rotation}; play {id,
 * rate}; pause {id}; seek {id, ms}; seekFresh {id, ms} (a plain seek here: the
 * fresh item is for an AirPlay trap); setRate {id, rate}; setEnd {id,
 * ms|null}; clock {id} → {positionUs, rate, wallUs}; dispose {id}.
 * Events on `vpc/video_transport/events`: {id, positionUs, rate, wallUs,
 * completed, failed, external} whenever the timeline changes, and twice a
 * second while it runs. `wallUs` is the Unix wall clock in microseconds, read
 * with the position: the clock of Dart's DateTime.now() and of the
 * calibration mic's stamps.
 *
 * Registered by hand from [MainActivity].
 */
@OptIn(UnstableApi::class)
class VideoTransportPlugin(
    messenger: BinaryMessenger,
    private val context: Context,
    private val textures: TextureRegistry,
    private val secondScreen: SecondScreenPlugin?,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private val channel = MethodChannel(messenger, CHANNEL).apply {
        setMethodCallHandler(this@VideoTransportPlugin)
    }
    private val events = EventChannel(messenger, "$CHANNEL/events").apply {
        setStreamHandler(this@VideoTransportPlugin)
    }
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private val players = mutableMapOf<Int, Transport>()
    private var nextId = 1

    fun dispose() {
        players.values.forEach { it.dispose() }
        players.clear()
        channel.setMethodCallHandler(null)
        events.setStreamHandler(null)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    private fun emit(event: Map<String, Any?>) {
        sink?.success(event)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "create") {
            val path = call.argument<String>("path")
            if (path == null || !File(path).exists()) {
                result.error("args", "no such file: $path", null)
                return
            }
            val id = nextId++
            val t = Transport(id, path, call.argument<Boolean>("picture") ?: true)
            players[id] = t
            t.load { info, error ->
                if (error != null) {
                    players.remove(id)?.dispose()
                    result.error("load", error, null)
                } else {
                    result.success(info)
                }
            }
            return
        }
        val id = call.argument<Int>("id")
        val t = id?.let { players[it] }
        if (t == null) {
            result.error("id", "no such player", null)
            return
        }
        when (call.method) {
            "play" -> {
                t.play((call.argument<Number>("rate") ?: 1.0).toFloat())
                result.success(null)
            }
            "pause" -> {
                t.pause()
                result.success(null)
            }
            "setRate" -> {
                t.setRate((call.argument<Number>("rate") ?: 1.0).toFloat())
                result.success(null)
            }
            "seek", "seekFresh" ->
                t.seek((call.argument<Number>("ms") ?: 0).toLong()) { result.success(null) }
            "setEnd" -> {
                t.setEnd(call.argument<Number>("ms")?.toLong())
                result.success(null)
            }
            "clock" -> result.success(t.clock())
            "dispose" -> {
                players.remove(id)?.dispose()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    companion object {
        const val CHANNEL = "vpc/video_transport"
        private const val TAG = "VideoTransport"
        private const val HEARTBEAT_MS = 500L
    }

    private inner class Transport(
        val id: Int,
        private val path: String,
        private val wantsPicture: Boolean,
    ) : Player.Listener, TextureRegistry.SurfaceProducer.Callback, TvPicture {
        // Slowed by Rubber Band, not Sonic: Sonic smears music below 1×
        // (TimeStretchAudioProcessor.kt).
        private val player: ExoPlayer =
            ExoPlayer.Builder(context, TimeStretchRenderersFactory(context)).build().apply {
            // Focus is audio_session's (app_audio_session.dart), as it is
            // for just_audio; music, as `.music()` gives it on Android.
            setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                    .build(),
                /* handleAudioFocus= */ false,
            )
            setSeekParameters(SeekParameters.EXACT)
        }
        private var producer: TextureRegistry.SurfaceProducer? = null
        private var tvView: SurfaceView? = null

        /** Whether Play is in force (Dart's `playing`), at an end too. */
        private var playing = false
        private var completed = false
        private var rate = 1f
        private var endMs: Long? = null
        /** Seeks asked for and not yet landed; see [seek]. */
        private var pendingSeeks = 0
        private var disposed = false
        private var onLoaded: ((Map<String, Any?>?, String?) -> Unit)? = null

        private val heartbeat = object : Runnable {
            override fun run() {
                if (disposed) return
                if (player.isPlaying) report()
                main.postDelayed(this, HEARTBEAT_MS)
            }
        }

        fun load(done: (Map<String, Any?>?, String?) -> Unit) {
            onLoaded = done
            player.addListener(this)
            if (wantsPicture) {
                producer = textures.createSurfaceProducer().also {
                    it.setCallback(this)
                    player.setVideoSurface(it.surface)
                }
            }
            setSourceKeeping(0)
            player.prepare()
        }

        private fun source(): MediaSource {
            val base = ProgressiveMediaSource.Factory(
                DefaultDataSource.Factory(context),
            ).createMediaSource(MediaItem.fromUri(Uri.fromFile(File(path))))
            val end = endMs ?: return base
            // The selection's end, exactly, as just_audio's
            // ClippingAudioSource gives on Android (the same media3 class).
            return ClippingMediaSource.Builder(base)
                .setEndPositionMs(end)
                .build()
        }

        private fun setSourceKeeping(positionMs: Long) {
            player.setMediaSource(source(), positionMs)
        }

        // ---- Player.Listener ---------------------------------------------

        override fun onPlaybackStateChanged(state: Int) {
            if (state == Player.STATE_READY) answerLoad()
            if (state == Player.STATE_ENDED && pendingSeeks == 0) {
                completed = true
                // Stop there, as AVPlayer does at its end (actionAtItemEnd
                // .pause): a seek afterwards must not set it going again
                // before Dart says Play. `playing` stays, as just_audio's does.
                player.playWhenReady = false
            }
            report()
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) = report()

        override fun onPlaybackParametersChanged(p: PlaybackParameters) = report()

        override fun onPlayerError(error: PlaybackException) {
            Log.w(TAG, "player $id: ${error.errorCodeName} ${error.message}")
            onLoaded?.let {
                onLoaded = null
                it(null, error.message ?: error.errorCodeName)
            }
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) {
            if (tvView != null || producer != null) offerToTv()
        }

        private fun answerLoad() {
            val done = onLoaded ?: return
            onLoaded = null
            val format = player.videoFormat
            val p = producer
            var textureId = -1L
            var width = 0
            var height = 0
            var rotation = 0
            if (p != null && format != null && format.width > 0) {
                textureId = p.id()
                val sideways = format.rotationDegrees == 90 || format.rotationDegrees == 270
                if (p.handlesCropAndRotation()) {
                    // Frames arrive turned already (the SurfaceTexture backend).
                    width = if (sideways) format.height else format.width
                    height = if (sideways) format.width else format.height
                } else {
                    // Frames as stored; the video window turns them.
                    width = format.width
                    height = format.height
                    rotation = format.rotationDegrees
                }
                p.setSize(format.width, format.height)
            } else if (p != null) {
                // Sound only after all: no texture.
                player.clearVideoSurface()
                p.release()
                producer = null
            }
            main.post(heartbeat)
            if (producer != null) offerToTv()
            done(
                mapOf(
                    "id" to id,
                    "textureId" to textureId,
                    "durationMs" to player.duration.coerceAtLeast(0),
                    "width" to width.toDouble(),
                    "height" to height.toDouble(),
                    "rotation" to rotation,
                ),
                null,
            )
        }

        // ---- The picture, here or on a TV ---------------------------------

        private fun offerToTv() {
            val size = player.videoSize
            val aspect = if (size.width > 0 && size.height > 0) {
                size.width * size.pixelWidthHeightRatio / size.height
            } else 16f / 9f
            secondScreen?.offer(this, aspect)
        }

        /**
         * From [SecondScreenPlugin]: the TV's surface to draw on, or null to
         * come back to the texture.
         */
        override fun showOn(view: SurfaceView?) {
            if (disposed || view === tvView) return
            tvView = view
            if (view != null) {
                player.setVideoSurfaceView(view)
            } else {
                player.setVideoSurface(producer?.surface)
            }
            Log.i(TAG, "player $id: picture ${if (view != null) "on the TV" else "here"}")
            report()
        }

        override fun onSurfaceAvailable() {
            if (tvView == null) player.setVideoSurface(producer?.surface)
        }

        override fun onSurfaceCleanup() {
            if (tvView == null) player.setVideoSurface(null)
        }

        // ---- Transport -----------------------------------------------------

        fun play(rate: Float) {
            this.rate = rate
            playing = true
            completed = false
            player.playbackParameters = PlaybackParameters(rate)
            player.playWhenReady = true
            report()
        }

        fun pause() {
            playing = false
            player.playWhenReady = false
            report()
        }

        fun setRate(rate: Float) {
            this.rate = rate
            player.playbackParameters = PlaybackParameters(rate)
        }

        /**
         * Answers once the player has taken the seek: a message sent after it
         * is handled on the playback thread after the seek, then posted here.
         * Until then an end reported is the old one's (see
         * [onPlaybackStateChanged]), as on iOS.
         */
        fun seek(ms: Long, done: () -> Unit) {
            completed = false
            pendingSeeks++
            // Not set going: after an end the player waits for Play, as
            // AVPlayer does; mid-play it carries on by itself.
            player.seekTo(ms)
            player.createMessage { _, _ ->
                pendingSeeks--
                report()
                done()
            }.setLooper(Looper.getMainLooper()).send()
        }

        /** Where the player stops by itself: the selection's end. */
        fun setEnd(ms: Long?) {
            if (ms == endMs) return
            endMs = ms
            setSourceKeeping(player.currentPosition)
            player.prepare()
        }

        fun clock(): Map<String, Any?> = mapOf(
            "positionUs" to player.currentPosition * 1000,
            "rate" to (if (player.isPlaying) player.playbackParameters.speed.toDouble() else 0.0),
            "wallUs" to System.currentTimeMillis() * 1000,
        )

        private fun report() {
            if (disposed || onLoaded != null) return
            emit(clock() + mapOf(
                "id" to id,
                "completed" to completed,
                "failed" to false,
                "external" to (tvView != null),
            ))
        }

        fun dispose() {
            if (disposed) return
            disposed = true
            main.removeCallbacks(heartbeat)
            secondScreen?.withdraw(this)
            tvView = null
            player.removeListener(this)
            player.release()
            producer?.release()
            producer = null
        }
    }
}
