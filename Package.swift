// swift-tools-version: 6.0
import Foundation
import PackageDescription

// swiftpm links without -isysroot, so ld records the deployment target as the sdk and appkit keeps the pre-liquid-glass look
let sdkLinkerFlags: [String] = {
	let xcrun = Process()
	xcrun.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
	xcrun.arguments = ["--sdk", "macosx", "--show-sdk-path"]
	let output = Pipe()
	xcrun.standardOutput = output
	guard (try? xcrun.run()) != nil else { return [] }
	xcrun.waitUntilExit()
	let path = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
	return xcrun.terminationStatus == 0 && !path.isEmpty ? ["-Xclang-linker", "-isysroot", "-Xclang-linker", path] : []
}()

let package = Package(
	name: "Rewind",
	platforms: [.macOS(.v14)],
	products: [
		.executable(name: "Rewind", targets: ["Rewind"]),
	],
	dependencies: [
		.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.2"),
		.package(url: "https://github.com/CocoaLumberjack/CocoaLumberjack", exact: "3.8.5"),
		.package(url: "https://github.com/sindresorhus/Defaults", from: "8.2.0"),
		.package(url: "https://github.com/rampatra/TourKit", from: "1.0.0"),
	],
	targets: [
		.target(
			name: "RewindObjCSupport",
			path: "Sources/RewindObjCSupport"
		),
		.executableTarget(
			name: "Rewind",
			dependencies: [
				.product(name: "Sparkle", package: "Sparkle"),
				.product(name: "CocoaLumberjackSwift", package: "CocoaLumberjack"),
				.product(name: "Defaults", package: "Defaults"),
				.product(name: "TourKit", package: "TourKit"),
				"RewindObjCSupport",
			],
			path: "Sources/Rewind",
			linkerSettings: [
				.linkedLibrary("sqlite3"),
				.unsafeFlags([
					"-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
					"-Xlinker", "-rpath", "-Xlinker", "@executable_path",
				] + sdkLinkerFlags),
			]
		),
		.testTarget(
			name: "RewindTests",
			dependencies: [
				"Rewind",
				.product(name: "Defaults", package: "Defaults"),
			],
			path: "Tests/RewindTests",
			linkerSettings: [
				.unsafeFlags([
					"-Xlinker", "-rpath", "-Xlinker", "@loader_path/../../..",
				]),
			]
		),
	]
)
