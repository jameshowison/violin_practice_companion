import Flutter
import UIKit

/// The real path of a bundled Flutter asset — see
/// `lib/services/bundled_asset_path_io.dart`.
///
/// On iOS every asset is already a plain file inside the app bundle
/// (`App.framework/flutter_assets/<key>`), so a plugin that wants a path can
/// read it in place. Without this, flutter_onnxruntime copies what it loads
/// into Library/Caches: 142 MB of OMR models stored twice. (So did the live
/// synth, flutter_midi_pro, with the soundfont, until it was removed.)
class BundledAssetPlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "stringlings/bundled_asset", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(BundledAssetPlugin(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "modelsDir":
      modelsDir(result)
      return
    case "excludeFromBackup":
      guard let path = call.arguments as? String else {
        result(FlutterError(code: "bad_args", message: "a path", details: nil))
        return
      }
      do {
        try Self.excludeFromBackup(URL(fileURLWithPath: path))
        result(nil)
      } catch {
        result(FlutterError(code: "exclude_failed", message: "\(error)", details: nil))
      }
      return
    default:
      break
    }
    guard call.method == "path", let key = call.arguments as? String else {
      result(FlutterMethodNotImplemented)
      return
    }
    let lookup = FlutterDartProject.lookupKey(forAsset: key)
    // nil when the key isn't bundled; Dart then falls back to the plugin's copy.
    result(Bundle.main.path(forResource: lookup, ofType: nil))
  }

  /// The downloaded scanning models' store (lib/services/model_source_app_io.dart):
  /// Library/Application Support/models, excluded from iCloud backup. Not
  /// Caches, which the system purges: that would undo scanning offline.
  private func modelsDir(_ result: @escaping FlutterResult) {
    do {
      let support = try FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask,
        appropriateFor: nil, create: true)
      let dir = support.appendingPathComponent("models", isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try Self.excludeFromBackup(dir)
      result(dir.path)
    } catch {
      result(FlutterError(code: "models_dir_failed", message: "\(error)", details: nil))
    }
  }

  /// Apple asks for this on each file as it is (re)created, since a new file
  /// doesn't keep a replaced one's flag; the store calls it after every rename.
  private static func excludeFromBackup(_ url: URL) throws {
    var url = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try url.setResourceValues(values)
  }
}
