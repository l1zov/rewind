@preconcurrency import AVFoundation
import Foundation

/// Stitches buffered replay segments and exports the selected time range.
struct ReplayExporter {
    func export(
        segments: [ReplaySegment],
        seconds: TimeInterval,
        container: CaptureContainer,
        audioMix: ExportAudioMix = .unity,
        outputURL: URL
    ) async throws -> URL {
        guard !segments.isEmpty else { throw CaptureError.noFramesCaptured }

        let replay = try await ReplayComposition.build(segmentURLs: segments.map(\.url))
        let cursor = replay.duration
        let totalSeconds = cursor.seconds
        let clipSeconds = max(0, min(seconds, totalSeconds))
        guard clipSeconds > 0 else {
            throw CaptureError.noFramesCaptured
        }
        let timescale = cursor.timescale == 0 ? CMTimeScale(600) : cursor.timescale
        let startTime = CMTime(
            seconds: max(totalSeconds - clipSeconds, 0), preferredTimescale: timescale)
        let timeRange = CMTimeRange(
            start: startTime, duration: CMTime(seconds: clipSeconds, preferredTimescale: timescale))
        return try await export(replay, timeRange: timeRange, container: container, audioMix: audioMix, outputURL: outputURL)
    }

    func export(
        _ replay: ReplayComposition,
        timeRange: CMTimeRange,
        container: CaptureContainer,
        audioMix: ExportAudioMix = .unity,
        outputURL exportURL: URL,
        encoding: DraftExportEncoding = .init()
    ) async throws -> URL {
        try FileManager.default.createDirectory(
            at: exportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: exportURL.path) else {
            throw CocoaError(.fileWriteFileExists)
        }

        do {
            let reconciledMix = audioMix.reconciled(trackCount: replay.audioTrackCount)
            if reconciledMix != audioMix {
                AppLog.error(
                    .capture,
                    "Audio roles (\(audioMix.roles.count)) don't match recorded tracks (\(replay.audioTrackCount)); using unity gain")
            }
            if encoding.reencodesVideo || reconciledMix.needsMixdown(trackCount: replay.audioTrackCount) {
                return try await exportWithWriter(
                    asset: replay.composition,
                    timeRange: timeRange,
                    outputURL: exportURL,
                    container: container,
                    audioMix: reconciledMix,
                    encoding: encoding
                )
            }
            return try await exportWithPassthrough(
                asset: replay.composition,
                timeRange: timeRange,
                outputURL: exportURL,
                container: container
            )
        } catch {
            try? FileManager.default.removeItem(at: exportURL)
            throw error
        }
    }

    private func exportWithPassthrough(
        asset: AVAsset,
        timeRange: CMTimeRange,
        outputURL: URL,
        container: CaptureContainer
    ) async throws -> URL {
        guard
            let exportSession = AVAssetExportSession(
                asset: asset, presetName: AVAssetExportPresetPassthrough)
        else {
            throw CaptureError.exportFailed
        }

        guard exportSession.supportedFileTypes.contains(container.avFileType) else {
            throw CaptureError.exportFailed
        }

        exportSession.outputURL = outputURL
        exportSession.outputFileType = container.avFileType
        exportSession.timeRange = timeRange
        // Puts the index (moov) at the front so players can stream
        // before the whole file is downloaded.
        exportSession.shouldOptimizeForNetworkUse = true

        let session = UncheckedSendable(exportSession)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                session.value.exportAsynchronously {
                    switch session.value.status {
                    case .completed:
                        continuation.resume(returning: outputURL)
                    case .cancelled:
                        continuation.resume(throwing: CancellationError())
                    default:
                        continuation.resume(throwing: session.value.error ?? CaptureError.exportFailed)
                    }
                }
                if Task.isCancelled { session.value.cancelExport() }
            }
        } onCancel: {
            session.value.cancelExport()
        }
    }

    // - Mixdown ---

    private static var mixdownPCMSettings: [String: Any] { [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 48_000,
        AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ] }

    private static var mixdownAACSettings: [String: Any] { [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: 48_000,
        AVNumberOfChannelsKey: 2,
        AVEncoderBitRateKey: ExportAudioMix.aacBitrate,
    ] }

    private func exportWithWriter(
        asset: AVAsset,
        timeRange: CMTimeRange,
        outputURL: URL,
        container: CaptureContainer,
        audioMix: ExportAudioMix,
        encoding: DraftExportEncoding
    ) async throws -> URL {
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let videoTrack = videoTracks.first else {
            throw CaptureError.exportFailed
        }

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = timeRange

        let videoSettings = try await encoding.videoSettings(for: videoTrack)
        let decodeSettings: [String: Any]? = videoSettings.map { _ in
            [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        }
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: decodeSettings)
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw CaptureError.exportFailed }
        reader.add(videoOutput)

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: container.avFileType)
        writer.shouldOptimizeForNetworkUse = true

        let formatHint = videoSettings == nil ? try await videoTrack.load(.formatDescriptions).first : nil
        let videoInput = AVAssetWriterInput(
            mediaType: .video, outputSettings: videoSettings, sourceFormatHint: formatHint)
        var transform = try await videoTrack.load(.preferredTransform)
        if let size = encoding.resolution {
            let source = try await videoTrack.load(.naturalSize)
            transform.tx *= size.width / source.width
            transform.ty *= size.height / source.height
        }
        videoInput.transform = transform
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw CaptureError.exportFailed }
        writer.add(videoInput)

        let audio: (output: AVAssetReaderAudioMixOutput, input: AVAssetWriterInput)?
        if audioTracks.isEmpty {
            audio = nil
        } else {
            let mix = AVMutableAudioMix()
            mix.inputParameters = audioTracks.enumerated().map { index, track in
                let parameters = AVMutableAudioMixInputParameters(track: track)
                parameters.setVolume(audioMix.volume(forTrack: index), at: .zero)
                return parameters
            }
            let output = AVAssetReaderAudioMixOutput(
                audioTracks: audioTracks, audioSettings: Self.mixdownPCMSettings)
            output.audioMix = mix
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.mixdownAACSettings)
            input.expectsMediaDataInRealTime = false
            guard reader.canAdd(output), writer.canAdd(input) else { throw CaptureError.exportFailed }
            reader.add(output)
            writer.add(input)
            audio = (output, input)
        }

        try Task.checkCancellation()
        guard reader.startReading() else { throw reader.error ?? CaptureError.exportFailed }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw writer.error ?? CaptureError.exportFailed
        }
        writer.startSession(atSourceTime: timeRange.start)

        let cancelled = Locked(false)
        await withTaskCancellationHandler {
            let video = UncheckedSendable((videoOutput, videoInput, writer))
            async let videoDone: Void = Self.pump(
                output: video.value.0, into: video.value.1, writer: video.value.2,
                label: "rewind.export.video", cancelled: cancelled)
            if let audio {
                await Self.pump(
                    output: audio.output, into: audio.input, writer: writer, label: "rewind.export.audio",
                    cancelled: cancelled, gain: audioMix.outputGain)
            }
            await videoDone
        } onCancel: {
            _ = cancelled.exchange(true)
        }

        if Task.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            throw CancellationError()
        }
        if reader.status == .failed {
            writer.cancelWriting()
            throw reader.error ?? CaptureError.exportFailed
        }
        // finishWriting on a writer that is no longer `.writing` (disk full, encoder
        // error) raises an uncatchable NSInternalInconsistencyException.
        guard writer.status == .writing else {
            reader.cancelReading()
            let error = writer.error ?? CaptureError.exportFailed
            writer.cancelWriting()
            throw error
        }

        let finishingWriter = UncheckedSendable(writer)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            finishingWriter.value.finishWriting { continuation.resume() }
        }
        guard writer.status == .completed else {
            throw writer.error ?? CaptureError.exportFailed
        }
        return outputURL
    }

    /// Feeds every sample from `output` into `input`, then marks the input finished.
    private static func pump(
        output: AVAssetReaderOutput, into input: AVAssetWriterInput, writer: AVAssetWriter,
        label: String, cancelled: Locked<Bool>,
        gain: Float = 1
    ) async {
        let queue = DispatchQueue(label: label)
        let pair = UncheckedSendable((output, input, writer))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let finished = Locked(false)
            input.requestMediaDataWhenReady(on: queue) {
                let (output, input, writer) = pair.value
                while input.isReadyForMoreMediaData {
                    // Stop as soon as the writer has failed or been cancelled (by the other
                    // input's pump, say) so neither loop waits on a dead writer.
                    guard !cancelled.read(), writer.status == .writing,
                          let sample = output.copyNextSampleBuffer(),
                          gain == 1 || applyGain(gain, to: sample),
                          input.append(sample)
                    else {
                        input.markAsFinished()
                        if finished.exchange(true) == false { continuation.resume() }
                        return
                    }
                }
            }
        }
    }

    /// Scales the float PCM in place, hard-clipping at full scale.
    private static func applyGain(_ gain: Float, to sample: CMSampleBuffer) -> Bool {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return false }
        let total = CMBlockBufferGetDataLength(block)
        var offset = 0
        while offset < total {
            var length = 0
            var pointer: UnsafeMutablePointer<Int8>?
            guard CMBlockBufferGetDataPointer(
                block, atOffset: offset, lengthAtOffsetOut: &length, totalLengthOut: nil,
                dataPointerOut: &pointer) == kCMBlockBufferNoErr,
                let pointer, length > 0
            else { return false }
            pointer.withMemoryRebound(to: Float.self, capacity: length / 4) { floats in
                for i in 0 ..< length / 4 {
                    floats[i] = (floats[i] * gain).clamped(to: -1 ... 1)
                }
            }
            offset += length
        }
        return true
    }
}

/// Minimal lock-protected value, used to make a continuation resume exactly once.
private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func read() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func exchange(_ newValue: Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        let old = value
        value = newValue
        return old
    }
}
