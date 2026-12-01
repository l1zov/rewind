import AVFoundation
import Foundation
import SQLite3

@MainActor
final class ClipLibrary: ObservableObject {
	@Published private(set) var clips: [Clip] = []
	@Published private(set) var collections: [ClipCollection] = []
	@Published private(set) var isLoading = true
	@Published private(set) var loadError: Error?

	private let store: ClipStore
	let draftsFolder: URL
	private let outputFolder: () -> URL
	private let thumbnailCache: ClipThumbnailCache?
	private let loadStartedAt = Date()
	private var loadTask: Task<Void, Never>?
	private var exportsInFlight: [UUID: Task<Clip, Error>] = [:]
	private var rendersInFlight: [UUID: Task<URL, Error>] = [:]

	init(
		store: ClipStore, draftsFolder: URL, outputFolder: @escaping () -> URL,
		thumbnailCache: ClipThumbnailCache? = nil
	) {
		self.store = store
		self.draftsFolder = draftsFolder
		self.outputFolder = outputFolder
		self.thumbnailCache = thumbnailCache
		loadTask = Task { [weak self] in
			await self?.load()
		}
	}

	deinit {
		loadTask?.cancel()
	}

	func addClip(url: URL, duration: TimeInterval, kind: Clip.Kind = .file, app: ClipSourceApp? = nil) async throws -> Clip {
		var clip = Clip(url: url, duration: duration, kind: kind, app: app)
		clip = try await store.save(clip: clip)
		clips.insert(clip, at: 0)
		return clip
	}

	func exportDraft(
		_ clip: Clip, container: CaptureContainer, name: String? = nil,
		encoding: DraftExportEncoding = .init()
	) async throws -> Clip {
		guard clip.kind == .draft else { return clip }
		if let existing = exportsInFlight[clip.id] {
			guard name == nil else { throw DraftExportError.inProgress }
			return try await existing.value
		}
		guard rendersInFlight[clip.id] == nil else { throw DraftExportError.inProgress }
		let filename = try DraftExportError.filename(
			name ?? "Rewind_\(UUID().uuidString)", container: container)
		let task = Task<Clip, Error> { [self] in
			try await exportDraftNow(clip, filename: filename, container: container, encoding: encoding)
		}
		exportsInFlight[clip.id] = task
		defer { exportsInFlight[clip.id] = nil }
		return try await task.value
	}

	private func exportDraftNow(
		_ clip: Clip, filename: String, container: CaptureContainer, encoding: DraftExportEncoding
	) async throws -> Clip {
		let folder = outputFolder()
		let destination = folder.appendingPathComponent(filename)
		let fm = FileManager.default
		let cachedRender = DraftRender.load(from: clip.url)?.url
		let replacesCachedRender = cachedRender?.standardizedFileURL == destination.standardizedFileURL
		guard replacesCachedRender || !fm.fileExists(atPath: destination.path) else {
			throw DraftExportError.nameInUse
		}
		let staging = folder.appendingPathComponent(".Rewind-export-\(UUID().uuidString).\(container.fileExtension)")

		let draft = try ClipDraft.load(from: clip.url)
		try await render(draft, in: clip.url, container: container, encoding: encoding, to: staging)
		defer { try? fm.removeItem(at: staging) }

		let duration = (try? await AVURLAsset(url: staging).load(.duration).seconds) ?? draft.duration
		guard var rendered = clips.first(where: { $0.id == clip.id }),
		      rendered.kind == .draft, rendered.url == clip.url,
		      (try? ClipDraft.load(from: clip.url)) == draft else {
			throw DraftExportError.draftChanged
		}
		if let cachedRender {
			try? fm.removeItem(at: cachedRender)
		}
		do {
			try fm.moveItem(at: staging, to: destination)
		} catch let error as CocoaError where error.code == .fileWriteFileExists {
			throw DraftExportError.nameInUse
		}

		rendered.kind = .file
		rendered.url = destination
		rendered.name = nil
		rendered.duration = duration.isFinite && duration > 0 ? duration : draft.duration
		do {
			rendered = try await store.save(clip: rendered)
		} catch {
			try? fm.removeItem(at: destination)
			throw error
		}
		if let idx = clips.firstIndex(where: { $0.id == rendered.id }) {
			clips[idx] = rendered
		}
		thumbnailCache?.invalidate(clipID: clip.id)
		do {
			try FileManager.default.removeItem(at: clip.url)
		} catch {
			AppLog.error(.library, "Exported clip but failed to remove draft folder:", error)
		}
		return rendered
	}

	func renderedFile(for clip: Clip, container: CaptureContainer) async throws -> URL {
		guard clip.kind == .draft else { return clip.url }
		if let existing = rendersInFlight[clip.id] { return try await existing.value }
		guard exportsInFlight[clip.id] == nil else { throw DraftExportError.inProgress }
		let task = Task<URL, Error> { [self] in
			try await renderNow(clip, container: container)
		}
		rendersInFlight[clip.id] = task
		defer { rendersInFlight[clip.id] = nil }
		return try await task.value
	}

	private func renderNow(_ clip: Clip, container: CaptureContainer) async throws -> URL {
		let draft = try ClipDraft.load(from: clip.url)
		let previous = DraftRender.load(from: clip.url)
		if let previous, previous.isCurrent(for: draft, container: container) { return previous.url }

		let fm = FileManager.default
		let folder = outputFolder()
		let staging = folder.appendingPathComponent(".Rewind-export-\(UUID().uuidString).\(container.fileExtension)")
		try await render(draft, in: clip.url, container: container, encoding: .init(), to: staging)
		defer { try? fm.removeItem(at: staging) }

		guard clips.contains(where: { $0.id == clip.id && $0.kind == .draft && $0.url == clip.url }),
		      (try? ClipDraft.load(from: clip.url)) == draft else {
			throw DraftExportError.draftChanged
		}
		let destination: URL
		if let previous, previous.url.pathExtension == container.fileExtension,
		   previous.url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL,
		   fm.fileExists(atPath: previous.url.path) {
			try ClipFileReplacer.replace(at: previous.url, with: staging)
			destination = previous.url
		} else {
			if let previous { try? fm.removeItem(at: previous.url) }
			destination = try Self.moveToUnusedName(
				staging, in: folder, stem: clips.first { $0.id == clip.id }?.title ?? clip.title, fileExtension: container.fileExtension)
		}
		try DraftRender(url: destination, source: draft).write(to: clip.url)
		return destination
	}

	private func render(
		_ draft: ClipDraft, in folder: URL, container: CaptureContainer,
		encoding: DraftExportEncoding, to output: URL
	) async throws {
		let replay = try await ReplayComposition.build(segmentURLs: draft.segmentURLs(in: folder))
		let start = CMTime(seconds: draft.inPoint, preferredTimescale: 600)
		let end = CMTime(seconds: min(draft.outPoint, replay.duration.seconds), preferredTimescale: 600)
		guard end > start else { throw CaptureError.invalidDuration }
		_ = try await ReplayExporter().export(
			replay,
			timeRange: CMTimeRange(start: start, end: end),
			container: container,
			audioMix: draft.audioMix,
			outputURL: output,
			encoding: encoding)
	}

	private static func moveToUnusedName(
		_ source: URL, in folder: URL, stem: String, fileExtension: String
	) throws -> URL {
		for index in 1 ... 1000 {
			let name = index == 1 ? stem : "\(stem) \(index)"
			let destination = folder.appendingPathComponent(name).appendingPathExtension(fileExtension)
			do {
				try FileManager.default.moveItem(at: source, to: destination)
				return destination
			} catch let error as CocoaError where error.code == .fileWriteFileExists {
				continue
			}
		}
		throw DraftExportError.nameInUse
	}

	private static func sameFile(_ first: URL, _ second: URL) -> Bool {
		let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
		let firstID = try? first.resourceValues(forKeys: keys).fileResourceIdentifier
		let secondID = try? second.resourceValues(forKeys: keys).fileResourceIdentifier
		guard let firstID, let secondID else { return false }
		return firstID.isEqual(secondID)
	}

	func rename(_ clip: Clip, to newName: String) async throws -> Clip {
		guard exportsInFlight[clip.id] == nil, rendersInFlight[clip.id] == nil else {
			throw DraftExportError.inProgress
		}
		let current = clips.first { $0.id == clip.id } ?? clip
		let render = current.kind == .draft ? DraftRender.load(from: current.url) : nil
		let stem = try DraftExportError.validatedStem(
			newName, fileExtension: render?.url.pathExtension ?? current.url.pathExtension.nonEmpty ?? "mov")
		guard stem != current.title else { return current }
		let fm = FileManager.default

		switch current.kind {
		case .file:
			let destination = current.url.deletingLastPathComponent()
				.appendingPathComponent(stem)
				.appendingPathExtension(current.url.pathExtension)
			if fm.fileExists(atPath: destination.path), !Self.sameFile(current.url, destination) {
				throw DraftExportError.nameInUse
			}
			try fm.moveItem(at: current.url, to: destination)
			var updated = current
			updated.url = destination
			updated.name = nil
			do {
				updated = try await store.save(clip: updated)
			} catch {
				try? fm.moveItem(at: destination, to: current.url)
				throw error
			}
			if let index = clips.firstIndex(where: { $0.id == updated.id }) {
				clips[index] = updated
			}
			return updated

		case .draft:
			var updated = current
			updated.name = stem
			var movedRender: (from: URL, to: URL, render: DraftRender)?
			if let render, fm.fileExists(atPath: render.url.path) {
				let destination = render.url.deletingLastPathComponent()
					.appendingPathComponent(stem)
					.appendingPathExtension(render.url.pathExtension)
				if fm.fileExists(atPath: destination.path), !Self.sameFile(render.url, destination) {
					throw DraftExportError.nameInUse
				}
				try fm.moveItem(at: render.url, to: destination)
				var moved = render
				moved.url = destination
				try moved.write(to: current.url)
				movedRender = (render.url, destination, render)
			}
			do {
				updated = try await store.save(clip: updated)
			} catch {
				if let movedRender {
					try? fm.moveItem(at: movedRender.to, to: movedRender.from)
					try? movedRender.render.write(to: current.url)
				}
				throw error
			}
			if let index = clips.firstIndex(where: { $0.id == updated.id }) {
				clips[index] = updated
			}
			return updated
		}
	}

	private static func validatedCollectionName(_ name: String, existing: [ClipCollection], excluding excludedID: UUID? = nil) throws -> String {
		let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { throw ClipCollectionError.invalidName }
		guard !existing.contains(where: {
			$0.id != excludedID && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
		}) else { throw ClipCollectionError.nameInUse }
		return trimmed
	}

	func createCollection(named name: String) async throws -> ClipCollection {
		let name = try Self.validatedCollectionName(name, existing: collections)
		let collection = ClipCollection(name: name)
		try await store.save(collection: collection)
		collections.append(collection)
		collections.sort { $0.createdAt < $1.createdAt }
		return collection
	}

	func renameCollection(_ collection: ClipCollection, to name: String) async throws {
		let name = try Self.validatedCollectionName(name, existing: collections, excluding: collection.id)
		guard var updated = collections.first(where: { $0.id == collection.id }) else { return }
		updated.name = name
		try await store.save(collection: updated)
		if let index = collections.firstIndex(where: { $0.id == collection.id }) {
			collections[index] = updated
		}
	}

	func deleteCollection(_ collection: ClipCollection) async throws {
		for clip in clips where clip.collectionIDs.contains(collection.id) {
			var updated = clip
			updated.collectionIDs.removeAll { $0 == collection.id }
			updated = try await store.save(clip: updated)
			if let index = clips.firstIndex(where: { $0.id == updated.id }) {
				clips[index] = updated
			}
		}
		try await store.deleteCollection(id: collection.id)
		collections.removeAll { $0.id == collection.id }
	}

	func setClip(_ clip: Clip, in collection: ClipCollection, _ isMember: Bool) async throws -> Clip {
		var updated = clips.first { $0.id == clip.id } ?? clip
		if isMember {
			if !updated.collectionIDs.contains(collection.id) {
				updated.collectionIDs.append(collection.id)
			}
		} else {
			updated.collectionIDs.removeAll { $0 == collection.id }
		}
		guard updated != (clips.first { $0.id == clip.id } ?? clip) else { return updated }
		updated = try await store.save(clip: updated)
		if let index = clips.firstIndex(where: { $0.id == updated.id }) {
			clips[index] = updated
		}
		return updated
	}

	// manifest first: it's the source of truth for drafts
	func updateDraft(_ clip: Clip, draft: ClipDraft) async throws -> Clip {
		guard exportsInFlight[clip.id] == nil, rendersInFlight[clip.id] == nil else {
			throw DraftExportError.inProgress
		}
		try draft.write(to: clip.url)
		var updatedClip = clip
		updatedClip.duration = draft.duration
		updatedClip = try await store.save(clip: updatedClip)
		if let idx = clips.firstIndex(where: { $0.id == updatedClip.id }) {
			clips[idx] = updatedClip
		}
		thumbnailCache?.invalidate(clipID: clip.id)
		return updatedClip
	}

	func toggleFavorite(clip: Clip) {
		var updatedClip = clip
		if updatedClip.isFavorite {
			updatedClip.tags.removeAll { $0 == "favorite" }
		} else {
			updatedClip.tags.append("favorite")
		}
		
		if let idx = clips.firstIndex(where: { $0.id == updatedClip.id }) {
			clips[idx] = updatedClip
		}

		Task {
			do {
				_ = try await store.save(clip: updatedClip)
			} catch {
				AppLog.error(.library, "Unable to favorite clip:", error)
				if let idx = clips.firstIndex(where: { $0.id == updatedClip.id }) {
					clips[idx] = clip
				}
			}
		}
	}

	func deleteClip(_ clip: Clip) async {
		guard exportsInFlight[clip.id] == nil, rendersInFlight[clip.id] == nil else { return }
		do {
			try await store.delete(id: clip.id)
		} catch {
			AppLog.error(.library, "Unable to delete clip from store:", error)
			return
		}

		let fm = FileManager.default
		if clip.kind == .draft, let render = DraftRender.load(from: clip.url) {
			try? fm.removeItem(at: render.url)
		}
		if clip.url.isFileURL, fm.fileExists(atPath: clip.url.path) {
			do {
				try fm.removeItem(at: clip.url)
			} catch {
				AppLog.error(.library, "Deleted clip row but failed to remove file:", error)
			}
		}

		clips.removeAll { $0.id == clip.id }
		// Otherwise the thumbnails directory grows forever.
		thumbnailCache?.invalidate(clipID: clip.id)
	}

	private func load() async {
		isLoading = true
		loadError = nil
		do {
			clips = await pruningMissingFiles(from: try await store.fetchAll())
			do {
				collections = try await store.fetchCollections()
			} catch {
				collections = []
				AppLog.error(.library, "ClipLibrary: failed to load collections:", error)
			}
			let referenced = Set(clips.lazy
				.filter { $0.kind == .draft }
				.map { $0.url.standardizedFileURL.resolvingSymlinksInPath().path })
			// the cutoff spares folders a save created after this load started
			DraftStorage.removeUnreferenced(
				in: draftsFolder, keeping: referenced, createdBefore: loadStartedAt)
		} catch {
			loadError = error
			clips = []
			AppLog.error(.library, "ClipLibrary: failed to load clips:", error)
		}
		isLoading = false
	}

	/// True for `/Volumes/<name>/...` paths whose `/Volumes/<name>` mount point is gone.
	nonisolated static func isOnUnmountedVolume(_ url: URL) -> Bool {
		let components = url.standardizedFileURL.pathComponents
		guard components.count > 3, components[1] == "Volumes" else { return false }
		return !FileManager.default.fileExists(atPath: "/Volumes/\(components[2])")
	}

	private func pruningMissingFiles(from stored: [Clip]) async -> [Clip] {
		let fm = FileManager.default
		var surviving: [Clip] = []
		for clip in stored {
			guard clip.url.isFileURL, !fm.fileExists(atPath: clip.url.path) else {
				surviving.append(clip)
				continue
			}
			// An unmounted external drive or network share: keep the metadata and
			// favorites so they come back with the volume, and hide the clip until
			// then. A missing folder on a volume that *is* mounted was deleted, so
			// its rows are pruned like any other missing file.
			if Self.isOnUnmountedVolume(clip.url) {
				AppLog.debug(.library, "ClipLibrary: keeping clip on unmounted volume:", clip.url.path)
				continue
			}
			do {
				try await store.delete(id: clip.id)
			} catch {
				AppLog.error(.library, "ClipLibrary: failed to prune missing clip:", error)
			}
		}
		return surviving
	}

}

protocol ClipStore: Actor {
	func fetchAll() async throws -> [Clip]
	func save(clip: Clip) async throws -> Clip
	func delete(id: UUID) async throws
	func fetchCollections() async throws -> [ClipCollection]
	func save(collection: ClipCollection) async throws
	func deleteCollection(id: UUID) async throws
}

enum ClipStoreError: Error {
	case sqliteFailure(String)
}

actor SQLiteClipStore: ClipStore {
	private final class SQLiteHandle: @unchecked Sendable {
		let pointer: OpaquePointer?

		init(pointer: OpaquePointer?) {
			self.pointer = pointer
		}

		deinit {
			if let pointer {
				sqlite3_close(pointer)
			}
		}
	}

	private let dbURL: URL
	private let decoder: JSONDecoder
	private let encoder: JSONEncoder
	private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
	private let db: SQLiteHandle

	init(databaseURL: URL) {
		decoder = JSONDecoder()
		encoder = JSONEncoder()
		dbURL = databaseURL
		try? FileManager.default.createDirectory(
			at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
		let openedDB = Self.openDB(at: databaseURL)
		db = SQLiteHandle(pointer: openedDB)
		Self.createSchema(db: openedDB)
		Self.migrateSchema(db: openedDB)
	}

	init(fileManager: FileManager = .default) {
		let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
		let folder = base?.appendingPathComponent("Rewind", isDirectory: true)
			?? fileManager.temporaryDirectory.appendingPathComponent("Rewind", isDirectory: true)
		self.init(databaseURL: folder.appendingPathComponent("clips.sqlite"))
	}

	func fetchAll() async throws -> [Clip] {
		guard let db = db.pointer else { throw ClipStoreError.sqliteFailure("Database unavailable") }
		let sql = """
		SELECT id, url, created_at, duration, tags, kind, name, app_bundle_id, app_name, collection_ids
		FROM clips
		ORDER BY created_at DESC;
		"""
		var statement: OpaquePointer?
		guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
			throw ClipStoreError.sqliteFailure(sqliteErrorMessage(db))
		}
		defer { sqlite3_finalize(statement) }

		var results: [Clip] = []
		while sqlite3_step(statement) == SQLITE_ROW {
			guard let idText = sqlite3_column_text(statement, 0),
			      let urlText = sqlite3_column_text(statement, 1)
			else {
				continue
			}
			let idString = String(cString: idText)
			let urlString = String(cString: urlText)
			let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
			let duration = sqlite3_column_double(statement, 3)
			let tagsString = sqlite3_column_text(statement, 4).map { String(cString: $0) } ?? "[]"

			guard let id = UUID(uuidString: idString),
			      let url = URL(string: urlString)
			else {
				continue
			}
			let tagsData = Data(tagsString.utf8)
			let tags = (try? decoder.decode([String].self, from: tagsData)) ?? []
			let kind = sqlite3_column_text(statement, 5)
				.flatMap { Clip.Kind(rawValue: String(cString: $0)) } ?? .file
			let customName = sqlite3_column_text(statement, 6).map { String(cString: $0) }
			let appBundleID = sqlite3_column_text(statement, 7).map { String(cString: $0) }
			let appName = sqlite3_column_text(statement, 8).map { String(cString: $0) }
			let collectionIDsString = sqlite3_column_text(statement, 9).map { String(cString: $0) } ?? "[]"
			let collectionIDs = ((try? decoder.decode([String].self, from: Data(collectionIDsString.utf8))) ?? [])
				.compactMap(UUID.init(uuidString:))
			let app = appBundleID.flatMap { bundleID in
				appName.map { ClipSourceApp(bundleID: bundleID, name: $0) }
			}
			results.append(Clip(
				id: id, url: url, createdAt: createdAt, duration: duration, tags: tags, kind: kind,
				name: customName, app: app, collectionIDs: collectionIDs))
		}
		return results
	}

	func save(clip: Clip) async throws -> Clip {
		guard let db = db.pointer else { throw ClipStoreError.sqliteFailure("Database unavailable") }
		let sql = """
		INSERT OR REPLACE INTO clips (id, url, created_at, duration, tags, kind, name, app_bundle_id, app_name, collection_ids)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
		"""
		var statement: OpaquePointer?
		guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
			throw ClipStoreError.sqliteFailure(sqliteErrorMessage(db))
		}
		defer { sqlite3_finalize(statement) }

		let tagsData = (try? encoder.encode(clip.tags)) ?? Data("[]".utf8)
		let tagsString = String(decoding: tagsData, as: UTF8.self)

		bindText(statement, 1, clip.id.uuidString)
		bindText(statement, 2, clip.url.absoluteString)
		sqlite3_bind_double(statement, 3, clip.createdAt.timeIntervalSince1970)
		sqlite3_bind_double(statement, 4, clip.duration)
		bindText(statement, 5, tagsString)
		bindText(statement, 6, clip.kind.rawValue)
		bindOptionalText(statement, 7, clip.name)
		bindOptionalText(statement, 8, clip.app?.bundleID)
		bindOptionalText(statement, 9, clip.app?.name)
		let collectionData = (try? encoder.encode(clip.collectionIDs.map(\.uuidString))) ?? Data("[]".utf8)
		bindText(statement, 10, String(decoding: collectionData, as: UTF8.self))

		guard sqlite3_step(statement) == SQLITE_DONE else {
			throw ClipStoreError.sqliteFailure(sqliteErrorMessage(db))
		}
		return clip
	}

	func delete(id: UUID) async throws {
		guard let db = db.pointer else { throw ClipStoreError.sqliteFailure("Database unavailable") }
		let sql = "DELETE FROM clips WHERE id = ?;"
		var statement: OpaquePointer?
		guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
			throw ClipStoreError.sqliteFailure(sqliteErrorMessage(db))
		}
		defer { sqlite3_finalize(statement) }

		bindText(statement, 1, id.uuidString)

		guard sqlite3_step(statement) == SQLITE_DONE else {
			throw ClipStoreError.sqliteFailure(sqliteErrorMessage(db))
		}
	}

	func fetchCollections() async throws -> [ClipCollection] {
		guard let db = db.pointer else { throw ClipStoreError.sqliteFailure("Database unavailable") }
		let sql = "SELECT id, name, created_at FROM collections ORDER BY created_at ASC;"
		var statement: OpaquePointer?
		guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
			throw ClipStoreError.sqliteFailure(sqliteErrorMessage(db))
		}
		defer { sqlite3_finalize(statement) }
		var results: [ClipCollection] = []
		while sqlite3_step(statement) == SQLITE_ROW {
			guard let idText = sqlite3_column_text(statement, 0),
			      let nameText = sqlite3_column_text(statement, 1),
			      let id = UUID(uuidString: String(cString: idText)) else { continue }
			results.append(ClipCollection(
				id: id,
				name: String(cString: nameText),
				createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))))
		}
		return results
	}

	func save(collection: ClipCollection) async throws {
		guard let db = db.pointer else { throw ClipStoreError.sqliteFailure("Database unavailable") }
		let sql = "INSERT OR REPLACE INTO collections (id, name, created_at) VALUES (?, ?, ?);"
		var statement: OpaquePointer?
		guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
			throw ClipStoreError.sqliteFailure(sqliteErrorMessage(db))
		}
		defer { sqlite3_finalize(statement) }
		bindText(statement, 1, collection.id.uuidString)
		bindText(statement, 2, collection.name)
		sqlite3_bind_double(statement, 3, collection.createdAt.timeIntervalSince1970)
		guard sqlite3_step(statement) == SQLITE_DONE else {
			throw ClipStoreError.sqliteFailure(sqliteErrorMessage(db))
		}
	}

	func deleteCollection(id: UUID) async throws {
		guard let db = db.pointer else { throw ClipStoreError.sqliteFailure("Database unavailable") }
		let sql = "DELETE FROM collections WHERE id = ?;"
		var statement: OpaquePointer?
		guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
			throw ClipStoreError.sqliteFailure(sqliteErrorMessage(db))
		}
		defer { sqlite3_finalize(statement) }
		bindText(statement, 1, id.uuidString)
		guard sqlite3_step(statement) == SQLITE_DONE else {
			throw ClipStoreError.sqliteFailure(sqliteErrorMessage(db))
		}
	}

	private static func openDB(at url: URL) -> OpaquePointer? {
		var openedDB: OpaquePointer?
		if sqlite3_open_v2(url.path, &openedDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) != SQLITE_OK {
			return nil
		}
		return openedDB
	}

	private static func createSchema(db: OpaquePointer?) {
		guard let db else { return }
		let sql = """
		CREATE TABLE IF NOT EXISTS clips (
		  id TEXT PRIMARY KEY,
		  url TEXT NOT NULL,
		  created_at REAL NOT NULL,
		  duration REAL NOT NULL,
		  tags TEXT NOT NULL,
		  kind TEXT NOT NULL DEFAULT 'file',
		  name TEXT,
		  app_bundle_id TEXT,
		  app_name TEXT,
		  collection_ids TEXT NOT NULL DEFAULT '[]'
		);
		CREATE INDEX IF NOT EXISTS clips_created_at_idx ON clips(created_at DESC);
		CREATE TABLE IF NOT EXISTS collections (
		  id TEXT PRIMARY KEY,
		  name TEXT NOT NULL,
		  created_at REAL NOT NULL
		);
		"""
		sqlite3_exec(db, sql, nil, nil, nil)
	}

	private static func migrateSchema(db: OpaquePointer?) {
		guard let db else { return }
		var statement: OpaquePointer?
		guard sqlite3_prepare_v2(db, "PRAGMA table_info(clips)", -1, &statement, nil) == SQLITE_OK else {
			return
		}
		defer { sqlite3_finalize(statement) }
		var columns = Set<String>()
		while sqlite3_step(statement) == SQLITE_ROW {
			if let name = sqlite3_column_text(statement, 1) {
				columns.insert(String(cString: name))
			}
		}
		let migrations = [
			("kind", "ALTER TABLE clips ADD COLUMN kind TEXT NOT NULL DEFAULT 'file'"),
			("name", "ALTER TABLE clips ADD COLUMN name TEXT"),
			("app_bundle_id", "ALTER TABLE clips ADD COLUMN app_bundle_id TEXT"),
			("app_name", "ALTER TABLE clips ADD COLUMN app_name TEXT"),
			("collection_ids", "ALTER TABLE clips ADD COLUMN collection_ids TEXT NOT NULL DEFAULT '[]'"),
		]
		for (column, sql) in migrations where !columns.contains(column) {
			sqlite3_exec(db, sql, nil, nil, nil)
		}
	}

	private func sqliteErrorMessage(_ db: OpaquePointer?) -> String {
		guard let message = sqlite3_errmsg(db) else { return "SQLite error" }
		return String(cString: message)
	}

	private func bindText(_ statement: OpaquePointer?, _ index: Int32, _ value: String) {
		_ = value.withCString { ptr in
			sqlite3_bind_text(statement, index, ptr, -1, sqliteTransient)
		}
	}

	private func bindOptionalText(_ statement: OpaquePointer?, _ index: Int32, _ value: String?) {
		if let value {
			bindText(statement, index, value)
		} else {
			sqlite3_bind_null(statement, index)
		}
	}
}

private extension String {
	var nonEmpty: String? { isEmpty ? nil : self }
}
