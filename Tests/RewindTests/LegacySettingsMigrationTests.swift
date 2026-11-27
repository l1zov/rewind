import Defaults
@testable import Rewind
import XCTest

final class LegacySettingsMigrationTests: XCTestCase {
	private let suiteName = "test.rewind.legacy-settings"
	private var legacyStore: UserDefaults!

	override func setUp() {
		super.setUp()
		legacyStore = UserDefaults(suiteName: suiteName)!
		legacyStore.removePersistentDomain(forName: suiteName)
		AppSettings.resetAll()
	}

	override func tearDown() {
		legacyStore.removePersistentDomain(forName: suiteName)
		AppSettings.resetAll()
		super.tearDown()
	}

	private func migrate(_ json: String) {
		legacyStore.set(Data(json.utf8), forKey: LegacySettingsMigration.key)
		LegacySettingsMigration.migrateIfNeeded(from: legacyStore)
	}

	private func blob(_ json: String) throws -> LegacySettingsMigration.Blob {
		try JSONDecoder().decode(LegacySettingsMigration.Blob.self, from: Data(json.utf8))
	}

	func testMigratesA1_0Blob() {
		migrate("""
		{"replayDuration":60,"resolutionID":"1920x1080","qualityID":"high","frameRate":120,"containerID":"mov",
		"hotkey":{"keyCode":1,"modifiers":2},"startRecordingHotkey":{"keyCode":3,"modifiers":4},
		"autoRecordEnabled":true,"saveFeedbackEnabled":false,"saveFeedbackVolume":35,"saveFeedbackSoundID":"pop",
		"errorFeedbackSoundID":"ping","discordRPCEnabled":false,"fileLoggingEnabled":true,"betaUpdatesEnabled":true,
		"enabledUploadProviderIDs":["catbox"],"recordMicrophoneEnabled":true,"captureTargetPromptEnabled":false,
		"microphoneDeviceID":"mic-123","outputDirectoryPath":"/tmp/clips","desktopAudioVolume":0.5,"microphoneVolume":0.8}
		""")

		XCTAssertNil(legacyStore.object(forKey: LegacySettingsMigration.key))
		XCTAssertEqual(Defaults[.replayDuration], 60)
		XCTAssertEqual(Defaults[.resolutionID], "1920x1080")
		XCTAssertEqual(Defaults[.quality].id, "high")
		XCTAssertEqual(Defaults[.frameRate], .fps120)
		XCTAssertEqual(Defaults[.container], .mov)
		XCTAssertEqual(Defaults[.hotkey], Hotkey(keyCode: 1, modifiers: 2))
		XCTAssertEqual(Defaults[.startRecordingHotkey], Hotkey(keyCode: 3, modifiers: 4))
		XCTAssertTrue(Defaults[.alwaysRecordEnabled])
		XCTAssertFalse(Defaults[.saveFeedbackEnabled])
		XCTAssertEqual(Defaults[.saveFeedbackVolume], 35)
		XCTAssertEqual(Defaults[.saveFeedbackSound], .pop)
		XCTAssertEqual(Defaults[.errorFeedbackSound], .ping)
		XCTAssertFalse(Defaults[.discordRPCEnabled])
		XCTAssertTrue(Defaults[.fileLoggingEnabled])
		XCTAssertTrue(Defaults[.betaUpdatesEnabled])
		XCTAssertEqual(Defaults[.enabledUploadProviderIDs], ["catbox"])
		XCTAssertTrue(Defaults[.recordMicrophoneEnabled])
		XCTAssertFalse(Defaults[.captureTargetPromptEnabled])
		XCTAssertEqual(Defaults[.microphoneDeviceID], "mic-123")
		XCTAssertEqual(Defaults[.outputDirectoryPath], "/tmp/clips")
		XCTAssertEqual(Defaults[.desktopAudioVolume], 0.5)
		XCTAssertEqual(Defaults[.microphoneVolume], 0.8)
	}

	func testInvalidFieldsFallBackIndividually() {
		migrate("""
		{"replayDuration":9999,"qualityID":"removed","frameRate":15,"saveFeedbackVolume":500,
		"desktopAudioVolume":2,"errorFeedbackSoundID":"removed","recordDesktopAudioEnabled":false}
		""")

		XCTAssertEqual(Defaults[.replayDuration], 30)
		XCTAssertEqual(Defaults[.quality], .default)
		XCTAssertEqual(Defaults[.frameRate], .default)
		XCTAssertEqual(Defaults[.saveFeedbackVolume], 20)
		XCTAssertEqual(Defaults[.desktopAudioVolume], 1)
		XCTAssertEqual(Defaults[.errorFeedbackSound], .defaultError)
		XCTAssertFalse(Defaults[.recordDesktopAudioEnabled])
	}

	func testUndecodableBlobIsDroppedAndDefaultsRemain() {
		migrate("not json")
		XCTAssertNil(legacyStore.object(forKey: LegacySettingsMigration.key))
		XCTAssertEqual(Defaults[.replayDuration], 30)
	}

	func testMigrationRunsOnce() {
		migrate(#"{"replayDuration":60}"#)
		Defaults[.replayDuration] = 90
		LegacySettingsMigration.migrateIfNeeded(from: legacyStore)
		XCTAssertEqual(Defaults[.replayDuration], 90)
	}

	// - Upload providers ---

	func testLegacyBooleansMigrateOntoTheProviderList() throws {
		XCTAssertEqual(
			try blob(#"{"catboxEnabled":true,"litterboxEnabled":true}"#).uploadProviderIDs,
			[ClipUploadProvider.catboxID, ClipUploadProvider.litterboxID]
		)
	}

	func testLegacyBooleansSetToFalseMigrateToAnEmptyList() throws {
		XCTAssertEqual(try blob(#"{"catboxEnabled":false,"litterboxEnabled":false}"#).uploadProviderIDs, [])
	}

	func testProviderListWinsOverLegacyBooleans() throws {
		XCTAssertEqual(try blob(#"{"catboxEnabled":true,"enabledUploadProviderIDs":["uguu"]}"#).uploadProviderIDs, ["uguu"])
	}

	func testDuplicateProviderIDsAreCollapsed() throws {
		XCTAssertEqual(
			try blob(#"{"enabledUploadProviderIDs":["uguu","uguu","catbox"]}"#).uploadProviderIDs,
			["uguu", "catbox"]
		)
	}

	func testUnknownProviderIDsAreKept() throws {
		migrate(#"{"enabledUploadProviderIDs":["from-the-future"]}"#)
		XCTAssertEqual(Defaults[.enabledUploadProviderIDs], ["from-the-future"])
	}
}
