package name.howison.violinPracticeCompanion

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var mediaTools: MediaToolsPlugin? = null
    private var contentResolver: ContentResolverPlugin? = null
    private var incomingShare: IncomingSharePlugin? = null
    private var bundledAsset: BundledAssetPlugin? = null
    private var audioRoute: AudioRoutePlugin? = null
    private var audioCalibration: AudioCalibrationPlugin? = null
    private var secondScreen: SecondScreenPlugin? = null
    private var videoTransport: VideoTransportPlugin? = null

    // Registered by hand because they are app-local rather than pub packages —
    // GeneratedPluginRegistrant only knows about pubspec dependencies (which
    // now include packages/audio_decoder). See MediaToolsPlugin.kt.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        mediaTools = MediaToolsPlugin(
            flutterEngine.dartExecutor.binaryMessenger, applicationContext)
        contentResolver = ContentResolverPlugin(
            flutterEngine.dartExecutor.binaryMessenger, applicationContext)
        incomingShare = IncomingSharePlugin(
            flutterEngine.dartExecutor.binaryMessenger, applicationContext)
        bundledAsset = BundledAssetPlugin(
            flutterEngine.dartExecutor.binaryMessenger, applicationContext)
        audioRoute = AudioRoutePlugin(
            flutterEngine.dartExecutor.binaryMessenger, applicationContext)
        audioCalibration = AudioCalibrationPlugin(
            flutterEngine.dartExecutor.binaryMessenger, applicationContext)
            .also { it.activity = this }
        secondScreen = SecondScreenPlugin(
            flutterEngine.dartExecutor.binaryMessenger, applicationContext)
            .also { it.activity = this }
        videoTransport = VideoTransportPlugin(
            flutterEngine.dartExecutor.binaryMessenger, applicationContext,
            flutterEngine.renderer, secondScreen)
    }

    // The calibration asks for the microphone itself (as iOS's plugin does).
    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray,
    ) {
        if (audioCalibration?.onPermissionResult(requestCode, grantResults) == true) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    // A shared piece (.stringlings) opened from Files, Quick Share or a mail
    // attachment: at launch, or while running (singleTop delivers it here).
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) incomingShare?.receive(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        incomingShare?.receive(intent)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        mediaTools?.dispose()
        mediaTools = null
        contentResolver?.dispose()
        contentResolver = null
        incomingShare?.dispose()
        incomingShare = null
        bundledAsset?.dispose()
        bundledAsset = null
        audioRoute?.dispose()
        audioRoute = null
        audioCalibration?.activity = null
        audioCalibration?.dispose()
        audioCalibration = null
        videoTransport?.dispose()
        videoTransport = null
        secondScreen?.activity = null
        secondScreen?.dispose()
        secondScreen = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
