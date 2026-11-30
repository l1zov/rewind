@preconcurrency import AVFoundation
import Foundation

struct ReplayComposition {
    let composition: AVMutableComposition
    let audioTrackCount: Int
    let duration: CMTime

    static func build(segmentURLs: [URL]) async throws -> ReplayComposition {
        guard !segmentURLs.isEmpty else { throw CaptureError.noFramesCaptured }

        let composition = AVMutableComposition()
        let videoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        var audioTracks: [AVMutableCompositionTrack] = []

        var cursor = CMTime.zero
        var appliedTransform = false
        for url in segmentURLs {
            let asset = AVURLAsset(url: url)
            _ = try await asset.load(.tracks)
            let assetDuration = try await asset.load(.duration)

            let sourceVideo = try await asset.loadTracks(withMediaType: .video).first
            let sourceAudioTracks = try await asset.loadTracks(withMediaType: .audio)

            while audioTracks.count < sourceAudioTracks.count {
                if let newTrack = composition.addMutableTrack(
                    withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                {
                    audioTracks.append(newTrack)
                } else {
                    break
                }
            }

            var videoTimeRange: CMTimeRange? = nil
            if let sourceVideo, let videoTrack {
                let tr = try await sourceVideo.load(.timeRange)
                if tr.duration.isValid && tr.duration > .zero {
                    videoTimeRange = tr
                    try videoTrack.insertTimeRange(tr, of: sourceVideo, at: cursor)
                    if !appliedTransform {
                        let transform = try await sourceVideo.load(.preferredTransform)
                        videoTrack.preferredTransform = transform
                        appliedTransform = true
                    }
                }
            }

            for (index, sourceAudio) in sourceAudioTracks.enumerated() {
                if index < audioTracks.count {
                    let audioTR = try await sourceAudio.load(.timeRange)
                    let insertTR: CMTimeRange
                    if let videoTimeRange {
                        let audioStart = max(audioTR.start, videoTimeRange.start)
                        let audioEnd = min(audioTR.end, videoTimeRange.end)
                        let dur = audioEnd > audioStart ? CMTimeSubtract(audioEnd, audioStart) : videoTimeRange.duration
                        insertTR = CMTimeRange(start: audioStart, duration: dur)
                    } else {
                        insertTR = audioTR
                    }
                    if insertTR.duration.isValid && insertTR.duration > .zero {
                        try audioTracks[index].insertTimeRange(insertTR, of: sourceAudio, at: cursor)
                    }
                }
            }

            let stepDuration = videoTimeRange?.duration ?? assetDuration
            if stepDuration.isValid && stepDuration > .zero {
                cursor = cursor + stepDuration
            }
        }

        let totalSeconds = cursor.seconds
        guard totalSeconds.isFinite, totalSeconds > 0 else {
            throw CaptureError.noFramesCaptured
        }
        return ReplayComposition(
            composition: composition, audioTrackCount: audioTracks.count, duration: cursor)
    }
}
