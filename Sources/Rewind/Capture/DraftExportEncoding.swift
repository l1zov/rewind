import AVFoundation

struct DraftExportEncoding: Equatable {
	enum Compression: String, CaseIterable {
		case original = "No Extra Compression"
		case smallerFile = "Smaller File"
		case smallestFile = "Smallest File"

		var bitrateMultiplier: Double {
			switch self {
			case .original: 1
			case .smallerFile: 0.65
			case .smallestFile: 0.4
			}
		}
	}

	struct SourceVideo {
		let size: CGSize
		let bitrate: Double

		static func load(
			from track: AVAssetTrack, isolation: isolated (any Actor)? = #isolation
		) async throws -> SourceVideo {
			let size = try await track.load(.naturalSize)
			guard finitePixelDimension(size.width) != nil, finitePixelDimension(size.height) != nil else {
				throw CaptureError.exportFailed
			}
			let bitrate = Double((try? await track.load(.estimatedDataRate)) ?? 0)
			if bitrate.isFinite && bitrate > 0 {
				return SourceVideo(size: size, bitrate: bitrate)
			}
			let frameRate = Double((try? await track.load(.nominalFrameRate)) ?? 0)
			let fps = frameRate.isFinite ? max(30, frameRate) : 30
			return SourceVideo(size: size, bitrate: Double(size.width * size.height) * fps * 0.065)
		}
	}

	var resolution: CGSize?
	var compression: Compression = .original

	var reencodesVideo: Bool { resolution != nil || compression != .original }

	func videoSettings(for track: AVAssetTrack) async throws -> [String: Any]? {
		guard reencodesVideo else { return nil }
		let source = try await SourceVideo.load(from: track)
		guard let dimensions = encodingDimensions(for: source) else {
			throw CaptureError.exportFailed
		}
		let targetBitrate = self.targetBitrate(for: source, width: dimensions.width, height: dimensions.height)
		let format = try await track.load(.formatDescriptions).first
		let codec: AVVideoCodecType = format.map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_HEVC
			? .hevc : .h264
		return [
			AVVideoCodecKey: codec,
			AVVideoWidthKey: dimensions.width,
			AVVideoHeightKey: dimensions.height,
			AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
			AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: targetBitrate],
		]
	}

	func estimatedByteCount(for source: SourceVideo, duration: TimeInterval, includesAudio: Bool) -> Int64? {
		let videoBitrate: Double
		if reencodesVideo {
			guard let dimensions = encodingDimensions(for: source) else { return nil }
			videoBitrate = Double(targetBitrate(for: source, width: dimensions.width, height: dimensions.height))
		} else {
			videoBitrate = source.bitrate
		}
		let audioBitrate = includesAudio ? Double(ExportAudioMix.aacBitrate) : 0
		let bytes = ((videoBitrate + audioBitrate) * duration / 8).rounded(.up)
		guard bytes > 0, bytes < Double(Int64.max) else { return nil }
		return Int64(bytes)
	}

	private func encodingDimensions(for source: SourceVideo) -> (width: Int, height: Int)? {
		let size = resolution ?? source.size
		guard let pixelWidth = finitePixelDimension(size.width),
		      let pixelHeight = finitePixelDimension(size.height) else { return nil }
		let width = pixelWidth & ~1
		let height = pixelHeight & ~1
		guard width > 0, height > 0,
		      CGFloat(width) <= source.size.width, CGFloat(height) <= source.size.height else { return nil }
		return (width, height)
	}

	private func targetBitrate(for source: SourceVideo, width: Int, height: Int) -> Int {
		let scale = Double(width * height) / Double(source.size.width * source.size.height)
		return Int((source.bitrate * scale * compression.bitrateMultiplier).clamped(to: 1 ... 200_000_000))
	}
}
