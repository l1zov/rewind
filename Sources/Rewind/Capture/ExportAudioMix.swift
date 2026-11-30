import Foundation

/// How the audio tracks of a saved clip are combined.
///
/// While recording, the microphone and desktop audio are written as separate
/// tracks. Most players, browsers and chat apps (Discord included) only play the
/// first audio track, so a saved clip folds all tracks into one and applies the
/// user's per-source volume.
struct ExportAudioMix: Equatable {
	static let aacBitrate = 192_000

	enum Role: String, Codable {
		case desktop
		case microphone
	}

	/// One entry per audio track in the recorded segments, in track order.
	var roles: [Role]
	var desktopVolume: Double
	var microphoneVolume: Double

	/// Unity gain; any extra tracks are still folded into one.
	static let unity = ExportAudioMix(roles: [], desktopVolume: 1, microphoneVolume: 1)

	/// The track layout `ReplayWriter` produces: desktop audio first (when
	/// enabled), then the microphone (when enabled).
	static func roles(desktop: Bool, microphone: Bool) -> [Role] {
		var roles: [Role] = []
		if desktop { roles.append(.desktop) }
		if microphone { roles.append(.microphone) }
		return roles
	}

	/// Roles are matched to tracks by position, which is only valid when every
	/// recorded track exists. If the counts disagree (a track that never got
	/// created, say) the volumes could land on the wrong source, so fall back to
	/// unity gain rather than guess.
	func reconciled(trackCount: Int) -> ExportAudioMix {
		roles.isEmpty || roles.count == trackCount ? self : .unity
	}

	func gain(forTrack index: Int) -> Float {
		guard roles.indices.contains(index) else { return 1 }
		let volume = roles[index] == .desktop ? desktopVolume : microphoneVolume
		return Float(volume.clamped(to: AppSettings.audioGainRange))
	}

	/// Applied to the mixed PCM, since `AVAudioMix` volumes can't go above 1.
	var outputGain: Float {
		roles.indices.map(gain(forTrack:)).reduce(1, max)
	}

	/// The `AVAudioMix` volume for a track; times `outputGain` it gives the track's gain.
	func volume(forTrack index: Int) -> Float {
		gain(forTrack: index) / outputGain
	}

	/// Any audio is re-encoded, even a lone track at full volume: passthrough splices each
	/// segment's AAC mid-packet, and ffmpeg-based players (Chrome, so Discord) snap every
	/// splice to a packet boundary, shifting that stretch of audio by up to ~21ms.
	func needsMixdown(trackCount: Int) -> Bool {
		trackCount > 0
	}
}
