import AVFoundation

struct CaptureVideoCodec: Hashable, Identifiable {
	let id: String
	let label: String
	let avCodecType: AVVideoCodecType

	static let h264 = CaptureVideoCodec(id: "h264", label: "H.264", avCodecType: .h264)
	static let h265 = CaptureVideoCodec(id: "h265", label: "H.265 (HEVC)", avCodecType: .hevc)

	static let options: [CaptureVideoCodec] = [.h264, .h265]
	static let `default` = h264

	var isDefault: Bool { self == Self.default }
}
