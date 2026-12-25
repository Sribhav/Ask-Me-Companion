import CryptoKit
import Foundation
import UIKit

@MainActor
final class SupabaseCompanionService: CompanionService, ConversationService, DeviceAuthenticationService, AccessAdministrationService, PhotoConsentAdministrationService, ImageQuestionConsentAdministrationService, ImageQuestionAuthorizationService, CaregiverChangeStreamingService, NotificationEndpointService, NotificationDeliveryAttemptService, HelpRequestTransferService, CaregiverShiftService {
    private let configuration: SupabaseConfiguration
    private let sessionStore: AuthenticatedSessionStore
    private let snapshotCache: ResidentSnapshotCache
    private let urlSession: URLSession
    private var residentID: UUID?
    private var caregiverResidentID: UUID?
    private var helpRequestContext: [UUID: (question: String, idempotencyKey: UUID)] = [:]
    private var caregiverChangeTask: Task<Void, Never>?
    private var caregiverWebSocket: URLSessionWebSocketTask?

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
                isCurrent: type == .currentLocation,
                wasCompleted: event.completed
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

    func continueConversation(_ request: ConversationTurnRequest) async throws -> ConversationTurnResponse {
        try await invoke(
            "continue-resident-conversation",
            body: request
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

    func caregiverAccessContext() async throws -> CaregiverAccessContext {
        let session = try await validSession(forceRefresh: false)
        let authenticatedUserID = try Self.userID(fromAccessToken: session.accessToken)
        let profiles: [ProfileResponse] = try await restGet(
            path: "user_profiles",
            queryItems: [
                URLQueryItem(name: "select", value: "user_id,display_name"),
                URLQueryItem(name: "user_id", value: "eq.\(authenticatedUserID.uuidString.lowercased())"),
                URLQueryItem(name: "limit", value: "1")
            ]
        )
        guard let profile = profiles.first else {
            throw SupabaseServiceError.caregiverOperationUnavailable
        }

        let responses: [AccessGrantResponse] = try await restGet(
            path: "resident_access",
            queryItems: [
                URLQueryItem(
                    name: "select",
                    value: "id,user_id,resident_id,access_role,status,capabilities,granted_at,accepted_at,expires_at,suspended_at,revoked_at,residents(display_name)"
                ),
                URLQueryItem(name: "user_id", value: "eq.\(authenticatedUserID.uuidString.lowercased())"),
                URLQueryItem(name: "status", value: "eq.active"),
                URLQueryItem(name: "order", value: "granted_at.asc")
            ]
        )
        let now = Date()
        let grants = try responses.compactMap { response -> ResidentAccessGrant? in
            guard response.status == "active",
                  response.acceptedAt != nil,
                  response.suspendedAt == nil,
                  response.revokedAt == nil,
                  response.expiresAt.map({ $0 > now }) ?? true else {
                return nil
            }
            guard response.userID.lowercased() == authenticatedUserID.uuidString.lowercased(),
                  let id = UUID(uuidString: response.id),
                  let residentID = UUID(uuidString: response.residentID),
                  let relationship = AccessRelationship(rawValue: response.accessRole) else {
                throw SupabaseServiceError.invalidResponse
            }
            let capabilities = Set(response.capabilities.compactMap(ResidentCapability.init(rawValue:)))
            return ResidentAccessGrant(
                id: id,
                residentID: residentID,
                residentDisplayName: response.resident.displayName,
                relationship: relationship,
                capabilities: capabilities,
                grantedAt: response.grantedAt,
                expiresAt: response.expiresAt
            )
        }
        return CaregiverAccessContext(
            profileDisplayName: profile.displayName,
            grants: Self.effectiveGrants(from: grants)
        )
    }

    func selectCaregiverResident(_ residentID: UUID) throws {
        caregiverResidentID = residentID
    }

    func caregiverChanges() -> AsyncStream<CaregiverDataChange> {
        stopCaregiverChanges()
        return AsyncStream { continuation in
            caregiverChangeTask = Task { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                await runCaregiverChangeStream(continuation: continuation)
            }
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.stopCaregiverChanges() }
            }
        }
    }

    func stopCaregiverChanges() {
        caregiverChangeTask?.cancel()
        caregiverChangeTask = nil
        caregiverWebSocket?.cancel(with: .goingAway, reason: nil)
        caregiverWebSocket = nil
    }

    private func runCaregiverChangeStream(
        continuation: AsyncStream<CaregiverDataChange>.Continuation
    ) async {
        while !Task.isCancelled {
            do {
                try await receiveCaregiverChanges(continuation: continuation)
            } catch is CancellationError {
                break
            } catch {
                continuation.yield(.connectionLost)
                try? await Task.sleep(for: .seconds(2))
            }
        }
        continuation.finish()
    }

    private func receiveCaregiverChanges(
        continuation: AsyncStream<CaregiverDataChange>.Continuation
    ) async throws {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        let session = try await validSession(forceRefresh: false)
        guard var components = URLComponents(url: configuration.url, resolvingAgainstBaseURL: false) else {
            throw SupabaseServiceError.invalidResponse
        }
        components.scheme = "wss"
        components.path = "/realtime/v1/websocket"
        components.queryItems = [
            URLQueryItem(name: "apikey", value: configuration.anonKey),
            URLQueryItem(name: "vsn", value: "1.0.0")
        ]
        guard let url = components.url else {
            throw SupabaseServiceError.invalidResponse
        }

        // Realtime authenticates the socket with the public key in the URL and
        // the signed-in access token in the channel join payload. Supplying the
        // REST Authorization header during the websocket upgrade is rejected by
        // the hosted Realtime gateway.
        let socket = urlSession.webSocketTask(with: url)
        caregiverWebSocket = socket
        socket.resume()

        let joinReference = UUID().uuidString
        let residentFilter = "resident_id=eq.\(caregiverResidentID.uuidString.lowercased())"
        let changes: [[String: String]] = [
            ["event": "*", "schema": "public", "table": "events", "filter": residentFilter],
            ["event": "*", "schema": "public", "table": "confirmations", "filter": residentFilter],
            ["event": "*", "schema": "public", "table": "answer_decisions", "filter": residentFilter],
            ["event": "*", "schema": "public", "table": "help_requests", "filter": residentFilter],
            ["event": "*", "schema": "public", "table": "audit_entries", "filter": residentFilter],
            ["event": "*", "schema": "public", "table": "resident_access", "filter": residentFilter],
            ["event": "*", "schema": "public", "table": "access_invitations", "filter": residentFilter]
        ]
        try await sendRealtimeMessage(
            socket,
            value: [
                "topic": "realtime:caregiver:\(caregiverResidentID.uuidString.lowercased())",
                "event": "phx_join",
                "payload": [
                    "config": [
                        "broadcast": ["self": false],
                        "presence": ["key": ""],
                        "postgres_changes": changes
                    ],
                    "access_token": session.accessToken
                ],
                "ref": joinReference
            ]
        )

        let heartbeatTask = Task { [weak self, weak socket] in
            guard let self, let socket else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled else { return }
                try? await sendRealtimeMessage(
                    socket,
                    value: [
                        "topic": "phoenix",
                        "event": "heartbeat",
                        "payload": [:],
                        "ref": UUID().uuidString
                    ]
                )
            }
        }
        defer {
            heartbeatTask.cancel()
            socket.cancel(with: .goingAway, reason: nil)
            if caregiverWebSocket === socket { caregiverWebSocket = nil }
        }

        continuation.yield(.connected)
        while !Task.isCancelled {
            let message = try await socket.receive()
            guard let data = realtimeData(from: message),
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let event = object["event"] as? String else { continue }
            if event == "phx_error" || event == "phx_close" {
                throw SupabaseServiceError.invalidResponse
            }
            guard event == "postgres_changes",
                  let payload = object["payload"] as? [String: Any],
                  let change = caregiverChange(from: payload) else { continue }
            continuation.yield(change)
        }
    }

    private func sendRealtimeMessage(
        _ socket: URLSessionWebSocketTask,
        value: [String: Any]
    ) async throws {
        let data = try JSONSerialization.data(withJSONObject: value)
        guard let string = String(data: data, encoding: .utf8) else {
            throw SupabaseServiceError.invalidResponse
        }
        try await socket.send(.string(string))
    }

    private func realtimeData(from message: URLSessionWebSocketTask.Message) -> Data? {
        switch message {
        case .data(let data): data
        case .string(let string): string.data(using: .utf8)
        @unknown default: nil
        }
    }

    private func caregiverChange(from payload: [String: Any]) -> CaregiverDataChange? {
        let data = payload["data"] as? [String: Any]
        let table = data?["table"] as? String ?? payload["table"] as? String
        return switch table {
        case "events", "confirmations", "shifts": .facts
        case "answer_decisions", "decision_checks": .decisions
        case "help_requests", "help_recipients", "notification_attempts", "help_fallback_queue": .requests
        case "audit_entries": .audit
        case "resident_access", "access_invitations", "user_profiles": .access
        default: nil
        }
    }

    func caregiverShifts() async throws -> [CaregiverShift] {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        let responses: [CaregiverShiftResponse] = try await restGet(
            path: "shifts",
            queryItems: [
                URLQueryItem(name: "select", value: "id,resident_id,caregiver_display_name,starts_at,ends_at"),
                URLQueryItem(name: "resident_id", value: "eq.\(caregiverResidentID.uuidString.lowercased())"),
                URLQueryItem(name: "ends_at", value: "gt.now()"),
                URLQueryItem(name: "order", value: "starts_at.asc")
            ]
        )
        return try responses.map { response in
            guard let id = UUID(uuidString: response.id),
                  let residentID = UUID(uuidString: response.residentID) else {
                throw SupabaseServiceError.invalidResponse
            }
            return CaregiverShift(
                id: id,
                residentID: residentID,
                caregiverDisplayName: response.caregiverDisplayName,
                startsAt: response.startsAt,
                endsAt: response.endsAt
            )
        }
    }

    func allFacts() async throws -> [CareFact] {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        let responses: [CaregiverEventResponse] = try await restGet(
            path: "events",
            queryItems: [
                URLQueryItem(
                    name: "select",
                    value: "id,resident_id,event_type,starts_at,ends_at,timezone_identifier,resident_summary,resident_detail,location,state,valid_until,resident_visible,completed,actual_occurrence_at,completed_at,revision,correction_of_event_id,confirmations(source_display_name,confirmed_at,revoked_at)"
                ),
                URLQueryItem(name: "resident_id", value: "eq.\(caregiverResidentID.uuidString.lowercased())"),
                URLQueryItem(name: "valid_until", value: "gt.now()"),
                URLQueryItem(name: "order", value: "starts_at.asc")
            ]
        )
        return try responses.map { response in
            guard let id = UUID(uuidString: response.id),
                  let residentID = UUID(uuidString: response.residentID),
                  let type = FactType(rawValue: response.eventType) else {
                throw SupabaseServiceError.invalidResponse
            }
            guard let state = FactState(rawValue: response.state) else {
                throw SupabaseServiceError.invalidResponse
            }
            let confirmation = response.confirmations.first { $0.revokedAt == nil }
            return CareFact(
                id: id,
                residentID: residentID,
                type: type,
                start: response.startsAt,
                end: response.endsAt,
                timeZoneIdentifier: response.timezoneIdentifier,
                residentSummary: response.residentSummary,
                residentDetail: response.residentDetail,
                location: response.location,
                state: state,
                confirmedBy: confirmation?.sourceDisplayName,
                confirmedAt: confirmation?.confirmedAt,
                validUntil: response.validUntil,
                isResidentVisible: response.residentVisible,
                wasCompleted: response.completed,
                actualOccurrenceAt: response.actualOccurrenceAt,
                completedAt: response.completedAt,
                revision: response.revision,
                correctionOfEventID: response.correctionOfEventID.flatMap(UUID.init(uuidString:))
            )
        }
    }

    func decisionHistory() async throws -> [StaffDecisionHistoryItem] {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        let responses: [DecisionHistoryResponse] = try await restGet(
            path: "answer_decisions",
            queryItems: [
                URLQueryItem(
                    name: "select",
                    value: "id,resident_id,question,normalized_intent,outcome,selected_event_id,resident_text,internal_reason,decided_at,decision_checks(matched_record_ids)"
                ),
                URLQueryItem(name: "resident_id", value: "eq.\(caregiverResidentID.uuidString.lowercased())"),
                URLQueryItem(name: "order", value: "decided_at.desc")
            ]
        )
        return try responses.map { response in
            guard let id = UUID(uuidString: response.id),
                  let residentID = UUID(uuidString: response.residentID),
                  let outcome = AnswerOutcome(rawValue: response.outcome),
                  let reason = Self.answerReason(from: response.internalReason) else {
                throw SupabaseServiceError.invalidResponse
            }
            let matchedIDs = response.decisionChecks
                .flatMap(\.matchedRecordIDs)
                .compactMap(UUID.init(uuidString:))
            return StaffDecisionHistoryItem(
                id: id,
                residentID: residentID,
                question: response.question,
                normalizedIntent: response.normalizedIntent,
                outcome: outcome,
                reason: reason,
                selectedFactID: response.selectedEventID.flatMap(UUID.init(uuidString:)),
                matchedFactIDs: Array(Set(matchedIDs)),
                residentText: response.residentText,
                decidedAt: response.decidedAt
            )
        }
    }

    private static func answerReason(from serverValue: String) -> AnswerReason? {
        if let reason = AnswerReason(rawValue: serverValue) {
            return reason
        }
        return switch serverValue {
        case "noMatchingFact", "unsupportedQuestion": .missingFact
        default: nil
        }
    }

    func saveDraft(_ draft: CareFactDraft) async throws {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        let summary = draft.residentSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty, TimeZone(identifier: draft.timeZoneIdentifier) != nil,
              draft.end >= draft.start, draft.validUntil >= draft.start else {
            throw DraftSaveError.invalidDraft
        }

        let request = CaregiverEventWriteRequest(
            residentID: caregiverResidentID.uuidString.lowercased(),
            eventType: draft.type.rawValue,
            startsAt: draft.start,
            endsAt: draft.end,
            timezoneIdentifier: draft.timeZoneIdentifier,
            residentSummary: summary,
            residentDetail: draft.residentDetail,
            location: draft.location,
            state: "draft",
            validUntil: draft.validUntil,
            residentVisible: draft.isResidentVisible,
            completed: draft.wasCompleted,
            revision: draft.expectedRevision.map { $0 + 1 } ?? 1,
            correctionOfEventID: draft.correctionOfEventID?.uuidString.lowercased()
        )

        if let eventID = draft.eventID, let expectedRevision = draft.expectedRevision {
            let rows: [EventWriteResponse] = try await restWrite(
                path: "events",
                method: "PATCH",
                queryItems: [
                    URLQueryItem(name: "id", value: "eq.\(eventID.uuidString.lowercased())"),
                    URLQueryItem(name: "resident_id", value: "eq.\(caregiverResidentID.uuidString.lowercased())"),
                    URLQueryItem(name: "state", value: "eq.draft"),
                    URLQueryItem(name: "revision", value: "eq.\(expectedRevision)"),
                    URLQueryItem(name: "select", value: "id,revision")
                ],
                body: request
            )
            guard rows.count == 1 else {
                throw DraftSaveError.conflict
            }
        } else {
            let rows: [EventWriteResponse] = try await restWrite(
                path: "events",
                method: "POST",
                queryItems: [URLQueryItem(name: "select", value: "id,revision")],
                body: request
            )
            guard rows.count == 1 else {
                throw SupabaseServiceError.invalidResponse
            }
        }
    }

    func confirmFact(id: UUID, expectedRevision: Int, caregiver: String) async throws {
        do {
            let _: Int = try await restWrite(
                path: "rpc/confirm_event_draft",
                method: "POST",
                queryItems: [],
                body: ConfirmEventRequest(
                    eventID: id.uuidString.lowercased(),
                    expectedRevision: expectedRevision
                )
            )
        } catch SupabaseServiceError.server(_, let message)
            where message.localizedCaseInsensitiveContains("stale event revision") {
            throw ConfirmationError.conflict
        } catch SupabaseServiceError.server(_, let message)
            where message.localizedCaseInsensitiveContains("not a draft")
                || message.localizedCaseInsensitiveContains("event is stale") {
            throw ConfirmationError.invalidState
        }
    }

    func completeFact(id: UUID, expectedRevision: Int, actualOccurrenceAt: Date?, caregiver: String) async throws {
        do {
            let _: Int = try await restWrite(
                path: "rpc/complete_event",
                method: "POST",
                queryItems: [],
                body: CompleteEventRequest(
                    eventID: id.uuidString.lowercased(),
                    expectedRevision: expectedRevision,
                    actualOccurrenceAt: actualOccurrenceAt
                )
            )
        } catch SupabaseServiceError.server(_, let message)
            where message.localizedCaseInsensitiveContains("stale event revision") {
            throw EventLifecycleError.conflict
        } catch SupabaseServiceError.server(_, let message)
            where message.localizedCaseInsensitiveContains("cannot be completed") {
            throw EventLifecycleError.invalidState
        }
    }

    func transitionFact(id: UUID, expectedRevision: Int, action: EventLifecycleAction, reason: String?, caregiver: String) async throws {
        do {
            let _: Int = try await restWrite(
                path: "rpc/transition_event_lifecycle",
                method: "POST",
                queryItems: [],
                body: TransitionEventRequest(
                    eventID: id.uuidString.lowercased(),
                    expectedRevision: expectedRevision,
                    targetState: action.rawValue,
                    reason: reason
                )
            )
        } catch SupabaseServiceError.server(_, let message)
            where message.localizedCaseInsensitiveContains("stale event revision") {
            throw EventLifecycleError.conflict
        } catch SupabaseServiceError.server(_, let message)
            where message.localizedCaseInsensitiveContains("cannot transition") {
            throw EventLifecycleError.invalidState
        }
    }

    func allHelpRequests() async throws -> [HelpRequestStatus] {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        let responses: [CaregiverHelpRequestResponse] = try await restGet(
            path: "help_requests",
            queryItems: [
                URLQueryItem(
                    name: "select",
                    value: "id,resident_id,idempotency_key,question_summary,lifecycle,created_at,sent_at,acknowledged_at,closed_at,failure_reason,staff_response,updated_at,help_recipients(id,display_name,role,authorized)"
                ),
                URLQueryItem(name: "resident_id", value: "eq.\(caregiverResidentID.uuidString.lowercased())"),
                URLQueryItem(name: "order", value: "updated_at.desc")
            ]
        )
        return try responses.map { response in
            guard let id = UUID(uuidString: response.id),
                  let residentID = UUID(uuidString: response.residentID),
                  let idempotencyKey = UUID(uuidString: response.idempotencyKey),
                  let lifecycle = HelpRequestLifecycle(rawValue: response.lifecycle) else {
                throw SupabaseServiceError.invalidResponse
            }
            let recipients = try response.recipients
                .filter(\.authorized)
                .map { recipient -> HelpRecipient in
                    guard let id = UUID(uuidString: recipient.id) else {
                        throw SupabaseServiceError.invalidResponse
                    }
                    return HelpRecipient(id: id, displayName: recipient.displayName, role: recipient.role)
                }
            return HelpRequestStatus(
                id: id,
                residentID: residentID,
                questionSummary: response.questionSummary,
                idempotencyKey: idempotencyKey,
                lifecycle: lifecycle,
                recipients: recipients,
                createdAt: response.createdAt,
                sentAt: response.sentAt,
                acknowledgedAt: response.acknowledgedAt,
                closedAt: response.closedAt,
                failureReason: response.failureReason,
                staffResponse: response.staffResponse,
                updatedAt: response.updatedAt
            )
        }
    }

    func notificationDeliveryAttempts(for requestID: UUID) async throws -> [NotificationDeliveryAttempt] {
        let responses: [NotificationDeliveryAttemptResponse] = try await restGet(
            path: "notification_attempts",
            queryItems: [
                URLQueryItem(
                    name: "select",
                    value: "id,provider,status,attempt_number,attempted_at,delivered_at,failed_at,failure_code"
                ),
                URLQueryItem(name: "help_request_id", value: "eq.\(requestID.uuidString.lowercased())"),
                URLQueryItem(name: "order", value: "attempted_at.desc")
            ]
        )
        return try responses.map { response in
            guard let id = UUID(uuidString: response.id) else {
                throw SupabaseServiceError.invalidResponse
            }
            return NotificationDeliveryAttempt(
                id: id,
                provider: response.provider,
                status: response.status,
                attemptNumber: response.attemptNumber,
                attemptedAt: response.attemptedAt,
                deliveredAt: response.deliveredAt,
                failedAt: response.failedAt,
                failureCode: response.failureCode
            )
        }
    }

    func updateHelpRequest(id: UUID, lifecycle: HelpRequestLifecycle, response: String?) async throws {
        switch lifecycle {
        case .acknowledged:
            try await acknowledgeHelpRequest(id: id)
        case .responding:
            try await respondToHelpRequest(id: id, response: response ?? "A caregiver is responding.")
        case .transferred:
            try await transferHelpRequestToCareTeam(id: id, reason: nil)
        case .closed:
            try await closeHelpRequest(id: id)
        case .created, .routing, .sent, .failed:
            throw SupabaseServiceError.caregiverOperationUnavailable
        }
    }

    func acknowledgeHelpRequest(id: UUID) async throws {
        let _: Int = try await restWrite(
            path: "rpc/acknowledge_help_request",
            method: "POST",
            queryItems: [],
            body: HelpRequestID(requestID: id.uuidString.lowercased())
        )
    }

    func respondToHelpRequest(id: UUID, response: String) async throws {
        let _: Int = try await restWrite(
            path: "rpc/respond_to_help_request",
            method: "POST",
            queryItems: [],
            body: HelpRequestResponseBody(
                requestID: id.uuidString.lowercased(),
                response: response
            )
        )
    }

    func transferHelpRequestToCareTeam(id: UUID, reason: String?) async throws {
        let _: Int = try await restWrite(
            path: "rpc/transfer_help_request_to_care_team",
            method: "POST",
            queryItems: [],
            body: HelpRequestTransferBody(
                requestID: id.uuidString.lowercased(),
                reason: reason
            )
        )
    }

    func eligibleHelpTransferTargets() async throws -> [HelpTransferTarget] {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        let responses: [HelpTransferTargetResponse] = try await restWrite(
            path: "rpc/eligible_help_transfer_targets",
            method: "POST",
            queryItems: [],
            body: HelpTransferTargetsRequest(residentID: caregiverResidentID.uuidString.lowercased())
        )
        return try responses.map { response in
            guard let id = UUID(uuidString: response.userID) else {
                throw SupabaseServiceError.invalidResponse
            }
            return HelpTransferTarget(
                id: id,
                displayName: response.displayName,
                role: response.role,
                isAvailable: response.isAvailable
            )
        }
    }

    func transferHelpRequest(id: UUID, to targetUserID: UUID, reason: String?) async throws {
        let _: Int = try await restWrite(
            path: "rpc/transfer_help_request_to_caregiver",
            method: "POST",
            queryItems: [],
            body: TargetedHelpRequestTransferBody(
                requestID: id.uuidString.lowercased(),
                targetUserID: targetUserID.uuidString.lowercased(),
                reason: reason
            )
        )
    }

    func closeHelpRequest(id: UUID) async throws {
        let _: Int = try await restWrite(
            path: "rpc/close_help_request",
            method: "POST",
            queryItems: [],
            body: HelpRequestID(requestID: id.uuidString.lowercased())
        )
    }

    func caregiverAvailability() async throws -> Bool {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        return try await restWrite(
            path: "rpc/get_my_caregiver_availability",
            method: "POST",
            queryItems: [],
            body: CaregiverAvailabilityRequest(
                residentID: caregiverResidentID.uuidString.lowercased()
            )
        )
    }

    func setCaregiverAvailability(_ isAvailable: Bool) async throws {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        let _: Bool = try await restWrite(
            path: "rpc/set_caregiver_availability",
            method: "POST",
            queryItems: [],
            body: SetCaregiverAvailabilityBody(
                residentID: caregiverResidentID.uuidString.lowercased(),
                available: isAvailable
            )
        )
    }

    func registerNotificationEndpoint(
        deviceToken: String,
        environment: APNsEnvironment,
        bundleID: String
    ) async throws {
        let _: UUID = try await restWrite(
            path: "rpc/register_notification_endpoint",
            method: "POST",
            queryItems: [],
            body: RegisterNotificationEndpointBody(
                deviceToken: deviceToken,
                environment: environment.rawValue,
                bundleID: bundleID
            )
        )
    }

    func revokeNotificationEndpoint(deviceToken: String) async throws {
        let _: Int = try await restWrite(
            path: "rpc/revoke_notification_endpoint",
            method: "POST",
            queryItems: [],
            body: RevokeNotificationEndpointBody(deviceToken: deviceToken)
        )
    }

    func auditLog() async throws -> [AuditEntry] {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        let responses: [AuditEntryResponse] = try await restGet(
            path: "audit_entries",
            queryItems: [
                URLQueryItem(
                    name: "select",
                    value: "id,occurred_at,actor_display_name,action,summary"
                ),
                URLQueryItem(name: "resident_id", value: "eq.\(caregiverResidentID.uuidString.lowercased())"),
                URLQueryItem(name: "order", value: "occurred_at.desc")
            ]
        )
        return try responses.map { response in
            guard let id = UUID(uuidString: response.id) else {
                throw SupabaseServiceError.invalidResponse
            }
            return AuditEntry(
                id: id,
                timestamp: response.occurredAt,
                actor: response.actorDisplayName,
                action: response.action,
                summary: response.summary
            )
        }
    }

    func restoreDemoData() async throws {
        throw SupabaseServiceError.caregiverOperationUnavailable
    }

    func acceptAccessInvitation(token: String, deviceIdentifierHash: String?) async throws {
        let resolvedDeviceIdentifier = deviceIdentifierHash
            ?? Self.hashedDeviceIdentifier()
        let _: UUID = try await restWrite(
            path: "rpc/accept_access_invitation",
            method: "POST",
            queryItems: [],
            body: AcceptInvitationRequest(
                invitationToken: token,
                deviceIdentifierHash: resolvedDeviceIdentifier
            )
        )
    }

    func managedResidentAccess() async throws -> [ManagedResidentAccess] {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        let responses: [ManagedAccessResponse] = try await restGet(
            path: "resident_access",
            queryItems: [
                URLQueryItem(
                    name: "select",
                    value: "id,user_id,access_role,capabilities,accepted_at,expires_at,suspended_at,revoked_at,user_profiles!resident_access_user_id_fkey(display_name)"
                ),
                URLQueryItem(name: "resident_id", value: "eq.\(caregiverResidentID.uuidString.lowercased())"),
                URLQueryItem(name: "order", value: "granted_at.asc")
            ]
        )
        return try responses.map { response in
            guard let id = UUID(uuidString: response.id),
                  let userID = UUID(uuidString: response.userID),
                  let relationship = AccessRelationship(rawValue: response.accessRole) else {
                throw SupabaseServiceError.invalidResponse
            }
            return ManagedResidentAccess(
                id: id,
                userID: userID,
                displayName: response.profile.displayName,
                relationship: relationship,
                capabilities: Set(response.capabilities.compactMap(ResidentCapability.init(rawValue:))),
                acceptedAt: response.acceptedAt,
                expiresAt: response.expiresAt,
                suspendedAt: response.suspendedAt,
                revokedAt: response.revokedAt
            )
        }
    }

    func accessInvitations() async throws -> [AccessInvitation] {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        let responses: [AccessInvitationResponse] = try await restGet(
            path: "access_invitations",
            queryItems: [
                URLQueryItem(
                    name: "select",
                    value: "id,invited_email,access_role,capabilities,created_at,expires_at,accepted_at,revoked_at"
                ),
                URLQueryItem(name: "resident_id", value: "eq.\(caregiverResidentID.uuidString.lowercased())"),
                URLQueryItem(name: "order", value: "created_at.desc")
            ]
        )
        return try responses.map { response in
            guard let id = UUID(uuidString: response.id),
                  let relationship = AccessRelationship(rawValue: response.accessRole) else {
                throw SupabaseServiceError.invalidResponse
            }
            return AccessInvitation(
                id: id,
                invitedEmail: response.invitedEmail,
                relationship: relationship,
                capabilities: Set(response.capabilities.compactMap(ResidentCapability.init(rawValue:))),
                createdAt: response.createdAt,
                expiresAt: response.expiresAt,
                acceptedAt: response.acceptedAt,
                revokedAt: response.revokedAt
            )
        }
    }

    func createAccessInvitation(
        email: String,
        relationship: AccessRelationship,
        capabilities: Set<ResidentCapability>
    ) async throws -> CreatedAccessInvitation {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        let token: String = try await restWrite(
            path: "rpc/create_access_invitation",
            method: "POST",
            queryItems: [],
            body: CreateInvitationRequest(
                residentID: caregiverResidentID.uuidString.lowercased(),
                email: email,
                role: relationship.rawValue,
                capabilities: capabilities.map(\.rawValue).sorted(),
                lifetimeHours: 72
            )
        )
        return CreatedAccessInvitation(
            token: token,
            email: email,
            relationship: relationship,
            expiresAt: Date().addingTimeInterval(72 * 3_600)
        )
    }

    func updateResidentAccess(id: UUID, action: ResidentAccessAction) async throws {
        let _: EmptyRPCResponse? = try await restWrite(
            path: "rpc/update_resident_access",
            method: "POST",
            queryItems: [],
            body: UpdateAccessRequest(grantID: id.uuidString.lowercased(), action: action.rawValue)
        )
    }

    func revokeAccessInvitation(id: UUID) async throws {
        let _: EmptyRPCResponse? = try await restWrite(
            path: "rpc/revoke_access_invitation",
            method: "POST",
            queryItems: [],
            body: RevokeInvitationRequest(invitationID: id.uuidString.lowercased())
        )
    }

    func photoConsentEnabled() async throws -> Bool {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        return try await restWrite(
            path: "rpc/get_photo_consent_status",
            method: "POST",
            queryItems: [],
            body: PhotoConsentStatusRequest(residentID: caregiverResidentID.uuidString.lowercased())
        )
    }

    func setPhotoConsentEnabled(_ enabled: Bool) async throws -> Bool {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        return try await restWrite(
            path: "rpc/set_photo_consent",
            method: "POST",
            queryItems: [],
            body: SetPhotoConsentRequest(
                residentID: caregiverResidentID.uuidString.lowercased(),
                granted: enabled
            )
        )
    }

    func imageQuestionConsentEnabled() async throws -> Bool {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        return try await restWrite(
            path: "rpc/get_image_question_consent_status",
            method: "POST",
            queryItems: [],
            body: PhotoConsentStatusRequest(residentID: caregiverResidentID.uuidString.lowercased())
        )
    }

    func setImageQuestionConsentEnabled(_ enabled: Bool) async throws -> Bool {
        guard let caregiverResidentID else {
            throw CaregiverSelectionError.residentNotFound
        }
        return try await restWrite(
            path: "rpc/set_image_question_consent",
            method: "POST",
            queryItems: [],
            body: SetPhotoConsentRequest(
                residentID: caregiverResidentID.uuidString.lowercased(),
                granted: enabled
            )
        )
    }

    func imageQuestionsAuthorized() async throws -> Bool {
        let resolvedResidentID: UUID
        if let residentID {
            resolvedResidentID = residentID
        } else {
            resolvedResidentID = try await residentSnapshot().residentID
        }
        return try await restWrite(
            path: "rpc/image_questions_are_authorized",
            method: "POST",
            queryItems: [],
            body: PhotoConsentStatusRequest(residentID: resolvedResidentID.uuidString.lowercased())
        )
    }

    func uploadEventPhoto(eventID: UUID, data: Data, mimeType: String) async throws {
        do {
            let _: EventPhotoUploadResponse = try await invoke(
                "upload-event-photo",
                body: EventPhotoUploadRequest(
                    eventID: eventID.uuidString.lowercased(),
                    imageBase64: data.base64EncodedString(),
                    mimeType: mimeType
                )
            )
        } catch SupabaseServiceError.server(_, let message)
            where message.localizedCaseInsensitiveContains("consent") {
            throw EventPhotoUploadError.consentRequired
        } catch SupabaseServiceError.server(let status, _) where status == 403 {
            throw EventPhotoUploadError.unauthorized
        } catch {
            throw EventPhotoUploadError.unavailable
        }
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
        if httpResponse.statusCode == 401 {
            if retryingAfterRefresh {
                try sessionStore.clear()
                throw SupabaseServiceError.authenticationFailed
            }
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

    private func restWrite<Body: Encodable, Response: Decodable>(
        path: String,
        method: String,
        queryItems: [URLQueryItem],
        body: Body,
        retryingAfterRefresh: Bool = false
    ) async throws -> Response {
        let session = try await validSession(forceRefresh: retryingAfterRefresh)
        let restBaseURL = configuration.url
            .appendingPathComponent("rest")
            .appendingPathComponent("v1")
        let endpointURL = path.split(separator: "/").reduce(restBaseURL) { url, component in
            url.appendingPathComponent(String(component))
        }
        var components = URLComponents(url: endpointURL, resolvingAgainstBaseURL: false)
        components?.queryItems = queryItems
        guard let endpoint = components?.url else {
            throw SupabaseServiceError.invalidResponse
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("return=representation", forHTTPHeaderField: "Prefer")
        request.httpBody = try Self.encoder.encode(body)

        let (data, response) = try await urlSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SupabaseServiceError.invalidResponse
        }
        if httpResponse.statusCode == 401 {
            if retryingAfterRefresh {
                try sessionStore.clear()
                throw SupabaseServiceError.authenticationFailed
            }
            return try await restWrite(
                path: path,
                method: method,
                queryItems: queryItems,
                body: body,
                retryingAfterRefresh: true
            )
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

    private func restGet<Response: Decodable>(
        path: String,
        queryItems: [URLQueryItem],
        retryingAfterRefresh: Bool = false
    ) async throws -> Response {
        let session = try await validSession(forceRefresh: retryingAfterRefresh)
        let restBaseURL = configuration.url
            .appendingPathComponent("rest")
            .appendingPathComponent("v1")
        let endpointURL = path.split(separator: "/").reduce(restBaseURL) { url, component in
            url.appendingPathComponent(String(component))
        }
        var components = URLComponents(url: endpointURL, resolvingAgainstBaseURL: false)
        components?.queryItems = queryItems
        guard let endpoint = components?.url else {
            throw SupabaseServiceError.invalidResponse
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await urlSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SupabaseServiceError.invalidResponse
        }
        if httpResponse.statusCode == 401 {
            if retryingAfterRefresh {
                try sessionStore.clear()
                throw SupabaseServiceError.authenticationFailed
            }
            return try await restGet(path: path, queryItems: queryItems, retryingAfterRefresh: true)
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
        return try await signInWithConfiguredDeviceCredentials(email: email, password: password)
    }

    func hasStoredSession() throws -> Bool {
        try sessionStore.load() != nil
    }

    func signIn(email: String, password: String) async throws {
        _ = try await authenticate(
            grant: "password",
            body: PasswordGrant(email: email, password: password)
        )
    }

    func register(
        email: String,
        password: String,
        displayName: String
    ) async throws -> AccountRegistrationOutcome {
        let endpoint = configuration.url.appendingPathComponent("auth/v1/signup")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.encoder.encode(
            RegistrationRequest(
                email: email,
                password: password,
                data: RegistrationMetadata(displayName: displayName)
            )
        )

        let (data, response) = try await urlSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SupabaseServiceError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw SupabaseServiceError.server(
                status: httpResponse.statusCode,
                message: "The account could not be created."
            )
        }
        let result = try Self.decoder.decode(RegistrationResponse.self, from: data)
        if let accessToken = result.accessToken,
           !accessToken.isEmpty,
           let refreshToken = result.refreshToken,
           !refreshToken.isEmpty,
           let expiresIn = result.expiresIn,
           expiresIn > 0 {
            try sessionStore.save(
                AuthenticatedSession(
                    accessToken: accessToken,
                    refreshToken: refreshToken,
                    expiresAt: Date().addingTimeInterval(TimeInterval(expiresIn))
                )
            )
            return .authenticated
        }
        return .emailConfirmationRequired
    }

    private static func hashedDeviceIdentifier() -> String? {
        guard let identifier = UIDevice.current.identifierForVendor?.uuidString.lowercased() else {
            return nil
        }
        return SHA256.hash(data: Data(identifier.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    func requestPasswordReset(email: String) async throws {
        let endpoint = configuration.url.appendingPathComponent("auth/v1/recover")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.encoder.encode(PasswordRecoveryRequest(email: email))

        let (_, response) = try await urlSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SupabaseServiceError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw SupabaseServiceError.server(
                status: httpResponse.statusCode,
                message: "The password recovery request could not be completed."
            )
        }
    }

    func completePasswordRecovery(
        email: String,
        token: String,
        newPassword: String
    ) async throws {
        let verifyEndpoint = configuration.url.appendingPathComponent("auth/v1/verify")
        var verifyRequest = URLRequest(url: verifyEndpoint)
        verifyRequest.httpMethod = "POST"
        verifyRequest.timeoutInterval = 20
        verifyRequest.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        verifyRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        verifyRequest.httpBody = try Self.encoder.encode(
            RecoveryVerificationRequest(email: email, token: token, type: "recovery")
        )
        let (verificationData, verificationResponse) = try await urlSession.data(for: verifyRequest)
        guard let verificationHTTP = verificationResponse as? HTTPURLResponse,
              (200..<300).contains(verificationHTTP.statusCode),
              let tokenResponse = try? Self.decoder.decode(TokenResponse.self, from: verificationData) else {
            throw SupabaseServiceError.authenticationFailed
        }

        let updateEndpoint = configuration.url.appendingPathComponent("auth/v1/user")
        var updateRequest = URLRequest(url: updateEndpoint)
        updateRequest.httpMethod = "PUT"
        updateRequest.timeoutInterval = 20
        updateRequest.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        updateRequest.setValue("Bearer \(tokenResponse.accessToken)", forHTTPHeaderField: "Authorization")
        updateRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        updateRequest.httpBody = try Self.encoder.encode(PasswordUpdateRequest(password: newPassword))
        let (_, updateResponse) = try await urlSession.data(for: updateRequest)
        guard let updateHTTP = updateResponse as? HTTPURLResponse,
              (200..<300).contains(updateHTTP.statusCode) else {
            throw SupabaseServiceError.authenticationFailed
        }
        try sessionStore.save(
            AuthenticatedSession(
                accessToken: tokenResponse.accessToken,
                refreshToken: tokenResponse.refreshToken,
                expiresAt: Date().addingTimeInterval(TimeInterval(tokenResponse.expiresIn))
            )
        )
    }

    func deactivateAccount() async throws {
        let _: EmptyRPCResponse? = try await restWrite(
            path: "rpc/deactivate_my_account",
            method: "POST",
            queryItems: [],
            body: EmptyRequest()
        )
        try signOut()
    }

    func signOut() throws {
        try sessionStore.clear()
        try snapshotCache.clear()
        residentID = nil
        helpRequestContext.removeAll()
    }

    private func signInWithConfiguredDeviceCredentials(
        email: String,
        password: String
    ) async throws -> AuthenticatedSession {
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
        guard (200..<300).contains(httpResponse.statusCode) else {
            if httpResponse.statusCode == 400 || httpResponse.statusCode == 401 {
                throw SupabaseServiceError.authenticationFailed
            }
            throw SupabaseServiceError.server(
                status: httpResponse.statusCode,
                message: "Authentication is temporarily unavailable."
            )
        }
        guard let token = try? Self.decoder.decode(TokenResponse.self, from: data) else {
            throw SupabaseServiceError.invalidResponse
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
            staffResponse: response.staffResponse,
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

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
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

    private static func userID(fromAccessToken token: String) throws -> UUID {
        let segments = token.split(separator: ".")
        guard segments.count == 3 else { throw SupabaseServiceError.authenticationFailed }
        var payload = String(segments[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload.append(String(repeating: "=", count: (4 - payload.count % 4) % 4))
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONDecoder().decode(AccessTokenClaims.self, from: data),
              let userID = UUID(uuidString: claims.subject) else {
            throw SupabaseServiceError.authenticationFailed
        }
        return userID
    }

    private static func effectiveGrants(from grants: [ResidentAccessGrant]) -> [ResidentAccessGrant] {
        Dictionary(grouping: grants, by: \.residentID).values.compactMap { residentGrants in
            guard let preferred = residentGrants.max(by: {
                relationshipPriority($0.relationship) < relationshipPriority($1.relationship)
            }) else { return nil }
            return ResidentAccessGrant(
                id: preferred.id,
                residentID: preferred.residentID,
                residentDisplayName: preferred.residentDisplayName,
                relationship: preferred.relationship,
                capabilities: residentGrants.reduce(into: []) { $0.formUnion($1.capabilities) },
                grantedAt: residentGrants.map(\.grantedAt).min() ?? preferred.grantedAt,
                expiresAt: preferred.expiresAt
            )
        }
        .sorted { $0.residentDisplayName.localizedStandardCompare($1.residentDisplayName) == .orderedAscending }
    }

    private static func relationshipPriority(_ relationship: AccessRelationship) -> Int {
        switch relationship {
        case .residentDevice: 0
        case .family: 1
        case .caregiver: 2
        case .administrator: 3
        }
    }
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

private struct AccessTokenClaims: Decodable {
    let subject: String

    enum CodingKeys: String, CodingKey {
        case subject = "sub"
    }
}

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

private struct PasswordRecoveryRequest: Encodable {
    let email: String
}

private struct RegistrationMetadata: Encodable {
    let displayName: String

    enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
    }
}

private struct RegistrationRequest: Encodable {
    let email: String
    let password: String
    let data: RegistrationMetadata
}

private struct RegistrationResponse: Decodable {
    let accessToken: String?
    let refreshToken: String?
    let expiresIn: Int?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

private struct RecoveryVerificationRequest: Encodable {
    let email: String
    let token: String
    let type: String
}

private struct PasswordUpdateRequest: Encodable {
    let password: String
}

private struct AcceptInvitationRequest: Encodable {
    let invitationToken: String
    let deviceIdentifierHash: String?

    enum CodingKeys: String, CodingKey {
        case invitationToken = "invitation_token"
        case deviceIdentifierHash = "target_device_identifier_hash"
    }
}

private struct CreateInvitationRequest: Encodable {
    let residentID: String
    let email: String
    let role: String
    let capabilities: [String]
    let lifetimeHours: Int

    enum CodingKeys: String, CodingKey {
        case residentID = "target_resident_id"
        case email = "target_email"
        case role = "target_role"
        case capabilities = "target_capabilities"
        case lifetimeHours = "lifetime_hours"
    }
}

private struct UpdateAccessRequest: Encodable {
    let grantID: String
    let action: String

    enum CodingKeys: String, CodingKey {
        case grantID = "target_grant_id"
        case action = "target_action"
    }
}

private struct RevokeInvitationRequest: Encodable {
    let invitationID: String

    enum CodingKeys: String, CodingKey {
        case invitationID = "target_invitation_id"
    }
}

private struct PhotoConsentStatusRequest: Encodable {
    let residentID: String

    enum CodingKeys: String, CodingKey {
        case residentID = "target_resident_id"
    }
}

private struct SetPhotoConsentRequest: Encodable {
    let residentID: String
    let granted: Bool

    enum CodingKeys: String, CodingKey {
        case residentID = "target_resident_id"
        case granted
    }
}

private struct EmptyRPCResponse: Decodable {}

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

private struct ConfirmEventRequest: Encodable {
    let eventID: String
    let expectedRevision: Int

    enum CodingKeys: String, CodingKey {
        case eventID = "target_event_id"
        case expectedRevision = "expected_revision"
    }
}

private struct TransitionEventRequest: Encodable {
    let eventID: String
    let expectedRevision: Int
    let targetState: String
    let reason: String?

    enum CodingKeys: String, CodingKey {
        case eventID = "target_event_id"
        case expectedRevision = "expected_revision"
        case targetState = "target_state"
        case reason
    }
}

private struct CompleteEventRequest: Encodable {
    let eventID: String
    let expectedRevision: Int
    let actualOccurrenceAt: Date?

    enum CodingKeys: String, CodingKey {
        case eventID = "target_event_id"
        case expectedRevision = "expected_revision"
        case actualOccurrenceAt = "actual_occurrence_at"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(eventID, forKey: .eventID)
        try container.encode(expectedRevision, forKey: .expectedRevision)
        try container.encode(actualOccurrenceAt, forKey: .actualOccurrenceAt)
    }
}

private struct CaregiverEventWriteRequest: Encodable {
    let residentID: String
    let eventType: String
    let startsAt: Date
    let endsAt: Date
    let timezoneIdentifier: String
    let residentSummary: String
    let residentDetail: String?
    let location: String?
    let state: String
    let validUntil: Date
    let residentVisible: Bool
    let completed: Bool
    let revision: Int
    let correctionOfEventID: String?

    enum CodingKeys: String, CodingKey {
        case residentID = "resident_id"
        case eventType = "event_type"
        case startsAt = "starts_at"
        case endsAt = "ends_at"
        case timezoneIdentifier = "timezone_identifier"
        case residentSummary = "resident_summary"
        case residentDetail = "resident_detail"
        case location
        case state
        case validUntil = "valid_until"
        case residentVisible = "resident_visible"
        case completed
        case revision
        case correctionOfEventID = "correction_of_event_id"
    }
}

private struct EventWriteResponse: Decodable {
    let id: String
    let revision: Int
}

private struct CaregiverShiftResponse: Decodable {
    let id: String
    let residentID: String
    let caregiverDisplayName: String
    let startsAt: Date
    let endsAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case residentID = "resident_id"
        case caregiverDisplayName = "caregiver_display_name"
        case startsAt = "starts_at"
        case endsAt = "ends_at"
    }
}

private struct CaregiverEventResponse: Decodable {
    let id: String
    let residentID: String
    let eventType: String
    let startsAt: Date
    let endsAt: Date
    let timezoneIdentifier: String
    let residentSummary: String
    let residentDetail: String?
    let location: String?
    let state: String
    let validUntil: Date
    let residentVisible: Bool
    let completed: Bool
    let actualOccurrenceAt: Date?
    let completedAt: Date?
    let revision: Int
    let correctionOfEventID: String?
    let confirmations: [CaregiverConfirmationResponse]

    enum CodingKeys: String, CodingKey {
        case id
        case residentID = "resident_id"
        case eventType = "event_type"
        case startsAt = "starts_at"
        case endsAt = "ends_at"
        case timezoneIdentifier = "timezone_identifier"
        case residentSummary = "resident_summary"
        case residentDetail = "resident_detail"
        case location
        case state
        case validUntil = "valid_until"
        case residentVisible = "resident_visible"
        case completed
        case actualOccurrenceAt = "actual_occurrence_at"
        case completedAt = "completed_at"
        case revision
        case correctionOfEventID = "correction_of_event_id"
        case confirmations
    }
}

private struct CaregiverConfirmationResponse: Decodable {
    let sourceDisplayName: String
    let confirmedAt: Date
    let revokedAt: Date?

    enum CodingKeys: String, CodingKey {
        case sourceDisplayName = "source_display_name"
        case confirmedAt = "confirmed_at"
        case revokedAt = "revoked_at"
    }
}

private struct DecisionHistoryResponse: Decodable {
    let id: String
    let residentID: String
    let question: String
    let normalizedIntent: String
    let outcome: String
    let selectedEventID: String?
    let residentText: String
    let internalReason: String
    let decidedAt: Date
    let decisionChecks: [DecisionCheckResponse]

    enum CodingKeys: String, CodingKey {
        case id
        case residentID = "resident_id"
        case question
        case normalizedIntent = "normalized_intent"
        case outcome
        case selectedEventID = "selected_event_id"
        case residentText = "resident_text"
        case internalReason = "internal_reason"
        case decidedAt = "decided_at"
        case decisionChecks = "decision_checks"
    }
}

private struct DecisionCheckResponse: Decodable {
    let matchedRecordIDs: [String]

    enum CodingKeys: String, CodingKey {
        case matchedRecordIDs = "matched_record_ids"
    }
}

private struct AuditEntryResponse: Decodable {
    let id: String
    let occurredAt: Date
    let actorDisplayName: String
    let action: String
    let summary: String

    enum CodingKeys: String, CodingKey {
        case id
        case occurredAt = "occurred_at"
        case actorDisplayName = "actor_display_name"
        case action
        case summary
    }
}

private struct ProfileResponse: Decodable {
    let userID: String
    let displayName: String

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case displayName = "display_name"
    }
}

private struct AccessGrantResponse: Decodable {
    let id: String
    let userID: String
    let residentID: String
    let accessRole: String
    let status: String
    let capabilities: [String]
    let grantedAt: Date
    let acceptedAt: Date?
    let expiresAt: Date?
    let suspendedAt: Date?
    let revokedAt: Date?
    let resident: AccessResidentResponse

    enum CodingKeys: String, CodingKey {
        case id
        case userID = "user_id"
        case residentID = "resident_id"
        case accessRole = "access_role"
        case status
        case capabilities
        case grantedAt = "granted_at"
        case acceptedAt = "accepted_at"
        case expiresAt = "expires_at"
        case suspendedAt = "suspended_at"
        case revokedAt = "revoked_at"
        case resident = "residents"
    }
}

private struct AccessResidentResponse: Decodable {
    let displayName: String

    enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
    }
}

private struct ManagedAccessResponse: Decodable {
    let id: String
    let userID: String
    let accessRole: String
    let capabilities: [String]
    let acceptedAt: Date?
    let expiresAt: Date?
    let suspendedAt: Date?
    let revokedAt: Date?
    let profile: ProfileResponse

    enum CodingKeys: String, CodingKey {
        case id
        case userID = "user_id"
        case accessRole = "access_role"
        case capabilities
        case acceptedAt = "accepted_at"
        case expiresAt = "expires_at"
        case suspendedAt = "suspended_at"
        case revokedAt = "revoked_at"
        case profile = "user_profiles"
    }
}

private struct AccessInvitationResponse: Decodable {
    let id: String
    let invitedEmail: String
    let accessRole: String
    let capabilities: [String]
    let createdAt: Date
    let expiresAt: Date
    let acceptedAt: Date?
    let revokedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case invitedEmail = "invited_email"
        case accessRole = "access_role"
        case capabilities
        case createdAt = "created_at"
        case expiresAt = "expires_at"
        case acceptedAt = "accepted_at"
        case revokedAt = "revoked_at"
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
    let completed: Bool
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
    let staffResponse: String?
    let failureMessage: String?
}

private struct HelpRequestID: Encodable {
    let requestID: String

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
    }
}

private struct HelpRequestResponseBody: Encodable {
    let requestID: String
    let response: String

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case response
    }
}

private struct HelpRequestTransferBody: Encodable {
    let requestID: String
    let reason: String?

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case reason
    }
}

private struct TargetedHelpRequestTransferBody: Encodable {
    let requestID: String
    let targetUserID: String
    let reason: String?

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case targetUserID = "target_user_id"
        case reason
    }
}

private struct HelpTransferTargetsRequest: Encodable {
    let residentID: String

    enum CodingKeys: String, CodingKey {
        case residentID = "target_resident_id"
    }
}

private struct HelpTransferTargetResponse: Decodable {
    let userID: String
    let displayName: String
    let role: String
    let isAvailable: Bool

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case displayName = "display_name"
        case role
        case isAvailable = "is_available"
    }
}

private struct SetCaregiverAvailabilityBody: Encodable {
    let residentID: String
    let available: Bool

    enum CodingKeys: String, CodingKey {
        case residentID = "target_resident_id"
        case available
    }
}

private struct CaregiverAvailabilityRequest: Encodable {
    let residentID: String

    enum CodingKeys: String, CodingKey {
        case residentID = "target_resident_id"
    }
}

private struct RegisterNotificationEndpointBody: Encodable {
    let deviceToken: String
    let environment: String
    let bundleID: String

    enum CodingKeys: String, CodingKey {
        case deviceToken = "endpoint_device_token"
        case environment = "apns_environment"
        case bundleID = "target_bundle_id"
    }
}

private struct RevokeNotificationEndpointBody: Encodable {
    let deviceToken: String

    enum CodingKeys: String, CodingKey {
        case deviceToken = "endpoint_device_token"
    }
}

private struct CaregiverHelpRecipientResponse: Decodable {
    let id: String
    let displayName: String
    let role: String
    let authorized: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case role
        case authorized
    }
}

private struct CaregiverHelpRequestResponse: Decodable {
    let id: String
    let residentID: String
    let idempotencyKey: String
    let questionSummary: String
    let lifecycle: String
    let createdAt: Date
    let sentAt: Date?
    let acknowledgedAt: Date?
    let closedAt: Date?
    let failureReason: String?
    let staffResponse: String?
    let updatedAt: Date
    let recipients: [CaregiverHelpRecipientResponse]

    enum CodingKeys: String, CodingKey {
        case id
        case residentID = "resident_id"
        case idempotencyKey = "idempotency_key"
        case questionSummary = "question_summary"
        case lifecycle
        case createdAt = "created_at"
        case sentAt = "sent_at"
        case acknowledgedAt = "acknowledged_at"
        case closedAt = "closed_at"
        case failureReason = "failure_reason"
        case staffResponse = "staff_response"
        case updatedAt = "updated_at"
        case recipients = "help_recipients"
    }
}

private struct NotificationDeliveryAttemptResponse: Decodable {
    let id: String
    let provider: String
    let status: String
    let attemptNumber: Int
    let attemptedAt: Date
    let deliveredAt: Date?
    let failedAt: Date?
    let failureCode: String?

    enum CodingKeys: String, CodingKey {
        case id
        case provider
        case status
        case attemptNumber = "attempt_number"
        case attemptedAt = "attempted_at"
        case deliveredAt = "delivered_at"
        case failedAt = "failed_at"
        case failureCode = "failure_code"
    }
}

private struct ServerErrorResponse: Decodable {
    let message: String
}

private struct EventPhotoUploadRequest: Encodable {
    let eventID: String
    let imageBase64: String
    let mimeType: String
}

private struct EventPhotoUploadResponse: Decodable {
    let authorizationID: String
    let storagePath: String
}

extension SupabaseCompanionService: EventPhotoUploadingService {}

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

    func clear() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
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
