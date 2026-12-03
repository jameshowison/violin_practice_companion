import XCTest

/// The hands for scanning on the simulator: taps Done on each crop screen
/// (the native cropper Marionette can't reach; the full frame), then waits
/// for recognition to finish and the piece to open, [COUNT] scans in turn.
/// The files come from outside, the way the Share Extension delivers them:
/// `scripts/sim_scan_files.sh` drops each into the App Group's `Inbox/`
/// and nudges the app, once this prints "[scan-pdf] ready".
///
///   TEST_RUNNER_COUNT=2 xcodebuild test -workspace ios/Runner.xcworkspace \
///     -scheme Runner -destination "platform=iOS Simulator,name=dev-iphone-se" \
///     -only-testing:RunnerUITests/ScanPdfTests/testScanPdfs
///
/// Known gap: `app.buttons["Done"]` doesn't find the cropper's Done
/// (TOCropViewController's toolbar) on iOS 27, so a person taps it; the
/// test still taps the Open prompt and waits out each scan.
///
/// The scanned pieces stay in the app's library. Never commit a file this
/// is run on (CLAUDE.md, "Content and copyright").
final class ScanPdfTests: XCTestCase {
  private let app = XCUIApplication()
  private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

  private func log(_ s: String) { print("[scan-pdf] \(s)") }

  func testScanPdfs() throws {
    let count = Int(ProcessInfo.processInfo.environment["COUNT"] ?? "") ?? 1
    app.launch()
    sleep(5)
    log("ready")
    for n in 1...count {
      let done = app.buttons["Done"]
      var pages = 0
      // The nudge's link asks first: "Open in “Stringlings”?"
      let open = springboard.buttons["Open"]
      if open.waitForExistence(timeout: 120) {
        open.tap()
        log("scan \(n): opened")
      }
      // The first crop waits for the file to arrive and render.
      while done.waitForExistence(timeout: pages == 0 ? 120 : 15) {
        sleep(2) // the image loads after the screen appears
        done.tap()
        pages += 1
        log("scan \(n): cropped page \(pages)")
      }
      XCTAssertGreaterThan(pages, 0, "no crop screen for scan \(n)")
      // Recognition runs on the scan screen; it closes when the piece is saved.
      let scanning = app.staticTexts["Scan a Page"]
      let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: scanning)
      XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 600), .completed, "scan \(n) didn't finish")
      log("scanned \(n)")
      sleep(3)
    }
  }
}
