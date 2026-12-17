import AVFoundation
import Flutter
import UIKit
import VisionKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Without a category iOS applies the default one, which the ringer/silent
    // switch mutes: the score went silent on the phone while the simulator
    // (which ignores the switch) kept playing. Muting is the app's own button.
    // Play-and-record rather than .playback so the speaker sync calibration
    // can use the mic without switching sessions — see AudioCalibrationPlugin.
    AudioCalibrationPlugin.applyAppSession()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // Registered by hand because they are app-local rather than pub packages —
    // GeneratedPluginRegistrant only knows about pubspec dependencies (which
    // now include packages/audio_decoder). See MediaToolsPlugin.swift.
    MediaToolsPlugin.register(
      with: engineBridge.pluginRegistry.registrar(forPlugin: "MediaToolsPlugin")!)
    AudioRoutePlugin.register(
      with: engineBridge.pluginRegistry.registrar(forPlugin: "AudioRoutePlugin")!)
    AudioCalibrationPlugin.register(
      with: engineBridge.pluginRegistry.registrar(forPlugin: "AudioCalibrationPlugin")!)
    IncomingSharePlugin.register(
      with: engineBridge.pluginRegistry.registrar(forPlugin: "IncomingSharePlugin")!)
    BundledAssetPlugin.register(
      with: engineBridge.pluginRegistry.registrar(forPlugin: "BundledAssetPlugin")!)
    VideoTransportPlugin.register(
      with: engineBridge.pluginRegistry.registrar(forPlugin: "VideoTransportPlugin")!)
    registerOrientationLock(
      engineBridge.pluginRegistry.registrar(forPlugin: "OrientationLock")!)
    registerInstallSource(
      engineBridge.pluginRegistry.registrar(forPlugin: "InstallSource")!)
    registerDocumentCamera(
      engineBridge.pluginRegistry.registrar(forPlugin: "DocumentCamera")!)
  }

  // MARK: Document camera (lib/services/omr_service_io.dart, _acquireFromCamera)
  //
  // Whether VisionKit's document camera exists here. Where it doesn't, its
  // initializer throws an NSException that Dart can't catch and the app
  // aborts: the Simulator, and the iPad app on a Mac (Mac App Store 1.2.1
  // build 11 crashed so, 2026-12-17). On a Mac the scan then takes a plain
  // photo instead; on the Simulator it refuses.

  private func registerDocumentCamera(_ registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "stringlings/document_camera", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "isSupported" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(VNDocumentCameraViewController.isSupported)
    }
  }

  // MARK: Install source (lib/services/install_source_io.dart)
  //
  // A prerelease install is a TestFlight one (its receipt is a sandbox
  // receipt) or a development or ad hoc build (it carries a provisioning
  // profile; the App Store strips it, and TestFlight too). Only an App Store
  // install is neither. Instruments still being tried out are offered only in
  // a prerelease install (experimentalInstruments in instrument_setting.dart).

  private func registerInstallSource(_ registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "stringlings/install_source", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "isPrerelease" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let sandbox = Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
      let provisioned = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision") != nil
      result(sandbox || provisioned)
    }
  }

  // MARK: Orientation lock (the document scanner)
  //
  // VisionKit's document camera is presented full screen over Flutter, so it
  // ignores SystemChrome and rotates with the device, mid-scan included. The
  // app delegate's mask bounds every view controller in the window, Apple's
  // camera too, so `lock` pins the app to the orientation it is in while
  // the scanner is up (lib/services/omr_service_io.dart, _acquireFromCamera).
  // On iPad this holds only while Info.plist's UIRequiresFullScreen does.

  private static var orientationLock: UIInterfaceOrientationMask?
  private static var orientationChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    supportedInterfaceOrientationsFor window: UIWindow?
  ) -> UIInterfaceOrientationMask {
    AppDelegate.orientationLock
      ?? super.application(application, supportedInterfaceOrientationsFor: window)
  }

  private func registerOrientationLock(_ registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "stringlings/orientation_lock", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "lock": AppDelegate.setOrientationLock(AppDelegate.currentOrientationMask())
      case "unlock": AppDelegate.setOrientationLock(nil)
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      result(nil)
    }
    AppDelegate.orientationChannel = channel
  }

  private static func activeScene() -> UIWindowScene? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
  }

  private static func currentOrientationMask() -> UIInterfaceOrientationMask {
    switch activeScene()?.interfaceOrientation {
    case .portraitUpsideDown: return .portraitUpsideDown
    case .landscapeLeft: return .landscapeLeft
    case .landscapeRight: return .landscapeRight
    default: return .portrait
    }
  }

  private static func setOrientationLock(_ mask: UIInterfaceOrientationMask?) {
    orientationLock = mask
    // Ask UIKit to re-read the masks, so an unlock rotates to the device's
    // orientation now rather than at the next turn.
    for window in activeScene()?.windows ?? [] {
      var vc = window.rootViewController
      while let current = vc {
        current.setNeedsUpdateOfSupportedInterfaceOrientations()
        vc = current.presentedViewController
      }
    }
  }
}
