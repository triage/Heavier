//
//  LaunchCrashTests.swift
//  HeavierUITests
//

import XCTest

/// End-to-end smoke test: does the app survive being launched?
///
/// Launches the real app as a user would and fails if the process dies within
/// `Constants.survivalSeconds`. It knows nothing about the app's screens, so it keeps
/// working as the UI changes; it only answers "does it crash?".
///
/// Some crashes only happen in optimized builds (a compiler regression, a race that the
/// slower Debug build hides), so run it against Release before shipping:
///
/// ```
/// PATH="/usr/bin:/bin:/usr/sbin:/sbin" xcodebuild test \
///   -project Heavier.xcodeproj -scheme HeavierLaunchTest -configuration Release \
///   -destination 'platform=iOS Simulator,name=iPhone 17' \
///   -only-testing:HeavierUITests
/// ```
///
/// (`HeavierLaunchTest` holds only these UI tests: the unit tests use `@testable import`,
/// which doesn't build in Release.)
///
/// The App Clip runs the same tests: this file is also compiled into `HeavierAppClipUITests`,
/// whose `TEST_TARGET_NAME` is `HeavierAppClip`, so `XCUIApplication()` launches the clip.
/// Use `-scheme HeavierAppClipLaunchTest` in the command above.
///
/// App Review installs the app fresh, so a simulator that has never run the app (or
/// `xcrun simctl erase`) is the closest match.
final class LaunchCrashTests: XCTestCase {

    private enum Constants {
        /// How long the app may take to reach the foreground. Generous for a cold
        /// simulator on a CI machine.
        static let launchTimeout: TimeInterval = 60
        /// How long the app must stay alive after launch. Long enough for the work that
        /// starts at launch (Core Data, Firebase, the first cloud-function replies) to
        /// finish, since a crash there comes seconds after the first frame.
        static let survivalSeconds: TimeInterval = 20
        /// How long the app stays in the background before it's brought back.
        static let backgroundSeconds: TimeInterval = 2
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// A cold launch, as after installing or updating the app.
    func testColdLaunchDoesNotCrash() {
        let app = XCUIApplication()
        app.launch()

        assertReachesForeground(app)
        assertStaysRunning(app, phase: "after a cold launch")
    }

    /// Leaving the app and coming back, which runs the work tied to the scene becoming
    /// active again (refreshes, cloud-function warm-ups).
    func testReturningFromBackgroundDoesNotCrash() {
        let app = XCUIApplication()
        app.launch()
        assertReachesForeground(app)

        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: Constants.backgroundSeconds)

        app.activate()
        assertReachesForeground(app)
        assertStaysRunning(app, phase: "after returning from the background")
    }

    // MARK: - Helpers

    private func assertReachesForeground(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            app.wait(for: .runningForeground, timeout: Constants.launchTimeout),
            "The app never reached the foreground (state: \(app.state.rawValue)). It may have crashed during launch.",
            file: file,
            line: line
        )
    }

    /// Fails as soon as the app's process dies. Only `.notRunning` counts: the simulator
    /// sometimes moves an app to the background on its own (seen on CI after `activate()`),
    /// and that isn't a crash.
    private func assertStaysRunning(
        _ app: XCUIApplication,
        phase: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let died = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "state == %d", XCUIApplication.State.notRunning.rawValue),
            object: app
        )
        let result = XCTWaiter().wait(for: [died], timeout: Constants.survivalSeconds)
        XCTAssertEqual(
            result,
            .timedOut,
            "The app stopped running \(phase). It probably crashed: " +
                "check the crash log in the test results or ~/Library/Logs/DiagnosticReports.",
            file: file,
            line: line
        )
    }
}
