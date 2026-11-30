import Foundation

enum DraftExportError: LocalizedError {
	case invalidName
	case nameInUse
	case draftChanged
	case inProgress

	var errorDescription: String? {
		switch self {
		case .invalidName: "Enter a filename without slashes, colons, or a leading dot."
		case .nameInUse: "A file with that name already exists. Choose another name."
		case .draftChanged: "The draft changed during export. Try exporting again."
		case .inProgress: "This draft is already being exported."
		}
	}

	static func filename(_ name: String, container: CaptureContainer) throws -> String {
		let fileExtension = ".\(container.fileExtension)"
		var stem = name.trimmingCharacters(in: .whitespacesAndNewlines)
		if stem.lowercased().hasSuffix(fileExtension) {
			stem = String(stem.dropLast(fileExtension.count)).trimmingCharacters(in: .whitespaces)
		}
		let invalidCharacters = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))
		let filename = stem + fileExtension
		guard !stem.isEmpty, !stem.hasPrefix("."), stem.rangeOfCharacter(from: invalidCharacters) == nil,
		      filename.utf8.count <= 255 else {
			throw Self.invalidName
		}
		return filename
	}
}
