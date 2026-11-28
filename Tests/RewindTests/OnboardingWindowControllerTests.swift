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

		userDefaults.set(true, forKey: "ui.onboarding.shown.v2")
		let controller = OnboardingWindowController(userDefaults: userDefaults, changelog: [], currentVersion: "1.0.0")
		XCTAssertFalse(controller.shouldShow)
	}

	func testTourPagesConfiguredCorrectly() {
		let pages = OnboardingWindowController.tourPages
		XCTAssertEqual(pages.count, 4)
		XCTAssertEqual(pages[0].imageName, "tour-welcome")
		XCTAssertEqual(pages[1].imageName, "tour-menubar")
		XCTAssertEqual(pages[2].imageName, "tour-highlights")
		XCTAssertEqual(pages[3].imageName, "tour-settings")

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
		userDefaults.set(true, forKey: "ui.onboarding.shown.v2")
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
		userDefaults.set(true, forKey: "ui.onboarding.shown.v2")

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

	func testDiscordPageLinkPointsAtTheServer() throws {
		let links = try AttributedString(markdown: OnboardingWindowController.updateDiscordMarkdown).runs.compactMap(\.link)
		XCTAssertEqual(links, [OnboardingWindowController.discordURL])
	}
}
