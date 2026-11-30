@testable import Rewind
@preconcurrency import ScreenCaptureKit
import XCTest

private struct TransientError: Error {}

@MainActor
private final class FakePipeline {
	var running = false
	var startCalls = 0
	var stopCalls = 0
	var maxInFlight = 0
	var startFailures: [Error] = []
	var startedFilters: [SCContentFilter?] = []
	private var inFlight = 0

	var operations: CaptureSupervisor.Operations {
		.init(
			start: { [unowned self] filter in
				startCalls += 1
				try await track {
					if !startFailures.isEmpty { throw startFailures.removeFirst() }
					startedFilters.append(filter?.value)
					running = true
				}
			},
			stop: { [unowned self] in
				stopCalls += 1
				try? await track { running = false }
			},
			isRunning: { [unowned self] in running }
		)
	}

	func die() { running = false }

	private func track(_ body: () throws -> Void) async throws {
		inFlight += 1
		maxInFlight = max(maxInFlight, inFlight)
		defer { inFlight -= 1 }
		try await Task.sleep(nanoseconds: 5_000_000)
		try body()
	}
}

@MainActor
final class CaptureSupervisorTests: XCTestCase {
	private var pipeline: FakePipeline!
	private var supervisor: CaptureSupervisor!
	private var events: [String] = []
	private var runningChanges: [Bool] = []

	override func setUp() async throws {
		pipeline = FakePipeline()
		supervisor = CaptureSupervisor(operations: pipeline.operations, retryDelay: { _ in 0.01 })
		supervisor.onRunningChanged = { [unowned self] in runningChanges.append($0) }
		supervisor.onEvent = { [unowned self] event in
			switch event {
			case let .started(user): events.append("started(user: \(user))")
			case let .startFailed(_, user): events.append("failed(user: \(user))")
			}
		}
	}

	private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
		var attempts = 0
		while !condition(), attempts < 400 {
			attempts += 1
			try? await Task.sleep(nanoseconds: 5_000_000)
		}
		await supervisor.settle()
		XCTAssertTrue(condition(), "timed out", file: file, line: line)
	}

	func testUserStartRunsAndReportsOnce() async {
		supervisor.start(contentFilter: nil, userInitiated: true, retryOnFailure: false)
		await supervisor.settle()

		XCTAssertTrue(supervisor.isRunning)
		XCTAssertEqual(events, ["started(user: true)"])
		XCTAssertEqual(runningChanges, [true])
	}

	func testRestartStopsThenStartsWithoutReportingAGap() async {
		supervisor.resume()
		await supervisor.settle()

		supervisor.restart()
		supervisor.restart()
		supervisor.restart()
		await supervisor.settle()

		XCTAssertEqual(pipeline.stopCalls, 1, "a burst of restarts collapses into one")
		XCTAssertEqual(pipeline.startCalls, 2)
		XCTAssertTrue(pipeline.running)
		XCTAssertEqual(runningChanges, [true], "observers never see capture drop during a restart")
		XCTAssertEqual(pipeline.maxInFlight, 1)
	}

	func testRestartWhoseStartFailsKeepsRetrying() async {
		supervisor.resume()
		await supervisor.settle()

		pipeline.startFailures = [TransientError(), TransientError()]
		supervisor.restart()
		await supervisor.settle()
		XCTAssertFalse(pipeline.running)
		await waitUntil { self.pipeline.running }

		XCTAssertEqual(pipeline.startCalls, 4)
		XCTAssertTrue(supervisor.isRunning)
	}

	func testRestartDuringInitialStartAppliesAfterItFinishes() async {
		var operations = pipeline.operations
		let start = operations.start
		operations.start = { [unowned self] filter in
			if pipeline.startCalls == 0 { supervisor.restart() }
			try await start(filter)
		}
		supervisor = CaptureSupervisor(operations: operations)

		supervisor.resume()
		await supervisor.settle()

		XCTAssertEqual(pipeline.startCalls, 2)
		XCTAssertEqual(pipeline.stopCalls, 1)
		XCTAssertTrue(supervisor.isRunning)
	}

	func testStopDuringInFlightStartEndsStopped() async {
		supervisor.start(contentFilter: nil, userInitiated: true, retryOnFailure: false)
		try? await Task.sleep(nanoseconds: 1_000_000)
		supervisor.stop()
		await supervisor.settle()

		XCTAssertFalse(pipeline.running)
		XCTAssertFalse(supervisor.isRunning)
		XCTAssertEqual(pipeline.maxInFlight, 1)
	}

	func testSleepStopsAndWakeResumesManualCapture() async {
		supervisor.start(contentFilter: nil, userInitiated: true, retryOnFailure: false)
		await supervisor.settle()

		supervisor.setPaused(true)
		await supervisor.settle()
		XCTAssertFalse(pipeline.running)
		XCTAssertTrue(supervisor.wantsCapture)

		supervisor.setPaused(false)
		await supervisor.settle()
		XCTAssertTrue(pipeline.running)
		XCTAssertEqual(events, ["started(user: true)", "started(user: false)"])
	}

	func testSleepDuringInFlightStartDoesNotLeaveCaptureRunning() async {
		supervisor.resume()
		try? await Task.sleep(nanoseconds: 1_000_000)
		supervisor.setPaused(true)
		await supervisor.settle()

		XCTAssertFalse(pipeline.running)
		XCTAssertFalse(supervisor.isRunning)
	}

	func testInterruptedCaptureIsRetried() async {
		supervisor.resume()
		await supervisor.settle()

		pipeline.die()
		pipeline.startFailures = [TransientError()]
		supervisor.captureDidStop()
		await supervisor.settle()
		XCTAssertFalse(supervisor.isRunning, "observers see the drop")

		await waitUntil { self.pipeline.running }
		XCTAssertEqual(runningChanges, [true, false, true])
	}

	func testInterruptionWhilePausedWaitsForWake() async {
		supervisor.resume()
		await supervisor.settle()

		pipeline.die()
		supervisor.setPaused(true)
		supervisor.captureDidStop()
		try? await Task.sleep(nanoseconds: 50_000_000)
		await supervisor.settle()
		XCTAssertFalse(pipeline.running)
		XCTAssertFalse(supervisor.isRetryPending)

		supervisor.setPaused(false)
		await supervisor.settle()
		XCTAssertTrue(pipeline.running)
	}

	func testFailedUserStartWithoutRetryGivesUp() async {
		pipeline.startFailures = [TransientError()]
		supervisor.start(contentFilter: nil, userInitiated: true, retryOnFailure: false)
		await supervisor.settle()

		XCTAssertFalse(supervisor.wantsCapture)
		XCTAssertFalse(supervisor.isRetryPending)
		XCTAssertEqual(events, ["failed(user: true)"])
	}

	func testMissingPermissionIsNotRetried() async {
		pipeline.startFailures = [PermissionError.screenRecordingDenied]
		supervisor.resume()
		await supervisor.settle()

		XCTAssertFalse(supervisor.wantsCapture)
		XCTAssertFalse(supervisor.isRetryPending)
		XCTAssertEqual(pipeline.startCalls, 1)
	}

	func testRepeatedFailuresWithPickedTargetFallBackToFullDisplay() async {
		pipeline.startFailures = Array(repeating: TransientError(), count: CaptureSupervisor.maxFailuresBeforeFallback)
		supervisor.start(contentFilter: UncheckedSendable(SCContentFilter()), userInitiated: false, retryOnFailure: true)
		await waitUntil { self.pipeline.running }

		XCTAssertNil(supervisor.contentFilter)
		XCTAssertEqual(pipeline.startedFilters.count, 1)
		XCTAssertNil(pipeline.startedFilters[0])
	}

	func testUserStopCancelsPendingRetry() async {
		pipeline.startFailures = [TransientError()]
		supervisor.resume()
		await supervisor.settle()
		XCTAssertTrue(supervisor.isRetryPending)

		supervisor.stop()
		try? await Task.sleep(nanoseconds: 50_000_000)
		await supervisor.settle()
		XCTAssertFalse(pipeline.running)
		XCTAssertEqual(pipeline.startCalls, 1)
	}
}
