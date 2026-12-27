import Foundation
import Security

/// A local, non-migrating identity survives reinstall while Keychain access remains
/// available. It is never synchronized to other devices or inferred from their names.
enum SyncDeviceIdentity {
    private static let cache = Cache()

    static func load(service: String = CodaIdentity.keychainService("sync-device")) async throws -> UUID {
        try await cache.load(service: service)
    }

    private actor Cache {
        private var identities: [String: UUID] = [:]

        func load(service: String) async throws -> UUID {
            if let identity = identities[service] { return identity }
            let identity = try await SyncDeviceIdentity.readOrCreate(service: service)
            identities[service] = identity
            return identity
        }
    }

    private static func readOrCreate(service: String) async throws -> UUID {
        try await Task.detached(priority: .utility) {
            // Stored in the shared KeychainVault item (legacy standalone item
            // migrates on first read) so it adds no extra password prompt.
            let key = "sync/" + service
            if let data = KeychainVault.shared.data(forKey: key, legacyService: service, legacyAccount: "device-id"),
               let value = String(data: data, encoding: .utf8),
               let identity = UUID(uuidString: value) {
                return identity
            }
            let identity = UUID()
            let status = KeychainVault.shared.set(Data(identity.uuidString.utf8), forKey: key)
            guard status == errSecSuccess else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
            }
            return identity
        }.value
    }
}
