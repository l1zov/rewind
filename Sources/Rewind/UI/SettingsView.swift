import AppKit
import Carbon
import Defaults
import SwiftUI

struct SettingsView: View {
	@ObservedObject var appState: AppState
	@ObservedObject var updaterController: UpdaterController
	@State private var didApplyWindowSizing = false

	private var settingsLocked: Bool {
		!appState.permissionState.screenRecording
	}

	var body: some View {
		TabView {
			GeneralSettingsPane(appState: appState, updaterController: updaterController)
				.tabItem { Label("General", systemImage: "gearshape") }

			CaptureSettingsPane(appState: appState, settingsLocked: settingsLocked)
				.tabItem { Label("Capture", systemImage: "record.circle") }

			HotkeysSettingsPane(settingsLocked: settingsLocked)
				.tabItem { Label("Hotkeys", systemImage: "keyboard") }

			FeedbackSettingsPane(appState: appState, settingsLocked: settingsLocked)
				.tabItem { Label("Feedback", systemImage: "speaker.wave.2") }

			IntegrationsSettingsPane(settingsLocked: settingsLocked)
				.tabItem { Label("Integrations", systemImage: "puzzlepiece.extension") }

			AboutSettingsPane()
				.tabItem { Label("About", systemImage: "info.circle") }
		}
		.frame(minWidth: 440, minHeight: 440)
		.safeAreaInset(edge: .top, spacing: 0) {
			if settingsLocked {
				PermissionCallout(appState: appState)
			}
		}
		.background(
			WindowAccessor { window in
				applyNaturalWindowSizeIfNeeded(window)
			}
		)
		.onAppear {
			appState.refreshPermissions()
			if appState.availableResolutions.isEmpty, !appState.isLoadingResolutions {
				appState.refreshResolutions()
			}
			appState.refreshMicrophones()
		}
	}

	private func applyNaturalWindowSizeIfNeeded(_ window: NSWindow) {
		guard !didApplyWindowSizing else { return }
		didApplyWindowSizing = true

		let naturalSize = NSSize(width: 520, height: 440)
		window.contentMinSize = naturalSize
		window.setContentSize(naturalSize)
	}
}

private struct GeneralSettingsPane: View {
	@ObservedObject var appState: AppState
	@ObservedObject var updaterController: UpdaterController
	@Default(.betaUpdatesEnabled) var betaUpdatesEnabled
	@Default(.fileLoggingEnabled) var fileLoggingEnabled
	@State private var showingResetConfirmation = false

	var body: some View {
		Form {
			Section("Startup") {
				LabeledContent {
					Toggle("", isOn: $appState.launchAtLoginEnabled)
						.labelsHidden()
						.toggleStyle(.switch)
				} label: {
					HelpLabel("Open on login", help: "Automatically launch Rewind when you log in to your Mac.")
				}
			}

			Section("Updates") {
				Button("Check for Updates...") {
					updaterController.checkForUpdates()
				}
				.disabled(!updaterController.updater.canCheckForUpdates)

				Toggle(isOn: $betaUpdatesEnabled) {
					HelpLabel("Receive beta updates", help: "Opt in to early beta releases. Betas may be less stable. Turn off to return to stable releases on the next update.")
				}
			}

			Section("Diagnostics") {
				Toggle(isOn: $fileLoggingEnabled) {
					HelpLabel("Enable verbose file logging", help: "Writes detailed debug logs to disk for troubleshooting.")
				}

				Button("Reveal Log File in Finder") {
					if let url = AppLog.logFileURL {
						NSWorkspace.shared.activateFileViewerSelecting([url])
					}
				}
			}

			Section("Advanced") {
				Button("Reset to Defaults...", role: .destructive) {
					showingResetConfirmation = true
				}
			}
		}
		.formStyle(.grouped)
		.confirmationDialog(
			"Reset all settings to their defaults?",
			isPresented: $showingResetConfirmation,
			titleVisibility: .visible
		) {
			Button("Reset to Defaults", role: .destructive) {
				appState.resetToDefaults()
			}
			Button("Cancel", role: .cancel) {}
		}
	}
}

private struct CaptureSettingsPane: View {
	@ObservedObject var appState: AppState
	let settingsLocked: Bool
	@Default(.captureTargetPromptEnabled) private var captureTargetPromptEnabled
	@Default(.cropMenuBarEnabled) private var cropMenuBarEnabled
	@Default(.replayDuration) private var replayDuration
	@Default(.alwaysRecordEnabled) private var alwaysRecordEnabled
	@Default(.quality) private var quality
	@Default(.frameRate) private var frameRate
	@Default(.videoCodec) private var videoCodec
	@Default(.recordDesktopAudioEnabled) private var recordDesktopAudioEnabled
	@Default(.desktopAudioVolume) private var desktopAudioVolume
	@Default(.recordMicrophoneEnabled) private var recordMicrophoneEnabled
	@Default(.microphoneDeviceID) private var microphoneDeviceID
	@Default(.microphoneVolume) private var microphoneVolume
	@Default(.outputDirectoryPath) private var outputDirectoryPath
	@Default(.container) private var container

	private var replayDurationRange: ClosedRange<Int> {
		Int(AppSettings.replayDurationRange.lowerBound) ... Int(AppSettings.replayDurationRange.upperBound)
	}

	private var replayDurationStep: Int {
		max(1, Int(AppSettings.replayDurationStep))
	}

	private var replayDurationSecondsBinding: Binding<Int> {
		Binding(
			get: { Int(replayDuration) },
			set: { newValue in
				let clampedValue = min(max(newValue, replayDurationRange.lowerBound), replayDurationRange.upperBound)
				replayDuration = TimeInterval(clampedValue)
			}
		)
	}

	var body: some View {
		Form {
			Section("Recording") {
				LabeledContent {
					Toggle("", isOn: $captureTargetPromptEnabled)
						.labelsHidden()
						.toggleStyle(.switch)
						.disabled(!AppState.supportsCaptureTargetPrompt)
				} label: {
					HelpLabel(
						"Choose what to record",
						help: AppState.supportsCaptureTargetPrompt
							? "When you start recording manually, macOS asks which display, window or app to capture. Turn off to always record the main display."
							: "Choosing a display, window, or app to capture requires macOS 14 or later."
					)
				}

				LabeledContent {
					Toggle("", isOn: $cropMenuBarEnabled)
						.labelsHidden()
						.toggleStyle(.switch)
				} label: {
					HelpLabel(
						"Crop menu bar area",
						help: "On displays with a camera notch, leaves out the strip at the top of the screen that fullscreen games show as black."
					)
				}

				LabeledContent {
					Stepper(
						value: replayDurationSecondsBinding,
						in: replayDurationRange,
						step: replayDurationStep
					) {
						Text(Int(replayDuration).formattedDuration)
							.foregroundStyle(.secondary)
					}
					.frame(width: 200, alignment: .trailing)
				} label: {
					HelpLabel("Clip length", help: "Determines how many seconds of video to save when capturing.")
				}

				LabeledContent {
					Toggle("", isOn: $alwaysRecordEnabled)
						.labelsHidden()
						.toggleStyle(.switch)
				} label: {
					HelpLabel("Always record", help: "Keeps recording in the background whenever Rewind is open, so a replay is always ready to save.")
				}
			}
			.disabled(settingsLocked)

			Section("Video") {
				LabeledContent("Resolution") {
					resolutionControl
						.frame(width: 200, alignment: .trailing)
				}

				Picker(selection: $quality) {
					ForEach(QualityPreset.presets) { preset in
						Text(defaultTaggedLabel(preset.label, isDefault: preset.isDefault)).tag(preset)
					}
				} label: {
					HelpLabel("Quality", help: "Higher quality increases file size but produces clearer video.")
				}
				.pickerStyle(.menu)

				Picker(selection: $frameRate) {
					ForEach(CaptureFrameRate.options) { option in
						Text(defaultTaggedLabel(option.label, isDefault: option.isDefault)).tag(option)
					}
				} label: {
					HelpLabel("Frame rate", help: "Higher frame rates produce smoother video but use more system resources.")
				}
				.pickerStyle(.menu)

				Picker(selection: $videoCodec) {
					ForEach(CaptureVideoCodec.options) { option in
						Text(defaultTaggedLabel(option.label, isDefault: option.isDefault)).tag(option)
					}
				} label: {
					HelpLabel(
						"Video codec",
						help: "H.264 works on more devices. H.265 gives you better quality at the same file size. Some devices and apps can't play H.265 clips."
					)
				}
				.pickerStyle(.menu)
			}
			.disabled(settingsLocked)

			Section("Audio") {
				LabeledContent {
					Toggle("", isOn: $recordDesktopAudioEnabled)
						.labelsHidden()
						.toggleStyle(.switch)
				} label: {
					HelpLabel("Record desktop audio", help: "Captures system/app audio playing on your Mac.")
				}

				if recordDesktopAudioEnabled {
					audioVolumeRow(
						title: "Desktop volume",
						help: "How loud desktop audio is in saved clips. Above 100% boosts it.",
						value: $desktopAudioVolume)
				}

				LabeledContent {
					Toggle("", isOn: $recordMicrophoneEnabled)
						.labelsHidden()
						.toggleStyle(.switch)
						.disabled(!AppState.supportsMicrophoneCapture)
				} label: {
					HelpLabel(
						"Record Microphone",
						help: AppState.supportsMicrophoneCapture
							? "Captures microphone audio. Requires microphone permissions."
							: "Captures microphone audio. Requires macOS 15 or later."
					)
				}

				if AppState.supportsMicrophoneCapture {
					Picker(selection: $microphoneDeviceID) {
						Text("System Default").tag(String?.none)
						ForEach(appState.availableMicrophones) { device in
							Text(device.name).tag(Optional(device.id))
						}
					} label: {
						HelpLabel("Microphone", help: "Which microphone to capture. System Default follows your Mac's input device.")
					}
					.pickerStyle(.menu)
					.disabled(!recordMicrophoneEnabled)

					if recordMicrophoneEnabled {
						audioVolumeRow(
							title: "Microphone volume",
							help: "How loud your microphone is in saved clips. Above 100% boosts it.",
							value: $microphoneVolume)
					}
				}
			}
			.disabled(settingsLocked)

			Section("Output") {
				LabeledContent("Save location") {
					HStack(spacing: 8) {
						Text(outputDirectoryPath ?? "Movies/Rewind")
							.lineLimit(1)
							.truncationMode(.middle)
							.foregroundStyle(.secondary)
							.frame(maxWidth: 160, alignment: .trailing)

						Button("Change...") {
							let panel = NSOpenPanel()
							panel.canChooseFiles = false
							panel.canChooseDirectories = true
							panel.canCreateDirectories = true
							if panel.runModal() == .OK, let url = panel.url {
								outputDirectoryPath = url.path
							}
						}
						.controlSize(.small)
					}
				}

				Picker(selection: $container) {
					ForEach(CaptureContainer.options) { option in
						Text(defaultTaggedLabel(option.label, isDefault: option.isDefault)).tag(option)
					}
				} label: {
					HelpLabel("Container", help: "Video file format for saved clips (.mp4 or .mov).")
				}
				.pickerStyle(.menu)
			}
			.disabled(settingsLocked)
		}
		.formStyle(.grouped)
	}

	private func audioVolumeRow(title: String, help: String, value: Binding<Double>) -> some View {
		LabeledContent {
			HStack(spacing: 8) {
				// step draws one tick per stop, which reads as a dotted line under the track
				Slider(value: value, in: AppSettings.audioGainRange)
					.frame(width: 150)
				Text("\(Int((value.wrappedValue * 100).rounded()))%")
					.monospacedDigit()
					.foregroundStyle(.secondary)
					.frame(width: 44, alignment: .trailing)
			}
		} label: {
			HelpLabel(title, help: help)
		}
	}

	@ViewBuilder
	private var resolutionControl: some View {
		if appState.availableResolutions.isEmpty {
			if appState.isLoadingResolutions {
				ProgressView()
					.controlSize(.small)
			} else {
				HStack(spacing: 8) {
					Text(appState.resolutionLoadingMessage ?? "Resolution unavailable")
						.foregroundStyle(.secondary)
					Button("Reload") {
						appState.refreshResolutions()
					}
					.buttonStyle(.link)
				}
			}
		} else {
			Picker("Resolution", selection: $appState.selectedResolution) {
				ForEach(appState.availableResolutions) { resolution in
					Text(defaultTaggedLabel(resolution.label, isDefault: resolution.isNative))
							.tag(Optional(resolution))
				}
			}
			.labelsHidden()
			.pickerStyle(.menu)
		}
	}
}

private struct HotkeysSettingsPane: View {
	let settingsLocked: Bool
	@Default(.hotkey) private var hotkey
	@Default(.startRecordingHotkey) private var startRecordingHotkey

	var body: some View {
		Form {
			Section {
				HotkeyRecorderRow(title: "Start/Stop recording", hotkey: $startRecordingHotkey)
				HotkeyRecorderRow(title: "Save last clip", hotkey: $hotkey)
			} header: {
				Text("Shortcuts")
			} footer: {
				Text("Press Escape to cancel recording.")
			}
			.disabled(settingsLocked)
		}
		.formStyle(.grouped)
	}
}

private struct FeedbackSection: View {
	let title: String
	let toggleLabel: String
	@Default private var enabled: Bool
	@Default private var sound: FeedbackSound
	@Default private var volume: Double
	let settingsLocked: Bool
	let onPlay: () -> Void

	init(title: String, toggleLabel: String, cue: SoundFeedbackController.Cue, settingsLocked: Bool, onPlay: @escaping () -> Void) {
		self.title = title
		self.toggleLabel = toggleLabel
		_enabled = Default(cue.enabledKey)
		_sound = Default(cue.soundKey)
		_volume = Default(cue.volumeKey)
		self.settingsLocked = settingsLocked
		self.onPlay = onPlay
	}

	private var feedbackVolumeRange: ClosedRange<Int> {
		Int(AppSettings.feedbackVolumeRange.lowerBound) ... Int(AppSettings.feedbackVolumeRange.upperBound)
	}

	private var volumeBinding: Binding<Int> {
		Binding(
			get: { Int(volume.rounded()) },
			set: { newValue in
				let clamped = min(max(newValue, feedbackVolumeRange.lowerBound), feedbackVolumeRange.upperBound)
				volume = Double(clamped)
			}
		)
	}

	var body: some View {
		Section(title) {
			Toggle(toggleLabel, isOn: $enabled)

			Picker("Feedback sound", selection: $sound) {
				ForEach(FeedbackSound.options) { soundOption in
					Text(soundOption.label).tag(soundOption)
				}
			}
			.pickerStyle(.menu)
			.disabled(!enabled)

			LabeledContent("Feedback volume") {
				HStack(spacing: 6) {
					TextField("", value: volumeBinding, format: .number.grouping(.never))
						.textFieldStyle(.roundedBorder)
						.multilineTextAlignment(.trailing)
						.frame(width: 64)
						.help("Range: \(feedbackVolumeRange.lowerBound)-\(feedbackVolumeRange.upperBound)")
						.disabled(!enabled)

					Text("%")
						.foregroundStyle(.secondary)

					Button {
						onPlay()
					} label: {
						Image(systemName: "play.circle")
					}
					.buttonStyle(.plain)
					.padding(.leading, 4)
					.disabled(!enabled)
				}
			}
		}
		.disabled(settingsLocked)
	}
}

private struct FeedbackSettingsPane: View {
	@ObservedObject var appState: AppState
	let settingsLocked: Bool

	var body: some View {
		Form {
			section("Save Feedback", toggle: "Enable save feedback", cue: .saved)
			section("Recording Start Feedback", toggle: "Enable start feedback", cue: .recordingStart)
			section("Recording End Feedback", toggle: "Enable end feedback", cue: .recordingEnd)
			section("Error Feedback", toggle: "Enable error feedback", cue: .error)
		}
		.formStyle(.grouped)
	}

	private func section(_ title: String, toggle: String, cue: SoundFeedbackController.Cue) -> FeedbackSection {
		FeedbackSection(
			title: title,
			toggleLabel: toggle,
			cue: cue,
			settingsLocked: settingsLocked,
			onPlay: { appState.playFeedback(cue) }
		)
	}
}

private struct WindowAccessor: NSViewRepresentable {
	let onResolve: (NSWindow) -> Void

	func makeNSView(context _: Context) -> NSView {
		let view = NSView()
		DispatchQueue.main.async {
			if let window = view.window {
				onResolve(window)
			}
		}
		return view
	}

	func updateNSView(_ nsView: NSView, context _: Context) {
		DispatchQueue.main.async {
			if let window = nsView.window {
				onResolve(window)
			}
		}
	}
}

private struct IntegrationsSettingsPane: View {
	let settingsLocked: Bool
	@Default(.enabledUploadProviderIDs) private var enabledUploadProviderIDs
	@State private var snippKeySaved = false
	@State private var showingSnippSetup = false
	@Default(.discordRPCEnabled) var discordRPCEnabled
	@Default(.shareGamePresenceEnabled) var shareGamePresenceEnabled
	@Default(.shareRobloxExperienceEnabled) var shareRobloxExperienceEnabled

	var body: some View {
		Form {
			Section("Connections") {
				Toggle(isOn: $discordRPCEnabled) {
					HelpLabel("Enable Discord RPC", help: "Shows your recording status on your Discord profile.")
				}
				Toggle(isOn: $shareGamePresenceEnabled) {
					HelpLabel("Show when you're playing Roblox", help: "Adds Roblox to your Discord status while it's running. Turn this off to show only that you're recording.")
				}
				.disabled(!discordRPCEnabled)
				Toggle(isOn: $shareRobloxExperienceEnabled) {
					HelpLabel("Show your Roblox experience", help: "Shows exactly which Roblox experience you're in, with a button friends can use to join you. Turn this off to show just \"Roblox\".")
				}
				.disabled(!discordRPCEnabled || !shareGamePresenceEnabled)
			}
			.disabled(settingsLocked)

			Section {
				ForEach(ClipUploadProvider.providers) { provider in
					Toggle(isOn: uploadProviderBinding(for: provider)) {
						HelpLabel(provider.displayName, help: provider.summary)
					}
				}

				if snippKeySaved || enabledUploadProviderIDs.contains(ClipUploadProvider.snipp.id) {
					LabeledContent("Snipp API key") {
						HStack(spacing: 8) {
							Text(snippKeySaved ? "Saved in Keychain" : "Key required")
								.foregroundStyle(.secondary)
							Button(snippKeySaved ? "Manage..." : "Set Up...") { showingSnippSetup = true }
								.controlSize(.small)
						}
					}
				}
			} header: {
				Text("Upload Providers")
			} footer: {
				Text("Enabling a provider adds it to the upload options. Clips are never uploaded automatically. The provider’s terms and privacy policy apply.")
			}
			.disabled(settingsLocked)
		}
		.formStyle(.grouped)
		.task { snippKeySaved = await SnippAPIKey.isSaved() }
		.sheet(isPresented: $showingSnippSetup) {
			SnippSetupSheet(keySaved: snippKeySaved) { saved in
				guard saved != snippKeySaved else { return }
				snippKeySaved = saved
				setUploadProvider(.snipp, enabled: saved)
			}
		}
	}

	private func uploadProviderBinding(for provider: ClipUploadProvider) -> Binding<Bool> {
		Binding(
			get: { enabledUploadProviderIDs.contains(provider.id) },
			set: { enabled in
				if provider == .snipp, enabled, !snippKeySaved {
					showingSnippSetup = true
				} else {
					setUploadProvider(provider, enabled: enabled)
				}
			}
		)
	}

	private func setUploadProvider(_ provider: ClipUploadProvider, enabled: Bool) {
		enabledUploadProviderIDs.removeAll { $0 == provider.id }
		if enabled { enabledUploadProviderIDs.append(provider.id) }
	}
}

private struct AboutSettingsPane: View {
	private var appVersion: String {
		let shortVersion = normalizedVersion(
			Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
		) ?? normalizedVersion(ProcessInfo.processInfo.environment["REWIND_VERSION"])

		let buildVersion = normalizedVersion(
			Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
		)

		if let shortVersion {
			if let buildVersion, buildVersion != shortVersion {
				return "\(shortVersion) (\(buildVersion))"
			}
			return shortVersion
		}

		if let buildVersion {
			return buildVersion
		}

		return "Dev"
	}

	private func normalizedVersion(_ value: String?) -> String? {
		guard let value else { return nil }
		let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
		return trimmed.isEmpty ? nil : trimmed
	}

	var body: some View {
		Form {
			Section("Rewind") {
				LabeledContent("Version") {
					Text(appVersion)
				}
			}
		}
		.formStyle(.grouped)
	}
}

private func defaultTaggedLabel(_ label: String, isDefault: Bool) -> String {
	isDefault ? "\(label) (Default)" : label
}

private struct HelpLabel: View {
	let title: String
	let help: String
	@State private var isHovering = false
	@State private var hoverTask: Task<Void, Never>?

	init(_ title: String, help: String) {
		self.title = title
		self.help = help
	}

	var body: some View {
		HStack(spacing: 4) {
			Text(title)
			Image(systemName: "questionmark.circle")
				.foregroundStyle(isHovering ? .primary : .secondary)
				.onHover { hovering in
					hoverTask?.cancel()
					if hovering {
						hoverTask = Task {
							try? await Task.sleep(nanoseconds: 500_000_000)
							if !Task.isCancelled {
								isHovering = true
							}
						}
					} else {
						isHovering = false
					}
				}
				.popover(isPresented: $isHovering, arrowEdge: .top) {
					Text(help)
						.lineLimit(nil)
						.frame(width: 220, alignment: .leading)
						.padding(10)
				}
		}
	}
}

private struct PermissionCallout: View {
	@ObservedObject var appState: AppState

	var body: some View {
		HStack(spacing: 12) {
			Image(systemName: "lock.fill")
				.font(.title3)
				.foregroundStyle(.secondary)

			VStack(alignment: .leading, spacing: 2) {
				Text("Screen recording permission required")
					.font(.callout.weight(.medium))
				Text("Grant access to change capture settings.")
					.font(.caption)
					.foregroundStyle(.secondary)
			}

			Spacer(minLength: 8)

			Button("Open System Settings") {
				appState.requestScreenRecordingAccess()
			}
			.buttonStyle(.borderedProminent)
			.controlSize(.small)
		}
		.padding(12)
		.background(
			RoundedRectangle(cornerRadius: 12, style: .continuous)
				.fill(.ultraThinMaterial)
		)
		.overlay(
			RoundedRectangle(cornerRadius: 12, style: .continuous)
				.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
		)
		.padding(.horizontal)
		.padding(.top, 8)
	}
}

private struct HotkeyRecorderRow: View {
	let title: String
	@Binding var hotkey: Hotkey
	@State private var isRecording = false
	@State private var monitor: Any?

	var body: some View {
		LabeledContent(title) {
			HStack(spacing: 10) {
				Text(isRecording ? "Press keys..." : hotkey.displayString)
					.foregroundStyle(.secondary)
					.monospaced()

				Button(isRecording ? "Cancel" : "Record") {
					if isRecording {
						stopRecording()
					} else {
						startRecording()
					}
				}
				.controlSize(.small)
			}
		}
		.onDisappear {
			stopRecording()
		}
	}

	private func startRecording() {
		isRecording = true
		if monitor != nil { return }

		monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
			guard isRecording else { return event }

			if event.keyCode == UInt16(kVK_Escape) {
				stopRecording()
				return nil
			}

			let relevantFlags = event.modifierFlags.intersection([.command, .shift, .option, .control])

			hotkey = Hotkey(keyCode: UInt32(event.keyCode), modifiers: relevantFlags.carbonModifiers)
			stopRecording()
			return nil
		}
	}

	private func stopRecording() {
		isRecording = false
		if let monitor {
			NSEvent.removeMonitor(monitor)
			self.monitor = nil
		}
	}
}
