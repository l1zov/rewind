import SwiftUI

@main
struct RewindApp: App {
	@NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
	@ObservedObject private var appState: AppState
	@ObservedObject private var updaterController: UpdaterController

	init() {
		_appState = ObservedObject(initialValue: AppCompositionRoot.shared.appState)
		_updaterController = ObservedObject(initialValue: AppCompositionRoot.shared.updaterController)
		AppLog.startFileLogging()
		AppLog.installFallbackCrashHandlers()
	}

	var body: some Scene {
		MenuBarExtra("Rewind", systemImage: "backward.end.fill") {
			MenuBarView(appState: appState)
		}

		Settings {
			SettingsView(appState: appState, updaterController: updaterController)
		}
		.defaultSize(width: 520, height: 440)

		Window("Home", id: "home") {
			HomeView(appState: appState)
		}
		.defaultSize(width: 1100, height: 700)

		WindowGroup("Clip", id: "clip", for: UUID.self) { $clipID in
			if let clipID {
				ClipWindow(appState: appState, clipID: clipID)
			}
		}
		.defaultSize(width: 960, height: 600)

		Window("Settings", id: "settings-fallback") {
			SettingsView(appState: appState, updaterController: updaterController)
		}
		.defaultSize(width: 520, height: 440)
	}
}
