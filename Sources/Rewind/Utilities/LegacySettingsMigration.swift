import Defaults
import Foundation

// up to 1.0.0 settings lived in one json blob. frozen on purpose: settings added later
// never existed in the blob, so new settings don't belong here
enum LegacySettingsMigration {
	static let key = "settings.app.v1"

	// names mirror the blob exactly, hence `autoRecordEnabled` and the upload booleans
	struct Blob: Decodable {
		var replayDuration: TimeInterval?
		var resolutionID: String?
		var qualityID: String?
		var frameRate: Int?
		var containerID: String?
		var audioCodecID: String?
		var hotkey: Hotkey?
		var startRecordingHotkey: Hotkey?
		var autoRecordEnabled: Bool?
		var saveFeedbackEnabled: Bool?
		var saveFeedbackVolume: Double?
		var saveFeedbackSoundID: String?
		var recordingStartFeedbackEnabled: Bool?
		var recordingStartFeedbackVolume: Double?
		var recordingStartFeedbackSoundID: String?
		var recordingEndFeedbackEnabled: Bool?
		var recordingEndFeedbackVolume: Double?
		var recordingEndFeedbackSoundID: String?
		var errorFeedbackEnabled: Bool?
		var errorFeedbackVolume: Double?
		var errorFeedbackSoundID: String?
		var discordRPCEnabled: Bool?
		var shareGamePresenceEnabled: Bool?
		var shareRobloxExperienceEnabled: Bool?
		var fileLoggingEnabled: Bool?
		var betaUpdatesEnabled: Bool?
		var enabledUploadProviderIDs: [String]?
		var catboxEnabled: Bool?
		var litterboxEnabled: Bool?
		var recordMicrophoneEnabled: Bool?
		var recordDesktopAudioEnabled: Bool?
		var captureTargetPromptEnabled: Bool?
		var microphoneDeviceID: String?
		var outputDirectoryPath: String?
		var desktopAudioVolume: Double?
		var microphoneVolume: Double?

		var uploadProviderIDs: [String]? {
			if let enabledUploadProviderIDs {
				return enabledUploadProviderIDs.reduce(into: []) { unique, id in
					if !unique.contains(id) { unique.append(id) }
				}
			}
			guard catboxEnabled != nil || litterboxEnabled != nil else { return nil }
			return [
				catboxEnabled == true ? ClipUploadProvider.catboxID : nil,
				litterboxEnabled == true ? ClipUploadProvider.litterboxID : nil,
			].compactMap { $0 }
		}
	}

	static func migrateIfNeeded(from legacyStore: UserDefaults = .standard) {
		guard let data = legacyStore.data(forKey: key) else { return }
		defer { legacyStore.removeObject(forKey: key) }
		guard let blob = try? JSONDecoder().decode(Blob.self, from: data) else { return }
		apply(blob)
	}

	// invalid values are skipped rather than failing the blob, so only that field resets
	static func apply(_ blob: Blob) {
		func set<Value>(_ key: Defaults.Key<Value>, _ value: Value?) {
			if let value { Defaults[key] = value }
		}
		func set(_ key: Defaults.Key<Double>, _ value: Double?, in range: ClosedRange<Double>) {
			set(key, value.flatMap { range.contains($0) ? $0 : nil })
		}

		set(.replayDuration, blob.replayDuration, in: AppSettings.replayDurationRange)
		set(.resolutionID, blob.resolutionID)
		set(.quality, QualityPreset.option(id: blob.qualityID))
		set(.frameRate, CaptureFrameRate.option(id: blob.frameRate))
		set(.container, CaptureContainer.option(id: blob.containerID))
		set(.audioCodec, CaptureAudioCodec.option(id: blob.audioCodecID))
		set(.hotkey, blob.hotkey)
		set(.startRecordingHotkey, blob.startRecordingHotkey)
		set(.alwaysRecordEnabled, blob.autoRecordEnabled)
		set(.saveFeedbackEnabled, blob.saveFeedbackEnabled)
		set(.saveFeedbackVolume, blob.saveFeedbackVolume, in: AppSettings.feedbackVolumeRange)
		set(.saveFeedbackSound, FeedbackSound.option(id: blob.saveFeedbackSoundID))
		set(.recordingStartFeedbackEnabled, blob.recordingStartFeedbackEnabled)
		set(.recordingStartFeedbackVolume, blob.recordingStartFeedbackVolume, in: AppSettings.feedbackVolumeRange)
		set(.recordingStartFeedbackSound, FeedbackSound.option(id: blob.recordingStartFeedbackSoundID))
		set(.recordingEndFeedbackEnabled, blob.recordingEndFeedbackEnabled)
		set(.recordingEndFeedbackVolume, blob.recordingEndFeedbackVolume, in: AppSettings.feedbackVolumeRange)
		set(.recordingEndFeedbackSound, FeedbackSound.option(id: blob.recordingEndFeedbackSoundID))
		set(.errorFeedbackEnabled, blob.errorFeedbackEnabled)
		set(.errorFeedbackVolume, blob.errorFeedbackVolume, in: AppSettings.feedbackVolumeRange)
		set(.errorFeedbackSound, FeedbackSound.option(id: blob.errorFeedbackSoundID))
		set(.discordRPCEnabled, blob.discordRPCEnabled)
		set(.shareGamePresenceEnabled, blob.shareGamePresenceEnabled)
		set(.shareRobloxExperienceEnabled, blob.shareRobloxExperienceEnabled)
		set(.fileLoggingEnabled, blob.fileLoggingEnabled)
		set(.betaUpdatesEnabled, blob.betaUpdatesEnabled)
		set(.enabledUploadProviderIDs, blob.uploadProviderIDs)
		set(.recordMicrophoneEnabled, blob.recordMicrophoneEnabled)
		set(.recordDesktopAudioEnabled, blob.recordDesktopAudioEnabled)
		set(.captureTargetPromptEnabled, blob.captureTargetPromptEnabled)
		set(.microphoneDeviceID, blob.microphoneDeviceID)
		set(.outputDirectoryPath, blob.outputDirectoryPath)
		set(.desktopAudioVolume, blob.desktopAudioVolume, in: AppSettings.audioVolumeRange)
		set(.microphoneVolume, blob.microphoneVolume, in: AppSettings.audioVolumeRange)
	}
}
