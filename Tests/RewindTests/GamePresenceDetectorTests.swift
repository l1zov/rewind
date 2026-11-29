@testable import Rewind
import XCTest

final class GamePresenceDetectorTests: XCTestCase {
	private func app(_ name: String, bundleID: String = "", executable: String = "") -> GamePresenceDetector.RunningApp {
		GamePresenceDetector.RunningApp(name: name, bundleID: bundleID, executable: executable)
	}

	func testDetectsRobloxByExecutable() {
		XCTAssertTrue(GamePresenceDetector.isRobloxRunning(apps: [app("Roblox", bundleID: "com.roblox.RobloxPlayer", executable: "RobloxPlayer")]))
	}

	func testDetectionIsCaseInsensitive() {
		XCTAssertTrue(GamePresenceDetector.isRobloxRunning(apps: [app("", executable: "robloxplayer")]))
	}

	func testIgnoresOtherGames() {
		let apps = [
			app("Minecraft", bundleID: "com.mojang.minecraftlauncher", executable: "Minecraft"),
			app("Terraria", executable: "Terraria"),
			app("Finder", bundleID: "com.apple.finder", executable: "Finder"),
		]
		XCTAssertFalse(GamePresenceDetector.isRobloxRunning(apps: apps))
	}
}
