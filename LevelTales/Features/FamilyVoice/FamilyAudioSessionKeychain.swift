import Foundation
import Security

/// Keeps only a short-lived family session on this device so a book can reopen offline.
struct FamilyAudioSessionKeychain: Codable {
    let address: URL
    let token: String
    let scope: String

    private static func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.xiaoya.LevelTales.family-session",
            kSecAttrAccount as String: account
        ]
    }

    private static func read(account: String) -> Data? {
        var item = query(account: account)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var stored: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &stored) == errSecSuccess else { return nil }
        return stored as? Data
    }

    private static func write(_ data: Data, account: String) -> Bool {
        let match = query(account: account)
        var item = match
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            return SecItemUpdate(match as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess
        }
        return status == errSecSuccess
    }

    static func load() -> Self? {
        read(account: "current").flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    @discardableResult
    func save() -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        return Self.write(data, account: "current")
    }

    static func clear() { SecItemDelete(query(account: "current") as CFDictionary) }

    static var catalogUser: String? {
        read(account: "catalog-apple").flatMap { String(data: $0, encoding: .utf8) }
    }

    static func saveCatalogUser(_ user: String) -> Bool {
        write(Data(user.utf8), account: "catalog-apple")
    }

    static func clearCatalogUser() { SecItemDelete(query(account: "catalog-apple") as CFDictionary) }
}
