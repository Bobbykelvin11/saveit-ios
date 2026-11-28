import Foundation
import Security

/// The user's OWN Instagram web session, kept only in this iPhone's Keychain
/// (this-device-only, not synced to iCloud). Used solely to load stories the user can already see.
enum InstagramSession {
    private static let service = "com.bobbymedia.saveit.instagram"
    private static let account = "cookies"

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// "name=value; name=value" for the Cookie header, or nil when signed out.
    static func cookieHeader() -> String? {
        guard let dict = load(), dict["sessionid"]?.isEmpty == false else { return nil }
        return dict.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")
    }

    static var isSignedIn: Bool { cookieHeader() != nil }

    static var userID: String? { load()?["ds_user_id"] }

    /// Stores the Instagram cookies (everything on *.instagram.com) and returns true if it's a real login.
    @discardableResult
    static func save(cookies: [HTTPCookie]) -> Bool {
        var dict: [String: String] = [:]
        for c in cookies where c.domain.contains("instagram.com") && !c.value.isEmpty { dict[c.name] = c.value }
        guard dict["sessionid"]?.isEmpty == false, dict["ds_user_id"]?.isEmpty == false,
              let data = try? JSONEncoder().encode(dict) else { return false }
        SecItemDelete(baseQuery as CFDictionary)
        var q = baseQuery
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func clear() {
        SecItemDelete(baseQuery as CFDictionary)
    }

    private static func load() -> [String: String]? {
        var q = baseQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }
}
