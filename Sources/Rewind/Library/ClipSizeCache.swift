import Foundation

actor ClipSizeCache {
	static let shared = ClipSizeCache()

	private var cache: [String: Int64] = [:]

	func size(for url: URL) async -> Int64? {
		let key = url.standardizedFileURL.path
		if let cached = cache[key] { return cached }
		let fm = FileManager.default
		var isDirectory: ObjCBool = false
		guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
		let size: Int64?
		if isDirectory.boolValue {
			guard let files = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return nil }
			size = files.reduce(Int64(0)) { total, file in
				guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
				      let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return total }
				return total + Int64(bytes)
			}
		} else {
			guard let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
			size = Int64(bytes)
		}
		if let size { cache[key] = size }
		return size
	}

	func invalidate(url: URL) {
		cache[url.standardizedFileURL.path] = nil
	}
}
