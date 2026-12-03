import XCTest

/// Every UI test starts from the same place: no system dialog on screen,
/// and the app launched fresh on its piece list. A dialog an earlier run or
/// another tool left up (an "Open in “Stringlings”?" prompt, a permission
/// alert) would otherwise swallow the test's first taps.
///
/// UI tests check the UI. Scanning is checked headlessly, never by driving
/// the picker and cropper here (CLAUDE.md, "Scan testing and UI testing").
extension XCTestCase {
  /// Cancels every system alert on screen (Cancel where there is one, else
  /// the first button, the declining one on a permission alert), then
  /// terminates and relaunches [app].
  func startFresh(_ app: XCUIApplication, timeout: TimeInterval = 2) {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    for _ in 0..<5 {
      let alert = springboard.alerts.firstMatch
      let cancel = springboard.buttons["Cancel"]
      if alert.waitForExistence(timeout: timeout) {
        let button = alert.buttons["Cancel"].exists ? alert.buttons["Cancel"] : alert.buttons.firstMatch
        print("[known-start] cancelling \"\(alert.label)\" with \(button.label)")
        button.tap()
      } else if cancel.exists {
        // Some prompts aren't exposed as alerts.
        print("[known-start] cancelling a system prompt")
        cancel.tap()
      } else {
        break
      }
    }
    app.terminate()
    app.launch()
  }
}
