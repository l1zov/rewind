import Foundation
import Sparkle

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("Appcast error: \(message)\n".utf8))
    exit(1)
}

func items(_ path: String) throws -> [XMLElement] {
    let document = try XMLDocument(contentsOf: URL(fileURLWithPath: path))
    let entries = try document.nodes(forXPath: "/rss/channel/item").compactMap { $0 as? XMLElement }
    guard !entries.isEmpty else { fail("No releases in \(path)") }
    return entries
}

func value(_ item: XMLElement, _ key: String) -> String? {
    item.elements(forName: "sparkle:\(key)").first?.stringValue
}

guard CommandLine.arguments.count == 5 else {
    fail("Expected previous feed, generated feed, display version and build number")
}
let previous = try items(CommandLine.arguments[1])
let generated = try items(CommandLine.arguments[2])
let version = CommandLine.arguments[3]
let build = CommandLine.arguments[4]
let channel: String? = version.contains("-") ? "beta" : nil

for item in previous {
    guard let old = value(item, "version") else { fail("Missing previous version") }
    guard SUStandardVersionComparator.default.compareVersion(build, toVersion: old) == .orderedDescending else {
        fail("Sparkle does not rank \(build) above \(old)")
    }
}

guard let release = generated.first(where: { value($0, "version") == build }),
      value(release, "shortVersionString") == version,
      value(release, "channel") == channel,
      let enclosure = release.elements(forName: "enclosure").first,
      enclosure.attribute(forName: "sparkle:edSignature")?.stringValue?.isEmpty == false,
      enclosure.attribute(forName: "url")?.stringValue?.hasSuffix("/v\(version)/Rewind-v\(version).dmg") == true
else { fail("Expected signed \(version) (\(build)) on the \(channel ?? "stable") channel") }

print("Verified \(version) (\(build)) against \(previous.count) previous releases")
