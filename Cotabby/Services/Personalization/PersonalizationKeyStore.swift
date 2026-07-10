import Foundation
import Security

nonisolated protocol PersonalizationKeyStoring: AnyObject, Sendable {
    func loadOrCreateKey() throws -> Data
    func deleteKey() throws
}

nonisolated final class KeychainPersonalizationKeyStore: PersonalizationKeyStoring, @unchecked Sendable {
    private let service: String
    private let account = "storage-key"

    init(bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.terrimsh.cotabbist") {
        service = "\(bundleIdentifier).personalization"
    }

    func loadOrCreateKey() throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, data.count == 32 {
            return data
        }
        guard status == errSecItemNotFound else {
            throw PersonalizationKeyStoreError(status: status)
        }

        var key = Data(count: 32)
        let randomStatus = key.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        guard randomStatus == errSecSuccess else {
            throw PersonalizationKeyStoreError(status: randomStatus)
        }

        let insert: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let insertStatus = SecItemAdd(insert as CFDictionary, nil)
        guard insertStatus == errSecSuccess else {
            throw PersonalizationKeyStoreError(status: insertStatus)
        }
        return key
    }

    func deleteKey() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw PersonalizationKeyStoreError(status: status)
        }
    }
}

nonisolated struct PersonalizationKeyStoreError: LocalizedError {
    let status: OSStatus

    var errorDescription: String? {
        "The personalization encryption key could not be accessed (Keychain status \(status))."
    }
}
