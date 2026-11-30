import AVFoundation
import CoreMedia
import CoreVideo
@testable import Rewind
import XCTest

/// Exercises the real writer -> exporter path with tone audio, so the mixed level
/// of each source can be measured in the saved clip.
final class ReplayExporterMixdownTests: XCTestCase {
	private func makeTempDirectory() throws -> URL {
		let dir = FileManager.default.temporaryDirectory
			.appendingPathComponent("ReplayExporterMixdownTests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		return dir
	}

	private func audioTrackCount(of url: URL) async throws -> Int {
		try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).count
	}

	private func export(
		segments: [ReplaySegment], seconds: TimeInterval, container: CaptureContainer,
		in directory: URL, audioMix: ExportAudioMix = .unity
	) async throws -> URL {
		try await ReplayExporter().export(
			segments: segments, seconds: seconds, container: container, audioMix: audioMix,
			outputURL: directory.appendingPathComponent("\(UUID().uuidString).\(container.fileExtension)"))
	}

	/// True when the `moov` index comes before the media data, i.e. the file can
	/// start playing (and be previewed) before it is fully downloaded.
	private func hasIndexAtFront(_ url: URL) throws -> Bool {
		let data = try Data(contentsOf: url)
		let moov = data.range(of: Data("moov".utf8))?.lowerBound
		let mdat = data.range(of: Data("mdat".utf8))?.lowerBound
		guard let moov, let mdat else { return false }
		return moov < mdat
	}

	// - Tests ---

	func testMicAndDesktopAreFoldedIntoOneTrackThatContainsBoth() async throws {
		let directory = try makeTempDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let segment = try await TestMedia.makeSegment(in: directory, desktopAmplitude: 0.5, micAmplitude: 0.5)
		let recordedTracks = try await audioTrackCount(of: segment.url)
		XCTAssertEqual(recordedTracks, 2, "Precondition: the writer records the mic as a second track")

		let output = try await export(
			segments: [segment], seconds: 4, container: .mp4,
			in: directory,
			audioMix: ExportAudioMix(roles: [.desktop, .microphone], desktopVolume: 1, microphoneVolume: 1))
		defer { try? FileManager.default.removeItem(at: output) }

		let tracks = try await audioTrackCount(of: output)
		XCTAssertEqual(tracks, 1, "Players that only play the first track would otherwise never play the mic")
		// two uncorrelated 0.5-amplitude sines: rms = sqrt(2 * (0.5/sqrt2)^2) = 0.5
		let level = try await TestMedia.rms(of: output)
		XCTAssertEqual(level, 0.5, accuracy: 0.08)
	}

	func testMicrophoneVolumeScalesOnlyTheMic() async throws {
		let directory = try makeTempDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let segment = try await TestMedia.makeSegment(in: directory, desktopAmplitude: 0.5, micAmplitude: 0.5)

		let micMuted = try await export(
			segments: [segment], seconds: 4, container: .mp4,
			in: directory,
			audioMix: ExportAudioMix(roles: [.desktop, .microphone], desktopVolume: 1, microphoneVolume: 0))
		defer { try? FileManager.default.removeItem(at: micMuted) }
		let desktopMuted = try await export(
			segments: [segment], seconds: 4, container: .mp4,
			in: directory,
			audioMix: ExportAudioMix(roles: [.desktop, .microphone], desktopVolume: 0, microphoneVolume: 1))
		defer { try? FileManager.default.removeItem(at: desktopMuted) }

		// a single 0.5-amplitude sine: rms = 0.5 / sqrt2 = 0.354
		let desktopOnly = try await TestMedia.rms(of: micMuted)
		let micOnly = try await TestMedia.rms(of: desktopMuted)
		XCTAssertEqual(desktopOnly, 0.354, accuracy: 0.07)
		XCTAssertEqual(micOnly, 0.354, accuracy: 0.07)
	}

	func testDesktopVolumeOfHalfLowersALoneDesktopTrack() async throws {
		let directory = try makeTempDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let segment = try await TestMedia.makeSegment(in: directory, desktopAmplitude: 0.8, micAmplitude: nil)

		let full = try await export(
			segments: [segment], seconds: 4, container: .mp4,
			in: directory,
			audioMix: ExportAudioMix(roles: [.desktop], desktopVolume: 1, microphoneVolume: 1))
		defer { try? FileManager.default.removeItem(at: full) }
		let half = try await export(
			segments: [segment], seconds: 4, container: .mp4,
			in: directory,
			audioMix: ExportAudioMix(roles: [.desktop], desktopVolume: 0.5, microphoneVolume: 1))
		defer { try? FileManager.default.removeItem(at: half) }

		let fullLevel = try await TestMedia.rms(of: full)
		let halfLevel = try await TestMedia.rms(of: half)
		XCTAssertEqual(halfLevel / fullLevel, 0.5, accuracy: 0.08)
	}

	func testBoostRaisesOnlyTheBoostedSource() async throws {
		let directory = try makeTempDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let segment = try await TestMedia.makeSegment(in: directory, desktopAmplitude: 0.2, micAmplitude: 0.2)

		let micOnly = try await export(
			segments: [segment], seconds: 4, container: .mp4,
			in: directory,
			audioMix: ExportAudioMix(roles: [.desktop, .microphone], desktopVolume: 0, microphoneVolume: 1))
		defer { try? FileManager.default.removeItem(at: micOnly) }
		let micBoosted = try await export(
			segments: [segment], seconds: 4, container: .mp4,
			in: directory,
			audioMix: ExportAudioMix(roles: [.desktop, .microphone], desktopVolume: 0, microphoneVolume: 2))
		defer { try? FileManager.default.removeItem(at: micBoosted) }

		let unityLevel = try await TestMedia.rms(of: micOnly)
		let boostedLevel = try await TestMedia.rms(of: micBoosted)
		XCTAssertEqual(boostedLevel / unityLevel, 2, accuracy: 0.2)
	}

	func testBoostedLoneTrackClipsAtFullScale() async throws {
		let directory = try makeTempDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let segment = try await TestMedia.makeSegment(in: directory, desktopAmplitude: 0.9, micAmplitude: nil)

		let boosted = try await export(
			segments: [segment], seconds: 4, container: .mp4,
			in: directory,
			audioMix: ExportAudioMix(roles: [.desktop], desktopVolume: 2, microphoneVolume: 1))
		defer { try? FileManager.default.removeItem(at: boosted) }

		// a sine clipped to a square wave has rms 1; an unclipped 1.8 amplitude would be 1.27
		let level = try await TestMedia.rms(of: boosted)
		XCTAssertLessThan(level, 1.05)
		XCTAssertGreaterThan(level, 0.8)
	}

	func testBothPathsProduceAStreamableFile() async throws {
		let directory = try makeTempDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let twoTrack = try await TestMedia.makeSegment(in: directory, desktopAmplitude: 0.5, micAmplitude: 0.5)
		let silent = try await TestMedia.makeSegment(in: directory, desktopAmplitude: nil, micAmplitude: nil)

		let mixed = try await export(
			segments: [twoTrack], seconds: 3, container: .mp4,
			in: directory,
			audioMix: ExportAudioMix(roles: [.desktop, .microphone], desktopVolume: 1, microphoneVolume: 1))
		defer { try? FileManager.default.removeItem(at: mixed) }
		let passthrough = try await export(segments: [silent], seconds: 3, container: .mp4, in: directory)
		defer { try? FileManager.default.removeItem(at: passthrough) }

		XCTAssertTrue(try hasIndexAtFront(mixed), "mixdown path: moov must precede mdat")
		XCTAssertTrue(try hasIndexAtFront(passthrough), "passthrough path: moov must precede mdat")
	}

	func testMixdownKeepsTheVideoAndTheRequestedLength() async throws {
		let directory = try makeTempDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let segment = try await TestMedia.makeSegment(in: directory, desktopAmplitude: 0.5, micAmplitude: 0.5)

		// 2 s from the end: starts mid-GOP, which the video copy must handle cleanly
		let output = try await export(
			segments: [segment], seconds: 2, container: .mp4,
			in: directory,
			audioMix: ExportAudioMix(roles: [.desktop, .microphone], desktopVolume: 1, microphoneVolume: 1))
		defer { try? FileManager.default.removeItem(at: output) }

		let asset = AVURLAsset(url: output)
		let videoTracks = try await asset.loadTracks(withMediaType: .video)
		let video = try XCTUnwrap(videoTracks.first)
		let videoRange = try await video.load(.timeRange)
		XCTAssertEqual(videoRange.duration.seconds, 2, accuracy: 0.25)
		let audioTracks = try await asset.loadTracks(withMediaType: .audio)
		let audio = try XCTUnwrap(audioTracks.first)
		let audioRange = try await audio.load(.timeRange)
		XCTAssertEqual(audioRange.duration.seconds, 2, accuracy: 0.25)

		// the first stored video sample must be decodable on its own (a keyframe)
		let reader = try AVAssetReader(asset: asset)
		let output2 = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
		reader.add(output2)
		XCTAssertTrue(reader.startReading())
		let first = try XCTUnwrap(output2.copyNextSampleBuffer())
		let attachments = CMSampleBufferGetSampleAttachmentsArray(first, createIfNecessary: false) as? [[CFString: Any]]
		let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
		XCTAssertFalse(notSync, "Clip must begin on a keyframe")

		let formats = try await video.load(.formatDescriptions)
		let format = try XCTUnwrap(formats.first)
		XCTAssertEqual(CMFormatDescriptionGetMediaSubType(format), kCMVideoCodecType_H264, "Video should be copied, not re-encoded")
	}

	func testMixdownAcrossSeveralSegments() async throws {
		let directory = try makeTempDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let first = try await TestMedia.makeSegment(in: directory, desktopAmplitude: 0.5, micAmplitude: 0.5)
		let second = try await TestMedia.makeSegment(in: directory, desktopAmplitude: 0.5, micAmplitude: 0.5)

		let output = try await export(
			segments: [first, second], seconds: 8, container: .mp4,
			in: directory,
			audioMix: ExportAudioMix(roles: [.desktop, .microphone], desktopVolume: 1, microphoneVolume: 1))
		defer { try? FileManager.default.removeItem(at: output) }

		let tracks = try await audioTrackCount(of: output)
		XCTAssertEqual(tracks, 1)
		let asset = AVURLAsset(url: output)
		let duration = try await asset.load(.duration).seconds
		XCTAssertEqual(duration, 8, accuracy: 0.4)
		let level = try await TestMedia.rms(of: output)
		XCTAssertEqual(level, 0.5, accuracy: 0.08)
	}

	func testMixdownWhenSegmentsDifferInVideoSize() async throws {
		let directory = try makeTempDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		// e.g. the captured window was resized between two rotations
		let first = try await TestMedia.makeSegment(
			in: directory, desktopAmplitude: 0.5, micAmplitude: 0.5, size: CGSize(width: 320, height: 240))
		let second = try await TestMedia.makeSegment(
			in: directory, desktopAmplitude: 0.5, micAmplitude: 0.5, size: CGSize(width: 160, height: 120))

		let output = try await export(
			segments: [first, second], seconds: 8, container: .mp4,
			in: directory,
			audioMix: ExportAudioMix(roles: [.desktop, .microphone], desktopVolume: 1, microphoneVolume: 1))
		defer { try? FileManager.default.removeItem(at: output) }

		let asset = AVURLAsset(url: output)
		let videoTracks = try await asset.loadTracks(withMediaType: .video)
		let video = try XCTUnwrap(videoTracks.first)
		let range = try await video.load(.timeRange)
		XCTAssertEqual(range.duration.seconds, 8, accuracy: 0.5, "Both segments' video must survive the copy")
		// the whole file must decode end to end
		let reader = try AVAssetReader(asset: asset)
		let out = AVAssetReaderTrackOutput(track: video, outputSettings: [
			kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
		])
		reader.add(out)
		XCTAssertTrue(reader.startReading())
		var frames = 0
		var lastPTS = 0.0
		while let sample = out.copyNextSampleBuffer() {
			frames += 1
			lastPTS = CMSampleBufferGetPresentationTimeStamp(sample).seconds
		}
		XCTAssertEqual(reader.status, .completed, "\(String(describing: reader.error))")
		// The encoder may shed some frames under load (so no exact count), but decoding must
		// reach the end of the second, differently sized segment.
		XCTAssertGreaterThan(frames, 30)
		XCTAssertGreaterThan(lastPTS, 7, "Frames from the second segment are missing")
	}
}
