import Defaults
@testable import Rewind
import XCTest

@MainActor
final class SettingsTests: XCTestCase {
	override func setUp() {
		super.setUp()
		AppSettings.resetAll()
		AppLog.fileLoggingEnabled = false
	}

	override func tearDown() {
		AppSettings.resetAll()
		AppLog.fileLoggingEnabled = false
		super.tearDown()
	}

	func testUnsetSettingsReadAsTheirDefaults() {
		XCTAssertEqual(Defaults[.replayDuration], 30)
		XCTAssertEqual(Defaults[.quality], .default)
		XCTAssertEqual(Defaults[.frameRate], .default)
		XCTAssertTrue(Defaults[.cropMenuBarEnabled])
		XCTAssertEqual(Defaults[.videoCodec], .h264)
		XCTAssertEqual(Defaults[.container], .default)
		XCTAssertEqual(Defaults[.saveFeedbackSound], .default)
		XCTAssertEqual(Defaults[.hotkey], .default)
		XCTAssertNil(Defaults[.outputDirectoryPath])
		XCTAssertEqual(Defaults[.enabledUploadProviderIDs], [ClipUploadProvider.pomfID])
	}

	func testSettingsLiveInTheirOwnSuite() {
		Defaults[.replayDuration] = 285
		XCTAssertEqual(AppSettings.store.double(forKey: "replayDuration"), 285)
		XCTAssertNotEqual(UserDefaults.standard.double(forKey: "replayDuration"), 285)
	}

	func testOptionsAreStoredByID() throws {
		let quality = try XCTUnwrap(QualityPreset.presets.first { !$0.isDefault })
		Defaults[.quality] = quality
		Defaults[.frameRate] = .fps120
		Defaults[.videoCodec] = .h265
		Defaults[.errorFeedbackSound] = .pop

		XCTAssertEqual(AppSettings.store.string(forKey: "qualityID"), quality.id)
		XCTAssertEqual(AppSettings.store.integer(forKey: "frameRate"), 120)
		XCTAssertEqual(AppSettings.store.string(forKey: "videoCodecID"), "h265")
		XCTAssertEqual(Defaults[.videoCodec], .h265)
		XCTAssertEqual(AppSettings.store.string(forKey: "errorFeedbackSoundID"), "pop")
		XCTAssertEqual(Defaults[.quality], quality)
	}

	func testUnknownStoredIDsFallBackToTheDefault() {
		AppSettings.store.set("removed-preset", forKey: "qualityID")
		AppSettings.store.set(15, forKey: "frameRate")
		AppSettings.store.set("removed-sound", forKey: "saveFeedbackSoundID")
		AppSettings.store.set(45, forKey: "replayDuration")

		XCTAssertEqual(Defaults[.quality], .default)
		XCTAssertEqual(Defaults[.frameRate], .default)
		XCTAssertEqual(Defaults[.saveFeedbackSound], .default)
		XCTAssertEqual(Defaults[.replayDuration], 45)
	}

	func testResetClearsEverySetting() throws {
		Defaults[.replayDuration] = 120
		Defaults[.frameRate] = .fps30
		Defaults[.discordRPCEnabled] = false
		Defaults[.enabledUploadProviderIDs] = [ClipUploadProvider.catboxID]

		try makeTestAppState().resetToDefaults()

		XCTAssertTrue(AppSettings.store.persistentDomain(forName: AppSettings.suiteName)?.isEmpty ?? true)
		XCTAssertEqual(Defaults[.replayDuration], 30)
		XCTAssertEqual(Defaults[.frameRate], .default)
		XCTAssertTrue(Defaults[.discordRPCEnabled])
		XCTAssertEqual(Defaults[.enabledUploadProviderIDs], [ClipUploadProvider.pomfID])
	}

	func testAllUploadProvidersCanBeDisabled() {
		Defaults[.enabledUploadProviderIDs] = []
		XCTAssertEqual(Defaults[.enabledUploadProviderIDs], [])
	}

	func testSideEffectsRunWhateverWritesTheSetting() throws {
		let appState = try makeTestAppState()
		Defaults[.fileLoggingEnabled] = true
		XCTAssertTrue(AppLog.fileLoggingEnabled)

		appState.resetToDefaults()
		XCTAssertFalse(AppLog.fileLoggingEnabled)
	}

	func testWritesThatDontChangeTheValueTriggerNoSideEffects() throws {
		let appState = try makeTestAppState()
		Defaults[.fileLoggingEnabled] = true
		AppLog.fileLoggingEnabled = false

		Defaults[.fileLoggingEnabled] = true

		XCTAssertFalse(AppLog.fileLoggingEnabled)
		withExtendedLifetime(appState) {}
	}

	func testWritesFromAnotherThreadStillRunSideEffects() async throws {
		let appState = try makeTestAppState()
		await Task.detached { Defaults[.fileLoggingEnabled] = true }.value
		for _ in 0 ..< 50 where !AppLog.fileLoggingEnabled {
			try? await Task.sleep(nanoseconds: 10_000_000)
		}
		XCTAssertTrue(AppLog.fileLoggingEnabled)
		withExtendedLifetime(appState) {}
	}

	func testEnabledUploadProvidersFollowCatalogOrder() {
		let ids = ClipUploadProvider.providers.map(\.id)
		XCTAssertEqual(ClipUploadProvider.enabled(ids: ids.reversed() + ["from-the-future"]).map(\.id), ids)
	}
}
