import AVFoundation
import CoreMedia
import CoreVideo
@testable import Rewind
import XCTest

enum TestMedia {
	static var pcmAudioSettings: [String: Any] { [
		AVFormatIDKey: kAudioFormatLinearPCM,
		AVSampleRateKey: 48_000,
		AVNumberOfChannelsKey: 2,
		AVLinearPCMBitDepthKey: 16,
		AVLinearPCMIsFloatKey: false,
		AVLinearPCMIsBigEndianKey: false,
		"AVLinearPCMIsNonInterleaved": false,
	] }

	static func makeVideoSampleBuffer(
		pts: CMTime, size: CGSize = CGSize(width: 320, height: 240)
	) -> CMSampleBuffer? {
		var pixelBuffer: CVPixelBuffer?
		CVPixelBufferCreate(
			kCFAllocatorDefault,
			Int(size.width),
			Int(size.height),
			kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
			[kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary,
			&pixelBuffer
		)
		guard let pixelBuffer else { return nil }

		var formatDescription: CMVideoFormatDescription?
		CMVideoFormatDescriptionCreateForImageBuffer(
			allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
			formatDescriptionOut: &formatDescription)
		guard let formatDescription else { return nil }

		var sampleBuffer: CMSampleBuffer?
		var timing = CMSampleTimingInfo(
			duration: CMTime(value: 1, timescale: 60), presentationTimeStamp: pts,
			decodeTimeStamp: .invalid)
		CMSampleBufferCreateForImageBuffer(
			allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, dataReady: true,
			makeDataReadyCallback: nil, refcon: nil, formatDescription: formatDescription,
			sampleTiming: &timing, sampleBufferOut: &sampleBuffer)
		return sampleBuffer
	}

	static func makeAudioSampleBuffer(
		pts: CMTime, sampleRate: Double = 48_000, numFrames: Int = 1024
	) -> CMSampleBuffer? {
		var asbd = AudioStreamBasicDescription(
			mSampleRate: sampleRate,
			mFormatID: kAudioFormatLinearPCM,
			mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
			mBytesPerPacket: 4,
			mFramesPerPacket: 1,
			mBytesPerFrame: 4,
			mChannelsPerFrame: 2,
			mBitsPerChannel: 16,
			mReserved: 0
		)
		var formatDescription: CMAudioFormatDescription?
		CMAudioFormatDescriptionCreate(
			allocator: kCFAllocatorDefault,
			asbd: &asbd,
			layoutSize: 0,
			layout: nil,
			magicCookieSize: 0,
			magicCookie: nil,
			extensions: nil,
			formatDescriptionOut: &formatDescription
		)
		guard let formatDescription else { return nil }

		let dataSize = numFrames * 4
		let data = [UInt8](repeating: 0, count: dataSize)

		var blockBuffer: CMBlockBuffer?
		CMBlockBufferCreateWithMemoryBlock(
			allocator: kCFAllocatorDefault,
			memoryBlock: nil,
			blockLength: dataSize,
			blockAllocator: kCFAllocatorDefault,
			customBlockSource: nil,
			offsetToData: 0,
			dataLength: dataSize,
			flags: 0,
			blockBufferOut: &blockBuffer
		)
		guard let blockBuffer else { return nil }
		CMBlockBufferReplaceDataBytes(
			with: data, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: dataSize)

		var sampleBuffer: CMSampleBuffer?
		var timing = CMSampleTimingInfo(
			duration: CMTime(value: CMTimeValue(numFrames), timescale: CMTimeScale(sampleRate)),
			presentationTimeStamp: pts,
			decodeTimeStamp: .invalid
		)
		CMSampleBufferCreate(
			allocator: kCFAllocatorDefault,
			dataBuffer: blockBuffer,
			dataReady: true,
			makeDataReadyCallback: nil,
			refcon: nil,
			formatDescription: formatDescription,
			sampleCount: numFrames,
			sampleTimingEntryCount: 1,
			sampleTimingArray: &timing,
			sampleSizeEntryCount: 0,
			sampleSizeArray: nil,
			sampleBufferOut: &sampleBuffer
		)
		return sampleBuffer
	}

	@discardableResult
	static func writeSegment(
		to url: URL, seconds: TimeInterval = 0.5, includeAudio: Bool = true,
		recordMicrophone: Bool = false
	) async throws -> URL {
		let writer = ReplayWriter(queue: DispatchQueue(label: "TestMedia.\(UUID().uuidString)"))
		try writer.configure(
			outputURL: url,
			videoSize: CGSize(width: 320, height: 240),
			includeAudio: includeAudio,
			audioSettings: pcmAudioSettings,
			recordMicrophone: recordMicrophone
		)
		let frames = max(1, Int(seconds * 60))
		for i in 0..<frames {
			let pts = CMTime(value: Int64(i), timescale: 60)
			if let video = makeVideoSampleBuffer(pts: pts) { writer.appendVideo(video) }
			if includeAudio, let audio = makeAudioSampleBuffer(pts: pts) {
				writer.appendAudio(audio)
			}
			if recordMicrophone, let mic = makeAudioSampleBuffer(pts: pts) {
				writer.appendMic(mic)
			}
		}
		return try await writer.finishWriting()
	}

	// - tone segments & measurement ---

	static let toneSampleRate = 48_000.0

	private static func toneVideoBuffer(
		pts: CMTime, fps: Int32, size: CGSize
	) -> CMSampleBuffer? {
		var pixelBuffer: CVPixelBuffer?
		CVPixelBufferCreate(
			kCFAllocatorDefault, Int(size.width), Int(size.height), kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
			[kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &pixelBuffer)
		guard let pixelBuffer else { return nil }
		var format: CMVideoFormatDescription?
		CMVideoFormatDescriptionCreateForImageBuffer(
			allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
		guard let format else { return nil }
		var sample: CMSampleBuffer?
		var timing = CMSampleTimingInfo(
			duration: CMTime(value: 1, timescale: fps), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
		CMSampleBufferCreateForImageBuffer(
			allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, dataReady: true,
			makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
			sampleTiming: &timing, sampleBufferOut: &sample)
		return sample
	}

	/// 16-bit interleaved stereo sine wave. `amplitude` is 0...1 of full scale.
	static func toneBuffer(
		startFrame: Int, frames: Int, frequency: Double, amplitude: Double,
		sampleRate: Double = toneSampleRate
	) -> CMSampleBuffer? {
		var asbd = AudioStreamBasicDescription(
			mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
			mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
			mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2,
			mBitsPerChannel: 16, mReserved: 0)
		var format: CMAudioFormatDescription?
		CMAudioFormatDescriptionCreate(
			allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
			magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
		guard let format else { return nil }

		var samples = [Int16](repeating: 0, count: frames * 2)
		for i in 0 ..< frames {
			let value = sin(2 * .pi * frequency * Double(startFrame + i) / sampleRate) * amplitude
			let int = Int16(max(-1, min(1, value)) * Double(Int16.max))
			samples[i * 2] = int
			samples[i * 2 + 1] = int
		}
		let byteCount = samples.count * MemoryLayout<Int16>.size
		var block: CMBlockBuffer?
		CMBlockBufferCreateWithMemoryBlock(
			allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
			blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
			dataLength: byteCount, flags: 0, blockBufferOut: &block)
		guard let block else { return nil }
		samples.withUnsafeBytes {
			_ = CMBlockBufferReplaceDataBytes(
				with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
		}
		var sample: CMSampleBuffer?
		var timing = CMSampleTimingInfo(
			duration: CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(sampleRate)),
			presentationTimeStamp: CMTime(value: CMTimeValue(startFrame), timescale: CMTimeScale(sampleRate)),
			decodeTimeStamp: .invalid)
		CMSampleBufferCreate(
			allocator: kCFAllocatorDefault, dataBuffer: block, dataReady: true,
			makeDataReadyCallback: nil, refcon: nil, formatDescription: format, sampleCount: frames,
			sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0,
			sampleSizeArray: nil, sampleBufferOut: &sample)
		return sample
	}

	/// Records a 5 s segment: desktop tone (440 Hz) and, optionally, a mic tone (880 Hz).
	static func makeSegment(
		in directory: URL, desktopAmplitude: Double?, micAmplitude: Double?,
		size: CGSize = CGSize(width: 320, height: 240), seconds: Int = 5, fps: Int32 = 30
	) async throws -> ReplaySegment {
		let sampleRate = toneSampleRate
		let writer = ReplayWriter(queue: DispatchQueue(label: "TestMedia.tone.\(UUID().uuidString)"))
		let url = directory.appendingPathComponent("segment-\(UUID().uuidString).mov")
		try writer.configure(
			outputURL: url, videoSize: size,
			includeAudio: desktopAmplitude != nil, audioSettings: pcmAudioSettings,
			frameRate: Int(fps), recordMicrophone: micAmplitude != nil)

		let framesPerBuffer = 1024
		let totalAudioFrames = Int(sampleRate) * seconds
		var audioFrame = 0
		for frame in 0 ..< Int(fps) * seconds {
			let pts = CMTime(value: CMTimeValue(frame), timescale: fps)
			if let video = toneVideoBuffer(pts: pts, fps: fps, size: size) { writer.appendVideo(video) }
			// Pace the feed like real capture: pushing frames in a tight loop makes the
			// encoder shed frames, so how many survive would depend on machine load.
			try await Task.sleep(nanoseconds: 4_000_000)
			// keep audio roughly in step with video
			let audioTarget = min(totalAudioFrames, Int(Double(frame + 1) / Double(fps) * sampleRate))
			while audioFrame + framesPerBuffer <= audioTarget {
				if let amplitude = desktopAmplitude,
				   let buffer = toneBuffer(startFrame: audioFrame, frames: framesPerBuffer, frequency: 440, amplitude: amplitude)
				{
					writer.appendAudio(buffer)
				}
				if let amplitude = micAmplitude,
				   let buffer = toneBuffer(startFrame: audioFrame, frames: framesPerBuffer, frequency: 880, amplitude: amplitude)
				{
					writer.appendMic(buffer)
				}
				audioFrame += framesPerBuffer
			}
		}
		try await Task.sleep(nanoseconds: 300_000_000)
		let finished = try await writer.finishWriting()
		return ReplaySegment(url: finished, duration: Double(seconds))
	}

	/// RMS (0...1 of full scale) of the first audio track, decoded to float PCM.
	static func rms(of url: URL) async throws -> Double {
		let asset = AVURLAsset(url: url)
		let audioTracks = try await asset.loadTracks(withMediaType: .audio)
		let track = try XCTUnwrap(audioTracks.first)
		let reader = try AVAssetReader(asset: asset)
		let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
			AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
			AVLinearPCMIsBigEndianKey: false, "AVLinearPCMIsNonInterleaved": false,
			AVNumberOfChannelsKey: 2, AVSampleRateKey: 48_000,
		])
		reader.add(output)
		XCTAssertTrue(reader.startReading())
		var sumSquares = 0.0
		var count = 0
		while let sample = output.copyNextSampleBuffer() {
			guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
			var length = 0
			var pointer: UnsafeMutablePointer<Int8>?
			CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer)
			guard let pointer else { continue }
			pointer.withMemoryRebound(to: Float.self, capacity: length / 4) { floats in
				for i in 0 ..< length / 4 {
					sumSquares += Double(floats[i]) * Double(floats[i])
					count += 1
				}
			}
		}
		return count == 0 ? 0 : (sumSquares / Double(count)).squareRoot()
	}
}
