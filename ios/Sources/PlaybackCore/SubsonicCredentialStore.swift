import Foundation
import Security

/// Credentials for one user-owned Subsonic server. Never send this value to the EchoNest API.
public struct SubsonicCredentials: Sendable, Equatable, Codable {
    public let username: String
    public let password: String

    public init(username: String, password: String,
                allowEmptyPassword: Bool = false) throws {
        guard !username.isEmpty, allowEmptyPassword || !password.isEmpty else {
            throw SubsonicCredentialStoreError.emptyCredentials
        }
        self.username = username
        self.password = password
    }
}

public enum SubsonicCredentialStoreError: Error, Equatable {
    case emptyCredentials
    case encodingFailed
    case keychainStatus(OSStatus)
}

/// Stores credentials in the platform Keychain, scoped by a stable server identifier.
public actor SubsonicCredentialStore {
    private let service: String

    public init(service: String = Bundle.main.bundleIdentifier ?? "com.haostudio.echonest") {
        self.service = service
    }

    public func save(_ credentials: SubsonicCredentials, for serverID: String) throws {
        guard !serverID.isEmpty else { throw SubsonicCredentialStoreError.emptyCredentials }
        guard let data = try? JSONEncoder().encode(credentials) else {
            throw SubsonicCredentialStoreError.encodingFailed
        }

        let key = baseQuery(serverID: serverID)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw SubsonicCredentialStoreError.keychainStatus(updateStatus)
        }

        var insert = key
        attributes.forEach { insert[$0.key] = $0.value }
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SubsonicCredentialStoreError.keychainStatus(addStatus)
        }
    }

    public func load(for serverID: String) throws -> SubsonicCredentials? {
        guard !serverID.isEmpty else { throw SubsonicCredentialStoreError.emptyCredentials }
        var query = baseQuery(serverID: serverID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw SubsonicCredentialStoreError.keychainStatus(status)
        }
        guard let data = result as? Data,
              let credentials = try? JSONDecoder().decode(SubsonicCredentials.self, from: data) else {
            throw SubsonicCredentialStoreError.encodingFailed
        }
        return credentials
    }

    public func delete(for serverID: String) throws {
        guard !serverID.isEmpty else { throw SubsonicCredentialStoreError.emptyCredentials }
        let status = SecItemDelete(baseQuery(serverID: serverID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SubsonicCredentialStoreError.keychainStatus(status)
        }
    }

    private func baseQuery(serverID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: serverID
        ]
    }
}
