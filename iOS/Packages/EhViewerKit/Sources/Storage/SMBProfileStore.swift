import Domain
import Foundation

actor SMBProfileStore {
    private struct Envelope: Codable, Sendable {
        static let currentVersion = 1

        var version = currentVersion
        var profiles: [SMBStorageProfile]
    }

    private enum Key {
        static let profiles = "storage.smb.profiles.v1"
        static let selectionKind = "storage.download.originals.kind"
        static let selectedProfile = "storage.download.originals.smb-profile"
    }

    private let settings: any SettingsStore
    private let secureStorage: any SecureStore

    init(settings: any SettingsStore, secureStorage: any SecureStore) {
        self.settings = settings
        self.secureStorage = secureStorage
    }

    func profiles() async -> [SMBStorageProfile] {
        await loadProfiles().sorted {
            if $0.name != $1.name {
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return $0.id < $1.id
        }
    }

    func profile(id: String) async -> SMBStorageProfile? {
        await loadProfiles().first { $0.id == id }
    }

    func password(profileID: String) async throws -> String {
        guard let password = try await secureStorage.string(
            for: .smbPassword(profileID: profileID)
        ) else {
            throw AppError.authentication(.required)
        }
        return password
    }

    func selection() async -> DownloadOriginalsStorageSelection {
        guard await settings.string(forKey: Key.selectionKind, defaultValue: "local") == "smb",
              let profileID = await settings.string(forKey: Key.selectedProfile, defaultValue: nil),
              await profile(id: profileID) != nil else {
            return .local
        }
        return .smb(profileID: profileID)
    }

    func save(_ candidate: SMBStorageProfile, password: String?) async throws -> SMBStorageProfile {
        let profile = try Self.validated(candidate)
        let existing = await self.profile(id: profile.id)
        if let password {
            try await secureStorage.set(password, for: .smbPassword(profileID: profile.id))
        } else {
            let hasCredential = try await secureStorage.containsValue(
                for: .smbPassword(profileID: profile.id)
            )
            if existing == nil || !hasCredential {
                throw AppError.authentication(.required)
            }
        }

        var values = await loadProfiles()
        if let index = values.firstIndex(where: { $0.id == profile.id }) {
            values[index] = profile
        } else {
            values.append(profile)
        }
        await persist(values)
        return profile
    }

    func remove(id: String) async throws {
        var values = await loadProfiles()
        values.removeAll { $0.id == id }
        await persist(values)
        try await secureStorage.removeValue(for: .smbPassword(profileID: id))
        if case let .smb(selectedID) = await selection(), selectedID == id {
            await selectLocal()
        }
    }

    func selectLocal() async {
        await settings.set("local", forKey: Key.selectionKind)
        await settings.set(nil, forKey: Key.selectedProfile)
    }

    func select(profileID: String) async throws {
        guard await profile(id: profileID) != nil else { throw AppError.file(.notFound) }
        _ = try await password(profileID: profileID)
        await settings.set("smb", forKey: Key.selectionKind)
        await settings.set(profileID, forKey: Key.selectedProfile)
    }

    static func validated(_ candidate: SMBStorageProfile) throws -> SMBStorageProfile {
        var profile = candidate
        profile.id = profile.id.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.host = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.share = profile.share.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.username = profile.username.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.domain = profile.domain.trimmingCharacters(in: .whitespacesAndNewlines)

        let allowedID = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard !profile.id.isEmpty,
              profile.id.unicodeScalars.allSatisfy(allowedID.contains),
              !profile.host.isEmpty,
              !profile.host.contains("/"),
              !profile.host.contains("\\"),
              !profile.host.contains("\0"),
              (1...65_535).contains(profile.port),
              !profile.share.isEmpty,
              !profile.share.contains("/"),
              !profile.share.contains("\\"),
              !profile.share.contains("\0"),
              (5...300).contains(profile.timeoutSeconds) else {
            throw AppError.file(.invalidFormat)
        }

        let rawBase = profile.basePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        profile.basePath = rawBase.isEmpty ? "" : try GalleryResourcePath(rawBase).value
        if profile.name.isEmpty { profile.name = "\(profile.host)/\(profile.share)" }
        return profile
    }

    private func loadProfiles() async -> [SMBStorageProfile] {
        guard let raw = await settings.string(forKey: Key.profiles, defaultValue: nil),
              let data = raw.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.version == Envelope.currentVersion else {
            return []
        }
        return envelope.profiles.compactMap { try? Self.validated($0) }
    }

    private func persist(_ profiles: [SMBStorageProfile]) async {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(Envelope(profiles: profiles)),
              let raw = String(data: data, encoding: .utf8) else { return }
        await settings.set(raw, forKey: Key.profiles)
    }
}
