import Foundation
import Security

struct GatewayKeychain: GatewaySecrets {
    private let service = "org.luma-mac.gateway.v1"
    private var storage: AccountKeychain { .init(service:service) }
    func read(_ id: UUID, interactive: Bool) throws -> String? {
        do { return try storage.read(id,interactive:interactive) }
        catch AccountFailure.missingKey { return nil }
    }
    func insert(_ secret: String, id: UUID) throws {
        let item: [String:Any] = [
            kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service,
            kSecAttrAccount as String:id.uuidString, kSecAttrSynchronizable as String:false,
            kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String:Data(secret.utf8)
        ]
        guard SecItemAdd(item as CFDictionary,nil) == errSecSuccess else { throw AccountFailure.keychain }
    }
    func remove(_ id: UUID) throws { try storage.remove(id) }
}
