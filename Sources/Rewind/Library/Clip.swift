import Foundation

struct Clip: Identifiable, Codable {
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

	var isFavorite: Bool { tags.contains("favorite") }

	init(id: UUID, url: URL, createdAt: Date, duration: TimeInterval, tags: [String] = [], kind: Kind = .file) {
		self.id = id
		self.url = url
		self.createdAt = createdAt
		self.duration = duration
		self.tags = tags
		self.kind = kind
	}

	init(url: URL, duration: TimeInterval, tags: [String] = [], kind: Kind = .file) {
		id = UUID()
		self.url = url
		createdAt = Date()
		self.duration = duration
		self.tags = tags
		self.kind = kind
	}
}
