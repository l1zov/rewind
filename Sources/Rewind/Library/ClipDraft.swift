import Foundation

struct ClipDraft: Codable, Equatable {
	var segmentFileNames: [String]
	var inPoint: TimeInterval
	var outPoint: TimeInterval
	var audioRoles: [ExportAudioMix.Role]
	var desktopVolume: Double
	var microphoneVolume: Double
	var desktopMuted: Bool
	var microphoneMuted: Bool

	static let manifestFileName = "project.json"

	static func load(from folder: URL) throws -> ClipDraft {
		let data = try Data(contentsOf: folder.appendingPathComponent(manifestFileName))
		return try JSONDecoder().decode(ClipDraft.self, from: data)
	}

	func write(to folder: URL) throws {
		let data = try JSONEncoder().encode(self)
		try data.write(to: folder.appendingPathComponent(Self.manifestFileName), options: .atomic)
	}

	func segmentURLs(in folder: URL) -> [URL] {
		segmentFileNames.map { folder.appendingPathComponent($0) }
	}

	var audioMix: ExportAudioMix {
		ExportAudioMix(
			roles: audioRoles,
			desktopVolume: desktopMuted ? 0 : desktopVolume,
			microphoneVolume: microphoneMuted ? 0 : microphoneVolume)
	}

	var duration: TimeInterval { outPoint - inPoint }
}

struct DraftRender: Codable, Equatable {
	var url: URL
	var source: ClipDraft

	static let fileName = "render.json"

	static func load(from folder: URL) -> DraftRender? {
		guard let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)) else { return nil }
		return try? JSONDecoder().decode(DraftRender.self, from: data)
	}

	func write(to folder: URL) throws {
		let data = try JSONEncoder().encode(self)
		try data.write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
	}

	func isCurrent(for draft: ClipDraft, container: CaptureContainer) -> Bool {
		source == draft && url.pathExtension == container.fileExtension
			&& FileManager.default.fileExists(atPath: url.path)
	}
}

enum DraftStorage {
	static var defaultFolder: URL {
		let fileManager = FileManager.default
		let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
		let folder = base?.appendingPathComponent("Rewind", isDirectory: true)
			?? fileManager.temporaryDirectory.appendingPathComponent("Rewind", isDirectory: true)
		return folder.appendingPathComponent("Projects", isDirectory: true)
	}

	@discardableResult
	static func removeUnreferenced(in folder: URL, keeping referenced: Set<String>, createdBefore cutoff: Date) -> Int {
		let fileManager = FileManager.default
		guard let urls = try? fileManager.contentsOfDirectory(
			at: folder, includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey])
		else { return 0 }
		var removed = 0
		for url in urls {
			let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .creationDateKey])
			guard values?.isDirectory == true,
				!referenced.contains(url.resolvingSymlinksInPath().path),
				let created = values?.creationDate, created < cutoff
			else { continue }
			if (try? fileManager.removeItem(at: url)) != nil { removed += 1 }
		}
		return removed
	}

	@discardableResult
	static func removeIncomplete(in folder: URL = defaultFolder) -> Int {
		let fileManager = FileManager.default
		guard let urls = try? fileManager.contentsOfDirectory(
			at: folder, includingPropertiesForKeys: [.isDirectoryKey])
		else { return 0 }
		var removed = 0
		for url in urls {
			var isDirectory: ObjCBool = false
			guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
				isDirectory.boolValue,
				!fileManager.fileExists(
					atPath: url.appendingPathComponent(ClipDraft.manifestFileName).path)
			else { continue }
			if (try? fileManager.removeItem(at: url)) != nil { removed += 1 }
		}
		return removed
	}
}
