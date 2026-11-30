@testable import Rewind
import XCTest

@MainActor
final class SleepWakeTests: XCTestCase {
	func testSleepAndWakeUpdatesState() throws {
		let appState = try makeTestAppState()
		XCTAssertFalse(appState.isAsleep)

		appState.handleSleep()
		XCTAssertTrue(appState.isAsleep)
		XCTAssertTrue(appState.isDisplayOrSystemAsleep)

		appState.handleWake()
		XCTAssertFalse(appState.isAsleep)
	}

	func testStartAlwaysRecordingSkippedWhenAsleep() throws {
		let appState = try makeTestAppState()
		appState.handleSleep()

		appState.startAlwaysRecording()
		XCTAssertFalse(appState.isCapturing)
	}
}
