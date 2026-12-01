import Foundation

struct ClipSourceApp: Codable, Hashable {
	var bundleID: String
	var name: String
}

struct Clip: Identifiable, Codable, Equatable {
	enum Kind: String, Codable {
		case file
		case draft = "project"
	}

	let id: UUID
	// a .draft's url is its folder
	var url: URL
	let createdAt: Date
	var duration: TimeInterval
	var tags: [String]
	var kind: Kind
	var name: String?
	var app: ClipSourceApp?
	var collectionIDs: [UUID]

	var isFavorite: Bool { tags.contains("favorite") }

	var title: String {
		if let name { return name }
		return switch kind {
		case .file: url.deletingPathExtension().lastPathComponent
		case .draft: "Rewind \(Self.draftTitleFormatter.string(from: createdAt))"
		}
	}

	private static let draftTitleFormatter: DateFormatter = {
		let formatter = DateFormatter()
		formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
		formatter.timeZone = .autoupdatingCurrent
		return formatter
	}()

	init(id: UUID, url: URL, createdAt: Date, duration: TimeInterval, tags: [String] = [], kind: Kind = .file, name: String? = nil, app: ClipSourceApp? = nil, collectionIDs: [UUID] = []) {
		self.id = id
		self.url = url
		self.createdAt = createdAt
		self.duration = duration
		self.tags = tags
		self.kind = kind
		self.name = name
		self.app = app
		self.collectionIDs = collectionIDs
	}

	init(url: URL, duration: TimeInterval, tags: [String] = [], kind: Kind = .file, name: String? = nil, app: ClipSourceApp? = nil, collectionIDs: [UUID] = []) {
		id = UUID()
		self.url = url
		createdAt = Date()
		self.duration = duration
		self.tags = tags
		self.kind = kind
		self.name = name
		self.app = app
		self.collectionIDs = collectionIDs
	}
}
