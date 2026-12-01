import UIKit
import UniformTypeIdentifiers

/// The Share Extension: Stringlings in the share sheet of Photos (and of
/// any app that shares an image, a PDF or a MusicXML file).
///
/// An extension can't hand a file to its app directly. This one copies what
/// it was given into the App Group's `Inbox/<batch>/`, in order, writes a
/// `done` marker, then asks the system to open the app at `<app id>://share`.
/// The app (`ios/Runner/IncomingSharePlugin.swift`) moves the batch out when
/// it opens, or the next time it comes to the front, so the files still get
/// there if the open is refused.
///
/// It copies and never decodes: a share extension has ~120 MB, and one
/// 48 MP HEIC decoded is more than that. The app makes such images JPEG.
class ShareViewController: UIViewController {
  private var started = false

  /// The types taken, most specific first; anything else is skipped.
  private static let wanted: [String] = [
    "com.adobe.pdf",
    "com.recordare.musicxml",
    "com.recordare.musicxml.uncompressed",
    "public.xml",
    "public.image",
  ]

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let label = UILabel()
    label.text = "Opening in \(Self.appName)…"
    label.font = .preferredFont(forTextStyle: .headline)
    label.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(label)
    NSLayoutConstraint.activate([
      label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
    ])
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !started else { return }
    started = true
    handOver()
  }

  /// The app's bundle id: this extension's, less its last component.
  private static var appId: String {
    let id = Bundle.main.bundleIdentifier ?? ""
    return id.components(separatedBy: ".").dropLast().joined(separator: ".")
  }

  private static var appName: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "the app"
  }

  private func handOver() {
    let fm = FileManager.default
    guard
      let root = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.\(Self.appId)")
    else {
      NSLog("[share-ext] no app group container for %@", Self.appId)
      extensionContext?.completeRequest(returningItems: nil)
      return
    }
    // Named by time, so the app drains batches oldest first.
    let stamp = String(format: "%.0f", Date().timeIntervalSince1970 * 1000)
    let batch = root.appendingPathComponent("Inbox/\(stamp)-\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: batch, withIntermediateDirectories: true)

    let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
      .flatMap { $0.attachments ?? [] }
    let group = DispatchGroup()
    var copied = 0
    let lock = NSLock()
    for (index, provider) in providers.enumerated() {
      guard let type = Self.wanted.first(where: { provider.hasItemConformingToTypeIdentifier($0) })
      else { continue }
      group.enter()
      provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
        defer { group.leave() }
        guard let url else {
          NSLog("[share-ext] could not load item %d: %@", index, "\(String(describing: error))")
          return
        }
        // The file is only ours until this returns. Numbered, so the pages
        // keep the order they were shared in.
        let name = String(format: "%03d-%@", index, url.lastPathComponent)
        do {
          try fm.copyItem(at: url, to: batch.appendingPathComponent(name))
          lock.lock()
          copied += 1
          lock.unlock()
        } catch {
          NSLog("[share-ext] could not copy %@: %@", url.path, "\(error)")
        }
      }
    }
    group.notify(queue: .main) {
      guard copied > 0 else {
        // Nothing it could take: close without a word.
        try? fm.removeItem(at: batch)
        self.extensionContext?.completeRequest(returningItems: nil)
        return
      }
      fm.createFile(atPath: batch.appendingPathComponent("done").path, contents: nil)
      let opened = self.openApp(URL(string: "\(Self.appId)://share")!)
      self.finish(opened: opened)
    }
  }

  /// An extension may not call `UIApplication.shared`; the application is
  /// still reachable up the responder chain.
  private func openApp(_ url: URL) -> Bool {
    var responder: UIResponder? = self
    while let r = responder {
      if let app = r as? UIApplication {
        app.open(url, options: [:], completionHandler: nil)
        return true
      }
      responder = r.next
    }
    return false
  }

  private func finish(opened: Bool) {
    if opened {
      extensionContext?.completeRequest(returningItems: nil)
      return
    }
    // Couldn't open the app: say where the files went, then close.
    let alert = UIAlertController(
      title: "Sent to \(Self.appName)",
      message: "Open \(Self.appName) to scan it.",
      preferredStyle: .alert)
    alert.addAction(
      UIAlertAction(title: "OK", style: .default) { _ in
        self.extensionContext?.completeRequest(returningItems: nil)
      })
    present(alert, animated: true)
  }
}
