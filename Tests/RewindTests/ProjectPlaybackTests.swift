import AVFoundation
@testable import Rewind
import XCTest

final class ProjectPlaybackTests: XCTestCase {
	private static func makeTempFolder() throws -> URL {
		let folder = FileManager.default.temporaryDirectory
			.appendingPathComponent("ProjectPlaybackTests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		return folder
	}

	private static func makeProject(
		inPoint: TimeInterval = 2, outPoint: TimeInterval = 18,
		audioRoles: [ExportAudioMix.Role] = [.desktop, .microphone],
		desktopVolume: Double = 1, microphoneVolume: Double = 1,
		desktopMuted: Bool = false, microphoneMuted: Bool = false
	) -> ClipProject {
		ClipProject(
			segmentFileNames: ["segment-000.mov"],
			inPoint: inPoint, outPoint: outPoint,
			audioRoles: audioRoles,
			desktopVolume: desktopVolume, microphoneVolume: microphoneVolume,
			desktopMuted: desktopMuted, microphoneMuted: microphoneMuted)
	}

	private static func volume(of parameters: AVAudioMixInputParameters) -> Float {
		var start: Float = 0, end: Float = 0
		var range = CMTimeRange()
		parameters.getVolumeRamp(
			for: .zero, startVolume: &start, endVolume: &end, timeRange: &range)
		return start
	}

	// - applyTrim ---

	func testApplyTrimAppliesInRangeValues() {
		var project = Self.makeProject()
		let duration = CMTime(seconds: 20, preferredTimescale: 600)
		XCTAssertTrue(project.applyTrim(
			start: CMTime(seconds: 5, preferredTimescale: 600),
			end: CMTime(seconds: 15, preferredTimescale: 600),
			compositionDuration: duration))
		XCTAssertEqual(project.inPoint, 5, accuracy: 0.001)
		XCTAssertEqual(project.outPoint, 15, accuracy: 0.001)
		XCTAssertEqual(project.duration, 10, accuracy: 0.001)
	}

	func testApplyTrimWideningPastOldInPointWorks() {
		var project = Self.makeProject(inPoint: 5, outPoint: 10)
		let duration = CMTime(seconds: 20, preferredTimescale: 600)
		XCTAssertTrue(project.applyTrim(
			start: CMTime(seconds: 1, preferredTimescale: 600),
			end: CMTime(seconds: 12, preferredTimescale: 600),
			compositionDuration: duration))
		XCTAssertEqual(project.inPoint, 1, accuracy: 0.001)
		XCTAssertEqual(project.outPoint, 12, accuracy: 0.001)
	}

	func testApplyTrimInvalidEndsFallBackToEdges() {
		var project = Self.makeProject()
		let duration = CMTime(seconds: 20, preferredTimescale: 600)
		XCTAssertTrue(project.applyTrim(
			start: .invalid, end: .invalid, compositionDuration: duration))
		XCTAssertEqual(project.inPoint, 0)
		XCTAssertEqual(project.outPoint, 20)
	}

	func testApplyTrimClampsToCompositionDuration() {
		var project = Self.makeProject()
		let duration = CMTime(seconds: 20, preferredTimescale: 600)
		XCTAssertTrue(project.applyTrim(
			start: CMTime(seconds: -5, preferredTimescale: 600),
			end: CMTime(seconds: 25, preferredTimescale: 600),
			compositionDuration: duration))
		XCTAssertEqual(project.inPoint, 0)
		XCTAssertEqual(project.outPoint, 20)
	}

	func testApplyTrimRejectsTooShortRange() {
		var project = Self.makeProject(inPoint: 5, outPoint: 10)
		let duration = CMTime(seconds: 20, preferredTimescale: 600)
		XCTAssertFalse(project.applyTrim(
			start: CMTime(seconds: 8, preferredTimescale: 600),
			end: CMTime(seconds: 8.05, preferredTimescale: 600),
			compositionDuration: duration))
		XCTAssertEqual(project.inPoint, 5)
		XCTAssertEqual(project.outPoint, 10)
	}

	// - audioMix ---

	private static func audioTracks(from url: URL) async throws -> [AVAssetTrack] {
		try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
	}

	@MainActor
	func testAudioMixZeroesMutedDesktopOnly() async throws {
		let folder = try Self.makeTempFolder()
		defer { try? FileManager.default.removeItem(at: folder) }
		let url = try await TestMedia.writeSegment(
			to: folder.appendingPathComponent("s.mov"), recordMicrophone: true)
		let tracks = try await Self.audioTracks(from: url)
		XCTAssertEqual(tracks.count, 2)
		let project = Self.makeProject(microphoneVolume: 0.5, desktopMuted: true)
		let mix = ProjectPlayback.audioMix(for: project, tracks: tracks)
		XCTAssertEqual(mix.inputParameters.count, tracks.count)
		XCTAssertEqual(Self.volume(of: mix.inputParameters[0]), 0)
		XCTAssertEqual(Self.volume(of: mix.inputParameters[1]), 0.5, accuracy: 0.0001)
	}

	@MainActor
	func testAudioMixUnmutedAtUnityStaysUnity() async throws {
		let folder = try Self.makeTempFolder()
		defer { try? FileManager.default.removeItem(at: folder) }
		let url = try await TestMedia.writeSegment(
			to: folder.appendingPathComponent("s.mov"), recordMicrophone: true)
		let tracks = try await Self.audioTracks(from: url)
		XCTAssertEqual(tracks.count, 2)
		let project = Self.makeProject()
		let mix = ProjectPlayback.audioMix(for: project, tracks: tracks)
		for parameters in mix.inputParameters {
			XCTAssertEqual(Self.volume(of: parameters), 1, accuracy: 0.0001)
		}
	}

	@MainActor
	func testAudioMixFallsBackToUnityWhenCountsMismatch() async throws {
		let folder = try Self.makeTempFolder()
		defer { try? FileManager.default.removeItem(at: folder) }
		let url = try await TestMedia.writeSegment(to: folder.appendingPathComponent("s.mov"))
		let tracks = try await Self.audioTracks(from: url)
		// two roles recorded but only one audio track survived: volumes would land
		// on the wrong source, so the mix must be unity.
		let project = Self.makeProject(desktopVolume: 0.2, microphoneVolume: 0.4)
		let mix = ProjectPlayback.audioMix(for: project, tracks: tracks)
		for parameters in mix.inputParameters {
			XCTAssertEqual(Self.volume(of: parameters), 1, accuracy: 0.0001)
		}
	}

	// - makePlayerItem ---

	@MainActor
	func testMakePlayerItemSpansCompositionWithEndTimesAtInOutPoints() async throws {
		let folder = try Self.makeTempFolder()
		defer { try? FileManager.default.removeItem(at: folder) }
		try await TestMedia.writeSegment(to: folder.appendingPathComponent("segment-000.mov"))
		let project = ClipProject(
			segmentFileNames: ["segment-000.mov"],
			inPoint: 0, outPoint: 0.1,
			audioRoles: [.desktop],
			desktopVolume: 1, microphoneVolume: 1,
			desktopMuted: false, microphoneMuted: false)
		try project.write(to: folder)

		let (item, compositionDuration) = try await ProjectPlayback.makePlayerItem(
			project: project, folder: folder)

		let assetDuration = try await item.asset.load(.duration)
		XCTAssertEqual(assetDuration.seconds, compositionDuration.seconds, accuracy: 0.001)
		XCTAssertEqual(item.reversePlaybackEndTime.seconds, 0, accuracy: 0.001)
		XCTAssertEqual(item.forwardPlaybackEndTime.seconds, 0.1, accuracy: 0.001)
		XCTAssertEqual(try XCTUnwrap(item.audioMix).inputParameters.count, 1)
	}

	@MainActor
	func testPlayerStartsAtTheInPoint() async throws {
		let folder = try Self.makeTempFolder()
		defer { try? FileManager.default.removeItem(at: folder) }
		try await TestMedia.writeSegment(to: folder.appendingPathComponent("segment-000.mov"))
		let project = ClipProject(
			segmentFileNames: ["segment-000.mov"],
			inPoint: 0.1, outPoint: 0.2,
			audioRoles: [.desktop],
			desktopVolume: 1, microphoneVolume: 1,
			desktopMuted: false, microphoneMuted: false)
		try project.write(to: folder)

		let (item, _) = try await ProjectPlayback.makePlayerItem(
			project: project, folder: folder)
		let player = AVPlayer(playerItem: item)
		player.pause()

		let deadline = Date().addingTimeInterval(5)
		while item.status != .readyToPlay, Date() < deadline {
			try await Task.sleep(nanoseconds: 50_000_000)
		}
		XCTAssertEqual(item.status, .readyToPlay)
		XCTAssertEqual(item.currentTime().seconds, 0.1, accuracy: 1.0 / 60.0)
	}
}
