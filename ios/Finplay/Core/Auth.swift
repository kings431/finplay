import Foundation
import Security
import Observation

struct Account: Codable, Hashable, Identifiable {
    var server: String
    var userId: String
    var username: String
    var token: String
    var imageTag: String?
    var isAdmin: Bool
    var id: String { "\(server)|\(userId)" }
}

/// Tokens live in the Keychain, never in UserDefaults.
enum Keychain {
    private static let service = "com.finplay.ios"

    static func read(_ key: String) -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key, kSecReturnData as String: true]
        var out: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    static func write(_ key: String, _ data: Data) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func delete(_ key: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key] as CFDictionary)
    }
}

/// Signed-in accounts, the one in use, and this device's id. One device id per server, so Jellyfin
/// sees a single device however many accounts are added.
@Observable
final class AccountStore {
    private(set) var accounts: [Account] = []
    private(set) var current: Account?
    var addingAccount = false

    private let accountsKey = "accounts"
    private let defaults = UserDefaults.standard

    init() {
        if let data = Keychain.read(accountsKey), let list = try? JSONDecoder().decode([Account].self, from: data) {
            accounts = list
            let wanted = defaults.string(forKey: "currentAccount")
            current = list.first { $0.id == wanted } ?? list.first
        }
    }

    var deviceId: String {
        if let existing = defaults.string(forKey: "deviceId") { return existing }
        let made = UUID().uuidString.lowercased()
        defaults.set(made, forKey: "deviceId")
        return made
    }

    func signIn(_ account: Account) {
        accounts.removeAll { $0.id == account.id }
        accounts.append(account)
        current = account
        addingAccount = false
        persist()
    }

    func switchTo(_ account: Account) {
        current = account
        addingAccount = false
        defaults.set(account.id, forKey: "currentAccount")
    }

    func signOut(_ account: Account) {
        accounts.removeAll { $0.id == account.id }
        if current?.id == account.id { current = accounts.first }
        persist()
    }

    /// The server turned the token down: drop that account.
    func expired(_ account: Account) { signOut(account) }

    private func persist() {
        if let data = try? JSONEncoder().encode(accounts) { Keychain.write(accountsKey, data) }
        if let current { defaults.set(current.id, forKey: "currentAccount") } else { defaults.removeObject(forKey: "currentAccount") }
    }
}
