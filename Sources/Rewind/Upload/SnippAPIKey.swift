import Foundation
import Security

enum SnippAPIKey {
	private static var query: [String: Any] {
		[
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: "\(AppSettings.suiteName).snipp.gg",
			kSecAttrAccount as String: "api-key",
		]
	}

	static func isValid(_ key: String) -> Bool {
		!key.isEmpty && key.utf8.allSatisfy { (33 ... 126).contains($0) }
	}

	static func isSaved() async -> Bool {
		SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
	}

	static func load() throws -> String {
		var request = query
		request[kSecReturnData as String] = true
		var result: CFTypeRef?
		let status = SecItemCopyMatching(request as CFDictionary, &result)
		if status == errSecItemNotFound { throw ClipUploadError.snippKeyRequired }
		guard status == errSecSuccess, let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
			throw KeychainError(status: status)
		}
		return key
	}

	static func save(_ key: String) async throws {
		let value = [kSecValueData as String: Data(key.utf8)]
		var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
		if status == errSecItemNotFound {
			var item = query
			item[kSecValueData as String] = Data(key.utf8)
			item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
			status = SecItemAdd(item as CFDictionary, nil)
		}
		guard status == errSecSuccess else { throw KeychainError(status: status) }
	}

	static func remove() async throws {
		let status = SecItemDelete(query as CFDictionary)
		guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
	}

	private struct KeychainError: LocalizedError {
		let status: OSStatus

		var errorDescription: String? {
			let message = SecCopyErrorMessageString(status, nil) as String? ?? "Error \(status)"
			return "Couldn’t access the Snipp key in Keychain. \(message)"
		}
	}
}
