import AppKit
import Defaults
import SwiftUI

struct MenuBarView: View {
	@ObservedObject var appState: AppState
	@Default(.replayDuration) private var replayDuration
	@Default(.quality) private var quality
	@Default(.recordMicrophoneEnabled) private var recordMicrophoneEnabled
	@Default(.microphoneDeviceID) private var microphoneDeviceID
	@Default(.alwaysRecordEnabled) private var alwaysRecordEnabled
	@Default(.hotkey) private var hotkey
	@Default(.startRecordingHotkey) private var startRecordingHotkey

	var body: some View {
		Button(recordingButtonTitle) {
			appState.toggleCapture()
		}
		.disabled(recordingButtonDisabled)
		.applyHotkey(startRecordingHotkey)

		Button("Save Last \(Int(replayDuration).formattedDuration)") {
			appState.saveReplay()
		}
		.disabled(!appState.isCapturing)
		.applyHotkey(hotkey)

		Divider()

		Button("Open Last Clip") {
			appState.clipToOpen = appState.lastClip ?? appState.clipLibrary.clips.first
			NSApp.activate(ignoringOtherApps: true)
			openWindow(id: "home")
		}
		.disabled(appState.lastClip == nil && appState.clipLibrary.clips.isEmpty)

		Button("Open Home") {
			NSApp.activate(ignoringOtherApps: true)
			openWindow(id: "home")
		}

		Divider()

		Menu("Replay Duration") {
			ForEach(replayDurationOptions, id: \.self) { duration in
				Toggle(
					duration.formattedDuration,
					isOn: Binding(
						get: {
							Int(replayDuration) == duration
						},
						set: { isEnabled in
							if isEnabled {
								replayDuration = TimeInterval(duration)
							}
						}
					)
				)
				.toggleStyle(.checkbox)
				.help("Set replay duration to \(duration) seconds")
			}
		}

		Menu("Resolution") {
			resolutionMenuContent
		}
		.disabled(!appState.permissionState.screenRecording)

		Menu("Quality") {
			ForEach(QualityPreset.presets) { preset in
				Toggle(
					preset.label,
					isOn: Binding(
						get: {
							quality.id == preset.id
						},
						set: { isEnabled in
							if isEnabled {
								quality = preset
							}
						}
					)
				)
				.toggleStyle(.checkbox)
			}
		}
		.disabled(!appState.permissionState.screenRecording)

		Menu("Microphone") {
			microphoneMenuContent
		}
		.disabled(!AppState.supportsMicrophoneCapture)

		Button("Show in Finder") {
			showLastClipInFinder()
		}
		.disabled(appState.lastClip == nil && appState.clipLibrary.clips.isEmpty)

		if !appState.permissionState.screenRecording {
			Divider()
			Button("⚠ Screen Recording Required") {
				appState.requestScreenRecordingAccess()
			}
		}

		Divider()

		settingsMenuItem

		Button("Quit Rewind") {
			NSApp.terminate(nil)
		}
		.keyboardShortcut("q", modifiers: .command)
	}

	private var replayDurationOptions: [Int] {
		var durations = AppSettings.replayDurationQuickOptions
		let currentDuration = Int(replayDuration)
		if !durations.contains(currentDuration) {
			durations.append(currentDuration)
			durations.sort()
		}
		return durations
	}

	private var recordingButtonTitle: String {
		if alwaysRecordEnabled {
			return appState.isCapturing ? "Recording (Always)" : "Start Recording"
		}
		return appState.isCapturing ? "Stop Recording" : "Start Recording"
	}

	private var recordingButtonDisabled: Bool {
		alwaysRecordEnabled && appState.isCapturing
	}

	@ViewBuilder
	private var microphoneMenuContent: some View {
		Toggle(
			"None",
			isOn: Binding(
				get: { !recordMicrophoneEnabled },
				set: { isEnabled in
					if isEnabled {
						recordMicrophoneEnabled = false
					}
				}
			)
		)
		.toggleStyle(.checkbox)

		Divider()

		Toggle("System Default", isOn: microphoneSelection(nil))
			.toggleStyle(.checkbox)

		ForEach(appState.availableMicrophones) { device in
			Toggle(device.name, isOn: microphoneSelection(device.id))
				.toggleStyle(.checkbox)
		}
	}

	private func microphoneSelection(_ deviceID: String?) -> Binding<Bool> {
		Binding(
			get: {
				recordMicrophoneEnabled
					&& microphoneDeviceID == deviceID
			},
			set: { isEnabled in
				if isEnabled {
					microphoneDeviceID = deviceID
					recordMicrophoneEnabled = true
				}
			}
		)
	}

	@ViewBuilder
	private var resolutionMenuContent: some View {
		if appState.availableResolutions.isEmpty {
			if appState.isLoadingResolutions {
				Text("Loading…")
			} else {
				if let resolutionLoadingMessage = appState.resolutionLoadingMessage {
					Text(resolutionLoadingMessage)
				}
				Button("Refresh Resolutions") {
					appState.refreshResolutions()
				}
			}
		} else {
			ForEach(appState.availableResolutions) { resolution in
				Toggle(
					resolution.label,
					isOn: Binding(
						get: {
							appState.selectedResolution?.id == resolution.id
						},
						set: { isEnabled in
							if isEnabled {
								appState.selectedResolution = resolution
							}
						}
					)
				)
				.toggleStyle(.checkbox)
			}
			Divider()
			Button("Refresh Resolutions") {
				appState.refreshResolutions()
			}
		}
	}

	private func showLastClipInFinder() {
		guard let clip = appState.lastClip ?? appState.clipLibrary.clips.first else { return }
		if clip.kind == .project {
			Task { @MainActor in
				do {
					revealInFinder(try await appState.fileURL(for: clip))
				} catch {
					AppLog.error(.app, "Failed to render project for reveal:", error)
				}
			}
			return
		}
		revealInFinder(clip.url)
	}

	private func revealInFinder(_ url: URL) {
		let scriptSource = """
		tell application "Finder"
		    activate
		    reveal POSIX file "\(url.path)"
		end tell
		"""

		if let script = NSAppleScript(source: scriptSource) {
			var error: NSDictionary?
			script.executeAndReturnError(&error)
			if error == nil {
				return
			}
		}

		// fallback
		NSWorkspace.shared.activateFileViewerSelecting([url])
		if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
			finder.activate()
		}
	}

	@Environment(\.openWindow) private var openWindow

	@ViewBuilder
	private var settingsMenuItem: some View {
		if #available(macOS 14.0, *) {
			OpenSettingsMenuItem()
		} else {
			Button("Settings…") {
				NSApp.activate(ignoringOtherApps: true)
				openWindow(id: "settings-fallback")
			}
			.keyboardShortcut(",", modifiers: .command)
		}
	}
}

@available(macOS 14.0, *)
private struct OpenSettingsMenuItem: View {
	@Environment(\.openSettings) private var openSettings

	var body: some View {
		Button("Settings…") {
			NSApp.activate(ignoringOtherApps: true)
			DispatchQueue.main.async {
				openSettings()
			}
		}
		.keyboardShortcut(",", modifiers: .command)
	}
}

private extension View {
	@ViewBuilder
	func applyHotkey(_ hotkey: Hotkey) -> some View {
		if let keyEquivalent = hotkey.keyEquivalent {
			keyboardShortcut(keyEquivalent, modifiers: hotkey.eventModifiers)
		} else {
			self
		}
	}
}

private extension Hotkey {
	var keyEquivalent: KeyEquivalent? {
		guard let keyCharacter = menuKeyEquivalent.first else { return nil }
		return KeyEquivalent(keyCharacter)
	}

	var eventModifiers: EventModifiers {
		EventModifiers(modifierFlags)
	}
}

private extension EventModifiers {
	init(_ modifierFlags: NSEvent.ModifierFlags) {
		var eventModifiers: EventModifiers = []
		if modifierFlags.contains(.command) {
			eventModifiers.insert(.command)
		}
		if modifierFlags.contains(.shift) {
			eventModifiers.insert(.shift)
		}
		if modifierFlags.contains(.option) {
			eventModifiers.insert(.option)
		}
		if modifierFlags.contains(.control) {
			eventModifiers.insert(.control)
		}
		self = eventModifiers
	}
}
