package name.howison.violinPracticeCompanion

import android.app.Activity
import android.app.Presentation
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.hardware.display.DisplayManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Display
import android.view.Gravity
import android.view.SurfaceView
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.AspectRatioFrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** What [SecondScreenPlugin] needs of a player with a picture. */
interface TvPicture {
    /** Draw on [view], the TV's surface; null to come back to the device. */
    fun showOn(view: SurfaceView?)
}

/**
 * A second screen: a TV reached by Miracast (Roku calls it screen
 * mirroring), HDMI or USB-C, while the score stays on the device. Android's
 * counterpart to an AirPlay TV on iOS; see `lib/services/second_screen.dart`.
 *
 * Android shows a "presentation" display for each such screen. While one is
 * there, and the whole screen isn't being mirrored to it, the recording's
 * own player ([VideoTransportPlugin], one ExoPlayer for sound and picture)
 * draws its picture on a [Presentation] here instead of the app's texture.
 * The sound goes on through the same player, so over Miracast picture and
 * sound leave together and the TV keeps them together. (A second, muted
 * player on the TV, steered after the sound, lagged it on a Roku: PaperT,
 * 2026-11-30.)
 *
 * Channel `vpc/second_screen`: setMirror {on}; pick → bool. Events on
 * `vpc/second_screen/events`: {name} of the presentation display, or
 * {name: null} when there is none.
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
        set(value) {
            field = value
            refresh()
        }

    /** The whole screen is mirrored: no picture window of our own there. */
    private var mirror = false

    /** The player whose picture may go to the TV: the latest to offer. */
    private var picture: TvPicture? = null
    private var aspect = 16f / 9f
    private var presentation: PicturePresentation? = null

    private val listener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = changed()
        override fun onDisplayRemoved(displayId: Int) = changed()
        override fun onDisplayChanged(displayId: Int) = changed()
    }

    init {
        displays.registerDisplayListener(listener, main)
    }

    fun dispose() {
        close()
        displays.unregisterDisplayListener(listener)
        channel.setMethodCallHandler(null)
        events.setStreamHandler(null)
    }

    private fun screen(): Display? =
        displays.getDisplays(DisplayManager.DISPLAY_CATEGORY_PRESENTATION).firstOrNull()

    private fun changed() {
        refresh()
        report()
    }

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
            "setMirror" -> {
                mirror = call.argument<Boolean>("on") ?: false
                refresh()
                result.success(null)
            }
            "pick" -> result.success(pick())
            else -> result.notImplemented()
        }
    }

    // ---- The picture's window on the TV -------------------------------------

    /** [p]'s picture may go to the TV, at [aspect] (width / height). */
    fun offer(p: TvPicture, aspect: Float) {
        if (picture !== p) close()
        picture = p
        if (aspect > 0 && aspect != this.aspect) {
            this.aspect = aspect
            presentation?.setAspect(aspect)
        }
        refresh()
    }

    /** [p] has gone (disposed): its picture leaves the TV. */
    fun withdraw(p: TvPicture) {
        if (picture !== p) return
        close()
        picture = null
    }

    /** Opens or closes the TV's window to match what is there and wanted. */
    private fun refresh() {
        val p = picture
        val display = screen()
        val a = activity
        val want = p != null && display != null && a != null && !mirror
        val current = presentation
        if (current != null &&
            (!want || current.display?.displayId != display?.displayId)
        ) close()
        if (!want || presentation != null) return
        try {
            val shown = PicturePresentation(a!!, display!!, aspect)
            shown.show()
            presentation = shown
            p!!.showOn(shown.surface)
        } catch (e: Exception) {
            // WindowManager.InvalidDisplayException and the like: the screen
            // went away between the check and the window.
            presentation = null
        }
    }

    /** The picture back to the device, then the TV's window shut. */
    private fun close() {
        val shown = presentation ?: return
        presentation = null
        picture?.showOn(null)
        try {
            shown.dismiss()
        } catch (e: Exception) {
            // The display is already gone, and the window with it.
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

    companion object {
        const val CHANNEL = "vpc/second_screen"
    }

    /** The window on the second screen: a surface, letterboxed in black. */
    private class PicturePresentation(
        outer: Context,
        display: Display,
        private var aspect: Float,
    ) : Presentation(outer, display) {
        /** Made with the presentation's own context, in [onCreate]. */
        lateinit var surface: SurfaceView
        private var frame: AspectRatioFrameLayout? = null

        override fun onCreate(savedInstanceState: Bundle?) {
            super.onCreate(savedInstanceState)
            surface = SurfaceView(context)
            val f = AspectRatioFrameLayout(context).apply {
                setAspectRatio(aspect)
                resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                addView(surface, FrameLayout.LayoutParams(
                    FrameLayout.LayoutParams.MATCH_PARENT,
                    FrameLayout.LayoutParams.MATCH_PARENT))
            }
            frame = f
            setContentView(FrameLayout(context).apply {
                setBackgroundColor(Color.BLACK)
                addView(f, FrameLayout.LayoutParams(
                    FrameLayout.LayoutParams.MATCH_PARENT,
                    FrameLayout.LayoutParams.MATCH_PARENT,
                    Gravity.CENTER))
            })
        }

        fun setAspect(a: Float) {
            aspect = a
            frame?.setAspectRatio(a)
        }
    }
}
