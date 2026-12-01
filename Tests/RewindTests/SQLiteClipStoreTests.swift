import Foundation
import SQLite3
@testable import Rewind
import XCTest

final class SQLiteClipStoreTests: XCTestCase {
	private func makeDatabaseURL() throws -> URL {
		let folder = FileManager.default.temporaryDirectory
			.appendingPathComponent("SQLiteClipStoreTests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		return folder.appendingPathComponent("clips.sqlite")
	}

	func testKindRoundTripsForFilesAndDrafts() async throws {
		let url = try makeDatabaseURL()
		defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
		let store = SQLiteClipStore(databaseURL: url)

		let file = Clip(url: URL(fileURLWithPath: "/tmp/a.mov"), duration: 10, kind: .file)
		let draft = Clip(url: URL(fileURLWithPath: "/tmp/b-draft"), duration: 20, kind: .draft)
		XCTAssertEqual(draft.kind.rawValue, "project")
		_ = try await store.save(clip: file)
		_ = try await store.save(clip: draft)

		let clips = try await store.fetchAll()
		XCTAssertEqual(Set(clips.map(\.id)), Set([file.id, draft.id]))
		XCTAssertEqual(clips.first(where: { $0.id == file.id })?.kind, .file)
		XCTAssertEqual(clips.first(where: { $0.id == draft.id })?.kind, .draft)
	}

	func testPreKindDatabaseMigratesAndKeepsItsRows() async throws {
		let url = try makeDatabaseURL()
		defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

		// Recreate the schema shipped before `kind` existed.
		var db: OpaquePointer?
		XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
		sqlite3_exec(db, """
			CREATE TABLE clips (
			  id TEXT PRIMARY KEY,
			  url TEXT NOT NULL,
			  created_at REAL NOT NULL,
			  duration REAL NOT NULL,
			  tags TEXT NOT NULL
			);
			""", nil, nil, nil)
		sqlite3_exec(db, """
			INSERT INTO clips (id, url, created_at, duration, tags)
			VALUES ('11111111-1111-1111-1111-111111111111', 'file:///tmp/old.mov', 1000, 7.5, '[]');
			""", nil, nil, nil)
		sqlite3_close(db)

		let store = SQLiteClipStore(databaseURL: url)
		let clips = try await store.fetchAll()
		XCTAssertEqual(clips.count, 1)
		XCTAssertEqual(clips.first?.kind, .file, "Rows saved before drafts existed are rendered files")
		XCTAssertEqual(clips.first?.duration, 7.5)

		// Reopening the migrated database must not fail or alter the rows.
		let reopened = SQLiteClipStore(databaseURL: url)
		let reloaded = try await reopened.fetchAll()
		XCTAssertEqual(reloaded.count, 1)
		XCTAssertEqual(reloaded.first?.kind, .file)
	}
	func testNameAppAndCollectionsRoundTrip() async throws {
		let url = try makeDatabaseURL()
		defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
		let store = SQLiteClipStore(databaseURL: url)
		let collectionID = UUID()
		let app = ClipSourceApp(bundleID: "com.example.app", name: "Example")
		let clip = Clip(
			url: URL(fileURLWithPath: "/tmp/named.mov"), duration: 12,
			name: "Custom name", app: app, collectionIDs: [collectionID])

		_ = try await store.save(clip: clip)
		let clips = try await store.fetchAll()
		let fetched = try XCTUnwrap(clips.first)

		XCTAssertEqual(fetched.name, "Custom name")
		XCTAssertEqual(fetched.app, app)
		XCTAssertEqual(fetched.collectionIDs, [collectionID])
	}

	func testCollectionsSaveFetchInCreationOrderAndDelete() async throws {
		let url = try makeDatabaseURL()
		defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
		let store = SQLiteClipStore(databaseURL: url)
		let first = ClipCollection(name: "First", createdAt: Date(timeIntervalSince1970: 10))
		let second = ClipCollection(name: "Second", createdAt: Date(timeIntervalSince1970: 20))

		try await store.save(collection: second)
		try await store.save(collection: first)
		var fetched = try await store.fetchCollections()
		XCTAssertEqual(fetched.map(\.name), ["First", "Second"])

		try await store.deleteCollection(id: first.id)
		fetched = try await store.fetchCollections()
		XCTAssertEqual(fetched.map(\.id), [second.id])
	}

	func testPreOrganizerDatabaseMigratesWithEmptyDefaults() async throws {
		let url = try makeDatabaseURL()
		defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

		var db: OpaquePointer?
		XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
		sqlite3_exec(db, """
			CREATE TABLE clips (
			  id TEXT PRIMARY KEY,
			  url TEXT NOT NULL,
			  created_at REAL NOT NULL,
			  duration REAL NOT NULL,
			  tags TEXT NOT NULL
			);
			""", nil, nil, nil)
		sqlite3_exec(db, """
			INSERT INTO clips (id, url, created_at, duration, tags)
			VALUES ('22222222-2222-2222-2222-222222222222', 'file:///tmp/old.mov', 1000, 7.5, '[]');
			""", nil, nil, nil)
		sqlite3_close(db)

		let store = SQLiteClipStore(databaseURL: url)
		let clips = try await store.fetchAll()
		let clip = try XCTUnwrap(clips.first)
		XCTAssertNil(clip.name)
		XCTAssertNil(clip.app)
		XCTAssertEqual(clip.collectionIDs, [])
	}

}
