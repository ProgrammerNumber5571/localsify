import Foundation
import Security

enum Keychain {
    private static let place: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "locals",
        kSecAttrAccount as String: "spotify",
    ]

    static func save(_ text: String) {
        SecItemDelete(place as CFDictionary)
        var item = place
        item[kSecValueData as String] = Data(text.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }

    static func load() -> String? {
        var query = place
        query[kSecReturnData as String] = true
        var found: CFTypeRef?
        SecItemCopyMatching(query as CFDictionary, &found)
        guard let data = found as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}