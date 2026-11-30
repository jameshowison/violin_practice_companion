package name.howison.violinPracticeCompanion

import android.app.Activity
import android.app.Presentation
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.hardware.display.DisplayManager
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.view.Display
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.math.abs

/**
 * A recording's picture on a second screen: a TV reached by Miracast (Roku
 * calls it screen mirroring), HDMI or USB-C, while the score stays on the
 * device. Android's counterpart to sending the picture to an AirPlay TV on
 * iOS (VideoTransportPlugin.swift); see `lib/services/second_screen.dart`.
 *
 * Android shows a "presentation" display for each such screen. While one is
 * there, [show] opens a [Presentation] on it holding a muted ExoPlayer of the
 * same file. The sound stays with the recording's own player (just_audio),
 * which over Miracast is heard on the TV too, so picture and sound share the
 * link's delay. Dart sends `sync` four times a second with where the picture
 * should be, as the in-app overlay corrects its own muted player; this seeks
 * only when it is more than 100 ms out.
 *
 * Channel `vpc/second_screen`: show {path} → bool; sync {positionMs, playing,
 * speed}; hide; pick → bool. Events on `vpc/second_screen/events`: {name} of
 * the presentation display, or {name: null} when there is none.
 *
 * Connecting to a TV can't be done by an app: starting a Miracast session
 * needs CONFIGURE_WIFI_DISPLAY, a system permission. So [pick] opens the
 * device's own picker, TCL's cast dialog where there is one (it also offers
 * to stop casting), else Android's Cast settings; the connection then
 * arrives as a new presentation display like any other.
 *
 * Registered by hand from [MainActivity], which sets [activity]: a
 * Presentation needs an activity's context.
 */
@OptIn(UnstableApi::class)
class SecondScreenPlugin(
    messenger: BinaryMessenger,
    private val context: Context,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private val channel = MethodChannel(messenger, CHANNEL).apply {
        setMethodCallHandler(this@SecondScreenPlugin)
    }
    private val events = EventChannel(messenger, "$CHANNEL/events").apply {
        setStreamHandler(this@SecondScreenPlugin)
    }
    private val displays = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null

    var activity: Activity? = null

    private var presentation: VideoPresentation? = null
    private var shownPath: String? = null

    private val listener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = report()
        override fun onDisplayRemoved(displayId: Int) {
            // The screen went (Miracast dropped): the window went with it.
            if (presentation?.display?.displayId == displayId) hide()
            report()
        }
        override fun onDisplayChanged(displayId: Int) = report()
    }

    init {
        displays.registerDisplayListener(listener, main)
    }

    fun dispose() {
        hide()
        displays.unregisterDisplayListener(listener)
        channel.setMethodCallHandler(null)
        events.setStreamHandler(null)
    }

    private fun screen(): Display? =
        displays.getDisplays(DisplayManager.DISPLAY_CATEGORY_PRESENTATION).firstOrNull()

    private fun report() {
        sink?.success(mapOf("name" to screen()?.name))
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
        report()
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "show" -> result.success(show(call.argument<String>("path")))
            "sync" -> {
                presentation?.sync(
                    (call.argument<Number>("positionMs") ?: 0).toLong(),
                    call.argument<Boolean>("playing") ?: false,
                    (call.argument<Number>("speed") ?: 1.0).toFloat(),
                )
                result.success(null)
            }
            "hide" -> {
                hide()
                result.success(null)
            }
            "pick" -> result.success(pick())
            else -> result.notImplemented()
        }
    }

    private fun show(path: String?): Boolean {
        if (path == null || !File(path).exists()) return false
        val display = screen() ?: return false
        val a = activity ?: return false
        if (presentation != null && shownPath == path &&
            presentation?.display?.displayId == display.displayId
        ) return true
        hide()
        return try {
            presentation = VideoPresentation(a, display, path).also { it.show() }
            shownPath = path
            true
        } catch (e: Exception) {
            // WindowManager.InvalidDisplayException and the like: the screen
            // went away between the check and the window.
            presentation = null
            shownPath = null
            false
        }
    }

    private fun pick(): Boolean {
        val a = activity ?: return false
        val candidates = listOf(
            // TCL's own cast dialog (its Quick Settings tile's).
            Intent("android.miracastcontrol.MEDIA_ROUTE_DIALOG"),
            Intent(Settings.ACTION_CAST_SETTINGS),
            Intent("android.settings.WIFI_DISPLAY_SETTINGS"),
        )
        for (intent in candidates) {
            if (intent.resolveActivity(a.packageManager) == null) continue
            try {
                a.startActivity(intent)
                return true
            } catch (e: Exception) {
                // Not exported, or gone: try the next.
            }
        }
        return false
    }

    private fun hide() {
        presentation?.dismiss()
        presentation = null
        shownPath = null
    }

    companion object {
        const val CHANNEL = "vpc/second_screen"
        private const val DRIFT_MS = 100L
        private const val NUDGE_MS = 20L
        private const val JUMP_MS = 1000L
        private const val SEEK_SETTLE_MS = 1000L
    }

    /** The window on the second screen: the picture, letterboxed in black. */
    private class VideoPresentation(
        outer: Context,
        display: Display,
        private val path: String,
    ) : Presentation(outer, display) {
        private var player: ExoPlayer? = null

        override fun onCreate(savedInstanceState: Bundle?) {
            super.onCreate(savedInstanceState)
            val p = ExoPlayer.Builder(context).build().apply {
                volume = 0f // the sound is the recording player's
                setMediaItem(MediaItem.fromUri(Uri.fromFile(File(path))))
                prepare()
            }
            player = p
            val view = PlayerView(context).apply {
                useController = false
                resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                setShutterBackgroundColor(Color.BLACK)
                setBackgroundColor(Color.BLACK)
                this.player = p
            }
            setContentView(FrameLayout(context).apply {
                setBackgroundColor(Color.BLACK)
                addView(view, FrameLayout.LayoutParams(
                    FrameLayout.LayoutParams.MATCH_PARENT,
                    FrameLayout.LayoutParams.MATCH_PARENT))
            })
        }

        /** When the last seek was asked for; corrections wait for it to land. */
        private var seekAt = 0L
        private var ticks = 0

        /**
         * Steers the picture to [positionMs]. Small drift is taken up by
         * running up to 10% fast or slow, which can't be seen; only a big
         * jump (a seek in the transport) seeks. Seeking at every tick was
         * what the in-app overlay's rule did here, and a seek takes longer
         * than a tick to land, so it never caught up: 128 seeks in 30 s,
         * each a visible jump (emulator, 2026-11-30).
         */
        fun sync(positionMs: Long, playing: Boolean, speed: Float) {
            val p = player ?: return
            if (p.playWhenReady != playing) p.playWhenReady = playing
            val now = System.currentTimeMillis()
            val settling = now - seekAt < SEEK_SETTLE_MS ||
                p.playbackState == ExoPlayer.STATE_BUFFERING
            val drift = p.currentPosition - positionMs
            // Every 2 s while playing, for a run to read how close it keeps.
            if (playing && ++ticks % 8 == 0) Log.d("SecondScreen", "drift ${drift} ms")
            var rate = speed
            when {
                settling -> {}
                !playing -> if (abs(drift) > DRIFT_MS) seek(p, positionMs, now)
                abs(drift) > JUMP_MS -> {
                    Log.i("SecondScreen", "seek: ${drift} ms out at ${positionMs} ms")
                    seek(p, positionMs, now)
                }
                // From 20 ms: at 50 the picture parked a steady 40 ms behind
                // (Roku, 2026-11-30), and a nudge this small can't be seen.
                abs(drift) > NUDGE_MS ->
                    // -200 ms (behind) runs 10% fast: caught up in ~2 s.
                    rate = speed * (1f - (drift / 2000f).coerceIn(-0.1f, 0.1f))
            }
            if (abs(p.playbackParameters.speed - rate) > 0.001f) {
                p.playbackParameters = PlaybackParameters(rate)
            }
        }

        private fun seek(p: ExoPlayer, positionMs: Long, now: Long) {
            seekAt = now
            p.seekTo(positionMs)
        }

        override fun onStop() {
            player?.release()
            player = null
            super.onStop()
        }
    }
}
