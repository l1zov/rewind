import AppKit
import SwiftUI
import TourKit

@MainActor
final class OnboardingWindowController: NSObject {
	private let shownKey = "ui.onboarding.shown.v2"
	private let lastSeenVersionKey = "ui.whatsnew.lastSeenVersion"
	private let userDefaults: UserDefaults
	private let changelog: [ChangelogRelease]
	private let currentVersion: String?
	private let tourController = TourKitWindowController()
	private var onDismiss: (() -> Void)?
	private var isTourPresented = false
	private var presentedWelcome = false
	private var windowCloseObserver: NSObjectProtocol?

	var shouldShowWelcome: Bool {
		userDefaults.bool(forKey: shownKey) == false
	}

	var pendingReleases: [ChangelogRelease] {
		guard let currentVersion else { return [] }
		return Changelog.releasesToShow(
			in: changelog,
			currentVersion: currentVersion,
			lastSeenVersion: userDefaults.string(forKey: lastSeenVersionKey)
		)
	}

	var shouldShow: Bool {
		shouldShowWelcome || !pendingReleases.isEmpty
	}

	init(
		userDefaults: UserDefaults = .standard,
		changelog: [ChangelogRelease] = OnboardingWindowController.bundledChangelog,
		currentVersion: String? = OnboardingWindowController.runningVersion
	) {
		self.userDefaults = userDefaults
		self.changelog = changelog
		self.currentVersion = currentVersion
		super.init()
	}

	/// - Returns: whether the tour was presented
	@discardableResult
	func showIfNeeded(onDismiss: (() -> Void)? = nil) -> Bool {
		guard shouldShow else {
			// an update without notes still counts as seen, so the next update
			// doesn't fall back to "current version only" and skip anything
			markCurrentVersionSeen()
			return false
		}
		show(onDismiss: onDismiss)
		return true
	}

	func show(onDismiss: (() -> Void)? = nil) {
		self.onDismiss = onDismiss
		ensureTourImagesLoaded()

		NSApplication.shared.setActivationPolicy(.regular)
		isTourPresented = true
		presentedWelcome = shouldShowWelcome

		let changelogPages = Self.changelogPages(for: pendingReleases)
		let pages = (presentedWelcome ? Self.tourPages : []) + changelogPages
		// tourkit only lets the final button be customised. on a fresh install it has to
		// stay "Get Started" (the corner checkmark doesn't complete the welcome), so the
		// discord page there relies on the link in its description
		let finishJoinsDiscord = !presentedWelcome && !changelogPages.isEmpty
		let window = tourController.present(
			pages: pages.isEmpty ? Self.tourPages : pages,
			continueButtonTitle: "Continue",
			finishButtonTitle: finishJoinsDiscord ? "Join Discord" : "Get Started",
			onFinish: { [weak self] in
				if finishJoinsDiscord {
					NSWorkspace.shared.open(Self.discordURL)
				}
				self?.handleTourDismissed(completed: true)
			},
			onClose: { [weak self] in
				self?.handleTourDismissed(completed: false)
			}
		)
		window.center()
		window.makeKeyAndOrderFront(nil)
		window.orderFrontRegardless()
		NSApplication.shared.activate(ignoringOtherApps: true)

		if let windowCloseObserver {
			NotificationCenter.default.removeObserver(windowCloseObserver)
		}
		windowCloseObserver = NotificationCenter.default.addObserver(
			forName: NSWindow.willCloseNotification,
			object: window,
			queue: .main
		) { [weak self] _ in
			Task { @MainActor in
				self?.handleTourDismissed(completed: false)
			}
		}
	}

	private func handleTourDismissed(completed: Bool) {
		guard isTourPresented else { return }
		isTourPresented = false

		if let windowCloseObserver {
			NotificationCenter.default.removeObserver(windowCloseObserver)
			self.windowCloseObserver = nil
		}

		if completed, presentedWelcome {
			userDefaults.set(true, forKey: shownKey)
		}
		markCurrentVersionSeen()

		let hasVisibleTitledWindows = NSApplication.shared.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
		if !hasVisibleTitledWindows {
			NSApplication.shared.setActivationPolicy(.accessory)
		}

		let callback = onDismiss
		onDismiss = nil
		callback?()
	}

	private func markCurrentVersionSeen() {
		guard let currentVersion else { return }
		userDefaults.set(currentVersion, forKey: lastSeenVersionKey)
	}

	private func ensureTourImagesLoaded() {
		let names = ["tour-welcome", "tour-menubar", "tour-highlights", "tour-settings"]
		let rootURL = URL(fileURLWithPath: #filePath)
			.deletingLastPathComponent()
			.deletingLastPathComponent()
			.deletingLastPathComponent()
			.deletingLastPathComponent()
		let devTourURL = rootURL.appendingPathComponent("Resources/Tour")

		for name in names {
			guard NSImage(named: NSImage.Name(name)) == nil else { continue }
			var imageURL = Bundle.main.url(forResource: name, withExtension: "png")
			if imageURL == nil {
				let candidate = devTourURL.appendingPathComponent("\(name).png")
				if FileManager.default.fileExists(atPath: candidate.path) {
					imageURL = candidate
				}
			}
			if let imageURL, let image = NSImage(contentsOf: imageURL) {
				image.setName(NSImage.Name(name))
			}
		}
	}

	static var tourBundle: Bundle {
		resourceBundle(folder: "Tour", probe: "tour-welcome", withExtension: "png")
	}

	static var whatsNewBundle: Bundle {
		resourceBundle(folder: "WhatsNew", probe: "changelog", withExtension: "json")
	}

	/// The packaged app has every resource flattened into Contents/Resources; `swift run`
	/// builds have no bundle, so they read straight from the repo's Resources folder.
	private static func resourceBundle(folder: String, probe: String, withExtension ext: String) -> Bundle {
		if Bundle.main.url(forResource: probe, withExtension: ext) != nil {
			return .main
		}
		let rootURL = URL(fileURLWithPath: #filePath)
			.deletingLastPathComponent()
			.deletingLastPathComponent()
			.deletingLastPathComponent()
			.deletingLastPathComponent()
		let devURL = rootURL.appendingPathComponent("Resources/\(folder)")
		if let bundle = Bundle(url: devURL), bundle.url(forResource: probe, withExtension: ext) != nil {
			return bundle
		}
		return .main
	}

	static let bundledChangelog: [ChangelogRelease] = {
		guard let url = whatsNewBundle.url(forResource: "changelog", withExtension: "json"),
		      let data = try? Data(contentsOf: url)
		else { return [] }
		return Changelog.decode(data)
	}()

	static var runningVersion: String? {
		if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
			return version
		}
		// swift run builds have no Info.plist; preview the newest notes instead
		return bundledChangelog
			.compactMap { release in AppVersion(release.version).map { (release.version, $0) } }
			.max { $0.1 < $1.1 }?.0
	}

	static let discordURL = URL(string: "https://discord.gg/4Dc9AgGC4e")!

	static func whatsNewImageExists(_ name: String) -> Bool {
		["jpg", "png"].contains { whatsNewBundle.url(forResource: name, withExtension: $0) != nil }
	}

	static func changelogPages(for releases: [ChangelogRelease]) -> [TourPage] {
		let entryPages = releases.flatMap { release in
			release.entries.map { entry in
				let hasImage = whatsNewImageExists(entry.image)
				if !hasImage {
					AppLog.error(.app, "Changelog image missing:", entry.image)
				}
				return TourPage(
					imageName: hasImage ? entry.image : "tour-welcome",
					imageBundle: hasImage ? whatsNewBundle : tourBundle,
					title: LocalizedStringKey(entry.title),
					description: LocalizedStringKey(entry.description)
				)
			}
		}
		guard !entryPages.isEmpty else { return [] }
		return entryPages + [discordPage]
	}

	// built as plain strings first: LocalizedStringKey("…\(url)…") turns the url into a %@
	// format argument before markdown is parsed, so the link would open "%@" (error -50)
	static let updateDiscordMarkdown = "Join our [Discord server](\(discordURL.absoluteString)) to find out more!"

	static var discordPage: TourPage {
		TourPage(
			imageName: "whatsnew-discord",
			imageBundle: whatsNewBundle,
			title: "There's More!",
			description: LocalizedStringKey(updateDiscordMarkdown)
		)
	}

	static var tourPages: [TourPage] {
		let bundle = tourBundle
		return [
			TourPage(
				imageName: "tour-welcome",
				imageBundle: bundle,
				title: "Welcome to Rewind",
				description: "Capture your best moments in the background and save instant replays anytime with zero performance impact."
			),
			TourPage(
				imageName: "tour-menubar",
				imageBundle: bundle,
				title: "Always in Your Menu Bar",
				description: "Rewind sits quietly in your menu bar. Click the icon to start recording, save clips, and access quick controls."
			),
			TourPage(
				imageName: "tour-highlights",
				imageBundle: bundle,
				title: "Review & Trim Your Clips",
				description: "Browse highlights, organize favorites, and trim clips right inside the Home window before sharing."
			),
			TourPage(
				imageName: "tour-settings",
				imageBundle: bundle,
				title: "Tailored to Your Setup",
				description: "Fine-tune clip duration, frame rate, synchronized mic and desktop audio, and hotkeys in Settings."
			),
		]
	}
}
