@testable import Rewind
import XCTest

@MainActor
final class OnboardingWindowControllerTests: XCTestCase {
	func testShouldShowDefaultsToTrueWhenUnset() {
		let suiteName = "OnboardingWindowControllerTests.\(UUID().uuidString)"
		let userDefaults = UserDefaults(suiteName: suiteName)!
		defer { userDefaults.removePersistentDomain(forName: suiteName) }

		let controller = OnboardingWindowController(userDefaults: userDefaults, changelog: [], currentVersion: "1.0.0")
		XCTAssertTrue(controller.shouldShow)
	}

	func testShouldShowReturnsFalseWhenShownKeySet() {
		let suiteName = "OnboardingWindowControllerTests.\(UUID().uuidString)"
		let userDefaults = UserDefaults(suiteName: suiteName)!
		defer { userDefaults.removePersistentDomain(forName: suiteName) }

		userDefaults.set(true, forKey: "ui.onboarding.shown.v3")
		let controller = OnboardingWindowController(userDefaults: userDefaults, changelog: [], currentVersion: "1.0.0")
		XCTAssertFalse(controller.shouldShow)
	}

	func testTourPagesConfiguredCorrectly() {
		let pages = OnboardingWindowController.tourPages
		XCTAssertEqual(pages.map(\.imageName), [
			"tour-welcome", "tour-replays", "tour-menubar", "tour-permissions", "tour-resolution",
			"tour-quality", "tour-framerate", "tour-audio", "tour-highlights", "tour-storage", "tour-settings",
		])

		for page in pages {
			let resURL = page.imageBundle?.url(forResource: page.imageName, withExtension: "png")
			XCTAssertNotNil(resURL, "Could not find image for \(page.imageName) in imageBundle")
		}
	}

	func testShowPresentsWindow() {
		let suiteName = "OnboardingWindowControllerTests.\(UUID().uuidString)"
		let userDefaults = UserDefaults(suiteName: suiteName)!
		defer { userDefaults.removePersistentDomain(forName: suiteName) }

		let controller = OnboardingWindowController(userDefaults: userDefaults, changelog: [], currentVersion: "1.0.0")
		controller.show()
		let tourWindow = NSApp.windows.first { $0.className.contains("HostWindow") }
		XCTAssertNotNil(tourWindow)
		XCTAssertGreaterThan(tourWindow?.frame.width ?? 0, 500)
		XCTAssertGreaterThan(tourWindow?.frame.height ?? 0, 500)
		tourWindow?.close()
	}

	func testClosingWindowEarlyDoesNotMarkOnboardingAsCompleted() {
		let suiteName = "OnboardingWindowControllerTests.\(UUID().uuidString)"
		let userDefaults = UserDefaults(suiteName: suiteName)!
		defer { userDefaults.removePersistentDomain(forName: suiteName) }

		let controller = OnboardingWindowController(userDefaults: userDefaults, changelog: [], currentVersion: "1.0.0")
		controller.show()
		let tourWindow = NSApp.windows.first { $0.className.contains("HostWindow") }
		tourWindow?.close()

		XCTAssertTrue(controller.shouldShow)
	}

	private let changelog = [
		ChangelogRelease(version: "1.1.0", entries: [ChangelogEntry(title: "New", description: "Thing", image: "whatsnew-audio")]),
	]

	func testFreshInstallShowsWelcomeAndCurrentChangelog() {
		let suiteName = "OnboardingWindowControllerTests.\(UUID().uuidString)"
		let userDefaults = UserDefaults(suiteName: suiteName)!
		defer { userDefaults.removePersistentDomain(forName: suiteName) }

		let controller = OnboardingWindowController(userDefaults: userDefaults, changelog: changelog, currentVersion: "1.1.0")
		XCTAssertTrue(controller.shouldShowWelcome)
		XCTAssertEqual(controller.pendingReleases.map(\.version), ["1.1.0"])
	}

	func testUpdateShowsChangelogOnlyAndMarksItSeenOnDismiss() {
		let suiteName = "OnboardingWindowControllerTests.\(UUID().uuidString)"
		let userDefaults = UserDefaults(suiteName: suiteName)!
		defer { userDefaults.removePersistentDomain(forName: suiteName) }
		userDefaults.set(true, forKey: "ui.onboarding.shown.v3")
		userDefaults.set("1.0.0", forKey: "ui.whatsnew.lastSeenVersion")

		let controller = OnboardingWindowController(userDefaults: userDefaults, changelog: changelog, currentVersion: "1.1.0")
		XCTAssertFalse(controller.shouldShowWelcome)
		XCTAssertTrue(controller.shouldShow)

		XCTAssertTrue(controller.showIfNeeded())
		let tourWindow = NSApp.windows.first { $0.isVisible && $0.className.contains("HostWindow") }
		XCTAssertNotNil(tourWindow)
		tourWindow?.close()
		RunLoop.main.run(until: Date().addingTimeInterval(0.2))

		XCTAssertEqual(userDefaults.string(forKey: "ui.whatsnew.lastSeenVersion"), "1.1.0")
		XCTAssertFalse(controller.shouldShow)
	}

	func testUpdateWithoutNotesIsRecordedAsSeen() {
		let suiteName = "OnboardingWindowControllerTests.\(UUID().uuidString)"
		let userDefaults = UserDefaults(suiteName: suiteName)!
		defer { userDefaults.removePersistentDomain(forName: suiteName) }
		userDefaults.set(true, forKey: "ui.onboarding.shown.v3")

		let controller = OnboardingWindowController(userDefaults: userDefaults, changelog: changelog, currentVersion: "1.2.0")
		XCTAssertFalse(controller.showIfNeeded())
		XCTAssertEqual(userDefaults.string(forKey: "ui.whatsnew.lastSeenVersion"), "1.2.0")
	}

	func testChangelogPagesUseEntryImagesAndFallBackWhenMissing() {
		let releases = [
			ChangelogRelease(version: "1.1.0", entries: [
				ChangelogEntry(title: "A", description: "a", image: "whatsnew-audio"),
				ChangelogEntry(title: "B", description: "b", image: "does-not-exist"),
			]),
		]
		let pages = OnboardingWindowController.changelogPages(for: releases)
		XCTAssertEqual(pages.map(\.imageName), ["whatsnew-audio", "tour-welcome", "whatsnew-discord"])
	}

	func testNoChangelogPagesMeansNoDiscordPage() {
		XCTAssertTrue(OnboardingWindowController.changelogPages(for: []).isEmpty)
	}

	func testWelcomeDiscordPageLinksToTheServer() {
		let page = OnboardingWindowController.welcomeDiscordPage
		XCTAssertEqual(page.imageName, "whatsnew-discord")
		XCTAssertNotNil(page.imageBundle?.url(forResource: page.imageName, withExtension: "jpg"))
		XCTAssertNotEqual(page.description, OnboardingWindowController.discordPage.description)
	}

	func testDiscordPageLinksPointAtTheServer() throws {
		for markdown in [OnboardingWindowController.welcomeDiscordMarkdown, OnboardingWindowController.updateDiscordMarkdown] {
			let links = try AttributedString(markdown: markdown).runs.compactMap(\.link)
			XCTAssertEqual(links, [OnboardingWindowController.discordURL])
		}
	}
}
