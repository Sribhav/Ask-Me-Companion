import Foundation

/// The only routes the conversational layer may return.
enum ConversationRouteKind: String, Codable, Sendable {
    case chat
    case informationRequest
    case clarificationRequired
    case urgentEscalation
    case unsupported
}

/// The allowlisted information intents available to the conversational layer.
enum ConversationIntent: String, Codable, CaseIterable, Sendable {
    case meal
    case wakeTime
    case call
    case medication
    case symptom
    case hydration
    case personLocation
    case nextEvent
    case visit
    case appointment
    case dailyCare
    case sleep
    case personalItem
    case currentLocation
    case dateTime
    case todaySummary
    case imageQuestion
    case helpRequest
}

/// Relative date scope resolved by the server using the resident's timezone.
enum ConversationDateScope: String, Codable, Sendable {
    case today
    case yesterday
    case tomorrow
    case recent
    case unspecified
}

/// Typed parameters for an allowlisted query plan.
///
/// This type intentionally has no SQL, table names, free-form filters, or resident IDs.
/// The server derives resident scope and authorization from the authenticated session.
struct ConversationQueryPlan: Codable, Equatable, Sendable {
    let version: Int
    let intent: ConversationIntent
    let dateScope: ConversationDateScope
    let meal: String?
    let personName: String?
    let itemName: String?
    let activityName: String?
    let medicationPeriod: String?

    init(
        version: Int = 1,
        intent: ConversationIntent,
        dateScope: ConversationDateScope = .unspecified,
        meal: String? = nil,
        personName: String? = nil,
        itemName: String? = nil,
        activityName: String? = nil,
        medicationPeriod: String? = nil
    ) {
        self.version = version
        self.intent = intent
        self.dateScope = dateScope
        self.meal = meal
        self.personName = personName
        self.itemName = itemName
        self.activityName = activityName
        self.medicationPeriod = medicationPeriod
    }
}

/// A short-lived turn retained only for the active conversation session.
struct ConversationTurn: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable {
        case resident
        case companion
    }

    let role: Role
    let text: String
    let createdAt: Date
}

/// Request sent to the server-owned conversational orchestrator.
struct ConversationTurnRequest: Codable, Equatable, Sendable {
    let version: Int
    let sessionID: UUID
    let utterance: String
    let residentTimeZoneIdentifier: String
    let recentTurns: [ConversationTurn]

    init(
        version: Int = 1,
        sessionID: UUID,
        utterance: String,
        residentTimeZoneIdentifier: String,
        recentTurns: [ConversationTurn] = []
    ) {
        self.version = version
        self.sessionID = sessionID
        self.utterance = utterance
        self.residentTimeZoneIdentifier = residentTimeZoneIdentifier
        self.recentTurns = recentTurns
    }
}

/// Resident-safe routing output. Internal prompts, chain-of-thought, raw records,
/// matched IDs, and authorization diagnostics must never be included here.
struct ConversationTurnResponse: Codable, Equatable, Sendable {
    let version: Int
    let sessionID: UUID
    let route: ConversationRouteKind
    let intent: ConversationIntent?
    let queryPlan: ConversationQueryPlan?
    let message: String?
    let clarification: String?
    let residentAnswer: ResidentAnswer?
    let usedDeterministicFallback: Bool
    let createdAt: Date

    static func chat(
        sessionID: UUID,
        message: String,
        usedDeterministicFallback: Bool = false,
        createdAt: Date = Date()
    ) -> ConversationTurnResponse {
        ConversationTurnResponse(
            version: 1,
            sessionID: sessionID,
            route: .chat,
            intent: nil,
            queryPlan: nil,
            message: message,
            clarification: nil,
            residentAnswer: nil,
            usedDeterministicFallback: usedDeterministicFallback,
            createdAt: createdAt
        )
    }

    static func clarification(
        sessionID: UUID,
        prompt: String,
        intent: ConversationIntent? = nil,
        usedDeterministicFallback: Bool = false,
        createdAt: Date = Date()
    ) -> ConversationTurnResponse {
        ConversationTurnResponse(
            version: 1,
            sessionID: sessionID,
            route: .clarificationRequired,
            intent: intent,
            queryPlan: nil,
            message: nil,
            clarification: prompt,
            residentAnswer: nil,
            usedDeterministicFallback: usedDeterministicFallback,
            createdAt: createdAt
        )
    }
}

@MainActor
protocol ConversationService: AnyObject {
    func continueConversation(_ request: ConversationTurnRequest) async throws -> ConversationTurnResponse
}

/// In-memory session context. It is intentionally not Codable-backed or persisted.
@MainActor
final class ConversationSessionStore {
    private let maximumTurnCount: Int
    private var turnsBySession: [UUID: [ConversationTurn]] = [:]

    init(maximumTurnCount: Int = 8) {
        self.maximumTurnCount = max(1, maximumTurnCount)
    }

    func turns(for sessionID: UUID) -> [ConversationTurn] {
        turnsBySession[sessionID] ?? []
    }

    func append(_ turn: ConversationTurn, to sessionID: UUID) {
        var turns = turnsBySession[sessionID] ?? []
        turns.append(turn)
        turnsBySession[sessionID] = Array(turns.suffix(maximumTurnCount))
    }

    func clear(sessionID: UUID) {
        turnsBySession.removeValue(forKey: sessionID)
    }

    func clearAll() {
        turnsBySession.removeAll()
    }
}

/// Temporary deterministic route classifier used until the server LLM endpoint is enabled.
///
/// It only decides whether the utterance belongs to the existing factual path. It never
/// fabricates chat content or bypasses CompanionService verification.
struct DeterministicConversationScaffold: Sendable {
    func route(_ utterance: String) -> ConversationRouteKind {
        let normalized = utterance.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if normalized.isEmpty {
            return .clarificationRequired
        }

        if Self.urgentTerms.contains(where: normalized.contains) {
            return .urgentEscalation
        }

        if Self.informationCues.contains(where: normalized.contains) {
            return .informationRequest
        }

        if normalized.contains("?") {
            return .informationRequest
        }

        return .chat
    }

    func queryPlan(for utterance: String) -> ConversationQueryPlan? {
        let normalized = utterance.lowercased()

        if normalized.contains("breakfast") || normalized.contains("lunch") || normalized.contains("dinner") {
            let meal = ["breakfast", "lunch", "dinner"].first { normalized.contains($0) }
            return ConversationQueryPlan(intent: .meal, dateScope: .today, meal: meal)
        }

        if normalized.contains("next") || normalized.contains("doing") {
            return ConversationQueryPlan(intent: .nextEvent, dateScope: .today)
        }

        if normalized.contains("today") || normalized.contains("my day") {
            return ConversationQueryPlan(intent: .todaySummary, dateScope: .today)
        }

        if normalized.contains("what time") || normalized.contains("what day") || normalized.contains("date") {
            return ConversationQueryPlan(intent: .dateTime)
        }

        if normalized.contains("dizzy") || normalized.contains("pain") || normalized.contains("hurt") {
            return ConversationQueryPlan(intent: .symptom)
        }

        return nil
    }

    private static let urgentTerms = [
        "dizzy", "pain", "hurt", "fell", "fall", "chest", "breathing",
        "can't breathe", "cannot breathe", "emergency", "unwell"
    ]

    private static let informationCues = [
        "when", "what", "where", "who", "did i", "have i", "am i",
        "is my", "tell me about", "what's next", "what is next"
    ]
}

@MainActor
final class ConversationCoordinator {
    private let service: any CompanionService
    private let conversationService: (any ConversationService)?
    private let sessionStore: ConversationSessionStore
    private let fallback = DeterministicConversationScaffold()

    init(
        service: any CompanionService,
        conversationService: (any ConversationService)? = nil,
        sessionStore: ConversationSessionStore? = nil
    ) {
        self.service = service
        self.conversationService = conversationService
        self.sessionStore = sessionStore ?? ConversationSessionStore()
    }

    func send(
        utterance: String,
        sessionID: UUID,
        residentTimeZoneIdentifier: String
    ) async throws -> ConversationTurnResponse {
        let request = ConversationTurnRequest(
            sessionID: sessionID,
            utterance: utterance,
            residentTimeZoneIdentifier: residentTimeZoneIdentifier,
            recentTurns: sessionStore.turns(for: sessionID)
        )

        var response: ConversationTurnResponse
        if let conversationService {
            do {
                response = try await conversationService.continueConversation(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                response = try await deterministicResponse(for: request)
            }
        } else {
            response = try await deterministicResponse(for: request)
        }

        if response.residentAnswer == nil,
           response.route == .informationRequest || response.route == .urgentEscalation {
            let answer = try await service.ask(request.utterance)
            response = ConversationTurnResponse(
                version: response.version,
                sessionID: response.sessionID,
                route: response.route,
                intent: response.intent,
                queryPlan: response.queryPlan,
                message: response.message,
                clarification: response.clarification,
                residentAnswer: answer,
                usedDeterministicFallback: response.usedDeterministicFallback,
                createdAt: response.createdAt
            )
        }

        sessionStore.append(
            ConversationTurn(role: .resident, text: utterance, createdAt: Date()),
            to: sessionID
        )
        if let responseText = response.message ?? response.clarification ?? response.residentAnswer?.residentText {
            sessionStore.append(
                ConversationTurn(role: .companion, text: responseText, createdAt: response.createdAt),
                to: sessionID
            )
        }
        return response
    }

    func clearSession(_ sessionID: UUID) {
        sessionStore.clear(sessionID: sessionID)
    }

    private func deterministicResponse(
        for request: ConversationTurnRequest
    ) async throws -> ConversationTurnResponse {
        switch fallback.route(request.utterance) {
        case .chat:
            return .chat(
                sessionID: request.sessionID,
                message: "I’m here with you. You can tell me what you’re thinking, or ask me about your day.",
                usedDeterministicFallback: true
            )
        case .clarificationRequired:
            return .clarification(
                sessionID: request.sessionID,
                prompt: "What would you like to know?",
                usedDeterministicFallback: true
            )
        case .urgentEscalation:
            let answer = try await service.ask(request.utterance)
            return ConversationTurnResponse(
                version: 1,
                sessionID: request.sessionID,
                route: .urgentEscalation,
                intent: .symptom,
                queryPlan: fallback.queryPlan(for: request.utterance),
                message: nil,
                clarification: nil,
                residentAnswer: answer,
                usedDeterministicFallback: true,
                createdAt: Date()
            )
        case .informationRequest:
            let answer = try await service.ask(request.utterance)
            return ConversationTurnResponse(
                version: 1,
                sessionID: request.sessionID,
                route: .informationRequest,
                intent: fallback.queryPlan(for: request.utterance)?.intent,
                queryPlan: fallback.queryPlan(for: request.utterance),
                message: nil,
                clarification: nil,
                residentAnswer: answer,
                usedDeterministicFallback: true,
                createdAt: Date()
            )
        case .unsupported:
            return ConversationTurnResponse(
                version: 1,
                sessionID: request.sessionID,
                route: .unsupported,
                intent: nil,
                queryPlan: nil,
                message: "I can chat with you or help look up confirmed information about your day.",
                clarification: nil,
                residentAnswer: nil,
                usedDeterministicFallback: true,
                createdAt: Date()
            )
        }
    }
}
