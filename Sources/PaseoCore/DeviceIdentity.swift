import CryptoKit
import Foundation
import Security

/// Keychain storage is separate from the host targets managed by CloudSync.
/// The install UUID scopes the item so a reinstall does not inherit a previous installation's key.
enum DeviceIdentity {
    private static let lock = NSLock()
    private static let installation = HostStore().clientId

    static func key() throws -> Curve25519.Signing.PrivateKey {
        try lock.withLock {
            let attributes: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: AppIdentity.scoped("device-auth"),
                kSecAttrAccount as String: installation,
                kSecAttrSynchronizable as String: false,
            ]
            #if os(iOS)
            let query = attributes.merging([kSecUseDataProtectionKeychain as String: true]) { _, value in value }
            #else
            let query = attributes
            #endif
            let read = query.merging([
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]) { _, value in value }
            func existing() throws -> Curve25519.Signing.PrivateKey? {
                var item: CFTypeRef?
                let status = SecItemCopyMatching(read as CFDictionary, &item)
                if status == errSecItemNotFound { return nil }
                guard status == errSecSuccess, let bytes = item as? Data else {
                    throw BridgeError.runtime("无法读取设备身份（钥匙串 \(status)）")
                }
                return try Curve25519.Signing.PrivateKey(rawRepresentation: bytes)
            }

            if let stored = try existing() { return stored }
            let fresh = Curve25519.Signing.PrivateKey()
            let add = query.merging([
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecValueData as String: fresh.rawRepresentation,
            ]) { _, value in value }
            let status = SecItemAdd(add as CFDictionary, nil)
            if status == errSecDuplicateItem, let stored = try existing() { return stored }
            guard status == errSecSuccess else {
                throw BridgeError.runtime("无法保存设备身份（钥匙串 \(status)）")
            }
            return fresh
        }
    }
}
