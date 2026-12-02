import Foundation
import Security

/// Keeps only a short-lived family session on this device so a book can reopen offline.
struct FamilyAudioSessionKeychain: Codable {
    let address: URL
    let token: String
    let scope: String

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.xiaoya.LevelTales.family-session",
            kSecAttrAccount as String: "current"
        ]
    }

    static func load() -> Self? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var stored: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &stored) == errSecSuccess,
              let data = stored as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    @discardableResult
    func save() -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        var item = Self.query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            return SecItemUpdate(Self.query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess
        }
        return status == errSecSuccess
    }

    static func clear() {
        SecItemDelete(query as CFDictionary)
    }
}
