import AVFoundation
import Foundation

extension ClipProject {
	mutating func applyTrim(start: CMTime, end: CMTime, compositionDuration: CMTime) -> Bool {
		let durationSeconds = compositionDuration.isNumeric ? compositionDuration.seconds : 0
		let startSeconds = start.isNumeric && start.seconds.isFinite ? start.seconds : 0
		let endSeconds = end.isNumeric && end.seconds.isFinite ? end.seconds : durationSeconds
		let newIn = min(max(startSeconds, 0), durationSeconds)
		let newOut = min(max(endSeconds, 0), durationSeconds)
		guard newOut - newIn >= 0.1 else { return false }
		inPoint = newIn
		outPoint = newOut
		return true
	}
}

@MainActor
enum ProjectPlayback {
	static func audioMix(for project: ClipProject, tracks: [AVAssetTrack]) -> AVAudioMix {
		let mix = project.audioMix.reconciled(trackCount: tracks.count)
		let audioMix = AVMutableAudioMix()
		audioMix.inputParameters = tracks.enumerated().map { index, track in
			let parameters = AVMutableAudioMixInputParameters(track: track)
			parameters.setVolume(mix.volume(forTrack: index), at: .zero)
			return parameters
		}
		return audioMix
	}

	static func makePlayerItem(
		project: ClipProject, folder: URL
	) async throws -> (item: AVPlayerItem, compositionDuration: CMTime) {
		let replay = try await ReplayComposition.build(
			segmentURLs: project.segmentURLs(in: folder))
		guard let composition = replay.composition.copy() as? AVComposition else {
			throw CaptureError.exportFailed
		}
		let item = AVPlayerItem(asset: composition)
		item.reversePlaybackEndTime = CMTime(seconds: project.inPoint, preferredTimescale: 600)
		item.forwardPlaybackEndTime = CMTime(seconds: project.outPoint, preferredTimescale: 600)
		let tracks = composition.tracks(withMediaType: .audio)
		item.audioMix = audioMix(for: project, tracks: tracks)
		item.seek(
			to: CMTime(seconds: project.inPoint, preferredTimescale: 600),
			toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
		return (item, replay.duration)
	}
}
