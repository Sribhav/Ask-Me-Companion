import Foundation

@MainActor
final class SupabaseCompanionService: CompanionService, DeviceAuthenticationService {
    private let configuration: SupabaseConfiguration
    private let sessionStore: AuthenticatedSessionStore
    private let snapshotCache: ResidentSnapshotCache
    private let urlSession: URLSession
    private var residentID: UUID?
    private var caregiverResidentID: UUID?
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

    func caregiverAccessContext() async throws -> CaregiverAccessContext {
        let profiles: [ProfileResponse] = try await restGet(
            path: "user_profiles",
            queryItems: [
                URLQueryItem(name: "select", value: "display_name"),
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
                    value: "id,resident_id,access_role,status,capabilities,granted_at,accepted_at,expires_at,suspended_at,revoked_at,residents(display_name)"
                ),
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
            guard let id = UUID(uuidString: response.id),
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
        return CaregiverAccessContext(profileDisplayName: profile.displayName, grants: grants)
    }

    func selectCaregiverResident(_ residentID: UUID) throws {
        caregiverResidentID = residentID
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
                    value: "id,resident_id,event_type,starts_at,ends_at,timezone_identifier,resident_summary,resident_detail,location,state,valid_until,resident_visible,completed,revision,correction_of_event_id,confirmations(source_display_name,confirmed_at,revoked_at)"
                ),
                URLQueryItem(name: "resident_id", value: "eq.\(caregiverResidentID.uuidString.lowercased())"),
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
                  let reason = AnswerReason(rawValue: response.internalReason) else {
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

    func completeFact(id: UUID, expectedRevision: Int, caregiver: String) async throws {
        do {
            let _: Int = try await restWrite(
                path: "rpc/complete_event",
                method: "POST",
                queryItems: [],
                body: CompleteEventRequest(
                    eventID: id.uuidString.lowercased(),
                    expectedRevision: expectedRevision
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
        throw SupabaseServiceError.caregiverOperationUnavailable
    }

    func updateHelpRequest(id: UUID, lifecycle: HelpRequestLifecycle, response: String?) async throws {
        throw SupabaseServiceError.caregiverOperationUnavailable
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

private struct PasswordRecoveryRequest: Encodable {
    let email: String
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

    enum CodingKeys: String, CodingKey {
        case eventID = "target_event_id"
        case expectedRevision = "expected_revision"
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
    let displayName: String

    enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
    }
}

private struct AccessGrantResponse: Decodable {
    let id: String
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
