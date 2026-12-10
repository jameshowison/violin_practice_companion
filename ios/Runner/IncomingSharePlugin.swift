import Flutter
import UIKit

/// Hands a file the system opened in the app (AirDrop, Files, Messages, Mail,
/// Drive) to Dart — a shared piece (`.stringlings`), MusicXML, or a PDF or
/// image to scan; see `lib/services/incoming_share.dart`. Images other than
/// JPEG and PNG (HEIC above all) are made JPEG here, since Dart can't decode
/// them.
///
/// The Share Extension (`ios/ShareExtension`, for the Photos share sheet)
/// can't hand files over this way: it copies them into the App Group's
/// `Inbox/`, then asks the system to open `<scheme>://share`. Whether or not
/// that open arrives, the inbox is drained at every `takePending` and every
/// time the app comes to the front.
///
/// Info.plist sets `LSSupportsOpeningDocumentsInPlace` to YES: without it,
/// iOS 17+ files an AirDropped `.stringlings` in Files ▸ Downloads and Files
/// will not hand it to the app on a tap. So the URL can be the user's own file,
/// behind a security scope; `copyIn` copies it out and Dart gets a plain path.
///
/// Paths are QUEUED, never pushed: a file that launches the app arrives before
/// Dart is listening. Dart drains the queue with `takePending` at startup and
/// whenever this sends `pending`.
class IncomingSharePlugin: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  private static var pending: [String] = []
  private static var channel: FlutterMethodChannel?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "stringlings/incoming_share", binaryMessenger: registrar.messenger())
    let instance = IncomingSharePlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.addSceneDelegate(instance)
    IncomingSharePlugin.channel = channel
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "takePending":
      IncomingSharePlugin.drainGroupInbox(nudge: false)
      result(IncomingSharePlugin.pending)
      IncomingSharePlugin.pending.removeAll()
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    guard let contexts = connectionOptions?.urlContexts else { return false }
    return IncomingSharePlugin.receive(contexts)
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    return IncomingSharePlugin.receive(URLContexts)
  }

  func sceneDidBecomeActive(_ scene: UIScene) {
    IncomingSharePlugin.drainGroupInbox(nudge: true)
  }

  /// The extensions taken, as Dart's `IncomingFileKind` sorts them.
  private static let accepted: Set<String> = [
    "stringlings", "musicxml", "mxl", "xml", "pdf", "jpg", "jpeg", "png",
    // An agent's alignment of a recording (`.stringlings-align.json`).
    "json",
  ]
  /// Images made JPEG on the way in.
  private static let convertible: Set<String> = [
    "heic", "heif", "tif", "tiff", "gif", "bmp", "webp",
  ]

  private static func receive(_ contexts: Set<UIOpenURLContext>) -> Bool {
    let urls = contexts.map(\.url)
    // The Share Extension's nudge: what it brought is in the group inbox.
    if urls.contains(where: { !$0.isFileURL && $0.host == "share" }) {
      drainGroupInbox(nudge: true)
    }
    let paths = urls
      .filter { url in
        let ext = url.pathExtension.lowercased()
        return url.isFileURL && (accepted.contains(ext) || convertible.contains(ext))
      }
      // Sorted so pages opened together keep their names' order.
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
      .compactMap(copyIn)
    guard !paths.isEmpty else { return urls.contains { !$0.isFileURL } }
    pending.append(contentsOf: paths)
    channel?.invokeMethod("pending", arguments: nil)
    return true
  }

  /// The App Group the Share Extension writes to: `group.` + the app's own
  /// bundle id, per flavor (see `ios/Runner/Runner.entitlements`).
  static var groupInbox: URL? {
    guard let id = Bundle.main.bundleIdentifier,
      let root = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.\(id)")
    else { return nil }
    return root.appendingPathComponent("Inbox", isDirectory: true)
  }

  /// Moves every batch the Share Extension left in the group inbox into
  /// Caches, oldest first, and queues its files in their order. Each batch
  /// is a folder; a folder still being written has no `done` marker yet and
  /// is left for next time.
  private static func drainGroupInbox(nudge: Bool) {
    let fm = FileManager.default
    guard let inbox = groupInbox,
      let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first,
      let batches = try? fm.contentsOfDirectory(
        at: inbox, includingPropertiesForKeys: nil)
    else { return }
    var found: [String] = []
    for batch in batches.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
      let done = batch.appendingPathComponent("done")
      guard fm.fileExists(atPath: done.path) else { continue }
      try? fm.removeItem(at: done)
      let files = (try? fm.contentsOfDirectory(at: batch, includingPropertiesForKeys: nil)) ?? []
      for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        let dest = caches.appendingPathComponent("\(UUID().uuidString)-\(file.lastPathComponent)")
        do {
          try fm.moveItem(at: file, to: dest)
          // The extension can't afford to decode a 48 MP HEIC; this can.
          let taken = convertible.contains(dest.pathExtension.lowercased())
            ? try jpeg(from: dest) : dest
          found.append(taken.path)
        } catch {
          NSLog("[share] could not take %@ from the inbox: %@", file.path, "\(error)")
        }
      }
      try? fm.removeItem(at: batch)
    }
    guard !found.isEmpty else { return }
    NSLog("[share] took %d file(s) from the share extension", found.count)
    pending.append(contentsOf: found)
    if nudge { channel?.invokeMethod("pending", arguments: nil) }
  }

  /// Copies the opened file to `Library/Caches/<uuid>-<name>` and
  /// returns the copy's path. With opening in place on, the URL is usually the
  /// user's own file (Files ▸ Downloads, where AirDrop puts it since iOS 17),
  /// readable only inside a security scope and only until this returns — and
  /// it must never be deleted. Caches is `getTemporaryDirectory()` on iOS, so
  /// `PieceShareIo.discardIncoming` cleans the copy up after the import.
  private static func copyIn(_ url: URL) -> String? {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let fm = FileManager.default
    guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else {
      return nil
    }
    let dest = caches.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
    do {
      // A file still downloading from iCloud reads through a coordinator.
      var coordError: NSError?
      var copyError: Error?
      NSFileCoordinator().coordinate(
        readingItemAt: url, options: .withoutChanges, error: &coordError
      ) { readable in
        do { try fm.copyItem(at: readable, to: dest) } catch { copyError = error }
      }
      if let e = coordError ?? copyError { throw e }
      let result = convertible.contains(url.pathExtension.lowercased())
        ? try jpeg(from: dest) : dest
      // Some routes still hand over a copy in our own Documents/Inbox; that
      // one is ours to remove (a file anywhere else is the user's).
      if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first,
        url.standardizedFileURL.path.hasPrefix(
          docs.appendingPathComponent("Inbox").standardizedFileURL.path + "/")
      {
        try? fm.removeItem(at: url)
      }
      NSLog("[share] copied incoming %@", url.path)
      return result.path
    } catch {
      NSLog("[share] could not copy incoming %@: %@", url.path, "\(error)")
      return nil
    }
  }

  /// Re-encodes an image Dart can't decode as a JPEG beside it, and removes
  /// the original copy. Throws if UIKit can't read it either.
  private static func jpeg(from url: URL) throws -> URL {
    guard let image = UIImage(contentsOfFile: url.path),
      let data = image.jpegData(compressionQuality: 0.95)
    else {
      throw NSError(
        domain: "IncomingShare", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "unreadable image"])
    }
    let out = url.deletingPathExtension().appendingPathExtension("jpg")
    try data.write(to: out)
    try? FileManager.default.removeItem(at: url)
    return out
  }
}
