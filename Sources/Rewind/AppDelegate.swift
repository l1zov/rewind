import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
	static var skipsQuitConfirmation = false

	private let compositionRoot = AppCompositionRoot.shared

	func applicationDidFinishLaunching(_: Notification) {
		// Segments left behind by a previous quit or crash (can be GBs).
		LiveSegmentCleanup.removeAll()
		ProjectStorage.removeIncomplete()
		compositionRoot.lifecycleController.start()
	}

	func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
		// apple-event quits come from logout/shutdown or other apps, which shouldn't be blocked by a modal
		if Self.skipsQuitConfirmation || NSAppleEventManager.shared().currentAppleEvent != nil {
			return .terminateNow
		}
		return confirmQuit() ? .terminateNow : .terminateCancel
	}

	private func confirmQuit() -> Bool {
		let alert = NSAlert()
		alert.alertStyle = .warning
		alert.icon = NSImage(named: NSImage.cautionName)
		alert.messageText = "Quit Rewind?"
		alert.informativeText = compositionRoot.appState.isCapturing
			? "Recording will stop and your unsaved replay buffer will be lost."
			: "Rewind won't record or respond to hotkeys until you open it again."
		alert.addButton(withTitle: "Quit")
		alert.addButton(withTitle: "Cancel")
		NSApp.activate(ignoringOtherApps: true)
		return alert.runModal() == .alertFirstButtonReturn
	}

	func applicationWillTerminate(_: Notification) {
		compositionRoot.lifecycleController.stop()
		LiveSegmentCleanup.removeAll()
	}
}
