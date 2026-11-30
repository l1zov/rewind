import Foundation
@testable import Rewind
import XCTest

extension XCTestCase {
	@MainActor
	func makeTestAppState() throws -> AppState {
		let scratch = FileManager.default.temporaryDirectory
			.appendingPathComponent("TestAppState-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
		addTeardownBlock { try FileManager.default.removeItem(at: scratch) }
		return AppState(
			captureManager: CaptureManager(liveSegmentsFolder: scratch.appendingPathComponent("Live", isDirectory: true)),
			clipLibrary: ClipLibrary(
				store: SQLiteClipStore(databaseURL: scratch.appendingPathComponent("clips.sqlite")),
				projectsFolder: scratch.appendingPathComponent("Projects", isDirectory: true),
				outputFolder: { scratch.appendingPathComponent("Exports", isDirectory: true) }))
	}
}
