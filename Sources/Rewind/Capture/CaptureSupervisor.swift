import Foundation
@preconcurrency import ScreenCaptureKit

// callers only record intent; one serialized loop moves the pipeline toward it, so a stop,
// sleep or settings change that lands mid-transition is applied after it instead of racing it
@MainActor
final class CaptureSupervisor {
	struct Operations {
		var start: @MainActor (UncheckedSendable<SCContentFilter>?) async throws -> Void
		var stop: @MainActor () async -> Void
		var isRunning: @MainActor () async -> Bool
	}

	enum Event {
		case started(userInitiated: Bool)
		case startFailed(Error, userInitiated: Bool)
	}

	static let maxFailuresBeforeFallback = 3

	private(set) var wantsCapture = false
	private(set) var isPaused = false
	private(set) var isRunning = false
	private(set) var contentFilter: UncheckedSendable<SCContentFilter>?
	var onRunningChanged: (@MainActor (Bool) -> Void)?
	var onEvent: (@MainActor (Event) -> Void)?

	private let operations: Operations
	private let retryDelay: (Int) -> TimeInterval
	private let loop = RestartCoalescer()
	private var needsRestart = false
	private var pendingUserStart = false
	private var retryOnFailure = true
	private var retryTask: Task<Void, Never>?
	private var failedAttempts = 0
	private var failuresWithFilter = 0

	init(
		operations: Operations,
		retryDelay: @escaping (Int) -> TimeInterval = CaptureRetryPolicy.delay(forAttempt:)
	) {
		self.operations = operations
		self.retryDelay = retryDelay
	}

	var isRetryPending: Bool { retryTask != nil }

	func start(contentFilter: UncheckedSendable<SCContentFilter>?, userInitiated: Bool, retryOnFailure: Bool) {
		self.contentFilter = contentFilter
		self.retryOnFailure = retryOnFailure
		wantsCapture = true
		pendingUserStart = userInitiated
		needsRestart = isRunning
		resetRetries()
		reconcile()
	}

	func resume() {
		retryOnFailure = true
		guard !wantsCapture else { return reconcile() }
		wantsCapture = true
		resetRetries()
		reconcile()
	}

	func stop() {
		wantsCapture = false
		pendingUserStart = false
		resetRetries()
		reconcile()
	}

	func restart() {
		guard wantsCapture else { return }
		needsRestart = true
		reconcile()
	}

	func setPaused(_ paused: Bool) {
		guard paused != isPaused else { return }
		isPaused = paused
		if paused {
			retryTask?.cancel()
			retryTask = nil
		}
		failedAttempts = 0
		reconcile()
	}

	func captureDidStop() {
		if wantsCapture, !isPaused {
			scheduleRetry()
		}
		reconcile()
	}

	func settle() async {
		await withCheckedContinuation { continuation in
			loop.request({ [weak self] in await self?.run() }, completion: { continuation.resume() })
		}
	}

	private func reconcile() {
		loop.request { [weak self] in await self?.run() }
	}

	private func run() async {
		while await step() {}
	}

	private func step() async -> Bool {
		var running = await operations.isRunning()
		var changed = false
		if running, !wantsCapture || isPaused || needsRestart {
			needsRestart = false
			await operations.stop()
			running = false
			changed = true
		}
		guard !running, wantsCapture, !isPaused, retryTask == nil else {
			setRunning(running)
			return changed
		}

		needsRestart = false
		let userInitiated = pendingUserStart
		pendingUserStart = false
		do {
			try await operations.start(contentFilter)
			failedAttempts = 0
			failuresWithFilter = 0
			setRunning(true)
			onEvent?(.started(userInitiated: userInitiated))
		} catch {
			setRunning(false)
			handleStartFailure(error, userInitiated: userInitiated)
		}
		return true
	}

	private func handleStartFailure(_ error: Error, userInitiated: Bool) {
		defer { onEvent?(.startFailed(error, userInitiated: userInitiated)) }
		guard CaptureRetryPolicy.shouldRetry(after: error), !userInitiated || retryOnFailure else {
			wantsCapture = false
			return
		}
		guard !isPaused else { return }
		if contentFilter != nil {
			failuresWithFilter += 1
			if failuresWithFilter >= Self.maxFailuresBeforeFallback {
				// the picked window/app/display is probably gone; every retry with it would fail
				AppLog.error(.app, "Capture repeatedly failed with the picked target; falling back to full-display capture.")
				contentFilter = nil
				failuresWithFilter = 0
			}
		}
		scheduleRetry()
	}

	private func scheduleRetry() {
		retryTask?.cancel()
		failedAttempts += 1
		let delay = retryDelay(failedAttempts)
		retryTask = Task { [weak self] in
			try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
			guard !Task.isCancelled, let self else { return }
			self.retryTask = nil
			self.reconcile()
		}
	}

	private func resetRetries() {
		retryTask?.cancel()
		retryTask = nil
		failedAttempts = 0
		failuresWithFilter = 0
	}

	private func setRunning(_ running: Bool) {
		guard running != isRunning else { return }
		isRunning = running
		onRunningChanged?(running)
	}
}
