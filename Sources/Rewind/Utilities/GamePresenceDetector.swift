import AppKit

actor GamePresenceDetector {
	struct RunningApp: Equatable {
		let name: String
		let bundleID: String
		let executable: String

		var haystacks: [String] { [name, bundleID, executable] }
	}

	struct Presence: Equatable {
		let name: String
		let joinURL: String?
		let artURL: String?

		init(name: String, joinURL: String? = nil, artURL: String? = nil) {
			self.name = name
			self.joinURL = joinURL
			self.artURL = artURL
		}
	}

	private let roblox: RobloxGameDetector

	init(roblox: RobloxGameDetector = RobloxGameDetector()) {
		self.roblox = roblox
	}

	func currentGame(enrichRoblox: Bool = true) async -> Presence? {
		guard Self.isRobloxRunning(apps: runningApps()) else { return nil }
		if enrichRoblox, let experience = await roblox.currentExperience() {
			return Presence(name: experience.name, joinURL: experience.joinURL, artURL: experience.iconURL)
		}
		return Presence(name: "Roblox")
	}

	static func isRobloxRunning(apps: [RunningApp]) -> Bool {
		apps.contains { app in
			app.haystacks.contains { $0.range(of: "roblox", options: .caseInsensitive) != nil }
		}
	}

	private func runningApps() -> [RunningApp] {
		NSWorkspace.shared.runningApplications.compactMap { app in
			// only foreground GUI app
			guard app.activationPolicy == .regular else { return nil }
			return RunningApp(
				name: app.localizedName ?? "",
				bundleID: app.bundleIdentifier ?? "",
				executable: app.executableURL?.lastPathComponent ?? ""
			)
		}
	}
}
