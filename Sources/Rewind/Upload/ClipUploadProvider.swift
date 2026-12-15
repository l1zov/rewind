import Foundation

struct ClipUploadProvider: Hashable, Identifiable, Sendable {
	/// Where the clip link sits in a successful response body.
	enum ResponseParser: Hashable, Sendable {
		/// The trimmed body is the link itself.
		case plainText
		/// Walk object keys and array indices down to a string value.
		case json(path: [JSONPathComponent])
	}

	enum JSONPathComponent: Hashable, Sendable {
		case key(String)
		case index(Int)
	}

	let id: String
	let displayName: String
	/// Shown beside the toggle in Settings.
	let summary: String
	let homepage: URL
	let endpoint: URL
	/// Name of the multipart part that carries the clip.
	let fileFieldName: String
	/// Text parts sent with every upload to this host.
	let staticFields: [String: String]
	let parser: ResponseParser
	/// Checked before uploading so an oversized clip fails immediately instead of
	/// after a long transfer. `nil` where the host publishes no limit we can rely on.
	let maxFileSizeBytes: Int64?

	init(
		id: String,
		displayName: String,
		summary: String,
		homepage: URL,
		endpoint: URL,
		fileFieldName: String,
		staticFields: [String: String] = [:],
		parser: ResponseParser,
		maxFileSizeBytes: Int64? = nil
	) {
		self.id = id
		self.displayName = displayName
		self.summary = summary
		self.homepage = homepage
		self.endpoint = endpoint
		self.fileFieldName = fileFieldName
		self.staticFields = staticFields
		self.parser = parser
		self.maxFileSizeBytes = maxFileSizeBytes
	}
}

extension ClipUploadProvider {
	static let pomfID = "pomf"
	static let snipp = ClipUploadProvider(
		id: "snipp",
		displayName: "Snipp.gg",
		summary: "Share unlisted clips with your Snipp API key. The free plan allows up to 50 MB per clip.",
		homepage: URL(string: "https://snipp.gg")!,
		endpoint: URL(string: "https://api.snipp.gg/upload")!,
		fileFieldName: "file",
		parser: .json(path: [.key("post"), .key("url")])
	)

	/// The two hosts that predate the provider list; legacy settings migrate onto these.
	static let catboxID = "catbox"
	static let litterboxID = "litterbox"

	/// Share menu order, with Pomf first when enabled.
	static let providers: [ClipUploadProvider] = [
		ClipUploadProvider(
			id: pomfID,
			displayName: "Pomf.lain.la",
			summary: "Public, permanent hosting for clips up to 1 GiB.",
			homepage: URL(string: "https://pomf.lain.la")!,
			endpoint: URL(string: "https://pomf2.lain.la/upload.php")!,
			fileFieldName: "files[]",
			parser: .json(path: [.key("files"), .index(0), .key("url")]),
			maxFileSizeBytes: 1_024 * 1_024 * 1_024
		),
		ClipUploadProvider(
			id: catboxID,
			displayName: "Catbox.moe",
			summary: "Permanent hosting, up to 200 MB.",
			homepage: URL(string: "https://catbox.moe")!,
			endpoint: URL(string: "https://catbox.moe/user/api.php")!,
			fileFieldName: "fileToUpload",
			staticFields: ["reqtype": "fileupload"],
			parser: .plainText,
			maxFileSizeBytes: 200 * 1_000_000
		),
		snipp,
	]

	static func provider(id: String) -> ClipUploadProvider? {
		providers.first { $0.id == id }
	}
}
