import AppKit
@preconcurrency import AVFoundation
import Combine
import Defaults
@preconcurrency import ScreenCaptureKit
import SwiftUI

@MainActor
final class AppState: ObservableObject {
	static let supportsMicrophoneCapture = ProcessInfo.processInfo.isOperatingSystemAtLeast(
		OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)
	)

	static let supportsCaptureTargetPrompt = ProcessInfo.processInfo.isOperatingSystemAtLeast(
		OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)
	)

	@Published private(set) var isCapturing = false
	@Published private(set) var lastClip: Clip?

	@Published var clipToOpen: Clip?

	/// Login-item state lives in the system (via `SMAppService`), not in app
	/// settings, so this is initialized from and written straight to that store.
	@Published var launchAtLoginEnabled: Bool = LaunchAtLogin.isEnabled {
		didSet {
			guard launchAtLoginEnabled != LaunchAtLogin.isEnabled else { return }
			do {
				try LaunchAtLogin.setEnabled(launchAtLoginEnabled)
			} catch {
				AppLog.error(.app, "Failed to update launch at login:", error)
				launchAtLoginEnabled = LaunchAtLogin.isEnabled
			}
		}
	}

	@Published private(set) var permissionState = PermissionState()
	@Published private(set) var availableResolutions: [CaptureResolution] = []
	@Published private(set) var isLoadingResolutions = false
	@Published private(set) var resolutionLoadingMessage: String?
	// runtime state, not a setting: it depends on which displays are connected right now
	@Published var selectedResolution: CaptureResolution? {
		didSet {
			guard selectedResolution != oldValue else { return }
			preferredResolutionID = selectedResolution?.id
			// the first pick after resolutions load is a fallback, not a user choice, so
			// it mustn't overwrite a preferred resolution saved on a different display
			if oldValue != nil {
				Defaults[.resolutionID] = preferredResolutionID
			}
			restartCaptureSilently()
		}
	}

	@Published private(set) var availableMicrophones: [MicrophoneDevice] = []
	@Published private(set) var lowStorageWarningMessage: String?
	@Published private(set) var isAsleep = false

	var isDisplayOrSystemAsleep: Bool {
		isAsleep || CGDisplayIsAsleep(CGMainDisplayID()) != 0
	}

	private let captureManager: CaptureManager
	let clipLibrary: ClipLibrary
	private let discordRPCClient: DiscordRPCClient
	private let hotkeyManager: GlobalHotkeyManager
	private let soundFeedback = SoundFeedbackController()
	private var storageMonitor: StorageMonitor!
	private var discordActivityState: DiscordActivityState = .idle
	private var discordPresenceRetryTask: Task<Void, Never>?
	private let gameDetector: GamePresenceDetector
	private var gamePresenceTask: Task<Void, Never>?
	private var automaticCaptureRetryTask: Task<Void, Never>?
	/// Keeps the system content picker alive while it is presented (it is only an
	/// observer, so it must be retained). Created lazily on macOS 14+.
	private var contentPicker: Any?
	/// The most recent content selection, reused for silent restarts and automatic
	/// retries so the user is not re-prompted mid-session.
	private var lastContentFilter: UncheckedSendable<SCContentFilter>?
	/// Consecutive automatic-restart failures with the current `lastContentFilter`.
	/// If the picked window/app/display has gone away, every retry fails identically
	/// forever; once this crosses the threshold we drop the stale filter so the next
	/// attempt falls back to full-display capture instead of looping forever.
	private var automaticRestartFailureCount = 0
	/// Consecutive failed automatic starts, for retry backoff. Unlike
	/// `automaticRestartFailureCount` it is not reset by the full-display fallback.
	private var automaticRetryAttempt = 0
	private let silentRestartCoalescer = RestartCoalescer()
	private static let maxAutomaticRestartFailuresBeforeFallback = 3
	private var awaitingScreenGrant = false
	private var screenGrantPollTask: Task<Void, Never>?
	private var preferredResolutionID: String?
	/// Whether the last Discord presence publish succeeded (i.e. Discord is reachable).
	private var discordPresenceConnected = false
	private var cancellables = Set<AnyCancellable>()

	init(
		captureManager: CaptureManager = CaptureManager(),
		clipLibrary: ClipLibrary = ClipLibrary(),
		discordRPCClient: DiscordRPCClient = DiscordRPCClient(),
		hotkeyManager: GlobalHotkeyManager = .shared
	) {
		self.captureManager = captureManager
		self.clipLibrary = clipLibrary
		self.discordRPCClient = discordRPCClient
		self.hotkeyManager = hotkeyManager
		gameDetector = GamePresenceDetector()

		clipLibrary.objectWillChange.sink { [weak self] _ in
			self?.objectWillChange.send()
		}.store(in: &cancellables)

		permissionState = PermissionManager.currentState()
		preferredResolutionID = Defaults[.resolutionID]
		refreshMicrophones()
		AppLog.fileLoggingEnabled = Defaults[.fileLoggingEnabled]
		Task { [weak self] in
			await self?.captureManager.setOnCaptureInterruptedHandler { [weak self] error in
				self?.handleCaptureInterrupted(error)
			}
		}
		Task { await loadAvailableResolutions() }
		storageMonitor = StorageMonitor { [weak self] message in
			self?.lowStorageWarningMessage = message
		}
		storageMonitor.start()
		Task {
			await discordRPCClient.setEnabled(Defaults[.discordRPCEnabled])
			self.publishDiscordPresenceWithRetry(for: self.discordActivityState)
		}
		observeSettings()
	}

	// side effects live here, not at write sites, so settings, menu bar, reset and `defaults write` agree
	private func observeSettings() {
		onChange(.quality) { $0.restartCaptureSilently() }
		onChange(.frameRate) { $0.restartCaptureSilently() }
		onChange(.audioCodec) { $0.restartCaptureSilently() }
		onChange(.recordDesktopAudioEnabled) { $0.restartCaptureSilently() }
		onChange(.microphoneDeviceID) { $0.restartCaptureSilently() }
		onChange(.recordMicrophoneEnabled) { $0.microphoneSettingChanged() }
		onChange(.hotkey) { $0.updateGlobalHotkeys() }
		onChange(.startRecordingHotkey) { $0.updateGlobalHotkeys() }
		onChange(.alwaysRecordEnabled) { appState in
			if Defaults[.alwaysRecordEnabled] {
				appState.startCapture(reason: .alwaysRecord)
			}
		}
		for cue in SoundFeedbackController.Cue.allCases {
			onChange(cue.soundKey) { $0.soundFeedback.invalidate(cue) }
		}
		onChange(.discordRPCEnabled) { $0.discordSettingChanged() }
		onChange(.shareGamePresenceEnabled) { $0.refreshGamePresenceIfRecording() }
		onChange(.shareRobloxExperienceEnabled) { $0.refreshGamePresenceIfRecording() }
		onChange(.fileLoggingEnabled) { _ in AppLog.fileLoggingEnabled = Defaults[.fileLoggingEnabled] }
		// a new folder may be on a different volume, so re-evaluate now
		onChange(.outputDirectoryPath) { $0.refreshStorageWarning() }
	}

	private func onChange<Value: Equatable>(
		_ key: Defaults.Key<Value>,
		_ action: @escaping @MainActor @Sendable (AppState) -> Void
	) {
		Self.observe(key, owner: self, action)
	}

	// nonisolated or the kvo closure is inferred main-actor and traps on off-main writes
	private nonisolated static func observe<Value: Equatable>(
		_ key: Defaults.Key<Value>,
		owner: AppState,
		_ action: @escaping @MainActor @Sendable (AppState) -> Void
	) {
		Defaults.observe(key, options: []) { [weak owner] change in
			// kvo fires on same-value writes too, and a spurious restart drops the replay buffer
			guard change.oldValue != change.newValue, let owner else { return }
			if Thread.isMainThread {
				MainActor.assumeIsolated { action(owner) }
			} else {
				Task { @MainActor in action(owner) }
			}
		}.tieToLifetime(of: owner)
	}

	private func microphoneSettingChanged() {
		guard Defaults[.recordMicrophoneEnabled] else { return restartCaptureSilently() }
		guard Self.supportsMicrophoneCapture else {
			Defaults[.recordMicrophoneEnabled] = false
			return
		}
		Task {
			do {
				try await PermissionManager.ensureMicrophoneAccess()
				permissionState = PermissionManager.currentState()
				restartCaptureSilently()
			} catch {
				AppLog.error(.app, "Microphone access denied:", error)
				Defaults[.recordMicrophoneEnabled] = false
			}
		}
	}

	private func discordSettingChanged() {
		let enabled = Defaults[.discordRPCEnabled]
		Task {
			await discordRPCClient.setEnabled(enabled)
			if enabled {
				publishDiscordPresenceWithRetry(for: discordActivityState)
				// The poller exits as soon as it observes discordRPCEnabled == false
				// (see startGamePresenceUpdates), so re-enabling mid-recording must
				// restart it explicitly or presence stays frozen on the stale game.
				if isCapturing, discordActivityState.isRecording, gamePresenceTask == nil {
					startGamePresenceUpdates()
				}
			} else {
				discordPresenceRetryTask?.cancel()
				discordPresenceRetryTask = nil
			}
		}
	}

	func resetToDefaults() {
		let wasAlwaysRecording = Defaults[.alwaysRecordEnabled]
		selectedResolution = availableResolutions.first(where: { $0.isNative }) ?? availableResolutions.first
		AppSettings.resetAll()
		preferredResolutionID = nil
		if wasAlwaysRecording, !Defaults[.alwaysRecordEnabled], isCapturing {
			Task { await stopCaptureAsync() }
		}
	}

	func startCapture(isAutomatic: Bool = false) {
		startCapture(reason: isAutomatic ? .retry : .manual)
	}

	func startAlwaysRecording(isAutomatic: Bool = true) {
		guard Defaults[.alwaysRecordEnabled] else { return }
		if isDisplayOrSystemAsleep {
			return
		}
		startCapture(reason: isAutomatic ? .alwaysRecord : .manual)
	}

	func stopCapture() {
		guard !Defaults[.alwaysRecordEnabled] else { return }
		Task { await stopCaptureAsync() }
	}

	func saveReplay() {
		Task { await saveReplayAsync() }
	}

	func toggleCapture() {
		if isCapturing {
			guard !Defaults[.alwaysRecordEnabled] else { return }
			stopCapture()
		} else {
			startCapture(isAutomatic: false)
		}
	}

	func refreshPermissions() {
		Task { await refreshPermissionsAsync() }
	}

	/// Opens the Screen Recording settings pane and watches for the grant, then
	/// relaunches automatically so the user never has to quit and reopen the app.
	func requestScreenRecordingAccess() {
		PermissionManager.openSystemSettings()
		awaitingScreenGrant = true
		screenGrantPollTask?.cancel()
		screenGrantPollTask = Task { @MainActor [weak self] in
			// Back up the app-becomes-active refresh in case the user grants
			// while Rewind is still frontmost. Give up after a few minutes.
			for _ in 0 ..< 200 {
				try? await Task.sleep(nanoseconds: 1_500_000_000)
				guard let self, self.awaitingScreenGrant else { return }
				if PermissionManager.currentState().screenRecording {
					self.relaunchForScreenGrant()
					return
				}
			}
		}
	}

	private func relaunchForScreenGrant() {
		guard awaitingScreenGrant else { return }
		awaitingScreenGrant = false
		screenGrantPollTask?.cancel()
		screenGrantPollTask = nil
		PermissionManager.relaunch()
	}

	func refreshResolutions() {
		Task { await loadAvailableResolutions() }
	}

	/// enumeration is instant, so this stays synchronous unlike resolutions.
	/// a selected-but-now-disconnected mic reconciles back to the system default.
	func refreshMicrophones() {
		let devices = MicrophoneDeviceProvider.availableDevices()
		availableMicrophones = devices
		if let selected = Defaults[.microphoneDeviceID],
		   !devices.contains(where: { $0.id == selected })
		{
			Defaults[.microphoneDeviceID] = nil
		}
	}

	private func loadAvailableResolutions() async {
		guard !isLoadingResolutions else { return }

		isLoadingResolutions = true
		resolutionLoadingMessage = nil
		defer { isLoadingResolutions = false }

		let resolutions = await CaptureResolutionProvider.availableResolutions()
		if !resolutions.isEmpty {
			availableResolutions = resolutions

			if let selectedResolutionID = selectedResolution?.id,
			   let currentSelection = resolutions.first(where: { $0.id == selectedResolutionID })
			{
				if selectedResolution != currentSelection {
					selectedResolution = currentSelection
				}
				preferredResolutionID = currentSelection.id
				return
			}

			if let preferredResolutionID,
			   let preferredResolution = resolutions.first(where: {
			   	$0.id == preferredResolutionID
			   })
			{
				selectedResolution = preferredResolution
				return
			}

			if let native = resolutions.first(where: { $0.isNative }) {
				selectedResolution = native
			} else {
				selectedResolution = resolutions.first
			}
			return
		}

		permissionState = PermissionManager.currentState()
		if !permissionState.screenRecording {
			availableResolutions = []
			resolutionLoadingMessage = "Screen recording permission required"
			return
		}

		availableResolutions = []
		resolutionLoadingMessage = "Could not load resolutions"
		AppLog.error(.app, "Resolutions did not load after multiple tries")
	}

	private func startCapture(reason: CaptureStartReason) {
		Task { await startCaptureAsync(reason: reason) }
	}

	private func startCaptureAsync(reason: CaptureStartReason) async {
		let isAutomatic = reason != .manual
		if isDisplayOrSystemAsleep {
			return
		}
		if !isAutomatic {
			automaticCaptureRetryTask?.cancel()
		}
		do {
			try await PermissionManager.ensureScreenAccess(prompt: !isAutomatic)
			permissionState = PermissionManager.currentState()

			// On a manual start, let the user choose what to capture. Automatic
			// starts (retries) silently reuse the last selection so recording can
			// resume without interrupting the user.
			let contentFilter: UncheckedSendable<SCContentFilter>?
			if isAutomatic {
				contentFilter = lastContentFilter
			} else if Defaults[.captureTargetPromptEnabled], #available(macOS 14.0, *) {
				do {
					contentFilter = try await presentContentPicker()
					lastContentFilter = contentFilter
				} catch is ContentSharingPicker.Cancelled {
					// User dismissed the picker; abort the start without an error.
					return
				}
			} else {
				contentFilter = nil
			}

			try await startCaptureManager(contentFilter: contentFilter)
			isCapturing = true
			automaticRestartFailureCount = 0
			automaticRetryAttempt = 0
			updateDiscordActivity(.recording(game: nil, joinURL: nil, artURL: nil))
			if !isAutomatic {
				playFeedback(.recordingStart)
			}
			automaticCaptureRetryTask?.cancel()
		} catch {
			isCapturing = false
			updateDiscordActivity(.idle)
			if case PermissionError.screenRecordingDenied = error {
				// Refresh so the menu-bar permission banner reflects reality.
				permissionState = PermissionManager.currentState()
			}
			if isAutomatic {
				if isDisplayOrSystemAsleep {
					return
				}
				AppLog.error(.app, "Automatic capture start failed", error)
				guard CaptureRetryPolicy.shouldRetry(after: error) else {
					AppLog.error(.app, "Not retrying automatic capture: Screen Recording permission is missing")
					return
				}
				automaticRestartFailureCount += 1
				if automaticRestartFailureCount >= Self.maxAutomaticRestartFailuresBeforeFallback {
					AppLog.error(
						.app,
						"Automatic capture repeatedly failed with the previous capture target; falling back to full-display capture."
					)
					lastContentFilter = nil
					automaticRestartFailureCount = 0
				}
				scheduleCaptureRetry()
				return
			}

			playFeedback(.error)

			let alert = NSAlert()
			alert.messageText = "Rewind failed to start capture"
			alert.informativeText =
				"Rewind could not start recording: \(error.localizedDescription)"
			alert.alertStyle = .critical
			alert.addButton(withTitle: "OK")

			NSApp.activate(ignoringOtherApps: true)
			alert.runModal()
		}
	}

	private func stopCaptureAsync() async {
		automaticCaptureRetryTask?.cancel()
		await captureManager.stop()
		isCapturing = false
		updateDiscordActivity(.idle)
		playFeedback(.recordingEnd)
	}

	/// Presents the macOS content picker and returns the chosen filter, boxed so it
	/// can cross into the capture actor. Retains the picker for the presentation.
	@available(macOS 14.0, *)
	private func presentContentPicker() async throws -> UncheckedSendable<SCContentFilter> {
		let picker = ContentSharingPicker()
		contentPicker = picker
		defer { contentPicker = nil }
		return try await picker.pick()
	}

	private func restartCaptureSilently() {
		guard isCapturing else { return }
		if isDisplayOrSystemAsleep {
			return
		}
		// Settings often change in bursts (quality then frame rate, ...). Coalesce
		// them so restarts never overlap and the last one uses the latest settings.
		silentRestartCoalescer.request { [weak self] in
			await self?.performSilentRestart()
		}
	}

	private func startCaptureManager(contentFilter: UncheckedSendable<SCContentFilter>?) async throws {
		try await captureManager.start(
			contentFilter: contentFilter,
			resolution: selectedResolution,
			quality: Defaults[.quality],
			frameRate: Defaults[.frameRate].framesPerSecond,
			audioCodec: Defaults[.audioCodec],
			recordMicrophoneEnabled: Defaults[.recordMicrophoneEnabled],
			recordDesktopAudioEnabled: Defaults[.recordDesktopAudioEnabled],
			microphoneDeviceID: Defaults[.microphoneDeviceID]
		)
	}

	private func performSilentRestart() async {
		guard isCapturing, !isDisplayOrSystemAsleep else { return }
		await captureManager.stop()
		// The user may have pressed Stop, or the system gone to sleep, while the
		// stop above was in flight; don't bring capture back in that case.
		guard isCapturing, !isDisplayOrSystemAsleep else { return }
		do {
			try await startCaptureManager(contentFilter: lastContentFilter)
		} catch {
			isCapturing = false
			updateDiscordActivity(.idle)
			playFeedback(.error)
			AppLog.error(.app, "Silent restart failed:", error)
		}
	}

	/// Clears `lastClip` if it points at a clip that was just deleted, so
	/// "Open Last Clip" doesn't stay enabled and try to open a missing file.
	func clipWasDeleted(_ clip: Clip) {
		if lastClip?.id == clip.id {
			lastClip = nil
		}
	}

	private func saveReplayAsync() async {
		do {
			let url = try await captureManager.saveReplay(
				seconds: Defaults[.replayDuration].clamped(to: AppSettings.replayDurationRange),
				container: Defaults[.container],
				desktopAudioVolume: Defaults[.desktopAudioVolume].clamped(to: AppSettings.audioVolumeRange),
				microphoneVolume: Defaults[.microphoneVolume].clamped(to: AppSettings.audioVolumeRange)
			)
			let clipDuration = try await resolvedClipDuration(for: url)
			let clip = try await clipLibrary.addClip(url: url, duration: clipDuration)
			lastClip = clip
			playFeedback(.saved)
			refreshStorageWarning()
		} catch {
			AppLog.error(.app, "Save replay failed:", error)
			playFeedback(.error)
		}
	}

	private func updateDiscordActivity(_ state: DiscordActivityState) {
		let previous = discordActivityState
		guard previous != state else { return }
		discordActivityState = state
		publishDiscordPresenceWithRetry(for: state)

		// Only manage the game poller on the idle<->recording transition, not
		// when the poller itself refines the game name (recording -> recording).
		if state.isRecording, !previous.isRecording {
			startGamePresenceUpdates()
		} else if !state.isRecording, previous.isRecording {
			gamePresenceTask?.cancel()
			gamePresenceTask = nil
		}
	}

	/// While recording, periodically look up the game being played and fold it
	/// into the Discord presence so it reads "Clipping <game>".
	private func startGamePresenceUpdates() {
		// (Only resolves the running game once Discord has accepted a presence,
		// since enumerating every running app is wasted work when nothing can show it.)
		gamePresenceTask?.cancel()
		gamePresenceTask = Task { @MainActor [weak self] in
			while !Task.isCancelled {
				guard let self, self.isCapturing, Defaults[.discordRPCEnabled],
				      self.discordActivityState.isRecording else { return }
				guard self.discordPresenceConnected else {
					try? await Task.sleep(nanoseconds: 10_000_000_000)
					continue
				}
				// Respect the privacy toggle: when game sharing is off, show only a
				// generic recording status instead of resolving the running game.
				let presence = Defaults[.shareGamePresenceEnabled]
					? await self.gameDetector.currentGame(enrichRoblox: Defaults[.shareRobloxExperienceEnabled])
					: nil
				if self.discordActivityState.isRecording {
					self.updateDiscordActivity(.recording(game: presence?.name, joinURL: presence?.joinURL, artURL: presence?.artURL))
				}
				try? await Task.sleep(nanoseconds: 10_000_000_000)
			}
		}
	}

	private func refreshGamePresenceIfRecording() {
		guard isCapturing, Defaults[.discordRPCEnabled], discordActivityState.isRecording else { return }
		startGamePresenceUpdates()
	}

	private func publishDiscordPresenceWithRetry(for state: DiscordActivityState) {
		guard Defaults[.discordRPCEnabled] else { return }

		discordPresenceRetryTask?.cancel()
		discordPresenceRetryTask = Task { @MainActor [weak self] in
			guard let self else { return }

			var failedAttempts = 0
			while !Task.isCancelled {
				guard Defaults[.discordRPCEnabled], self.discordActivityState == state else { return }
				let published = await self.discordRPCClient.publish(state: state)
				self.discordPresenceConnected = published
				if published { return }
				failedAttempts += 1
				let delay = DiscordPresenceRetry.delay(forAttempt: failedAttempts)
				try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
			}
		}
	}

	func playFeedback(_ cue: SoundFeedbackController.Cue) {
		soundFeedback.play(
			cue,
			enabled: Defaults[cue.enabledKey],
			volume: Defaults[cue.volumeKey],
			sound: Defaults[cue.soundKey],
			defaultSoundName: cue.defaultSoundName
		)
	}

	private func resolvedClipDuration(for url: URL) async throws -> TimeInterval {
		let asset = AVURLAsset(url: url)
		do {
			let duration = try await asset.load(.duration)
			let seconds = CMTimeGetSeconds(duration)
			if seconds.isFinite, seconds > 0 {
				return seconds
			}
		} catch {
			AppLog.info(.app, "Couldnt read export clip duration", error)
			throw error
		}
		throw CaptureError.invalidDuration
	}

	private func refreshPermissionsAsync() async {
		permissionState = PermissionManager.currentState()
		// If the user just granted Screen Recording (typically detected when the
		// app becomes active again), relaunch to apply it.
		if awaitingScreenGrant, permissionState.screenRecording {
			relaunchForScreenGrant()
		}
	}

	func handleSleep() {
		guard !isAsleep else { return }
		AppLog.info(.app, "System going to sleep")
		isAsleep = true
		automaticCaptureRetryTask?.cancel()
		automaticCaptureRetryTask = nil
		automaticRetryAttempt = 0
		if isCapturing {
			// Flip the flag first: if the system wakes while the stop is still in
			// flight, the wake's start (queued behind the stop) sets it back to
			// true afterwards instead of this task clobbering it.
			isCapturing = false
			updateDiscordActivity(.idle)
			Task { await captureManager.stop() }
		}
	}

	func handleWake() {
		guard isAsleep else { return }
		AppLog.info(.app, "System waking up")
		isAsleep = false
		automaticRetryAttempt = 0
		if Defaults[.alwaysRecordEnabled], !isDisplayOrSystemAsleep {
			startCapture(reason: .wake)
		}
	}

	private func handleCaptureInterrupted(_ error: Error) {
		isCapturing = false
		updateDiscordActivity(.idle)
		if isDisplayOrSystemAsleep {
			return
		}
		if !Defaults[.alwaysRecordEnabled] {
			playFeedback(.error)
		}
		AppLog.error(.app, "Capture interrupted:", error)
		scheduleCaptureRetry()
	}

	private func scheduleCaptureRetry() {
		automaticCaptureRetryTask?.cancel()
		automaticRetryAttempt += 1
		let delay = CaptureRetryPolicy.delay(forAttempt: automaticRetryAttempt)
		automaticCaptureRetryTask = Task { @MainActor [weak self] in
			guard let self else { return }
			try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
			if Task.isCancelled { return }
			if self.isDisplayOrSystemAsleep {
				return
			}
			if !self.isCapturing {
				self.startCapture(reason: .retry)
			}
		}
	}

	private func updateGlobalHotkeys() {
		hotkeyManager.updateHotkeys(
			saveReplay: Defaults[.hotkey],
			recordToggle: Defaults[.startRecordingHotkey]
		)
	}

	private func refreshStorageWarning() {
		storageMonitor.refresh()
	}
}
