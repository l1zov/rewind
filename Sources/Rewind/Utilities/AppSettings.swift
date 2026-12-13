import Defaults
import Foundation

// a setting is only its key below: views bind with `@Default`, AppState reads `Defaults[...]`
// and puts side effects in `observeSettings`. don't mirror settings into stored properties
enum AppSettings {
	static let replayDurationRange: ClosedRange<TimeInterval> = 10 ... 300
	static let replayDurationStep: TimeInterval = 5
	static let replayDurationQuickOptions = [15, 30, 45, 60, 90, 120, 180, 240, 300]
	static let feedbackVolumeRange: ClosedRange<Double> = 1 ... 100
	static let audioVolumeRange: ClosedRange<Double> = 0 ... 1
	static let audioGainRange: ClosedRange<Double> = 0 ... 2

	// own suite so reset clears every setting without a key list. named per bundle so
	// tests and `swift run` never touch the installed app's settings
	static let suiteName = "\(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName).settings"
	nonisolated(unsafe) static let store = UserDefaults(suiteName: suiteName)!

	// key by key rather than dropping the domain, so observers see each change
	static func resetAll() {
		for key in (store.persistentDomain(forName: suiteName) ?? [:]).keys {
			store.removeObject(forKey: key)
		}
	}
}

extension Defaults.Keys {
	// - General ---
	static let betaUpdatesEnabled = Key<Bool>("betaUpdatesEnabled", default: false, suite: AppSettings.store)
	static let outputDirectoryPath = Key<String?>("outputDirectoryPath", default: nil, suite: AppSettings.store)
	static let fileLoggingEnabled = Key<Bool>("fileLoggingEnabled", default: false, suite: AppSettings.store)

	// - Capture ---
	static let replayDuration = Key<TimeInterval>("replayDuration", default: 30, suite: AppSettings.store)
	static let resolutionID = Key<String?>("resolutionID", default: nil, suite: AppSettings.store)
	static let quality = Key<QualityPreset>("qualityID", default: .default, suite: AppSettings.store)
	static let frameRate = Key<CaptureFrameRate>("frameRate", default: .default, suite: AppSettings.store)
	static let container = Key<CaptureContainer>("containerID", default: .default, suite: AppSettings.store)
	static let videoCodec = Key<CaptureVideoCodec>("videoCodecID", default: .default, suite: AppSettings.store)
	static let audioCodec = Key<CaptureAudioCodec>("audioCodecID", default: .default, suite: AppSettings.store)
	static let alwaysRecordEnabled = Key<Bool>("alwaysRecordEnabled", default: false, suite: AppSettings.store)
	static let captureTargetPromptEnabled = Key<Bool>("captureTargetPromptEnabled", default: true, suite: AppSettings.store)
	static let cropMenuBarEnabled = Key<Bool>("cropMenuBarEnabled", default: true, suite: AppSettings.store)

	// - Audio ---
	static let recordMicrophoneEnabled = Key<Bool>("recordMicrophoneEnabled", default: false, suite: AppSettings.store)
	static let recordDesktopAudioEnabled = Key<Bool>("recordDesktopAudioEnabled", default: true, suite: AppSettings.store)
	/// nil = system default input
	static let microphoneDeviceID = Key<String?>("microphoneDeviceID", default: nil, suite: AppSettings.store)
	static let desktopAudioVolume = Key<Double>("desktopAudioVolume", default: 1, suite: AppSettings.store)
	static let microphoneVolume = Key<Double>("microphoneVolume", default: 1, suite: AppSettings.store)

	// - Hotkeys ---
	static let hotkey = Key<Hotkey>("hotkey", default: .default, suite: AppSettings.store)
	static let startRecordingHotkey = Key<Hotkey>("startRecordingHotkey", default: .startRecordingDefault, suite: AppSettings.store)

	// - Feedback ---
	static let saveFeedbackEnabled = Key<Bool>("saveFeedbackEnabled", default: true, suite: AppSettings.store)
	static let saveFeedbackVolume = Key<Double>("saveFeedbackVolume", default: 20, suite: AppSettings.store)
	static let saveFeedbackSound = Key<FeedbackSound>("saveFeedbackSoundID", default: .default, suite: AppSettings.store)
	static let recordingStartFeedbackEnabled = Key<Bool>("recordingStartFeedbackEnabled", default: true, suite: AppSettings.store)
	static let recordingStartFeedbackVolume = Key<Double>("recordingStartFeedbackVolume", default: 20, suite: AppSettings.store)
	static let recordingStartFeedbackSound = Key<FeedbackSound>("recordingStartFeedbackSoundID", default: .defaultStart, suite: AppSettings.store)
	static let recordingEndFeedbackEnabled = Key<Bool>("recordingEndFeedbackEnabled", default: true, suite: AppSettings.store)
	static let recordingEndFeedbackVolume = Key<Double>("recordingEndFeedbackVolume", default: 20, suite: AppSettings.store)
	static let recordingEndFeedbackSound = Key<FeedbackSound>("recordingEndFeedbackSoundID", default: .defaultEnd, suite: AppSettings.store)
	static let errorFeedbackEnabled = Key<Bool>("errorFeedbackEnabled", default: true, suite: AppSettings.store)
	static let errorFeedbackVolume = Key<Double>("errorFeedbackVolume", default: 20, suite: AppSettings.store)
	static let errorFeedbackSound = Key<FeedbackSound>("errorFeedbackSoundID", default: .defaultError, suite: AppSettings.store)

	// - Library ---
	static let librarySort = Key<LibrarySort>("librarySort", default: .newest, suite: AppSettings.store)

	// - Integrations ---
	static let discordRPCEnabled = Key<Bool>("discordRPCEnabled", default: true, suite: AppSettings.store)
	static let shareGamePresenceEnabled = Key<Bool>("shareGamePresenceEnabled", default: true, suite: AppSettings.store)
	static let shareRobloxExperienceEnabled = Key<Bool>("shareRobloxExperienceEnabled", default: true, suite: AppSettings.store)
	/// IDs from `ClipUploadProvider.providers`, in the order the user enabled them.
	// unknown ids are kept so a downgrade then upgrade doesn't switch a host back off
	static let enabledUploadProviderIDs = Key<[String]>("enabledUploadProviderIDs", default: [ClipUploadProvider.pomfID], suite: AppSettings.store)
}

enum LibrarySort: String, Hashable, Identifiable, CaseIterable {
	case newest
	case oldest
	case longest
	case name

	var id: String { rawValue }

	static var options: [LibrarySort] { allCases }

	var label: String {
		switch self {
		case .newest: "Newest first"
		case .oldest: "Oldest first"
		case .longest: "Longest first"
		case .name: "Name"
		}
	}
}

// stored by id; an id dropped from `options` in an update reads back as the key's default
protocol SettingOption: Identifiable, Equatable, Defaults.Serializable where ID: Defaults.Serializable {
	static var options: [Self] { get }
}

extension SettingOption {
	static var bridge: SettingOptionBridge<Self> { SettingOptionBridge() }

	static func option(id: ID?) -> Self? {
		options.first { $0.id == id }
	}
}

struct SettingOptionBridge<Value: SettingOption>: Defaults.Bridge {
	func serialize(_ value: Value?) -> Value.ID? { value?.id }
	func deserialize(_ object: Value.ID?) -> Value? { Value.option(id: object) }
}

extension QualityPreset: SettingOption {
	static var options: [QualityPreset] { presets }
}

extension CaptureFrameRate: SettingOption {}
extension LibrarySort: SettingOption {}
extension CaptureContainer: SettingOption {}
extension CaptureVideoCodec: SettingOption {}
extension CaptureAudioCodec: SettingOption {}
extension FeedbackSound: SettingOption {}
extension Hotkey: Defaults.Serializable {}

extension SoundFeedbackController.Cue {
	var enabledKey: Defaults.Key<Bool> {
		switch self {
		case .saved: .saveFeedbackEnabled
		case .recordingStart: .recordingStartFeedbackEnabled
		case .recordingEnd: .recordingEndFeedbackEnabled
		case .error: .errorFeedbackEnabled
		}
	}

	var volumeKey: Defaults.Key<Double> {
		switch self {
		case .saved: .saveFeedbackVolume
		case .recordingStart: .recordingStartFeedbackVolume
		case .recordingEnd: .recordingEndFeedbackVolume
		case .error: .errorFeedbackVolume
		}
	}

	var soundKey: Defaults.Key<FeedbackSound> {
		switch self {
		case .saved: .saveFeedbackSound
		case .recordingStart: .recordingStartFeedbackSound
		case .recordingEnd: .recordingEndFeedbackSound
		case .error: .errorFeedbackSound
		}
	}
}

extension ClipUploadProvider {
	/// Enabled hosts in catalog order, which is the order the share menu uses.
	static func enabled(ids: [String]) -> [ClipUploadProvider] {
		providers.filter { ids.contains($0.id) }
	}
}

extension Comparable {
	func clamped(to range: ClosedRange<Self>) -> Self {
		min(max(self, range.lowerBound), range.upperBound)
	}
}
