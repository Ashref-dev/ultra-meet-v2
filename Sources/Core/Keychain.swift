import Foundation
import Security

enum Keychain {
    static let service = "tn.achraf.ultratranscribe"
    /// Keys saved before the achraf.tn rebrand are moved to the new service on first read.
    private static let legacyService = "tn.ashref.ultratranscribe"
    private static let openRouter = "openrouter"
    /// The OpenRouter key.
    static func read() -> String {
        if let key = stored(openRouter) { return key }
        guard let legacy = stored(openRouter, in: legacyService), (try? save(legacy)) != nil else { return "" }
        SecItemDelete(query(openRouter, in: legacyService) as CFDictionary)
        return legacy
    }
    static func save(_ value: String) throws {
        // The pre-rebrand item goes too, or the next read would migrate the removed key back.
        if value.isEmpty { try remove(openRouter, in: legacyService) }
        try save(value, account: openRouter)
    }
    static func stored(_ account: String, in service: String = service) -> String? {
        var request = query(account, in: service)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty else { return nil }
        return value
    }
    /// Stores a secret for this app; an empty value removes it.
    static func save(_ value: String, account: String) throws {
        guard !value.isEmpty else { return try remove(account, in: service) }
        let item = query(account, in: service)
        let result = SecItemUpdate(item as CFDictionary, [kSecValueData as String: Data(value.utf8)] as CFDictionary)
        if result == errSecItemNotFound {
            var added = item
            added[kSecValueData as String] = Data(value.utf8)
            added[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let status = SecItemAdd(added as CFDictionary, nil)
            guard status == errSecSuccess else { throw AppError.message("Could not store the key in Keychain (\(status)).") }
        } else if result != errSecSuccess { throw AppError.message("Could not update Keychain (\(result)).") }
    }
    private static func remove(_ account: String, in service: String) throws {
        let result = SecItemDelete(query(account, in: service) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw AppError.message("Could not remove the key from Keychain (\(result)).") }
    }
    private static func query(_ account: String, in service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
}
enum AppError: LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case .message(let message): return message } }
}
