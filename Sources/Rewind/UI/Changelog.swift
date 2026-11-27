import Foundation

struct ChangelogEntry: Decodable, Equatable {
	let title: String
	let description: String
	let image: String
}

struct ChangelogRelease: Decodable, Equatable {
	let version: String
	let entries: [ChangelogEntry]
}

struct AppVersion: Comparable {
	let components: [Int]
	let prerelease: String?

	init?(_ string: String) {
		var value = string.trimmingCharacters(in: .whitespacesAndNewlines)
		if value.hasPrefix("v") { value.removeFirst() }
		let parts = value.split(separator: "-", maxSplits: 1)
		guard let core = parts.first else { return nil }
		let numbers = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
		guard !numbers.isEmpty, !numbers.contains(nil) else { return nil }
		components = numbers.compactMap { $0 }
		prerelease = parts.count > 1 ? String(parts[1]) : nil
	}

	static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
		for index in 0 ..< max(lhs.components.count, rhs.components.count) {
			let left = index < lhs.components.count ? lhs.components[index] : 0
			let right = index < rhs.components.count ? rhs.components[index] : 0
			if left != right { return left < right }
		}
		switch (lhs.prerelease, rhs.prerelease) {
		case (nil, _):
			return false
		case (_?, nil):
			return true
		case let (left?, right?):
			return left.compare(right, options: .numeric) == .orderedAscending
		}
	}

	static func == (lhs: AppVersion, rhs: AppVersion) -> Bool {
		!(lhs < rhs) && !(rhs < lhs)
	}
}

enum Changelog {
	static func decode(_ data: Data) -> [ChangelogRelease] {
		do {
			return try JSONDecoder().decode([ChangelogRelease].self, from: data)
		} catch {
			AppLog.error(.app, "Could not read changelog.json", error)
			return []
		}
	}

	/// Newest first. Without a previously seen version (fresh install, or the first
	/// update that ships this feature) only the running version's notes are shown,
	/// not the whole history.
	static func releasesToShow(
		in releases: [ChangelogRelease],
		currentVersion: String,
		lastSeenVersion: String?
	) -> [ChangelogRelease] {
		guard let current = AppVersion(currentVersion) else { return [] }
		let lastSeen = lastSeenVersion.flatMap(AppVersion.init)
		return releases
			.compactMap { release in AppVersion(release.version).map { (release, $0) } }
			.filter { release, version in
				guard version <= current, !release.entries.isEmpty else { return false }
				return lastSeen.map { version > $0 } ?? (version == current)
			}
			.sorted { $0.1 > $1.1 }
			.map(\.0)
	}
}
