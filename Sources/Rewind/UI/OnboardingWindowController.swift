import AppKit
import SwiftUI
import TourKit

@MainActor
final class OnboardingWindowController: NSObject {
	private let shownKey = "ui.onboarding.shown.v3"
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

		let pages = presentedWelcome
			? Self.tourPages + Self.changelogEntryPages(for: pendingReleases) + [Self.welcomeDiscordPage]
			: Self.changelogPages(for: pendingReleases)
		// tourkit only lets the final button be customised. on a fresh install it has to
		// stay "Get Started" (the corner checkmark doesn't complete the welcome), so the
		// discord page there relies on the link in its description
		let finishJoinsDiscord = !presentedWelcome && !pages.isEmpty
		let window = tourController.present(
			pages: pages.isEmpty ? Self.tourPages + [Self.welcomeDiscordPage] : pages,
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
		let names = Self.tourPages.map(\.imageName)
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
		let entryPages = changelogEntryPages(for: releases)
		return entryPages.isEmpty ? [] : entryPages + [discordPage]
	}

	static func changelogEntryPages(for releases: [ChangelogRelease]) -> [TourPage] {
		releases.flatMap { release in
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
	}

	// built as plain strings first: LocalizedStringKey("…\(url)…") turns the url into a %@
	// format argument before markdown is parsed, so the link would open "%@" (error -50)
	static let updateDiscordMarkdown = "Join our [Discord server](\(discordURL.absoluteString)) to find out more!"
	static let welcomeDiscordMarkdown = "Share your clips, get help and suggest features in our [Discord server](\(discordURL.absoluteString))."

	static var discordPage: TourPage {
		TourPage(
			imageName: "whatsnew-discord",
			imageBundle: whatsNewBundle,
			title: "There's More!",
			description: LocalizedStringKey(updateDiscordMarkdown)
		)
	}

	static var welcomeDiscordPage: TourPage {
		TourPage(
			imageName: "whatsnew-discord",
			imageBundle: whatsNewBundle,
			title: "Join the Community",
			description: LocalizedStringKey(welcomeDiscordMarkdown)
		)
	}

	static var tourPages: [TourPage] {
		let bundle = tourBundle
		let pages: [(image: String, title: LocalizedStringKey, description: LocalizedStringKey)] = [
			(
				"tour-welcome", "Welcome to Rewind",
				"Capture your best moments in the background and save instant replays anytime with zero performance impact."
			),
			(
				"tour-replays", "How Replays Work",
				"While recording, Rewind keeps the last few minutes of your screen in a rolling buffer. Press **⌘⇧S** to save the last 30 seconds as a clip. **⌘⇧R** starts or stops recording, and **Always record** keeps the buffer running whenever Rewind is open."
			),
			(
				"tour-menubar", "Always in Your Menu Bar",
				"Rewind sits quietly in your menu bar. Click the icon to start recording, save clips, and access quick controls."
			),
			(
				"tour-permissions", "Screen & Microphone Access",
				"Rewind needs **Screen Recording** permission before it can capture anything, and macOS asks for it the first time you record. Microphone access is only requested when you turn on mic recording."
			),
			(
				"tour-resolution", "Pick a Resolution",
				"**Native** records at your display's full pixel size for the sharpest clips. **1440p**, **1080p** and **720p** scale the video down for smaller files and lighter encoding. 1080p is plenty for Discord and most sharing."
			),
			(
				"tour-quality", "Quality Presets",
				"Quality sets how much data each frame gets. **Medium** balances clarity and file size. **High** to **Maximum** keep fine detail in fast motion like games, with larger files. Presets scale with your resolution and frame rate."
			),
			(
				"tour-framerate", "Frame Rate",
				"**60 FPS** is smooth and suits most games. **30 FPS** makes smaller files for slower content like tutorials. **120 FPS** is for fast games on high refresh displays, and uses the most space and power."
			),
			(
				"tour-audio", "Desktop & Mic Audio",
				"Record what your Mac plays, your microphone, or both. Each has its own volume, from muted up to a **200%** boost, and saved clips mix them into one track so they play everywhere."
			),
			(
				"tour-highlights", "Review & Trim Your Clips",
				"Browse highlights, organize favorites, and trim clips right inside the Home window before sharing."
			),
			(
				"tour-storage", "Storage & Sharing",
				"Clips save to **Movies/Rewind** as MP4, which plays everywhere. Rewind warns you when your disk drops below 5 GB free. Turn on an upload host in Settings to share any clip as a link."
			),
			(
				"tour-settings", "Tailored to Your Setup",
				"Everything here can be changed in Settings. Hover the **?** next to any option to see what it does."
			),
		]
		return pages.map { TourPage(imageName: $0.image, imageBundle: bundle, title: $0.title, description: $0.description) }
	}
}
