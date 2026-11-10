import Foundation

@MainActor
final class SupabaseCompanionService: CompanionService {
    private let configuration: SupabaseConfiguration
    private let sessionStore: AuthenticatedSessionStore
    private let snapshotCache: ResidentSnapshotCache
    private let urlSession: URLSession
    private var residentID: UUID?
    private var helpRequestContext: [UUID: (question: String, idempotencyKey: UUID)] = [:]

    init(
        configuration: SupabaseConfiguration,
        sessionStore: AuthenticatedSessionStore? = nil,
        snapshotCache: ResidentSnapshotCache? = nil,
        urlSession: URLSession = .shared
    ) {
        self.configuration = configuration
        self.sessionStore = sessionStore ?? AuthenticatedSessionStore()
        self.snapshotCache = snapshotCache ?? ResidentSnapshotCache()
        self.urlSession = urlSession
    }

    func residentSnapshot() async throws -> ResidentSnapshot {
        do {
            let response: SnapshotResponse = try await invoke("get-resident-snapshot", body: EmptyRequest())
            let snapshot = try makeSnapshot(from: response)
            try? snapshotCache.save(snapshot)
            return snapshot
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            guard let cached = try? snapshotCache.load() else {
                throw error
            }
            residentID = cached.residentID
            return ResidentSnapshot(
                residentID: cached.residentID,
                localDate: cached.localDate,
                displayName: cached.displayName,
                locationSummary: cached.locationSummary,
                timeline: cached.timeline,
                availablePrompts: cached.availablePrompts,
                freshness: ServiceFreshness(
                    dataAsOf: cached.dataAsOf,
                    source: .cached,
                    isStale: true
                )
            )
        }
    }

    private func makeSnapshot(from response: SnapshotResponse) throws -> ResidentSnapshot {
        guard let residentID = UUID(uuidString: response.residentID) else {
            throw SupabaseServiceError.invalidResponse
        }
        self.residentID = residentID

        let timezone = TimeZone(identifier: response.timezoneIdentifier) ?? .current
        let localDate = Self.localDate(response.localDate, timezone: timezone)
        let timeline = try response.today.map { event in
            guard let id = UUID(uuidString: event.id),
                  let type = FactType(rawValue: event.eventType) else {
                throw SupabaseServiceError.invalidResponse
            }
            return TimelineItem(
                id: id,
                type: type,
                time: event.startsAt,
                summary: event.summary,
                confirmedBy: event.confirmationSource,
                confirmedAt: event.confirmedAt,
                isCurrent: type == .currentLocation
            )
        }

        let prompts = response.prompts.enumerated().map { index, text in
            Prompt(id: Self.promptIDs[index % Self.promptIDs.count], text: text)
        }
        return ResidentSnapshot(
            residentID: residentID,
            localDate: localDate,
            displayName: response.displayName,
            locationSummary: response.locationSummary,
            timeline: timeline,
            availablePrompts: prompts,
            freshness: ServiceFreshness(dataAsOf: response.dataAsOf, source: .remote, isStale: false)
        )
    }

    func ask(_ question: String) async throws -> ResidentAnswer {
        let response: AnswerResponse = try await invoke(
            "ask-resident-question",
            body: AskRequest(question: question)
        )
        guard let decisionID = UUID(uuidString: response.decisionID),
              let outcome = AnswerOutcome(rawValue: response.outcome),
              let nextAction = ResidentNextAction(rawValue: response.nextAction) else {
            throw SupabaseServiceError.invalidResponse
        }
        return ResidentAnswer(
            decisionID: decisionID,
            outcome: outcome,
            residentText: response.message,
            residentDetail: response.detail,
            location: response.location,
            confirmationSource: response.confirmationSource,
            confirmationTime: response.confirmedAt,
            freshness: ServiceFreshness(dataAsOf: response.dataAsOf, source: .remote, isStale: false),
            nextAction: nextAction
        )
    }

    func createHelpRequest(question: String, idempotencyKey: UUID) async throws -> HelpRequestStatus {
        let response: HelpResponse = try await invoke(
            "create-help-request",
            body: CreateHelpRequest(
                idempotencyKey: idempotencyKey.uuidString.lowercased(),
                questionSummary: question,
                priority: "normal"
            )
        )
        guard let requestID = UUID(uuidString: response.requestID) else {
            throw SupabaseServiceError.invalidResponse
        }
        helpRequestContext[requestID] = (question, idempotencyKey)
        return try await makeHelpStatus(response, requestID: requestID)
    }

    func helpRequest(id: UUID) async throws -> HelpRequestStatus? {
        let response: HelpResponse = try await invoke(
            "get-help-request-status",
            body: HelpStatusRequest(requestID: id.uuidString.lowercased())
        )
        return try await makeHelpStatus(response, requestID: id)
    }

    func allFacts() async throws -> [CareFact] {
        throw SupabaseServiceError.caregiverOperationUnavailable
    }

    func saveDraft(_ draft: CareFactDraft) async throws {
        throw SupabaseServiceError.caregiverOperationUnavailable
    }

    func confirmFact(id: UUID, caregiver: String) async throws {
        throw SupabaseServiceError.caregiverOperationUnavailable
    }

    func revokeFact(id: UUID, caregiver: String) async throws {
        throw SupabaseServiceError.caregiverOperationUnavailable
    }

    func allHelpRequests() async throws -> [HelpRequestStatus] {
        throw SupabaseServiceError.caregiverOperationUnavailable
    }

    func updateHelpRequest(id: UUID, lifecycle: HelpRequestLifecycle, response: String?) async throws {
        throw SupabaseServiceError.caregiverOperationUnavailable
    }

    func auditLog() async throws -> [AuditEntry] {
        throw SupabaseServiceError.caregiverOperationUnavailable
    }

    func restoreDemoData() async throws {
        throw SupabaseServiceError.caregiverOperationUnavailable
    }

    private func invoke<Request: Encodable, Response: Decodable>(
        _ function: String,
        body: Request,
        retryingAfterRefresh: Bool = false
    ) async throws -> Response {
        let session = try await validSession(forceRefresh: retryingAfterRefresh)
        let endpoint = configuration.url
            .appendingPathComponent("functions")
            .appendingPathComponent("v1")
            .appendingPathComponent(function)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.encoder.encode(body)

        let (data, response) = try await urlSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SupabaseServiceError.invalidResponse
        }
        if httpResponse.statusCode == 401 && !retryingAfterRefresh {
            try sessionStore.clear()
            return try await invoke(function, body: body, retryingAfterRefresh: true)
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let serverError = try? Self.decoder.decode(ServerErrorResponse.self, from: data)
            throw SupabaseServiceError.server(
                status: httpResponse.statusCode,
                message: serverError?.message ?? "The server could not complete the request."
            )
        }
        do {
            return try Self.decoder.decode(Response.self, from: data)
        } catch {
            throw SupabaseServiceError.invalidResponse
        }
    }

    private func validSession(forceRefresh: Bool) async throws -> AuthenticatedSession {
        if let session = try sessionStore.load() {
            if !forceRefresh && session.expiresAt.timeIntervalSinceNow > 60 {
                return session
            }
            do {
                return try await refresh(session.refreshToken)
            } catch SupabaseServiceError.authenticationFailed {
                try sessionStore.clear()
            } catch {
                // Keep the refresh token during transient network or server failures.
                throw error
            }
        }
        guard let email = configuration.deviceEmail,
              let password = configuration.devicePassword else {
            throw SupabaseServiceError.deviceProvisioningRequired
        }
        return try await signIn(email: email, password: password)
    }

    private func signIn(email: String, password: String) async throws -> AuthenticatedSession {
        try await authenticate(
            grant: "password",
            body: PasswordGrant(email: email, password: password)
        )
    }

    private func refresh(_ refreshToken: String) async throws -> AuthenticatedSession {
        try await authenticate(
            grant: "refresh_token",
            body: RefreshGrant(refreshToken: refreshToken)
        )
    }

    private func authenticate<Request: Encodable>(
        grant: String,
        body: Request
    ) async throws -> AuthenticatedSession {
        var components = URLComponents(
            url: configuration.url.appendingPathComponent("auth/v1/token"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "grant_type", value: grant)]
        guard let endpoint = components?.url else {
            throw SupabaseServiceError.invalidResponse
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.encoder.encode(body)

        let (data, response) = try await urlSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SupabaseServiceError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode),
              let token = try? Self.decoder.decode(TokenResponse.self, from: data) else {
            throw SupabaseServiceError.authenticationFailed
        }
        let session = AuthenticatedSession(
            accessToken: token.accessToken,
            refreshToken: token.refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(token.expiresIn))
        )
        try sessionStore.save(session)
        return session
    }

    private func makeHelpStatus(
        _ response: HelpResponse,
        requestID: UUID
    ) async throws -> HelpRequestStatus {
        guard let lifecycle = HelpRequestLifecycle(rawValue: response.lifecycle) else {
            throw SupabaseServiceError.invalidResponse
        }
        let context = helpRequestContext[requestID]
        let resolvedResidentID: UUID
        if let residentID {
            resolvedResidentID = residentID
        } else {
            resolvedResidentID = try await residentSnapshot().residentID
        }
        let updatedAt = response.acknowledgedAt ?? response.sentAt ?? response.createdAt
        return HelpRequestStatus(
            id: requestID,
            residentID: resolvedResidentID,
            questionSummary: context?.question ?? "Help requested.",
            idempotencyKey: context?.idempotencyKey ?? requestID,
            lifecycle: lifecycle,
            recipients: [],
            createdAt: response.createdAt,
            sentAt: response.sentAt,
            acknowledgedAt: response.acknowledgedAt,
            closedAt: nil,
            failureReason: response.failureMessage,
            staffResponse: nil,
            updatedAt: updatedAt
        )
    }

    private static func localDate(_ value: String, timezone: TimeZone) -> Date {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timezone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: value) ?? Date()
    }

    private static let encoder = JSONEncoder()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = ISO8601DateFormatter.fractional.date(from: value)
                ?? ISO8601DateFormatter.standard.date(from: value) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected an ISO 8601 timestamp."
            )
        }
        return decoder
    }()
    private static let promptIDs = [
        UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
        UUID(uuidString: "10000000-0000-0000-0000-000000000002")!,
        UUID(uuidString: "10000000-0000-0000-0000-000000000003")!
    ]
}

private extension ISO8601DateFormatter {
    static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static let standard = ISO8601DateFormatter()
}

private struct EmptyRequest: Encodable {}

private struct AskRequest: Encodable {
    let question: String
}

private struct CreateHelpRequest: Encodable {
    let idempotencyKey: String
    let questionSummary: String
    let priority: String
}

private struct HelpStatusRequest: Encodable {
    let requestID: String
}

private struct PasswordGrant: Encodable {
    let email: String
    let password: String
}

private struct RefreshGrant: Encodable {
    let refreshToken: String

    enum CodingKeys: String, CodingKey {
        case refreshToken = "refresh_token"
    }
}

private struct TokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

private struct SnapshotResponse: Decodable {
    let residentID: String
    let displayName: String
    let locationSummary: String
    let localDate: String
    let timezoneIdentifier: String
    let dataAsOf: Date
    let prompts: [String]
    let today: [SnapshotEvent]
}

private struct SnapshotEvent: Decodable {
    let id: String
    let eventType: String
    let startsAt: Date
    let endsAt: Date
    let summary: String
    let detail: String?
    let location: String?
    let confirmationSource: String
    let confirmedAt: Date
}

private struct AnswerResponse: Decodable {
    let decisionID: String
    let outcome: String
    let message: String
    let detail: String?
    let location: String?
    let confirmationSource: String?
    let confirmedAt: Date?
    let dataAsOf: Date
    let nextAction: String
}

private struct HelpResponse: Decodable {
    let requestID: String
    let lifecycle: String
    let createdAt: Date
    let sentAt: Date?
    let acknowledgedAt: Date?
    let failureMessage: String?
}

private struct ServerErrorResponse: Decodable {
    let message: String
}

struct ResidentSnapshotCache {
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let directory = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("ResidentCache", isDirectory: true)
            self.fileURL = directory.appendingPathComponent("snapshot.json")
        }
    }

    func save(_ snapshot: ResidentSnapshot) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
    }

    func load() throws -> ResidentSnapshot? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(ResidentSnapshot.self, from: data)
    }
}

enum SupabaseServiceError: LocalizedError, Equatable {
    case deviceProvisioningRequired
    case authenticationFailed
    case invalidResponse
    case caregiverOperationUnavailable
    case server(status: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .deviceProvisioningRequired:
            "This phone needs its development resident-device sign-in configured once."
        case .authenticationFailed:
            "The resident-device sign-in could not be completed."
        case .invalidResponse:
            "The server returned information the app could not read."
        case .caregiverOperationUnavailable:
            "Caregiver operations are not available through the resident service."
        case .server(_, let message):
            message
        }
    }
}
