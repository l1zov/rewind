import AppKit

@MainActor
final class AppIconProvider {
	static let shared = AppIconProvider()

	private var cache: [String: NSImage?] = [:]

	func icon(forBundleID bundleID: String) -> NSImage? {
		if let cached = cache[bundleID] { return cached }
		let image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
			.map { NSWorkspace.shared.icon(forFile: $0.path) }
		cache[bundleID] = image
		return image
	}
}
