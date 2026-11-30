@MainActor
final class AppCompositionRoot {
	static let shared = AppCompositionRoot()

	let appState: AppState
	let lifecycleController: AppLifecycleController
	let updaterController: UpdaterController

	private init() {
		LegacySettingsMigration.migrateIfNeeded()
		let hotkeyManager = GlobalHotkeyManager.shared
		let clipLibrary = ClipLibrary(
			store: SQLiteClipStore(), projectsFolder: ProjectStorage.defaultFolder,
			outputFolder: ClipStorageLocation.current, thumbnailCache: .shared)
		let appState = AppState(
			captureManager: CaptureManager(liveSegmentsFolder: LiveSegmentCleanup.defaultFolder),
			clipLibrary: clipLibrary, hotkeyManager: hotkeyManager)
		let updaterController = UpdaterController()

		self.appState = appState
		self.updaterController = updaterController
		lifecycleController = AppLifecycleController(
			appState: appState,
			hotkeyManager: hotkeyManager
		)
	}
}
