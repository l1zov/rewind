import Foundation

struct ClipCollection: Identifiable, Codable, Hashable {
	let id: UUID
	var name: String
	let createdAt: Date

	init(id: UUID = UUID(), name: String, createdAt: Date = Date()) {
		self.id = id
		self.name = name
		self.createdAt = createdAt
	}
}

enum ClipCollectionError: LocalizedError {
	case invalidName
	case nameInUse

	var errorDescription: String? {
		switch self {
		case .invalidName: "Enter a collection name."
		case .nameInUse: "A collection with that name already exists."
		}
	}
}
