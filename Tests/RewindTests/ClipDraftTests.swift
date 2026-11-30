import Foundation
@testable import Rewind
import XCTest

final class ClipDraftTests: XCTestCase {
	private func makeTempFolder() throws -> URL {
		let folder = FileManager.default.temporaryDirectory
			.appendingPathComponent("ClipDraftTests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		return folder
	}

	private func makeDraft() -> ClipDraft {
		ClipDraft(
			segmentFileNames: ["segment-000.mov", "segment-001.mov"],
			inPoint: 1.5,
			outPoint: 21.5,
			audioRoles: [.desktop, .microphone],
			desktopVolume: 0.4,
			microphoneVolume: 1.3,
			desktopMuted: true,
			microphoneMuted: false)
	}

	func testWriteThenLoadRoundTrips() throws {
		let folder = try makeTempFolder()
		defer { try? FileManager.default.removeItem(at: folder) }
		let draft = makeDraft()

		try draft.write(to: folder)
		let loaded = try ClipDraft.load(from: folder)

		XCTAssertEqual(loaded, draft)
		XCTAssertTrue(FileManager.default.fileExists(
			atPath: folder.appendingPathComponent(ClipDraft.manifestFileName).path))
	}

	func testAudioMixZeroesMutedRolesOnly() {
		let mix = makeDraft().audioMix
		XCTAssertEqual(mix.roles, [.desktop, .microphone])
		XCTAssertEqual(mix.gain(forTrack: 0), 0, "A muted source's stored volume is ignored")
		XCTAssertEqual(mix.gain(forTrack: 1), 1.3, accuracy: 0.0001)
	}

	func testSegmentURLsResolveInsideTheFolder() throws {
		let folder = try makeTempFolder()
		defer { try? FileManager.default.removeItem(at: folder) }
		let urls = makeDraft().segmentURLs(in: folder)
		XCTAssertEqual(urls, [
			folder.appendingPathComponent("segment-000.mov"),
			folder.appendingPathComponent("segment-001.mov"),
		])
	}

	func testRemoveIncompleteDeletesFoldersWithoutManifest() throws {
		let root = try makeTempFolder()
		defer { try? FileManager.default.removeItem(at: root) }

		let orphaned = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: orphaned, withIntermediateDirectories: true)
		try Data("leftover".utf8).write(to: orphaned.appendingPathComponent("segment-000.mov"))

		let committed = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: committed, withIntermediateDirectories: true)
		try makeDraft().write(to: committed)

		let strayFile = root.appendingPathComponent("not-a-folder.txt")
		try Data("x".utf8).write(to: strayFile)

		XCTAssertEqual(DraftStorage.removeIncomplete(in: root), 1)
		XCTAssertFalse(FileManager.default.fileExists(atPath: orphaned.path))
		XCTAssertTrue(FileManager.default.fileExists(atPath: committed.path))
		XCTAssertTrue(FileManager.default.fileExists(atPath: strayFile.path),
			"Loose files next to draft folders are not drafts and must be left alone")
	}

	func testRemoveIncompleteOnMissingFolderRemovesNothing() {
		let missing = FileManager.default.temporaryDirectory
			.appendingPathComponent("ClipDraftTests-missing-\(UUID().uuidString)")
		XCTAssertEqual(DraftStorage.removeIncomplete(in: missing), 0)
	}

	func testRemoveUnreferencedDeletesOnlyUnreferencedOldFolders() throws {
		let root = try makeTempFolder()
		defer { try? FileManager.default.removeItem(at: root) }

		let referenced = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: referenced, withIntermediateDirectories: true)
		try makeDraft().write(to: referenced)

		let orphan = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
		try makeDraft().write(to: orphan)

		let keeping: Set<String> = [referenced.standardizedFileURL.resolvingSymlinksInPath().path]
		XCTAssertEqual(
			DraftStorage.removeUnreferenced(in: root, keeping: keeping, createdBefore: .distantFuture), 1)
		XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
		XCTAssertTrue(FileManager.default.fileExists(atPath: referenced.path))
	}

	func testRemoveUnreferencedKeepsFoldersCreatedAtOrAfterTheCutoff() throws {
		let root = try makeTempFolder()
		defer { try? FileManager.default.removeItem(at: root) }

		let fresh = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)

		XCTAssertEqual(
			DraftStorage.removeUnreferenced(in: root, keeping: [], createdBefore: .distantPast), 0)
		XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
	}
}
