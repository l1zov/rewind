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
}
