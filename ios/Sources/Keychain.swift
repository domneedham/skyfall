import Foundation
import Security

/// Small secrets, on this device only and out of its backups.
enum Keychain {
    private static func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.domneedham.skyfall.phone", kSecAttrAccount: name]
    }

    static func read(_ name: String) -> Data? {
        var query = query(name)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    @discardableResult
    static func write(_ name: String, _ data: Data?) -> Bool {
        SecItemDelete(query(name) as CFDictionary)
        guard let data else { return true }
        var item = query(name)
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
