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
	private var captureSupervisor: CaptureSupervisor!
	private var isPreparingManualStart = false
	/// Keeps the system content picker alive while it is presented (it is only an
	/// observer, so it must be retained). Created lazily on macOS 14+.
	private var contentPicker: Any?
	private var awaitingScreenGrant = false
	private var screenGrantPollTask: Task<Void, Never>?
	private var preferredResolutionID: String?
	/// Whether the last Discord presence publish succeeded (i.e. Discord is reachable).
	private var discordPresenceConnected = false
	private var cancellables = Set<AnyCancellable>()

	init(
		captureManager: CaptureManager,
		clipLibrary: ClipLibrary,
		discordRPCClient: DiscordRPCClient = DiscordRPCClient(),
		hotkeyManager: GlobalHotkeyManager = .shared,
		retryDelay: @escaping (Int) -> TimeInterval = CaptureRetryPolicy.delay(forAttempt:)
	) {
		self.captureManager = captureManager
		self.clipLibrary = clipLibrary
		self.discordRPCClient = discordRPCClient
		self.hotkeyManager = hotkeyManager
		gameDetector = GamePresenceDetector()
		captureSupervisor = CaptureSupervisor(
			operations: .init(
				start: { [weak self] filter in
					try await PermissionManager.ensureScreenAccess(prompt: false)
					try await self?.startCaptureManager(contentFilter: filter)
				},
				stop: { await captureManager.stop() },
				isRunning: { await captureManager.isCaptureRunning() }
			),
			retryDelay: retryDelay
		)
		captureSupervisor.onRunningChanged = { [weak self] running in
			self?.captureRunningChanged(running)
		}
		captureSupervisor.onEvent = { [weak self] event in
			self?.handleCaptureEvent(event)
		}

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
		onChange(.videoCodec) { $0.restartCaptureSilently() }
		onChange(.audioCodec) { $0.restartCaptureSilently() }
		onChange(.recordDesktopAudioEnabled) { $0.restartCaptureSilently() }
		onChange(.microphoneDeviceID) { $0.restartCaptureSilently() }
		onChange(.cropMenuBarEnabled) { $0.cropMenuBarSettingChanged() }
		onChange(.recordMicrophoneEnabled) { $0.microphoneSettingChanged() }
		onChange(.hotkey) { $0.updateGlobalHotkeys() }
		onChange(.startRecordingHotkey) { $0.updateGlobalHotkeys() }
		onChange(.alwaysRecordEnabled) { appState in
			if Defaults[.alwaysRecordEnabled] {
				appState.startAlwaysRecording()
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
		if wasAlwaysRecording, !Defaults[.alwaysRecordEnabled] {
			stopCaptureNow()
		}
	}

	func startAlwaysRecording() {
		guard Defaults[.alwaysRecordEnabled] else { return }
		captureSupervisor.resume()
	}

	func stopCapture() {
		guard !Defaults[.alwaysRecordEnabled] else { return }
		stopCaptureNow()
	}

	private func stopCaptureNow() {
		guard captureSupervisor.wantsCapture else { return }
		captureSupervisor.stop()
		playFeedback(.recordingEnd)
	}

	func saveReplay() {
		Task { await saveReplayAsync() }
	}

	func toggleCapture() {
		if isCapturing {
			guard !Defaults[.alwaysRecordEnabled] else { return }
			stopCapture()
		} else {
			startCapture()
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

		let resolutions = await CaptureResolutionProvider.availableResolutions(
			cropsNotch: Defaults[.cropMenuBarEnabled]
		)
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

	func startCapture() {
		guard !isPreparingManualStart else { return }
		isPreparingManualStart = true
		Task {
			defer { isPreparingManualStart = false }
			do {
				try await PermissionManager.ensureScreenAccess(prompt: true)
				permissionState = PermissionManager.currentState()
				var contentFilter: UncheckedSendable<SCContentFilter>?
				if Defaults[.captureTargetPromptEnabled], #available(macOS 14.0, *) {
					do {
						contentFilter = try await presentContentPicker()
					} catch is ContentSharingPicker.Cancelled {
						return
					}
				}
				captureSupervisor.start(
					contentFilter: contentFilter,
					userInitiated: true,
					retryOnFailure: Defaults[.alwaysRecordEnabled]
				)
			} catch {
				handleCaptureEvent(.startFailed(error, userInitiated: true))
			}
		}
	}

	private func captureRunningChanged(_ running: Bool) {
		isCapturing = running
		updateDiscordActivity(running ? .recording(game: nil, joinURL: nil, artURL: nil) : .idle)
	}

	private func handleCaptureEvent(_ event: CaptureSupervisor.Event) {
		switch event {
		case let .started(userInitiated):
			if userInitiated {
				playFeedback(.recordingStart)
			}
		case let .startFailed(error, userInitiated):
			if case PermissionError.screenRecordingDenied = error {
				permissionState = PermissionManager.currentState()
			}
			guard userInitiated else {
				return AppLog.error(.app, "Automatic capture start failed", error)
			}
			playFeedback(.error)
			let alert = NSAlert()
			alert.messageText = "Rewind failed to start capture"
			alert.informativeText = "Rewind could not start recording: \(error.localizedDescription)"
			alert.alertStyle = .critical
			alert.addButton(withTitle: "OK")
			NSApp.activate(ignoringOtherApps: true)
			alert.runModal()
		}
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
		captureSupervisor.restart()
	}

	private func cropMenuBarSettingChanged() {
		Task {
			await loadAvailableResolutions()
			restartCaptureSilently()
		}
	}

	private func startCaptureManager(contentFilter: UncheckedSendable<SCContentFilter>?) async throws {
		try await captureManager.start(
			contentFilter: contentFilter,
			resolution: selectedResolution,
			quality: Defaults[.quality],
			frameRate: Defaults[.frameRate].framesPerSecond,
			videoCodec: Defaults[.videoCodec],
			audioCodec: Defaults[.audioCodec],
			recordMicrophoneEnabled: Defaults[.recordMicrophoneEnabled],
			recordDesktopAudioEnabled: Defaults[.recordDesktopAudioEnabled],
			microphoneDeviceID: Defaults[.microphoneDeviceID],
			cropsNotch: Defaults[.cropMenuBarEnabled]
		)
	}

	/// Clears `lastClip` if it points at a clip that was just deleted, so
	/// "Open Last Clip" doesn't stay enabled and try to open a missing file.
	func clipWasDeleted(_ clip: Clip) {
		if lastClip?.id == clip.id {
			lastClip = nil
		}
	}

	private func saveReplayAsync() async {
		let frontmost = NSWorkspace.shared.frontmostApplication
		let sourceApp = frontmost?.bundleIdentifier.flatMap { bundleID -> ClipSourceApp? in
			guard bundleID != Bundle.main.bundleIdentifier else { return nil }
			return ClipSourceApp(bundleID: bundleID, name: frontmost?.localizedName ?? bundleID)
		}
		do {
			let (folder, draft) = try await captureManager.saveDraft(
				seconds: Defaults[.replayDuration].clamped(to: AppSettings.replayDurationRange),
				desktopAudioVolume: Defaults[.desktopAudioVolume].clamped(to: AppSettings.audioGainRange),
				microphoneVolume: Defaults[.microphoneVolume].clamped(to: AppSettings.audioGainRange),
				draftsFolder: clipLibrary.draftsFolder
			)
			let clip = try await clipLibrary.addClip(
				url: folder, duration: draft.duration, kind: .draft, app: sourceApp)
			lastClip = clip
			playFeedback(.saved)
			refreshStorageWarning()
		} catch {
			AppLog.error(.app, "Save replay failed:", error)
			playFeedback(.error)
		}
	}

	func exportDraft(
		_ clip: Clip, container: CaptureContainer, name: String, encoding: DraftExportEncoding
	) async throws -> Clip {
		let converted = try await clipLibrary.exportDraft(
			clip, container: container, name: name, encoding: encoding)
		if lastClip?.id == clip.id {
			lastClip = converted
		}
		return converted
	}

	func shareableFile(for clip: Clip) async throws -> URL {
		try await clipLibrary.renderedFile(for: clip, container: Defaults[.container])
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

	private func refreshPermissionsAsync() async {
		permissionState = PermissionManager.currentState()
		// If the user just granted Screen Recording (typically detected when the
		// app becomes active again), relaunch to apply it.
		if awaitingScreenGrant, permissionState.screenRecording {
			relaunchForScreenGrant()
		}
	}

	func handleSleep() {
		if !isAsleep {
			AppLog.info(.app, "System going to sleep")
			isAsleep = true
		}
		captureSupervisor.setPaused(true)
	}

	// called for both system and screen wake; the first one can arrive while the display is still dark
	func handleWake() {
		if isAsleep {
			AppLog.info(.app, "System waking up")
			isAsleep = false
		}
		captureSupervisor.setPaused(isDisplayOrSystemAsleep)
	}

	private func handleCaptureInterrupted(_ error: Error) {
		AppLog.error(.app, "Capture interrupted:", error)
		if isDisplayOrSystemAsleep {
			// the stream can die from the lid closing before the sleep notification arrives
			handleSleep()
		} else if !Defaults[.alwaysRecordEnabled] {
			playFeedback(.error)
		}
		captureSupervisor.captureDidStop()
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
