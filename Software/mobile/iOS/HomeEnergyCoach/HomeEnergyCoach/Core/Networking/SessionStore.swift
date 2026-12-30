import Foundation
import Security

/// The signed-in user as far as the app must remember it between launches.
struct UserSession: Codable, Equatable, Sendable {
    var refreshToken: String
    var userID: String
    var userName: String
    /// `false` until the questionnaire has been sent.
    var hasProfile: Bool
}

/// Raw storage for the session, so tests don't touch the Keychain.
@MainActor
protocol SecureStoring: AnyObject {
    func read() -> Data?
    func write(_ data: Data)
    func delete()
}

/// Holds the tokens. The access token stays in memory; the session (with the refresh token)
/// is saved in the Keychain only when the user wants to be remembered.
@MainActor
final class SessionStore {
    private(set) var accessToken: String?
    private(set) var session: UserSession?

    private let storage: SecureStoring
    private var isRemembered: Bool

    init(storage: SecureStoring) {
        self.storage = storage
        session = storage.read().flatMap { try? JSONDecoder().decode(UserSession.self, from: $0) }
        isRemembered = session != nil
    }

    func signIn(_ response: AuthResponseDTO, remember: Bool) {
        isRemembered = remember
        if !remember { storage.delete() }
        update(with: response)
    }

    /// Stores the rotated tokens after a refresh.
    func update(with response: AuthResponseDTO) {
        accessToken = response.accessToken
        session = UserSession(refreshToken: response.refreshToken, userID: response.user.id,
                              userName: response.user.name, hasProfile: response.user.hasProfile)
        save()
    }

    func markProfileSaved() {
        session?.hasProfile = true
        save()
    }

    func clear() {
        accessToken = nil
        session = nil
        isRemembered = false
        storage.delete()
    }

    private func save() {
        guard isRemembered, let session, let data = try? JSONEncoder().encode(session) else { return }
        storage.write(data)
    }
}

/// One generic-password item, readable only on this device after the first unlock.
@MainActor
final class KeychainStorage: SecureStoring {
    private let service: String
    private let account = "session"

    init(service: String = "com.greenhabit.HomeEnergyCoach.session", defaults: UserDefaults = .standard) {
        self.service = service
        // Keychain items survive deleting the app; a fresh install must start signed out.
        let installedKey = "hasLaunchedBefore"
        if !defaults.bool(forKey: installedKey) {
            delete()
            defaults.set(true, forKey: installedKey)
        }
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func read() -> Data? {
        var query = self.query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    func write(_ data: Data) {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            let item = query.merging(attributes) { _, new in new }
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
