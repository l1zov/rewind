import Foundation

/// A file host that accepts an anonymous multipart POST — no account, no API key —
/// and answers with a link to the uploaded clip.
///
/// Every host below was checked against its live endpoint before being added, so
/// adding another one is normally just one more entry in `providers`.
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
	/// The two hosts that predate the provider list; legacy settings migrate onto these.
	static let catboxID = "catbox"
	static let litterboxID = "litterbox"

	/// Ordered longest-lived first, so the most useful choice sits at the top of the menu.
	static let providers: [ClipUploadProvider] = [
		ClipUploadProvider(
			id: catboxID,
			displayName: "Catbox.moe",
			summary: "Permanent hosting, up to 200 MB. Links play inline in Discord.",
			homepage: URL(string: "https://catbox.moe")!,
			endpoint: URL(string: "https://catbox.moe/user/api.php")!,
			fileFieldName: "fileToUpload",
			staticFields: ["reqtype": "fileupload"],
			parser: .plainText,
			maxFileSizeBytes: 200 * 1_000_000
		),
		ClipUploadProvider(
			id: "x0at",
			displayName: "x0.at",
			summary: "Temporary hosting; smaller clips are kept longer.",
			homepage: URL(string: "https://x0.at")!,
			endpoint: URL(string: "https://x0.at")!,
			fileFieldName: "file",
			parser: .plainText
		),
		ClipUploadProvider(
			id: "uguu",
			displayName: "uguu.se",
			summary: "Deleted after 3 hours, up to 128 MB.",
			homepage: URL(string: "https://uguu.se")!,
			endpoint: URL(string: "https://uguu.se/upload")!,
			fileFieldName: "files[]",
			parser: .json(path: [.key("files"), .index(0), .key("url")]),
			maxFileSizeBytes: 128 * 1_024 * 1_024
		),
	]

	static func provider(id: String) -> ClipUploadProvider? {
		providers.first { $0.id == id }
	}
}
