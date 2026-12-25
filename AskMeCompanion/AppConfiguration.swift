import Foundation
import Security

enum ServiceEnvironment: String, Codable, Equatable {
    case local
    case development
    case staging
    case production
}

enum VoiceProvider: String, Codable, Equatable, Sendable {
    case appleOnDevice
    case openAILive
    case amazonNovaSonic
}

enum NotificationDeliveryMode: String, Codable, Equatable, Sendable {
    case inAppOnly
    case apns
}

struct VoiceConfiguration: Equatable, Sendable {
    let provider: VoiceProvider
    let sessionBrokerURL: URL?
}

struct SupabaseConfiguration: Equatable {
    let url: URL
    let anonKey: String
    let deviceEmail: String?
    let devicePassword: String?
}

struct AppConfiguration: Equatable {
    let serviceEnvironment: ServiceEnvironment
    let supabase: SupabaseConfiguration?
    let voice: VoiceConfiguration
    let notificationDeliveryMode: NotificationDeliveryMode

    static func loadForCurrentProcess(
        bundle: Bundle = .main,
        defaults: UserDefaults = .standard
    ) throws -> AppConfiguration {
        try load(
            environment: environmentForLaunch(
                environment: ProcessInfo.processInfo.environment,
                defaults: defaults
            ),
            bundle: bundle
        )
    }

    static func environmentForLaunch(
        environment: [String: String],
        defaults _: UserDefaults
    ) -> [String: String] {
        environment
    }

    static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundle: Bundle = .main
    ) throws -> AppConfiguration {
        let rawEnvironment = environment["ASKME_SERVICE_ENVIRONMENT"]
            ?? bundle.object(forInfoDictionaryKey: "AskMeServiceEnvironment") as? String
            ?? ServiceEnvironment.local.rawValue

        guard let serviceEnvironment = ServiceEnvironment(rawValue: rawEnvironment.lowercased()) else {
            throw AppConfigurationError.invalidServiceEnvironment(rawEnvironment)
        }

        let voice = try loadVoiceConfiguration(environment: environment, bundle: bundle)
        let notificationDeliveryMode = try loadNotificationDeliveryMode(
            environment: environment,
            bundle: bundle
        )

        guard serviceEnvironment != .local else {
            return AppConfiguration(
                serviceEnvironment: .local,
                supabase: nil,
                voice: voice,
                notificationDeliveryMode: notificationDeliveryMode
            )
        }

        let rawURL = environment["SUPABASE_URL"]
            ?? bundle.object(forInfoDictionaryKey: "SupabaseURL") as? String
        let anonKey = environment["SUPABASE_ANON_KEY"]
            ?? bundle.object(forInfoDictionaryKey: "SupabaseAnonKey") as? String

        guard let rawURL, let url = URL(string: rawURL), url.scheme == "https" else {
            throw AppConfigurationError.missingOrInvalidSupabaseURL
        }
        guard let anonKey, !anonKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppConfigurationError.missingSupabaseAnonKey
        }

        #if DEBUG
        let deviceEmail = environment["ASKME_DEVICE_EMAIL"]
        let devicePassword = environment["ASKME_DEVICE_PASSWORD"]
        #else
        let deviceEmail: String? = nil
        let devicePassword: String? = nil
        #endif

        return AppConfiguration(
            serviceEnvironment: serviceEnvironment,
            supabase: SupabaseConfiguration(
                url: url,
                anonKey: anonKey,
                deviceEmail: deviceEmail,
                devicePassword: devicePassword
            ),
            voice: voice,
            notificationDeliveryMode: notificationDeliveryMode
        )
    }

    private static func loadNotificationDeliveryMode(
        environment: [String: String],
        bundle: Bundle
    ) throws -> NotificationDeliveryMode {
        let rawMode = environment["ASKME_NOTIFICATION_DELIVERY"]
            ?? bundle.object(forInfoDictionaryKey: "AskMeNotificationDelivery") as? String
            ?? NotificationDeliveryMode.inAppOnly.rawValue

        guard let mode = NotificationDeliveryMode(rawValue: rawMode) else {
            throw AppConfigurationError.invalidNotificationDeliveryMode(rawMode)
        }
        return mode
    }

    private static func loadVoiceConfiguration(
        environment: [String: String],
        bundle: Bundle
    ) throws -> VoiceConfiguration {
        let rawProvider = environment["ASKME_VOICE_PROVIDER"]
            ?? bundle.object(forInfoDictionaryKey: "AskMeVoiceProvider") as? String
            ?? VoiceProvider.appleOnDevice.rawValue

        guard let provider = VoiceProvider(rawValue: rawProvider) else {
            throw AppConfigurationError.invalidVoiceProvider(rawProvider)
        }
        guard provider != .appleOnDevice else {
            return VoiceConfiguration(provider: provider, sessionBrokerURL: nil)
        }

        let rawBrokerURL = environment["VOICE_SESSION_BROKER_URL"]
            ?? bundle.object(forInfoDictionaryKey: "VoiceSessionBrokerURL") as? String
        guard let rawBrokerURL,
              let brokerURL = URL(string: rawBrokerURL),
              brokerURL.scheme == "https" else {
            throw AppConfigurationError.missingOrInvalidVoiceSessionBrokerURL
        }

        return VoiceConfiguration(provider: provider, sessionBrokerURL: brokerURL)
    }
}

enum AppConfigurationError: LocalizedError, Equatable {
    case invalidServiceEnvironment(String)
    case invalidVoiceProvider(String)
    case invalidNotificationDeliveryMode(String)
    case missingOrInvalidSupabaseURL
    case missingSupabaseAnonKey
    case missingOrInvalidVoiceSessionBrokerURL
    case missingSupabaseConfiguration

    var errorDescription: String? {
        switch self {
        case .invalidServiceEnvironment(let value):
            "Unknown service environment: \(value)."
        case .invalidVoiceProvider(let value):
            "Unknown voice provider: \(value)."
        case .invalidNotificationDeliveryMode(let value):
            "Unknown notification delivery mode: \(value)."
        case .missingOrInvalidSupabaseURL:
            "SupabaseURL must be configured with a valid HTTPS URL."
        case .missingSupabaseAnonKey:
            "SupabaseAnonKey is required for a remote service environment."
        case .missingOrInvalidVoiceSessionBrokerURL:
            "VoiceSessionBrokerURL must be configured with a valid HTTPS URL for a hosted voice provider."
        case .missingSupabaseConfiguration:
            "The remote service is missing its Supabase configuration."
        }
    }
}

protocol CredentialStore: Sendable {
    func data(for key: String) throws -> Data?
    func set(_ data: Data, for key: String) throws
    func removeValue(for key: String) throws
}

struct AuthenticatedSession: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date
}

struct AuthenticatedSessionStore: Sendable {
    private static let sessionKey = "authenticated-session"
    private let credentials: any CredentialStore

    init(credentials: any CredentialStore = KeychainCredentialStore()) {
        self.credentials = credentials
    }

    func load() throws -> AuthenticatedSession? {
        guard let data = try credentials.data(for: Self.sessionKey) else { return nil }
        return try JSONDecoder().decode(AuthenticatedSession.self, from: data)
    }

    func save(_ session: AuthenticatedSession) throws {
        try credentials.set(JSONEncoder().encode(session), for: Self.sessionKey)
    }

    func clear() throws {
        try credentials.removeValue(for: Self.sessionKey)
    }
}

struct KeychainCredentialStore: CredentialStore {
    private let service: String

    init(service: String = Bundle.main.bundleIdentifier ?? "AskMeCompanion") {
        self.service = service
    }

    func data(for key: String) throws -> Data? {
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return result as? Data
    }

    func set(_ data: Data, for key: String) throws {
        let query = baseQuery(for: key)
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)

        if updateStatus == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(newItem as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
        } else if updateStatus != errSecSuccess {
            throw KeychainError(status: updateStatus)
        }
    }

    func removeValue(for key: String) throws {
        let status = SecItemDelete(baseQuery(for: key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }

    private func baseQuery(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }
}

struct KeychainError: LocalizedError {
    let status: OSStatus

    var errorDescription: String? {
        SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)."
    }
}

@MainActor
enum AppDependencyFactory {
    static func makeService(
        configuration: AppConfiguration,
        useInMemoryLocalStore: Bool = false
    ) throws -> any CompanionService {
        switch configuration.serviceEnvironment {
        case .local:
            return try LocalCompanionService(inMemory: useInMemoryLocalStore)
        case .development, .staging, .production:
            guard let supabase = configuration.supabase else {
                throw AppConfigurationError.missingSupabaseConfiguration
            }
            return SupabaseCompanionService(configuration: supabase)
        }
    }
}
