@testable import Rewind
import XCTest

final class ChangelogTests: XCTestCase {
	private func release(_ version: String, entries: Int = 1) -> ChangelogRelease {
		ChangelogRelease(
			version: version,
			entries: (0 ..< entries).map { ChangelogEntry(title: "T\($0)", description: "D", image: "img\($0)") }
		)
	}

	func testVersionOrdering() throws {
		func v(_ string: String) throws -> AppVersion { try XCTUnwrap(AppVersion(string)) }
		XCTAssertLessThan(try v("1.0.0"), try v("1.1.0"))
		XCTAssertLessThan(try v("1.9"), try v("1.10"))
		XCTAssertEqual(try v("1.1"), try v("1.1.0"))
		XCTAssertEqual(try v("v1.2.0"), try v("1.2.0"))
		XCTAssertLessThan(try v("1.1.0-beta.1"), try v("1.1.0"))
		XCTAssertLessThan(try v("1.1.0-beta.2"), try v("1.1.0-beta.10"))
		XCTAssertNil(AppVersion("development"))
		XCTAssertNil(AppVersion("1..2"))
	}

	func testFirstLaunchShowsOnlyTheRunningVersion() {
		let releases = [release("1.0.0"), release("1.1.0"), release("1.2.0")]
		let shown = Changelog.releasesToShow(in: releases, currentVersion: "1.1.0", lastSeenVersion: nil)
		XCTAssertEqual(shown.map(\.version), ["1.1.0"])
	}

	func testUpdateShowsEverythingSinceLastSeenNewestFirst() {
		let releases = [release("1.0.0"), release("1.1.0"), release("1.2.0"), release("1.3.0")]
		let shown = Changelog.releasesToShow(in: releases, currentVersion: "1.2.0", lastSeenVersion: "1.0.0")
		XCTAssertEqual(shown.map(\.version), ["1.2.0", "1.1.0"])
	}

	func testNothingToShowWhenAlreadySeenOrDowngraded() {
		let releases = [release("1.1.0"), release("1.2.0")]
		XCTAssertTrue(Changelog.releasesToShow(in: releases, currentVersion: "1.2.0", lastSeenVersion: "1.2.0").isEmpty)
		XCTAssertTrue(Changelog.releasesToShow(in: releases, currentVersion: "1.1.0", lastSeenVersion: "1.2.0").isEmpty)
	}

	func testReleasesWithoutEntriesAreSkipped() {
		let releases = [release("1.1.0", entries: 0), release("1.2.0")]
		let shown = Changelog.releasesToShow(in: releases, currentVersion: "1.2.0", lastSeenVersion: "1.0.0")
		XCTAssertEqual(shown.map(\.version), ["1.2.0"])
	}

	func testMalformedJSONYieldsNoReleases() {
		XCTAssertTrue(Changelog.decode(Data("{".utf8)).isEmpty)
	}

	@MainActor
	func testBundledChangelogIsValidAndEveryEntryHasItsImage() {
		let releases = OnboardingWindowController.bundledChangelog
		XCTAssertFalse(releases.isEmpty)
		XCTAssertTrue(OnboardingWindowController.whatsNewImageExists("whatsnew-discord"))
		for release in releases {
			XCTAssertNotNil(AppVersion(release.version), "Unparseable version \(release.version)")
			XCTAssertFalse(release.entries.isEmpty, "\(release.version) has no entries")
			for entry in release.entries {
				XCTAssertTrue(
					OnboardingWindowController.whatsNewImageExists(entry.image),
					"Missing image \(entry.image) for \(release.version)"
				)
			}
		}
	}
}
