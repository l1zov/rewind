@testable import Rewind
import XCTest

final class ClipUploadTests: XCTestCase {
	// - Catalog ---

	func testProviderIDsAreUnique() {
		let ids = ClipUploadProvider.providers.map(\.id)
		XCTAssertEqual(ids.count, Set(ids).count, "Two providers share an id")
	}

	func testEveryProviderUsesHTTPSAndHasAFileField() {
		for provider in ClipUploadProvider.providers {
			XCTAssertEqual(provider.endpoint.scheme, "https", "\(provider.id) endpoint isn't https")
			XCTAssertEqual(provider.homepage.scheme, "https", "\(provider.id) homepage isn't https")
			XCTAssertFalse(provider.fileFieldName.isEmpty, "\(provider.id) has no file field")
			XCTAssertFalse(provider.displayName.isEmpty)
			XCTAssertFalse(provider.summary.isEmpty)
		}
	}

	func testProviderLookupByID() {
		XCTAssertNotNil(ClipUploadProvider.provider(id: ClipUploadProvider.catboxID))
		XCTAssertNil(ClipUploadProvider.provider(id: "not-a-host"))
	}

	func testEnabledProvidersIgnoreRemovedIDsAndUseCatalogOrder() {
		let removedIDs = ["snipp", "tempsh", "litterbox", "quax", "kappa", "uguu", "x0at"]
		let storedIDs = ["catbox", "pomf"] + removedIDs
		XCTAssertEqual(
			ClipUploadProvider.enabled(ids: storedIDs).map(\.id),
			["pomf", "catbox"]
		)
		for id in removedIDs {
			XCTAssertNil(ClipUploadProvider.provider(id: id), "\(id) is still in the catalog")
		}
	}

	// - Response parsing ---

	private func provider(parser: ClipUploadProvider.ResponseParser) -> ClipUploadProvider {
		ClipUploadProvider(
			id: "test",
			displayName: "Test",
			summary: "Test",
			homepage: URL(string: "https://example.com")!,
			endpoint: URL(string: "https://example.com/upload")!,
			fileFieldName: "file",
			parser: parser
		)
	}

	func testPlainTextResponseIsTrimmed() throws {
		let data = Data("https://files.catbox.moe/abc123.mp4\n".utf8)
		let link = try ClipUploader.parseLink(from: data, provider: provider(parser: .plainText))
		XCTAssertEqual(link.absoluteString, "https://files.catbox.moe/abc123.mp4")
	}

	func testPomfUploadAndShareURL() throws {
		let pomf = try XCTUnwrap(ClipUploadProvider.provider(id: "pomf"))
		XCTAssertEqual(pomf.endpoint.absoluteString, "https://pomf2.lain.la/upload.php")
		XCTAssertEqual(pomf.fileFieldName, "files[]")
		XCTAssertEqual(pomf.maxFileSizeBytes, 1_073_741_824)
		let data = Data(#"{"success":true,"files":[{"url":"https:\/\/pomf2.lain.la\/f\/abc.mp4?v=2"}]}"#.utf8)
		let link = try ClipUploader.parseLink(from: data, provider: pomf)
		XCTAssertEqual(link.absoluteString, "https://pomf.lain.la/f/abc.mp4?v=2")
	}

	func testPomfLeavesOtherHostsUnchanged() throws {
		let pomf = try XCTUnwrap(ClipUploadProvider.provider(id: "pomf"))
		for host in ["pomf.lain.la", "cdn.example.com"] {
			let url = "https://\(host)/f/abc.mp4"
			let data = Data(#"{"files":[{"url":"\#(url)"}]}"#.utf8)
			XCTAssertEqual(try ClipUploader.parseLink(from: data, provider: pomf).absoluteString, url)
		}
	}

	func testTopLevelJSONKeyResponse() throws {
		let data = Data(#"{"id":"ed3XwN","link":"https://example.com/ed3XwN"}"#.utf8)
		let link = try ClipUploader.parseLink(
			from: data, provider: provider(parser: .json(path: [.key("link")]))
		)
		XCTAssertEqual(link.absoluteString, "https://example.com/ed3XwN")
	}

	func testMissingJSONPathIsRejected() {
		let data = Data(#"{"success":false,"description":"file too big"}"#.utf8)
		let parser = ClipUploadProvider.ResponseParser.json(
			path: [.key("files"), .index(0), .key("url")]
		)
		XCTAssertThrowsError(
			try ClipUploader.parseLink(from: data, provider: provider(parser: parser))
		) { error in
			XCTAssertEqual(error as? ClipUploadError, .unreadableResponse)
		}
	}

	func testErrorTextInAPlainTextResponseIsRejected() {
		// Catbox answers 200 with a prose error rather than a link.
		let data = Data("File too large.".utf8)
		XCTAssertThrowsError(
			try ClipUploader.parseLink(from: data, provider: provider(parser: .plainText))
		)
	}

	func testNonHTTPSchemesAreRejected() {
		for body in ["file:///etc/passwd", "javascript:alert(1)", "ftp://example.com/x.mp4"] {
			XCTAssertThrowsError(
				try ClipUploader.parseLink(
					from: Data(body.utf8), provider: provider(parser: .plainText)
				),
				"\(body) should not be accepted"
			)
		}
	}

	// - Multipart helpers ---

	func testMimeTypeByExtension() {
		XCTAssertEqual(ClipUploader.mimeType(for: URL(fileURLWithPath: "/a/clip.mp4")), "video/mp4")
		XCTAssertEqual(
			ClipUploader.mimeType(for: URL(fileURLWithPath: "/a/clip.MOV")), "video/quicktime"
		)
		XCTAssertEqual(
			ClipUploader.mimeType(for: URL(fileURLWithPath: "/a/clip.bin")),
			"application/octet-stream"
		)
	}

	func testFilenameQuotesAreStrippedFromTheHeader() {
		let url = URL(fileURLWithPath: "/clips/my \"best\" play.mp4")
		let name = ClipUploader.safeFilename(for: url)
		XCTAssertFalse(name.contains("\""))
		XCTAssertTrue(name.hasSuffix(".mp4"))
	}

	func testFailedStagingDoesNotLeakMultipartBody() async throws {
		let folder = FileManager.default.temporaryDirectory
			.appendingPathComponent("ClipUploadTests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		defer {
			try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: folder.appendingPathComponent("clip.mp4").path)
			try? FileManager.default.removeItem(at: folder)
		}
		let clipURL = folder.appendingPathComponent("clip.mp4")
		try Data(repeating: 1, count: 1024).write(to: clipURL)
		// Size is readable but the contents are not, so staging fails after the body file exists.
		try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: clipURL.path)

		let before = multipartBodies()
		do {
			_ = try await ClipUploader.shared.upload(clipAt: clipURL, provider: try XCTUnwrap(ClipUploadProvider.providers.first))
			XCTFail("Expected upload to throw")
		} catch {}
		XCTAssertEqual(multipartBodies().subtracting(before), [], "Partial multipart body was leaked")
	}

	private func multipartBodies() -> Set<String> {
		let names = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
		return Set(names.filter { $0.hasPrefix("rewind-upload-") })
	}
}
