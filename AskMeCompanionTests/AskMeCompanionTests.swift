import Foundation
import Testing
@testable import AskMeCompanion

@MainActor
struct AskMeCompanionTests {
    private func makeService() throws -> LocalCompanionService {
        try LocalCompanionService(inMemory: true)
    }

    @Test
    func confirmedLunchReturnsSourcedAnswerAndStoresVerification() async throws {
        let service = try makeService()

        let answer = try await service.ask("When is lunch?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.confirmationSource == "Erica")
        #expect(answer.nextAction == .none)
        #expect(try service.latestDecisionReason() == .exactMatch)
        #expect(try service.decisionRecordCount() == 1)
        #expect(try service.decisionCheckCount() == 4)
    }

    @Test
    func unconfirmedVisitNeedsHuman() async throws {
        let service = try makeService()

        let answer = try await service.ask("When is Beth coming?")

        #expect(answer.outcome == .needsHuman)
        #expect(answer.nextAction == .askPerson)
        #expect(try service.latestDecisionReason() == .unconfirmedFact)
    }

    @Test
    func clinicalQuestionNeverGetsAutomatedAnswer() async throws {
        let service = try makeService()

        let answer = try await service.ask("Did I take my medication?")

        #expect(answer.outcome == .needsHuman)
        #expect(answer.nextAction == .askPerson)
        #expect(try service.latestDecisionReason() == .clinicalQuestion)
        #expect(try service.decisionCheckCount() == 1)
    }

    @Test
    func helpRequestIsIdempotent() async throws {
        let service = try makeService()
        let key = UUID()

        let first = try await service.createHelpRequest(question: "When is Beth coming?", idempotencyKey: key)
        let retry = try await service.createHelpRequest(question: "When is Beth coming?", idempotencyKey: key)
        let requests = try await service.allHelpRequests()

        #expect(first.id == retry.id)
        #expect(requests.count == 1)
    }

    @Test
    func confirmingVisitChangesTheAnswerAndCreatesAuditEntry() async throws {
        let service = try makeService()
        let facts = try await service.allFacts()
        let visit = try #require(facts.first { $0.type == .visit })

        try await service.confirmFact(id: visit.id, caregiver: "Erica")
        let answer = try await service.ask("When is Beth coming?")
        let audit = try await service.auditLog()

        #expect(answer.outcome == .confirmed)
        #expect(audit.contains { $0.action == "Confirmed fact" && $0.summary.contains("Beth") })
    }

    @Test
    func revokedFactIsNotReturnedAsConfirmed() async throws {
        let service = try makeService()
        let facts = try await service.allFacts()
        let lunch = try #require(facts.first { $0.type == .meal && $0.residentSummary.contains("Lunch") })

        try await service.revokeFact(id: lunch.id, caregiver: "Erica")
        let answer = try await service.ask("When is lunch?")

        #expect(answer.outcome == .needsHuman)
        #expect(answer.nextAction == .askPerson)
    }

    @Test
    func todayOverviewQuestionsOpenTodaySoFar() {
        #expect(AppModel.isTodayOverviewQuestion("What have I done today?"))
        #expect(AppModel.isTodayOverviewQuestion("Show me today so far"))
        #expect(!AppModel.isTodayOverviewQuestion("When is dinner today?"))
    }

    @Test
    func todayTimelineContainsOnlyConfirmedVisibleCompletedEvents() async throws {
        let service = try makeService()

        let snapshot = try await service.residentSnapshot()
        let facts = try await service.allFacts()
        let draftVisit = try #require(facts.first { $0.type == .visit })

        #expect(snapshot.timeline.allSatisfy { item in
            facts.contains { $0.id == item.id && $0.state == .confirmed && $0.isResidentVisible && $0.wasCompleted }
        })
        #expect(!snapshot.timeline.contains { $0.id == draftVisit.id })
        #expect(snapshot.timeline == snapshot.timeline.sorted { $0.time < $1.time })
    }

    @Test
    func acknowledgementIsSeparateFromSending() async throws {
        let service = try makeService()
        let request = try await service.createHelpRequest(question: "Please help", idempotencyKey: UUID())
        #expect(request.lifecycle == .sent)
        #expect(request.acknowledgedAt == nil)

        try await service.updateHelpRequest(id: request.id, lifecycle: .acknowledged, response: "Erica is checking.")
        let status = try await service.helpRequest(id: request.id)
        let updated = try #require(status)

        #expect(updated.lifecycle == .acknowledged)
        #expect(updated.acknowledgedAt != nil)
        #expect(updated.staffResponse == "Erica is checking.")
    }

    @Test
    func residentAnswerEncodingExcludesStaffOnlyDecisionDetails() throws {
        let answer = ResidentAnswer(
            decisionID: UUID(),
            outcome: .confirmed,
            residentText: "Lunch is at noon.",
            residentDetail: nil,
            location: "Dining room",
            confirmationSource: "Care team",
            confirmationTime: Date(),
            freshness: ServiceFreshness(dataAsOf: Date(), source: .remote, isStale: false),
            nextAction: .none
        )

        let data = try JSONEncoder().encode(answer)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object["reason"] == nil)
        #expect(object["factID"] == nil)
        #expect(object["selectedFactID"] == nil)
        #expect(object["matchedRecordIDs"] == nil)
    }

    @Test
    func localConfigurationRequiresNoSupabaseSecrets() throws {
        let configuration = try AppConfiguration.load(
            environment: ["ASKME_SERVICE_ENVIRONMENT": "local"],
            bundle: .main
        )

        #expect(configuration.serviceEnvironment == .local)
        #expect(configuration.supabase == nil)
        #expect(configuration.voice.provider == .appleOnDevice)
        #expect(configuration.voice.sessionBrokerURL == nil)
    }

    @Test
    func hostedVoiceProviderRequiresSecureBroker() {
        #expect(throws: AppConfigurationError.missingOrInvalidVoiceSessionBrokerURL) {
            try AppConfiguration.load(
                environment: [
                    "ASKME_SERVICE_ENVIRONMENT": "local",
                    "ASKME_VOICE_PROVIDER": "openAILive"
                ],
                bundle: .main
            )
        }
    }

    @Test
    func amazonVoiceProviderLoadsSecureBroker() throws {
        let configuration = try AppConfiguration.load(
            environment: [
                "ASKME_SERVICE_ENVIRONMENT": "local",
                "ASKME_VOICE_PROVIDER": "amazonNovaSonic",
                "VOICE_SESSION_BROKER_URL": "https://example.supabase.co/functions/v1/create-voice-session"
            ],
            bundle: .main
        )

        #expect(configuration.voice.provider == .amazonNovaSonic)
        #expect(configuration.voice.sessionBrokerURL?.scheme == "https")
    }

    @Test
    func remoteConfigurationRejectsMissingValues() {
        #expect(throws: AppConfigurationError.missingOrInvalidSupabaseURL) {
            try AppConfiguration.load(
                environment: [
                    "ASKME_SERVICE_ENVIRONMENT": "staging",
                    "SUPABASE_URL": ""
                ],
                bundle: .main
            )
        }
    }

    @Test
    func stagingConfigurationLoadsExternalSupabaseValues() throws {
        let configuration = try AppConfiguration.load(
            environment: [
                "ASKME_SERVICE_ENVIRONMENT": "staging",
                "SUPABASE_URL": "https://example.supabase.co",
                "SUPABASE_ANON_KEY": "public-test-key"
            ],
            bundle: .main
        )

        #expect(configuration.serviceEnvironment == .staging)
        #expect(configuration.supabase?.url.absoluteString == "https://example.supabase.co")
        #expect(configuration.supabase?.anonKey == "public-test-key")
    }

    @Test
    func authenticatedSessionRoundTripsThroughCredentialStore() throws {
        let credentials = InMemoryCredentialStore()
        let store = AuthenticatedSessionStore(credentials: credentials)
        let session = AuthenticatedSession(
            accessToken: "access-token",
            refreshToken: "refresh-token",
            expiresAt: Date().addingTimeInterval(3_600)
        )

        try store.save(session)
        #expect(try store.load() == session)

        try store.clear()
        #expect(try store.load() == nil)
    }

    @Test
    func speechEndpointRequiresVoiceBeforeSilenceCanFinish() {
        var detector = SpeechEndpointDetector()
        let start = Date()

        detector.observe(level: 0, at: start)

        #expect(!detector.hasReachedEndpoint(at: start.addingTimeInterval(5)))
    }

    @Test
    func speechEndpointFinishesAfterSustainedSilence() {
        var detector = SpeechEndpointDetector()
        let start = Date()

        let firstBufferDetectedVoice = detector.observe(level: 0.02, at: start)
        let secondBufferDetectedVoice = detector.observe(level: 0.02, at: start.addingTimeInterval(0.02))
        let thirdBufferDetectedVoice = detector.observe(level: 0.02, at: start.addingTimeInterval(0.04))

        #expect(!firstBufferDetectedVoice)
        #expect(!secondBufferDetectedVoice)
        #expect(thirdBufferDetectedVoice)
        #expect(!detector.hasReachedEndpoint(at: start.addingTimeInterval(1.28)))
        #expect(detector.hasReachedEndpoint(at: start.addingTimeInterval(1.30)))
    }

    @Test
    func resumedSpeechExtendsTheEndpoint() {
        var detector = SpeechEndpointDetector()
        let start = Date()

        detector.observe(level: 0.02, at: start)
        detector.observe(level: 0.02, at: start.addingTimeInterval(0.02))
        detector.observe(level: 0.02, at: start.addingTimeInterval(0.04))
        detector.observe(level: 0.02, at: start.addingTimeInterval(1.0))

        #expect(!detector.hasReachedEndpoint(at: start.addingTimeInterval(1.5)))
        #expect(detector.hasReachedEndpoint(at: start.addingTimeInterval(2.26)))
    }

    @Test
    func residentSnapshotCacheRoundTripsResidentSafeData() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let cache = ResidentSnapshotCache(fileURL: directory.appendingPathComponent("snapshot.json"))
        let dataAsOf = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = ResidentSnapshot(
            residentID: UUID(),
            localDate: dataAsOf,
            displayName: "Maggie",
            locationSummary: "In your room",
            timeline: [
                TimelineItem(
                    id: UUID(),
                    type: .meal,
                    time: dataAsOf,
                    summary: "Lunch was served",
                    confirmedBy: "Erica",
                    confirmedAt: dataAsOf,
                    isCurrent: true
                )
            ],
            availablePrompts: [Prompt(id: UUID(), text: "When is lunch?")],
            freshness: ServiceFreshness(dataAsOf: dataAsOf, source: .remote, isStale: false)
        )

        try cache.save(snapshot)

        #expect(try cache.load() == snapshot)
    }

    @Test
    func residentSnapshotCacheReturnsNilWhenNoSnapshotExists() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let cache = ResidentSnapshotCache(fileURL: directory.appendingPathComponent("snapshot.json"))

        #expect(try cache.load() == nil)
    }

    @Test
    func networkLossProducesOfflineResidentFailure() {
        let failure = AppModel.failure(
            for: URLError(.networkConnectionLost),
            operation: .question
        )

        #expect(failure.kind == .offline)
        #expect(failure.operation == .question)
    }

    @Test
    func timeoutProducesTimedOutResidentFailure() {
        let failure = AppModel.failure(
            for: URLError(.timedOut),
            operation: .helpRequest
        )

        #expect(failure.kind == .timedOut)
        #expect(failure.operation == .helpRequest)
    }

    @Test
    func authenticationFailureProducesReconnectResidentFailure() {
        let failure = AppModel.failure(
            for: SupabaseServiceError.authenticationFailed,
            operation: .snapshot
        )

        #expect(failure.kind == .authentication)
        #expect(failure.operation == .snapshot)
    }

    @Test
    func serverFailureIsDistinctFromInvalidResponse() {
        let serverFailure = AppModel.failure(
            for: SupabaseServiceError.server(status: 503, message: "Unavailable"),
            operation: .question
        )
        let invalidResponse = AppModel.failure(
            for: SupabaseServiceError.invalidResponse,
            operation: .question
        )

        #expect(serverFailure.kind == .server)
        #expect(invalidResponse.kind == .invalidResponse)
    }
}

private final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private var values: [String: Data] = [:]

    func data(for key: String) -> Data? {
        values[key]
    }

    func set(_ data: Data, for key: String) {
        values[key] = data
    }

    func removeValue(for key: String) {
        values[key] = nil
    }
}
