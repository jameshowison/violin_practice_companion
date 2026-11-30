package name.howison.violinPracticeCompanion

import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.MediaRouter2
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Where audio is going, and the system speaker picker: the Android half of
 * `ios/Runner/AudioRoutePlugin.swift`, for `lib/services/audio_output.dart`.
 * With a route reported, the tray shows the speaker button, which opens the
 * audio sheet with Calibrate, and each speaker keeps its own measured delay
 * and start-up delay.
 *
 * Port types reuse iOS's names (`Speaker`, `BluetoothA2DPOutput`,
 * `BluetoothHFP`, `Headphones`…), so the Dart side reads one vocabulary:
 * a speaker's calibration key is `<portType>|<portName>`, and the
 * calibrator's "switched to call mode" check looks for `HFP`.
 *
 * Latency is reported as 0, as on iOS in effect: the player's own clock
 * (ExoPlayer, from AudioTrack timestamps) already allows for the route, so
 * what remains is what calibration measures.
 *
 * Picking a speaker: Android 14+ has the system output switcher for an app
 * (MediaRouter2.showSystemOutputSwitcher); older versions get SystemUI's
 * media-output dialog where it exists, else Bluetooth settings. AirPlay has no
 * Android sender at all (docs/android-parity.md).
 *
 * Registered by hand from [MainActivity], like [MediaToolsPlugin].
 */
class AudioRoutePlugin(
    messenger: BinaryMessenger,
    private val context: Context,
) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, CHANNEL_NAME).apply {
        setMethodCallHandler(this@AudioRoutePlugin)
    }
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val main = Handler(Looper.getMainLooper())
    private var last: Map<String, Any>? = null

    // Devices coming and going (a Bluetooth speaker connecting) arrive here.
    private val devices = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) = changed()
        override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) = changed()
    }

    // Switching between devices that are all still connected (the output
    // switcher, phone speaker ↔ a paired speaker) adds and removes nothing, and
    // there is no public callback for it, so look once a second as well. Only
    // a difference is sent.
    private val poll = object : Runnable {
        override fun run() {
            push(describe(context))
            main.postDelayed(this, 1000)
        }
    }

    init {
        audio.registerAudioDeviceCallback(devices, main)
        main.postDelayed(poll, 1000)
    }

    fun dispose() {
        main.removeCallbacksAndMessages(null)
        audio.unregisterAudioDeviceCallback(devices)
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getRoute" -> result.success(describe(context).also { last = it })
            "showPicker" -> result.success(showPicker())
            else -> result.notImplemented()
        }
    }

    /** Like iOS: report now, and again once the new route has settled. */
    private fun changed() {
        push(describe(context))
        main.postDelayed({ push(describe(context)) }, 500)
    }

    private fun push(route: Map<String, Any>) {
        if (route == last) return
        last = route
        channel.invokeMethod("routeChanged", route)
    }

    private fun showPicker(): Boolean {
        if (Build.VERSION.SDK_INT >= 34) {
            try {
                if (MediaRouter2.getInstance(context).showSystemOutputSwitcher()) return true
            } catch (e: Exception) {
                // Fall through to the older routes.
            }
        }
        // Android 11–13: SystemUI's media output dialog, where the device has it.
        try {
            val intent = Intent("com.android.systemui.action.LAUNCH_MEDIA_OUTPUT_DIALOG")
                .setPackage("com.android.systemui")
                .putExtra("package_name", context.packageName)
            context.sendBroadcast(intent)
            if (Build.VERSION.SDK_INT in 30..33) return true
        } catch (e: Exception) {
            // Fall through.
        }
        return try {
            context.startActivity(
                Intent(Settings.ACTION_BLUETOOTH_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
            true
        } catch (e: Exception) {
            false
        }
    }

    companion object {
        const val CHANNEL_NAME = "violin_practice_companion/audio_route"

        /** The device media is playing to now. */
        fun mediaOutput(context: Context): AudioDeviceInfo? {
            val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            if (Build.VERSION.SDK_INT >= 33) {
                val media = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
                audio.getAudioDevicesForAttributes(media).firstOrNull()?.let { return it }
            }
            // Older: the device media would normally prefer, of those connected.
            val outputs = audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            val order = listOf(
                AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
                26, // TYPE_BLE_HEADSET
                27, // TYPE_BLE_SPEAKER
                AudioDeviceInfo.TYPE_USB_HEADSET,
                AudioDeviceInfo.TYPE_USB_DEVICE,
                AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                AudioDeviceInfo.TYPE_WIRED_HEADSET,
                AudioDeviceInfo.TYPE_HDMI,
                AudioDeviceInfo.TYPE_BUILTIN_SPEAKER,
            )
            for (type in order) outputs.firstOrNull { it.type == type }?.let { return it }
            return outputs.firstOrNull()
        }

        /** iOS's AVAudioSession port type for an Android output, where one fits. */
        fun portType(device: AudioDeviceInfo?): String = when (device?.type) {
            null -> ""
            AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "Speaker"
            AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> "Receiver"
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP -> "BluetoothA2DPOutput"
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "BluetoothHFP"
            26, 27, 30 -> "BluetoothLE" // BLE headset, speaker, broadcast
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            AudioDeviceInfo.TYPE_WIRED_HEADSET -> "Headphones"
            AudioDeviceInfo.TYPE_USB_HEADSET,
            AudioDeviceInfo.TYPE_USB_DEVICE,
            AudioDeviceInfo.TYPE_USB_ACCESSORY -> "USBAudio"
            AudioDeviceInfo.TYPE_HDMI,
            AudioDeviceInfo.TYPE_HDMI_ARC,
            AudioDeviceInfo.TYPE_HDMI_EARC -> "HDMI"
            AudioDeviceInfo.TYPE_LINE_ANALOG,
            AudioDeviceInfo.TYPE_LINE_DIGITAL -> "LineOut"
            AudioDeviceInfo.TYPE_REMOTE_SUBMIX -> "Cast"
            else -> "Android${device.type}"
        }

        /** The connected second screen's name (a Miracast TV), if any. */
        private fun castScreenName(context: Context): String? {
            val displays =
                context.getSystemService(Context.DISPLAY_SERVICE) as android.hardware.display.DisplayManager
            return displays
                .getDisplays(android.hardware.display.DisplayManager.DISPLAY_CATEGORY_PRESENTATION)
                .firstOrNull()?.name
        }

        fun describe(context: Context): Map<String, Any> {
            val device = mediaOutput(context)
            val type = portType(device)
            val name = when {
                device == null -> ""
                type == "Speaker" -> "Speaker"
                type == "Receiver" -> "Receiver"
                // Miracast sound goes out as "remote-submix", whatever the
                // TV; named for the screen, each TV keeps its own delay
                // (a Roku measured 235 ms; PaperT, 2026-11-30).
                type == "Cast" -> castScreenName(context) ?: "Cast"
                else -> device.productName?.toString() ?: type
            }
            val uid = when {
                device == null -> ""
                Build.VERSION.SDK_INT >= 28 && device.address.isNotEmpty() -> device.address
                else -> "${device.type}:${device.id}"
            }
            return mapOf(
                "outputLatency" to 0.0,
                "ioBufferDuration" to 0.0,
                "portName" to name,
                "portType" to type,
                "uid" to uid,
            )
        }
    }
}
