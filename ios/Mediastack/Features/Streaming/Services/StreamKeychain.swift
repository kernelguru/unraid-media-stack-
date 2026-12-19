import Foundation

/// Eigene Zugangsdaten für infinidysk/rclone (nur bei manueller Einrichtung).
/// Liegt im selben Keychain-Dienst wie KeychainStore, damit „Server trennen“ sie mitlöscht.
enum StreamKeychain {
    static func get(_ account: String) -> String {
        KeychainStore.get(account) ?? ""
    }

    static func set(_ value: String, for account: String) {
        KeychainStore.set(value, for: account)
    }
}
