import AVFoundation
import CoreGraphics
import Foundation
@testable import Rewind
import XCTest

final class ReplayWriterTests: XCTestCase {
	private func makeTempDirectory() throws -> URL {
		let base = FileManager.default.temporaryDirectory
		let dir = base.appendingPathComponent("ReplayWriterTests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		return dir
	}

	private func assertCaptureError(_ error: Error, is expected: CaptureError, file: StaticString = #filePath, line: UInt = #line) {
		guard let captureError = error as? CaptureError else {
			XCTFail("Expected CaptureError, got \(type(of: error))", file: file, line: line)
			return
		}

		switch (captureError, expected) {
		case (.writerUnavailable, .writerUnavailable),
		     (.noFramesCaptured, .noFramesCaptured),
		     (.exportFailed, .exportFailed),
		     (.writerFinishTimedOut, .writerFinishTimedOut),
		     (.saveInProgress, .saveInProgress),
		     (.invalidDuration, .invalidDuration),
		     (.noDisplay, .noDisplay),
		     (.noAudioDevice, .noAudioDevice):
			break
		default:
			XCTFail("Expected \(expected), got \(captureError)", file: file, line: line)
		}
	}

	func testFinishWritingWithoutConfigureThrowsWriterUnavailable() async {
		let writer = ReplayWriter(queue: DispatchQueue(label: "ReplayWriterTests.noConfig"))

		do {
			_ = try await writer.finishWriting()
			XCTFail("Expected finishWriting to throw")
		} catch {
			assertCaptureError(error, is: .writerUnavailable)
		}
	}

	func testConfigureRejectsNonFileOutputURL() throws {
		let writer = ReplayWriter(queue: DispatchQueue(label: "ReplayWriterTests.invalidURL"))
		let nonFileURL = try XCTUnwrap(URL(string: "https://example.com/output.mov"))

		XCTAssertThrowsError(
			try writer.configure(
				outputURL: nonFileURL,
				videoSize: CGSize(width: 1280, height: 720),
				includeAudio: false,
				audioSettings: nil
			)
		) { error in
			self.assertCaptureError(error, is: .exportFailed)
		}
	}

	func testFinishWritingWithoutFramesThrowsNoFramesCaptured() async throws {
		let directory = try makeTempDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }

		let writer = ReplayWriter(queue: DispatchQueue(label: "ReplayWriterTests.noFrames"))
		let outputURL = directory.appendingPathComponent("segment.mov")
		try writer.configure(
			outputURL: outputURL,
			videoSize: CGSize(width: 1280, height: 720),
			includeAudio: false,
			audioSettings: nil
		)

		do {
			_ = try await writer.finishWriting()
			XCTFail("Expected finishWriting to throw")
		} catch {
			assertCaptureError(error, is: .noFramesCaptured)
		}
	}

	func testBufferSizeReconfigurationPreservesH265() async throws {
		let directory = try makeTempDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }

		let writer = ReplayWriter(queue: DispatchQueue(label: "ReplayWriterTests.h265"))
		let outputURL = directory.appendingPathComponent("segment.mov")
		try writer.configure(
			outputURL: outputURL,
			videoSize: CGSize(width: 640, height: 480),
			includeAudio: false,
			audioSettings: nil,
			videoCodec: .h265
		)

		for frame in 0 ..< 10 {
			let pts = CMTime(value: Int64(frame), timescale: 60)
			writer.appendVideo(try XCTUnwrap(TestMedia.makeVideoSampleBuffer(pts: pts)))
		}

		let output = try await writer.finishWriting()
		let asset = AVURLAsset(url: output)
		let tracks = try await asset.loadTracks(withMediaType: .video)
		let track = try XCTUnwrap(tracks.first)
		let formats = try await track.load(.formatDescriptions)
		let format = try XCTUnwrap(formats.first)
		XCTAssertEqual(CMFormatDescriptionGetMediaSubType(format), kCMVideoCodecType_HEVC)
	}

	func testFinishWritingOnFailedWriterThrowsInsteadOfCrashing() async throws {
		let directory = try makeTempDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }

		let writer = ReplayWriter(queue: DispatchQueue(label: "ReplayWriterTests.failedWriter"))
		try writer.configure(
			outputURL: directory.appendingPathComponent("segment.mov"),
			videoSize: CGSize(width: 1280, height: 720),
			includeAudio: false,
			audioSettings: nil
		)
		// A writer that is no longer `.writing` (e.g. after a disk-full append failure)
		// while the session is still marked started.
		writer.writer?.cancelWriting()
		writer.sessionStarted = true

		do {
			_ = try await writer.finishWriting()
			XCTFail("Expected finishWriting to throw")
		} catch {
			// Any thrown error is acceptable; reaching here means no NSException trap.
		}
	}
}
