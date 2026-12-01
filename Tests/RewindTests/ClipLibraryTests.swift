import AVFoundation
import Foundation
@testable import Rewind
import XCTest

private actor TestClipStore: ClipStore {
	private let fetchResult: Result<[Clip], Error>
	private var saved: [Clip] = []
	private var deleted: [UUID] = []
	private var collections: [ClipCollection] = []

	init(fetchResult: Result<[Clip], Error>) {
		self.fetchResult = fetchResult
	}

	func fetchAll() async throws -> [Clip] {
		try fetchResult.get()
	}

	func save(clip: Clip) async throws -> Clip {
		saved.append(clip)
		return clip
	}

	func delete(id: UUID) async throws {
		deleted.append(id)
	}

	func fetchCollections() async throws -> [ClipCollection] {
		collections
	}

	func save(collection: ClipCollection) async throws {
		collections.removeAll { $0.id == collection.id }
		collections.append(collection)
	}

	func deleteCollection(id: UUID) async throws {
		collections.removeAll { $0.id == id }
	}

	func storedCollections() -> [ClipCollection] {
		collections
	}

	func savedClips() -> [Clip] {
		saved
	}

	func deletedIDs() -> [UUID] {
		deleted
	}
}

private enum ClipLibraryTestError: Error {
	case fetchFailed
}

@MainActor
final class ClipLibraryTests: XCTestCase {
	private func waitForLoadCompletion(_ library: ClipLibrary, timeout: TimeInterval = 1.0) async {
		let deadline = Date().addingTimeInterval(timeout)
		while library.isLoading, Date() < deadline {
			try? await Task.sleep(nanoseconds: 10_000_000)
		}
		XCTAssertFalse(library.isLoading, "Expected initial clip load to complete")
	}

	private func makeClipFile() throws -> URL {
		try makeClipFile(in: makeTempFolder())
	}

	private func makeTempFolder() throws -> URL {
		let folder = FileManager.default.temporaryDirectory
			.appendingPathComponent("ClipLibraryTests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		addTeardownBlock { try FileManager.default.removeItem(at: folder) }
		return folder
	}

	private func makeLibrary(store: TestClipStore, in root: URL? = nil, draftsFolder: URL? = nil) throws -> ClipLibrary {
		let scratch = try (root ?? makeTempFolder())
		return ClipLibrary(
			store: store, draftsFolder: draftsFolder ?? scratch.appendingPathComponent("Drafts", isDirectory: true),
			outputFolder: { scratch.appendingPathComponent("Exports", isDirectory: true) })
	}

	private func exportsFolder(in root: URL) -> URL {
		root.appendingPathComponent("Exports", isDirectory: true)
	}

	private func makeClipFile(in folder: URL) throws -> URL {
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		let url = folder.appendingPathComponent("ClipLibraryTests-\(UUID().uuidString).mov")
		FileManager.default.createFile(atPath: url.path, contents: Data([1, 2, 3]))
		return url
	}

	func testInitLoadsClipsFromStore() async throws {
		let fileURL = try makeClipFile()
		defer { try? FileManager.default.removeItem(at: fileURL) }
		let expectedClip = Clip(url: fileURL, duration: 12)
		let store = TestClipStore(fetchResult: .success([expectedClip]))

		let library = try makeLibrary(store: store)
		await waitForLoadCompletion(library)

		XCTAssertNil(library.loadError)
		XCTAssertEqual(library.clips.count, 1)
		XCTAssertEqual(library.clips.first?.id, expectedClip.id)
		XCTAssertEqual(library.clips.first?.url, expectedClip.url)
		let deleted = await store.deletedIDs()
		XCTAssertTrue(deleted.isEmpty)
	}

	func testInitPrunesClipsWhoseFileIsMissing() async throws {
		let presentURL = try makeClipFile()
		defer { try? FileManager.default.removeItem(at: presentURL) }
		let presentClip = Clip(url: presentURL, duration: 10)
		let missingClip = Clip(url: URL(fileURLWithPath: "/tmp/does-not-exist-\(UUID().uuidString).mov"), duration: 8)
		let store = TestClipStore(fetchResult: .success([presentClip, missingClip]))

		let library = try makeLibrary(store: store)
		await waitForLoadCompletion(library)

		XCTAssertNil(library.loadError)
		XCTAssertEqual(library.clips.map(\.id), [presentClip.id])
		let deleted = await store.deletedIDs()
		XCTAssertEqual(deleted, [missingClip.id])
	}

	func testInitDoesNotPruneClipsWhoseFolderIsUnreachable() async throws {
		let presentURL = try makeClipFile()
		defer { try? FileManager.default.removeItem(at: presentURL) }
		let presentClip = Clip(url: presentURL, duration: 10)
		// An unmounted external drive: the whole parent folder is gone, not just the file.
		let offlineClip = Clip(
			url: URL(fileURLWithPath: "/Volumes/RewindTestOffline-\(UUID().uuidString)/clip.mov"), duration: 8)
		let store = TestClipStore(fetchResult: .success([presentClip, offlineClip]))

		let library = try makeLibrary(store: store)
		await waitForLoadCompletion(library)

		XCTAssertEqual(library.clips.map(\.id), [presentClip.id])
		let deleted = await store.deletedIDs()
		XCTAssertTrue(deleted.isEmpty, "Metadata for an unreachable folder must be kept for when it returns")
	}

	func testInitPrunesClipsWhoseFolderWasDeletedOnAMountedVolume() async throws {
		let presentURL = try makeClipFile()
		defer { try? FileManager.default.removeItem(at: presentURL) }
		let presentClip = Clip(url: presentURL, duration: 10)
		// The user deleted the old clips folder; the volume it was on is still there.
		let orphan = Clip(
			url: URL(fileURLWithPath: "/tmp/RewindDeletedFolder-\(UUID().uuidString)/clip.mov"), duration: 8)
		let store = TestClipStore(fetchResult: .success([presentClip, orphan]))

		let library = try makeLibrary(store: store)
		await waitForLoadCompletion(library)

		XCTAssertEqual(library.clips.map(\.id), [presentClip.id])
		let deleted = await store.deletedIDs()
		XCTAssertEqual(deleted, [orphan.id], "Rows for a deleted folder on a mounted volume must not linger forever")
	}

	func testInitSetsLoadErrorWhenFetchFails() async throws {
		let store = TestClipStore(fetchResult: .failure(ClipLibraryTestError.fetchFailed))

		let library = try makeLibrary(store: store)
		await waitForLoadCompletion(library)

		XCTAssertTrue(library.clips.isEmpty)
		XCTAssertNotNil(library.loadError)
	}

	func testSuccessfulLoadSweepsUnreferencedDraftFolders() async throws {
		let root = try makeTempFolder()
		let draftsDir = root.appendingPathComponent("Drafts", isDirectory: true)
		let referenced = draftsDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
		let orphan = draftsDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
		let otherDraft = root.appendingPathComponent("OtherDrafts", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
		for folder in [referenced, orphan, otherDraft] {
			try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
			try Data("{}".utf8).write(to: folder.appendingPathComponent(ClipDraft.manifestFileName))
		}
		let clip = Clip(url: referenced, duration: 5, kind: .draft)
		let store = TestClipStore(fetchResult: .success([clip]))

		let library = try makeLibrary(store: store, draftsFolder: draftsDir)
		await waitForLoadCompletion(library)

		XCTAssertNil(library.loadError)
		XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
		XCTAssertTrue(FileManager.default.fileExists(atPath: referenced.path))
		XCTAssertTrue(FileManager.default.fileExists(atPath: otherDraft.path))
		XCTAssertEqual(library.clips.map(\.id), [clip.id])
	}

	func testFailedLoadLeavesDraftFoldersAlone() async throws {
		let draftsDir = try makeTempFolder()
		let orphan = draftsDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
		let store = TestClipStore(fetchResult: .failure(ClipLibraryTestError.fetchFailed))

		let library = try makeLibrary(store: store, draftsFolder: draftsDir)
		await waitForLoadCompletion(library)

		XCTAssertNotNil(library.loadError)
		XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path),
			"A failed fetch must not sweep: with no rows, every folder looks unreferenced")
	}

	func testDeleteClipRemovesFileRowAndPublishedEntry() async throws {
		let fileURL = try makeClipFile()
		defer { try? FileManager.default.removeItem(at: fileURL) }
		let clip = Clip(url: fileURL, duration: 5)
		let store = TestClipStore(fetchResult: .success([clip]))

		let library = try makeLibrary(store: store)
		await waitForLoadCompletion(library)
		XCTAssertEqual(library.clips.count, 1)

		await library.deleteClip(clip)

		XCTAssertTrue(library.clips.isEmpty)
		XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
		let deleted = await store.deletedIDs()
		XCTAssertEqual(deleted, [clip.id])
	}

	func testAddClipStoresGivenURLUnchanged() async throws {
		let folder = try makeTempFolder()
		let store = TestClipStore(fetchResult: .success([]))
		let library = try makeLibrary(store: store)
		await waitForLoadCompletion(library)

		let sourceURL = try makeClipFile(in: folder)

		let clip = try await library.addClip(url: sourceURL, duration: 27.5)

		XCTAssertEqual(clip.url, sourceURL, "The library records the clip where the exporter wrote it")
		XCTAssertEqual(clip.duration, 27.5)
		XCTAssertTrue(FileManager.default.fileExists(atPath: sourceURL.path))
		XCTAssertEqual(library.clips.count, 1)
		XCTAssertEqual(library.clips.first?.id, clip.id)

		let saved = await store.savedClips()
		XCTAssertEqual(saved.count, 1)
		XCTAssertEqual(saved.first?.id, clip.id)
		XCTAssertEqual(saved.first?.duration, 27.5)
	}

	func testDeleteDraftClipRemovesTheWholeFolder() async throws {
		let folder = try makeTempFolder()
		let draftFolder = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: draftFolder, withIntermediateDirectories: true)
		try Data("segment".utf8).write(to: draftFolder.appendingPathComponent("segment-000.mov"))
		try Data("{}".utf8).write(to: draftFolder.appendingPathComponent(ClipDraft.manifestFileName))
		let clip = Clip(url: draftFolder, duration: 5, kind: .draft)
		let store = TestClipStore(fetchResult: .success([clip]))

		let library = try makeLibrary(store: store)
		await waitForLoadCompletion(library)
		XCTAssertEqual(library.clips.count, 1, "A draft clip's folder counts as its file")

		await library.deleteClip(clip)

		XCTAssertTrue(library.clips.isEmpty)
		XCTAssertFalse(FileManager.default.fileExists(atPath: draftFolder.path))
		let deleted = await store.deletedIDs()
		XCTAssertEqual(deleted, [clip.id])
	}

	func testUpdateDraftWritesManifestAndRefreshesRow() async throws {
		let folder = try makeTempFolder()
		let draftFolder = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: draftFolder, withIntermediateDirectories: true)
		var draft = ClipDraft(
			segmentFileNames: ["segment-000.mov"],
			inPoint: 0, outPoint: 20,
			audioRoles: [.desktop],
			desktopVolume: 1, microphoneVolume: 1,
			desktopMuted: false, microphoneMuted: false)
		try draft.write(to: draftFolder)
		let clip = Clip(url: draftFolder, duration: 20, kind: .draft)
		let store = TestClipStore(fetchResult: .success([clip]))

		let library = try makeLibrary(store: store)
		await waitForLoadCompletion(library)

		draft.inPoint = 3
		draft.outPoint = 12
		draft.desktopMuted = true
		let updated = try await library.updateDraft(clip, draft: draft)

		let onDisk = try ClipDraft.load(from: draftFolder)
		XCTAssertEqual(onDisk, draft)
		XCTAssertEqual(updated.duration, 9)
		let saved = await store.savedClips()
		XCTAssertEqual(saved.count, 1)
		XCTAssertEqual(saved.first?.duration, 9)
		XCTAssertEqual(library.clips.count, 1)
		XCTAssertEqual(library.clips.first?.duration, 9)
	}

	// - exportDraft ---

	private func clipsFolderContents(in root: URL) throws -> Set<String> {
		let folder = exportsFolder(in: root)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		return Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
	}

	/// Real 2-track draft folder in `directory`; the library gets an empty temp
	/// draftsFolder so the load-time sweep can't touch the fixture.
	private func makeDraftFixture(
		in directory: URL, inPoint: Double = 1, outPoint: Double = 4,
		desktopMuted: Bool = false, microphoneMuted: Bool = false,
		tags: [String] = []
	) async throws -> (clip: Clip, library: ClipLibrary, store: TestClipStore, folder: URL) {
		let segment = try await TestMedia.makeSegment(
			in: directory, desktopAmplitude: 0.5, micAmplitude: 0.5)
		let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		try FileManager.default.moveItem(
			at: segment.url, to: folder.appendingPathComponent("segment-000.mov"))
		let draft = ClipDraft(
			segmentFileNames: ["segment-000.mov"],
			inPoint: inPoint, outPoint: outPoint,
			audioRoles: [.desktop, .microphone],
			desktopVolume: 1, microphoneVolume: 1,
			desktopMuted: desktopMuted, microphoneMuted: microphoneMuted)
		try draft.write(to: folder)
		let clip = Clip(url: folder, duration: draft.duration, tags: tags, kind: .draft)
		let store = TestClipStore(fetchResult: .success([clip]))
		let library = try makeLibrary(store: store, in: directory)
		await waitForLoadCompletion(library)
		return (clip, library, store, folder)
	}

	func testExportDraftRendersMutedMixAndRemovesFolder() async throws {
		let folder = try makeTempFolder()
		let (clip, library, store, draftFolder) = try await makeDraftFixture(
			in: folder, desktopMuted: true, tags: ["favorite"])

		let exported = try await library.exportDraft(clip, container: .mov)
		defer { try? FileManager.default.removeItem(at: exported.url) }

		XCTAssertEqual(exported.id, clip.id)
		XCTAssertEqual(exported.createdAt, clip.createdAt)
		XCTAssertEqual(exported.kind, .file)
		XCTAssertEqual(exported.tags, ["favorite"])
		XCTAssertTrue(FileManager.default.fileExists(atPath: exported.url.path))

		let asset = AVURLAsset(url: exported.url)
		let audioTracks = try await asset.loadTracks(withMediaType: .audio)
		XCTAssertEqual(audioTracks.count, 1)
		let duration = try await asset.load(.duration).seconds
		XCTAssertEqual(duration, 3, accuracy: 0.15)
		XCTAssertEqual(exported.duration, duration, accuracy: 0.05)
		// desktop muted: what remains is the mic tone alone (440+880 mixed would read higher)
		let level = try await TestMedia.rms(of: exported.url)
		XCTAssertEqual(level, 0.354, accuracy: 0.08)

		XCTAssertFalse(FileManager.default.fileExists(atPath: draftFolder.path))
		XCTAssertEqual(library.clips.count, 1)
		XCTAssertEqual(library.clips.first?.kind, .file)
		XCTAssertEqual(library.clips.first?.url, exported.url)
		let saved = await store.savedClips()
		XCTAssertEqual(saved.count, 1)
		XCTAssertEqual(saved.first?.kind, .file)
	}

	func testExportDraftWithBothTracksMutedYieldsSilence() async throws {
		let folder = try makeTempFolder()
		let (clip, library, _, _) = try await makeDraftFixture(
			in: folder, desktopMuted: true, microphoneMuted: true)

		let exported = try await library.exportDraft(clip, container: .mov)
		defer { try? FileManager.default.removeItem(at: exported.url) }

		let level = try await TestMedia.rms(of: exported.url)
		XCTAssertLessThan(level, 0.01)
	}

	func testNamedResizedExportPreservesAudioAndDoesNotOverwriteFiles() async throws {
		let folder = try makeTempFolder()
		let (clip, library, store, draftFolder) = try await makeDraftFixture(
			in: folder, desktopMuted: true)
		let size = CGSize(width: 160, height: 120)
		let encoding = DraftExportEncoding(resolution: size, compression: .smallestFile)

		let name = "Test export \(UUID().uuidString)"
		let destination = exportsFolder(in: folder).appendingPathComponent(name + ".mp4")
		let existing = Data("existing file".utf8)
		try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
		try existing.write(to: destination)
		defer { try? FileManager.default.removeItem(at: destination) }
		do {
			_ = try await library.exportDraft(clip, container: .mp4, name: name, encoding: encoding)
			XCTFail("Export must not overwrite an existing clip")
		} catch DraftExportError.nameInUse {
			XCTAssertEqual(try Data(contentsOf: destination), existing)
		}
		XCTAssertTrue(FileManager.default.fileExists(atPath: draftFolder.path))
		XCTAssertEqual(library.clips.first?.kind, .draft)
		let failedSaves = await store.savedClips()
		XCTAssertTrue(failedSaves.isEmpty)
		try FileManager.default.removeItem(at: destination)

		let exported = try await library.exportDraft(
			clip, container: .mp4, name: name + ".mp4", encoding: encoding)
		XCTAssertEqual(exported.url, destination)
		let byteCount = try XCTUnwrap(exported.url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
		XCTAssertGreaterThan(byteCount, 0)
		XCTAssertEqual(exported.kind, .file)
		XCTAssertFalse(FileManager.default.fileExists(atPath: draftFolder.path))
		let tracks = try await AVURLAsset(url: exported.url).loadTracks(withMediaType: .video)
		let renderedSize = try await XCTUnwrap(tracks.first).load(.naturalSize)
		XCTAssertEqual(renderedSize, size)
		let audioLevel = try await TestMedia.rms(of: exported.url)
		XCTAssertEqual(audioLevel, 0.354, accuracy: 0.08)
	}

	func testConcurrentExportsShareOneRender() async throws {
		let folder = try makeTempFolder()
		let (clip, library, _, _) = try await makeDraftFixture(in: folder)

		let before = try clipsFolderContents(in: folder)
		async let first = library.exportDraft(clip, container: .mov)
		async let second = library.exportDraft(clip, container: .mov)
		let (a, b) = try await (first, second)
		defer { try? FileManager.default.removeItem(at: a.url) }

		XCTAssertEqual(a.id, b.id)
		XCTAssertEqual(a.url, b.url)
		let newFiles = try clipsFolderContents(in: folder).subtracting(before)
		XCTAssertEqual(newFiles.count, 1, "Back-to-back exports render once")
	}

	func testExportDraftFailureLeavesEverythingUntouched() async throws {
		let folder = try makeTempFolder()
		let (clip, library, _, draftFolder) = try await makeDraftFixture(in: folder)
		try FileManager.default.removeItem(at: draftFolder.appendingPathComponent("segment-000.mov"))

		let before = try clipsFolderContents(in: folder)
		do {
			_ = try await library.exportDraft(clip, container: .mov)
			XCTFail("Exporting a draft with a missing segment must throw")
		} catch {}

		XCTAssertTrue(FileManager.default.fileExists(
			atPath: draftFolder.appendingPathComponent(ClipDraft.manifestFileName).path))
		XCTAssertEqual(library.clips.first?.kind, .draft)
		XCTAssertEqual(library.clips.first?.url, draftFolder)
		let newFiles = try clipsFolderContents(in: folder).subtracting(before)
		XCTAssertTrue(newFiles.isEmpty, "A failed render must not leave a partial file")
	}

	func testExportDraftOnFileClipReturnsItUnchanged() async throws {
		let fileURL = try makeClipFile()
		defer { try? FileManager.default.removeItem(at: fileURL) }
		let clip = Clip(url: fileURL, duration: 7)
		let store = TestClipStore(fetchResult: .success([clip]))
		let library = try makeLibrary(store: store)
		await waitForLoadCompletion(library)

		let returned = try await library.exportDraft(clip, container: .mov)

		XCTAssertEqual(returned.id, clip.id)
		XCTAssertEqual(returned.url, clip.url)
		XCTAssertEqual(returned.kind, .file)
	}

	// - renderedFile ---

	func testRenderedFileKeepsTheDraftAndReusesTheRender() async throws {
		let folder = try makeTempFolder()
		let (clip, library, _, draftFolder) = try await makeDraftFixture(in: folder)

		let url = try await library.renderedFile(for: clip, container: .mov)

		XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, exportsFolder(in: folder).standardizedFileURL)
		XCTAssertEqual(url.lastPathComponent, "\(clip.title).mov")
		let duration = try await AVURLAsset(url: url).load(.duration).seconds
		XCTAssertEqual(duration, 3, accuracy: 0.15)
		XCTAssertEqual(library.clips.first?.kind, .draft)
		XCTAssertTrue(FileManager.default.fileExists(
			atPath: draftFolder.appendingPathComponent(ClipDraft.manifestFileName).path))

		let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
		let again = try await library.renderedFile(for: clip, container: .mov)
		XCTAssertEqual(again, url)
		let remodified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
		XCTAssertEqual(modified, remodified, "An unchanged draft must not re-render")
		XCTAssertEqual(try clipsFolderContents(in: folder), [url.lastPathComponent])
	}

	func testRenderedFileRerendersInPlaceAfterAnEdit() async throws {
		let folder = try makeTempFolder()
		let (clip, library, _, draftFolder) = try await makeDraftFixture(in: folder)
		let first = try await library.renderedFile(for: clip, container: .mov)

		var draft = try ClipDraft.load(from: draftFolder)
		draft.outPoint = 3
		let updated = try await library.updateDraft(clip, draft: draft)
		let second = try await library.renderedFile(for: updated, container: .mov)

		XCTAssertEqual(second, first)
		let duration = try await AVURLAsset(url: second).load(.duration).seconds
		XCTAssertEqual(duration, 2, accuracy: 0.15)
		XCTAssertEqual(try clipsFolderContents(in: folder), [first.lastPathComponent])
	}

	func testRenderedFileAvoidsUnrelatedFilesWithTheSameName() async throws {
		let folder = try makeTempFolder()
		let (clip, library, _, _) = try await makeDraftFixture(in: folder)
		let exports = exportsFolder(in: folder)
		try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
		let unrelated = exports.appendingPathComponent("\(clip.title).mov")
		try Data([1, 2, 3]).write(to: unrelated)

		let url = try await library.renderedFile(for: clip, container: .mov)

		XCTAssertEqual(url.lastPathComponent, "\(clip.title) 2.mov")
		XCTAssertEqual(try Data(contentsOf: unrelated), Data([1, 2, 3]))
	}

	func testDeletingADraftRemovesItsRender() async throws {
		let folder = try makeTempFolder()
		let (clip, library, _, draftFolder) = try await makeDraftFixture(in: folder)
		let url = try await library.renderedFile(for: clip, container: .mov)

		await library.deleteClip(clip)

		XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
		XCTAssertFalse(FileManager.default.fileExists(atPath: draftFolder.path))
	}

	func testExportingOverTheCachedRenderNameReplacesIt() async throws {
		let folder = try makeTempFolder()
		let (clip, library, _, _) = try await makeDraftFixture(in: folder)
		let cached = try await library.renderedFile(for: clip, container: .mov)

		let exported = try await library.exportDraft(clip, container: .mov, name: clip.title)

		XCTAssertEqual(exported.kind, .file)
		XCTAssertEqual(exported.url.standardizedFileURL, cached.standardizedFileURL)
		XCTAssertEqual(try clipsFolderContents(in: folder), [cached.lastPathComponent])
	}

	// - rename ---

	private func makeFileClipLibrary(named name: String = "Original") async throws -> (Clip, ClipLibrary, URL) {
		let folder = try makeTempFolder()
		let url = folder.appendingPathComponent("\(name).mov")
		try Data([1, 2, 3]).write(to: url)
		let clip = Clip(url: url, duration: 5)
		let library = try makeLibrary(store: TestClipStore(fetchResult: .success([clip])))
		await waitForLoadCompletion(library)
		return (clip, library, folder)
	}

	func testRenameFileClipMovesTheFile() async throws {
		let (clip, library, folder) = try await makeFileClipLibrary()

		let renamed = try await library.rename(clip, to: "  Clutch round  ")

		let expected = folder.appendingPathComponent("Clutch round.mov")
		XCTAssertEqual(renamed.url, expected)
		XCTAssertEqual(renamed.title, "Clutch round")
		XCTAssertNil(renamed.name)
		XCTAssertFalse(FileManager.default.fileExists(atPath: clip.url.path))
		XCTAssertEqual(try Data(contentsOf: expected), Data([1, 2, 3]))
		XCTAssertEqual(library.clips.first?.url, expected)
	}

	func testCaseOnlyRenameOfFileClipSucceeds() async throws {
		let (clip, library, folder) = try await makeFileClipLibrary(named: "clutch")

		let renamed = try await library.rename(clip, to: "Clutch")

		XCTAssertEqual(renamed.title, "Clutch")
		let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
		XCTAssertEqual(names, ["Clutch.mov"])
	}

	func testRenameOntoAnExistingFileThrowsAndChangesNothing() async throws {
		let (clip, library, folder) = try await makeFileClipLibrary()
		let other = folder.appendingPathComponent("Taken.mov")
		try Data([9]).write(to: other)

		do {
			_ = try await library.rename(clip, to: "Taken")
			XCTFail("Expected nameInUse")
		} catch DraftExportError.nameInUse {}

		XCTAssertTrue(FileManager.default.fileExists(atPath: clip.url.path))
		XCTAssertEqual(try Data(contentsOf: other), Data([9]))
		XCTAssertEqual(library.clips.first?.url, clip.url)
	}

	func testRenameRejectsInvalidNames() async throws {
		let (clip, library, _) = try await makeFileClipLibrary()
		for name in ["", "   ", ".hidden", "a/b", "a:b"] {
			do {
				_ = try await library.rename(clip, to: name)
				XCTFail("Expected invalidName for \(name)")
			} catch DraftExportError.invalidName {}
		}
		XCTAssertTrue(FileManager.default.fileExists(atPath: clip.url.path))
	}

	func testRenameDraftMovesItsCachedRender() async throws {
		let folder = try makeTempFolder()
		let (clip, library, _, draftFolder) = try await makeDraftFixture(in: folder)
		let rendered = try await library.renderedFile(for: clip, container: .mov)

		let renamed = try await library.rename(clip, to: "Ace")

		XCTAssertEqual(renamed.name, "Ace")
		XCTAssertEqual(renamed.title, "Ace")
		XCTAssertEqual(renamed.kind, .draft)
		XCTAssertFalse(FileManager.default.fileExists(atPath: rendered.path))
		let render = try XCTUnwrap(DraftRender.load(from: draftFolder))
		XCTAssertEqual(render.url.lastPathComponent, "Ace.mov")
		XCTAssertTrue(FileManager.default.fileExists(atPath: render.url.path))
		let again = try await library.renderedFile(for: renamed, container: .mov)
		XCTAssertEqual(again, render.url)
	}

	func testRenderAfterRenamingADraftUsesTheNewTitle() async throws {
		let folder = try makeTempFolder()
		let (clip, library, _, _) = try await makeDraftFixture(in: folder)

		_ = try await library.rename(clip, to: "Ace")
		let url = try await library.renderedFile(for: clip, container: .mov)

		XCTAssertEqual(url.lastPathComponent, "Ace.mov")
	}

	func testExportClearsTheDraftName() async throws {
		let folder = try makeTempFolder()
		let (clip, library, _, _) = try await makeDraftFixture(in: folder)
		let renamed = try await library.rename(clip, to: "Ace")

		let exported = try await library.exportDraft(renamed, container: .mov, name: "Final")

		XCTAssertNil(exported.name)
		XCTAssertEqual(exported.title, "Final")
	}

	// - collections ---

	func testCollectionsCreateAddRemoveAndRejectDuplicates() async throws {
		let (clip, library, _) = try await makeFileClipLibrary()

		let best = try await library.createCollection(named: " Best of the week ")
		XCTAssertEqual(best.name, "Best of the week")
		XCTAssertEqual(library.collections.map(\.id), [best.id])
		do {
			_ = try await library.createCollection(named: "best OF the week")
			XCTFail("Expected nameInUse")
		} catch ClipCollectionError.nameInUse {}
		do {
			_ = try await library.createCollection(named: "  ")
			XCTFail("Expected invalidName")
		} catch ClipCollectionError.invalidName {}

		let added = try await library.setClip(clip, in: best, true)
		XCTAssertEqual(added.collectionIDs, [best.id])
		_ = try await library.setClip(added, in: best, true)
		XCTAssertEqual(library.clips.first?.collectionIDs, [best.id])

		let removed = try await library.setClip(added, in: best, false)
		XCTAssertEqual(removed.collectionIDs, [])
		XCTAssertEqual(library.clips.first?.collectionIDs, [])
	}

	func testDeleteCollectionStripsMembershipAndKeepsClips() async throws {
		let (clip, library, _) = try await makeFileClipLibrary()
		let best = try await library.createCollection(named: "Best")
		let other = try await library.createCollection(named: "Other")
		_ = try await library.setClip(clip, in: best, true)
		_ = try await library.setClip(clip, in: other, true)

		try await library.deleteCollection(best)

		XCTAssertEqual(library.collections.map(\.id), [other.id])
		XCTAssertEqual(library.clips.count, 1)
		XCTAssertEqual(library.clips.first?.collectionIDs, [other.id])
		XCTAssertTrue(FileManager.default.fileExists(atPath: clip.url.path))
	}
}
