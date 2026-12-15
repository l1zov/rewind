@testable import Rewind
import XCTest

/// Live checks against the real upload hosts. Skipped unless asked for, since they
/// need network and publish a small file to each service:
///
///     REWIND_UPLOAD_INTEGRATION=1 swift test --filter ClipUploadIntegrationTests
///
/// Run this when someone reports that a provider stopped working.
final class ClipUploadIntegrationTests: XCTestCase {
	private var isEnabled: Bool {
		ProcessInfo.processInfo.environment["REWIND_UPLOAD_INTEGRATION"] == "1"
	}

	private func makeSampleClip() throws -> URL {
		let url = FileManager.default.temporaryDirectory
			.appendingPathComponent("rewind-integration-\(UUID().uuidString).mp4")
		try Data(repeating: 0x21, count: 4_096).write(to: url)
		return url
	}

	func testSnippReturnsAShareLink() async throws {
		try XCTSkipUnless(isEnabled, "Set REWIND_UPLOAD_INTEGRATION=1 to run live upload checks")
		guard let key = ProcessInfo.processInfo.environment["REWIND_SNIPP_API_KEY"], !key.isEmpty else {
			throw XCTSkip("Set REWIND_SNIPP_API_KEY to upload a sample to Snipp")
		}
		let clipURL = FileManager.default.temporaryDirectory
			.appendingPathComponent("rewind-integration-\(UUID().uuidString).mov")
		defer { try? FileManager.default.removeItem(at: clipURL) }
		_ = try await TestMedia.writeSegment(to: clipURL, includeAudio: false)
		let uploader = ClipUploader(snippKey: { key })
		let link = try await uploader.upload(clipAt: clipURL, provider: .snipp)
		XCTAssertEqual(link.scheme, "https")
	}

	func testAnonymousProvidersReturnUsableLinks() async throws {
		try XCTSkipUnless(isEnabled, "Set REWIND_UPLOAD_INTEGRATION=1 to run live upload checks")

		let clipURL = try makeSampleClip()
		defer { try? FileManager.default.removeItem(at: clipURL) }

		var failures: [String] = []
		for provider in ClipUploadProvider.providers where provider != .snipp {
			do {
				let link = try await ClipUploader.shared.upload(clipAt: clipURL, provider: provider)
				XCTAssertEqual(link.scheme, "https", "\(provider.id) returned a non-https link")
				print("✅ \(provider.id): \(link.absoluteString)")
			} catch {
				failures.append("\(provider.id): \(error.localizedDescription)")
				print("❌ \(provider.id): \(error.localizedDescription)")
			}
		}

		XCTAssertTrue(failures.isEmpty, "Providers failed:\n" + failures.joined(separator: "\n"))
	}
}
