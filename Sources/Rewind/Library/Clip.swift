import Foundation

struct Clip: Identifiable, Codable {
	enum Kind: String, Codable {
		case file
		case project
	}

	let id: UUID
	// a .project's url is its folder
	let url: URL
	let createdAt: Date
	let duration: TimeInterval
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
