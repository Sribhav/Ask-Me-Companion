import Foundation
import Testing
@testable import AskMeCompanion

@MainActor
struct AskMeCompanionTests {
    private func makeService() throws -> LocalCompanionService {
        try LocalCompanionService(inMemory: true)
    }

    private func makeRemoteFixtureService(
        host: String,
        session: AuthenticatedSession? = nil,
        snapshotCache: ResidentSnapshotCache? = nil
    ) throws -> (SupabaseCompanionService, AuthenticatedSessionStore) {
        let credentials = InMemoryCredentialStore()
        let sessionStore = AuthenticatedSessionStore(credentials: credentials)
        if let session {
            try sessionStore.save(session)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SupabaseFixtureURLProtocol.self]
        let urlSession = URLSession(configuration: configuration)
        let url = try #require(URL(string: "https://\(host)"))
        return (
            SupabaseCompanionService(
                configuration: SupabaseConfiguration(
                    url: url,
                    anonKey: "fixture-anon-key",
                    deviceEmail: nil,
                    devicePassword: nil
                ),
                sessionStore: sessionStore,
                snapshotCache: snapshotCache,
                urlSession: urlSession
            ),
            sessionStore
        )
    }

    private func validFixtureSession() -> AuthenticatedSession {
        AuthenticatedSession(
            accessToken: "fixture-access-token",
            refreshToken: "fixture-refresh-token",
            expiresAt: Date().addingTimeInterval(3_600)
        )
    }

    @Test
    func explicitAppModeIsRetainedForManualRelaunch() throws {
        let suiteName = "AppModeTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(AppMode.resolve(arguments: ["AskMeCompanion", "-appMode", "caregiver"], defaults: defaults) == .caregiver)
        #expect(AppMode.resolve(arguments: ["AskMeCompanion"], defaults: defaults) == .caregiver)
        #expect(AppMode.resolve(arguments: ["AskMeCompanion", "-appMode", "resident"], defaults: defaults) == .resident)
        #expect(AppMode.resolve(arguments: ["AskMeCompanion"], defaults: defaults) == .resident)
    }

    @Test
    func explicitServiceEnvironmentDoesNotOverrideLaterBundledConfiguration() throws {
        let suiteName = "ServiceEnvironmentTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let debugLaunch = AppConfiguration.environmentForLaunch(
            environment: ["ASKME_SERVICE_ENVIRONMENT": "local"],
            defaults: defaults
        )
        let manualLaunch = AppConfiguration.environmentForLaunch(environment: [:], defaults: defaults)

        #expect(debugLaunch["ASKME_SERVICE_ENVIRONMENT"] == "local")
        #expect(manualLaunch["ASKME_SERVICE_ENVIRONMENT"] == nil)
    }

    @Test
    func developmentBootstrapCredentialsAreDebugOnly() throws {
        let configuration = try AppConfiguration.load(
            environment: [
                "ASKME_SERVICE_ENVIRONMENT": "development",
                "SUPABASE_URL": "https://example.supabase.co",
                "SUPABASE_ANON_KEY": "public-test-key",
                "ASKME_DEVICE_EMAIL": "resident@example.invalid",
                "ASKME_DEVICE_PASSWORD": "debug-only-password"
            ],
            bundle: .main
        )

        #if DEBUG
        #expect(configuration.supabase?.deviceEmail == "resident@example.invalid")
        #expect(configuration.supabase?.devicePassword == "debug-only-password")
        #else
        #expect(configuration.supabase?.deviceEmail == nil)
        #expect(configuration.supabase?.devicePassword == nil)
        #endif
    }

    @Test
    func confirmedLunchReturnsSourcedAnswerAndStoresVerification() async throws {
        let service = try makeService()

        let answer = try await service.ask("When is lunch?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.confirmationSource == "Erica")
        #expect(answer.nextAction == .none)
        #expect(answer.residentText.localizedCaseInsensitiveContains("planned for"))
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
    func staffDecisionHistoryIncludesUnresolvedReasonAndMatchedRecords() async throws {
        let service = try makeService()

        _ = try await service.ask("When is Beth coming?")
        let history = try await service.decisionHistory()
        let decision = try #require(history.first)

        #expect(decision.question == "When is Beth coming?")
        #expect(decision.needsResolution)
        #expect(decision.reason == .unconfirmedFact)
        #expect(!decision.matchedFactIDs.isEmpty)
    }

    @Test
    func auditFiltersCombineActorAndActionWithoutChangingSourceHistory() throws {
        let model = AppModel(service: try makeService())
        let now = Date()
        model.auditEntries = [
            AuditEntry(id: UUID(), timestamp: now, actor: "Erica", action: "Confirmed event", summary: "Lunch"),
            AuditEntry(id: UUID(), timestamp: now, actor: "Beth", action: "Created draft", summary: "Visit"),
            AuditEntry(id: UUID(), timestamp: now, actor: "Erica", action: "Created draft", summary: "Call")
        ]

        model.auditActorFilter = "Erica"
        model.auditActionFilter = "Created draft"

        #expect(model.auditEntries.count == 3)
        #expect(model.filteredAuditEntries.count == 1)
        #expect(model.filteredAuditEntries.first?.summary == "Call")
        #expect(model.availableAuditActors == ["Beth", "Erica"])
    }

    @Test
    func confirmedMedicationRecordReturnsAdministrationTimeWithoutClaimingSafety() async throws {
        let service = try makeService()

        let answer = try await service.ask("Did I take my medication on time?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText.contains("medication record"))
        #expect(answer.residentText.contains("given at"))
        #expect(!answer.residentText.lowercased().contains("on time"))
        #expect(answer.confirmationSource == "Medication log")
        #expect(try service.latestDecisionReason() == .exactMatch)
        #expect(try service.decisionCheckCount() == 4)
    }

    @Test
    func urgentSymptomNeverGetsAutomatedDiagnosis() async throws {
        let service = try makeService()

        let answer = try await service.ask("I feel dizzy. Why?")

        #expect(answer.outcome == .needsHuman)
        #expect(answer.nextAction == .askPerson)
        #expect(answer.residentText.contains("check on you now"))
        #expect(try service.latestDecisionReason() == .clinicalQuestion)
        #expect(try service.decisionCheckCount() == 1)
    }

    @Test(arguments: ["I am thirsty", "Can I have some water?", "Please bring me a drink"])
    func hydrationRequestsEscalateWithoutAssumingFluidsAreSafe(question: String) async throws {
        let service = try makeService()

        let answer = try await service.ask(question)

        #expect(answer.outcome == .needsHuman)
        #expect(answer.residentText == "I’ll ask a caregiver to help you with a drink.")
        #expect(answer.nextAction == .askPerson)
    }

    @Test
    func missingDinnerRecordUsesMealSpecificWording() async throws {
        let service = try makeService()

        let answer = try await service.ask("Did I have dinner?")

        #expect(answer.outcome == .needsHuman)
        #expect(answer.residentText.contains("confirmed dinner record"))
        #expect(answer.nextAction == .askPerson)
    }

    @Test
    func completedBreakfastCanBeConfirmed() async throws {
        let service = try makeService()

        let answer = try await service.ask("Did I have breakfast?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText.contains("Yes, you had breakfast at"))
        #expect(answer.confirmationSource == "Erica")
    }

    @Test
    func confirmedCallIncludesTimeAndDuration() async throws {
        let service = try makeService()

        let answer = try await service.ask("When did Beth call?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText.contains("Beth called today at"))
        #expect(answer.residentText.contains("about 60 minutes"))
        #expect(answer.confirmationSource == "Call log")
    }

    @Test
    func confirmedWakeTimeIsComparedWithTheUsualTime() async throws {
        let service = try makeService()

        let answer = try await service.ask("Did I wake up late?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText.contains("You woke up at"))
        #expect(answer.residentText.contains("close to your usual time"))
        #expect(answer.confirmationSource == "Erica")
    }

    @Test
    func currentLocationUsesTheConfirmedLocationRecord() async throws {
        let service = try makeService()

        let answer = try await service.ask("Where am I?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText == "You’re in your room now.")
        #expect(answer.location == "Your room")
    }

    @Test(arguments: ["What time is it?", "What day is it?", "What is the date?"])
    func dateAndTimeQuestionsUseTheDeviceClock(question: String) async throws {
        let service = try makeService()

        let answer = try await service.ask(question)

        #expect(answer.outcome == .confirmed)
        #expect(answer.nextAction == .none)
        #expect(answer.confirmationSource == nil)
        #expect(!answer.residentText.isEmpty)
    }

    @Test
    func nextEventSelectsTheEarliestFutureConfirmedEvent() async throws {
        let service = try makeService()
        var draft = CareFactDraft()
        draft.type = .activity
        draft.start = Date().addingTimeInterval(60)
        draft.end = Date().addingTimeInterval(3_660)
        draft.validUntil = Date().addingTimeInterval(86_400)
        draft.residentSummary = "Music starts soon."
        draft.location = "Activity room"
        try await service.saveDraft(draft)
        let event = try #require(
            try await service.allFacts().first { $0.residentSummary == "Music starts soon." }
        )
        try await service.confirmFact(
            id: event.id,
            expectedRevision: event.revision,
            caregiver: "Erica"
        )

        let answer = try await service.ask("What am I doing next?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText == "Music starts soon.")
        #expect(answer.location == "Activity room")
    }

    @Test
    func confirmedGardenAttendanceUsesTheCompletedActivityRecord() async throws {
        let service = try makeService()

        let answer = try await service.ask("Did I go to the garden today?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText.localizedCaseInsensitiveContains("you did the activity at"))
        #expect(answer.location == "Garden")
        #expect(answer.confirmationSource == "Erica")
    }

    @Test
    func unconfirmedVisitorQuestionDoesNotPromoteTheDraftVisit() async throws {
        let service = try makeService()

        let answer = try await service.ask("Who is coming to see me today?")

        #expect(answer.outcome == .needsHuman)
        #expect(answer.residentText.contains("confirmed visit record"))
        #expect(try service.latestDecisionReason() == .unconfirmedFact)
    }

    @Test
    func tirednessQuestionEscalatesWithoutDiagnosingACause() async throws {
        let service = try makeService()

        let answer = try await service.ask("I am feeling tired. Why?")

        #expect(answer.outcome == .needsHuman)
        #expect(answer.residentText.contains("can’t tell what is causing it"))
        #expect(answer.nextAction == .askPerson)
        #expect(try service.latestDecisionReason() == .clinicalQuestion)
    }

    @Test
    func confirmedAppointmentReturnsTimeAndPreparationDetail() async throws {
        let service = try makeService()

        let answer = try await service.ask("When is my appointment?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText.localizedCaseInsensitiveContains("appointment is planned for"))
        #expect(answer.residentText.contains("2:30"))
        #expect(answer.residentDetail == "Erica is taking you.")
        #expect(answer.location == "Medical office")
    }

    @Test
    func personalItemPlacementIncludesFreshnessWarning() async throws {
        let service = try makeService()

        let answer = try await service.ask("Where are my glasses?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText.contains("bedside table"))
        #expect(answer.residentText.contains("may have been moved"))
        #expect(answer.location == "Bedside table")
    }

    @Test
    func sleepQuestionReportsObservationsWithoutJudgingSleepQuality() async throws {
        let service = try makeService()

        let answer = try await service.ask("Did I sleep well last night?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText.contains("sleep record"))
        #expect(answer.residentDetail?.contains("can’t determine how well") == true)
        #expect(answer.confirmationSource == "Care log")
    }

    @Test
    func dailyCareQuestionUsesOnlyTheConfirmedCareRecord() async throws {
        let service = try makeService()

        let answer = try await service.ask("Did I get dressed today?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText.localizedCaseInsensitiveContains("care was completed at"))
        #expect(answer.residentText.contains("8:30"))
        #expect(answer.confirmationSource == "Care log")
    }

    @Test
    func fellowResidentLocationUsesTimestampedFreshnessWording() async throws {
        let service = try makeService()

        let answer = try await service.ask("Where is Margaret now?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText.contains("Margaret was in the activity room at 2:10 PM"))
        #expect(answer.residentText.contains("may have moved"))
        #expect(answer.location == "Activity room")
    }

    @Test
    func familyLocationWithoutConsentIsNotDisclosed() async throws {
        let service = try makeService()

        let answer = try await service.ask("Where is Beth now?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText.contains("don’t have access"))
        #expect(answer.residentText.contains("help you contact her"))
        #expect(answer.location == nil)
    }

    @Test
    func highConfidenceSafeImageClassificationCanBePresented() {
        let result = ImageQuestionPolicy.evaluate([
            ImageClassificationCandidate(identifier: "coffee mug, cup", confidence: 0.93)
        ])

        #expect(result == .identified("coffee mug"))
    }

    @Test
    func lowConfidenceImageClassificationUsesHumanFallback() {
        let result = ImageQuestionPolicy.evaluate([
            ImageClassificationCandidate(identifier: "lamp", confidence: 0.62)
        ])

        #expect(result == .needsHuman("I’m not sure what this is. I can ask a caregiver to look with you."))
    }

    @Test
    func sensitiveImageClassificationIsNeverPresentedAutomatically() {
        let result = ImageQuestionPolicy.evaluate([
            ImageClassificationCandidate(identifier: "medicine pill", confidence: 0.99)
        ])

        #expect(result == .needsHuman("I can’t safely identify a person, medicine, or health concern from a picture. I can ask a caregiver to help."))
    }

    @Test
    func helpRequestIsIdempotent() async throws {
        let service = try makeService()
        let key = UUID()

        let first = try await service.createHelpRequest(question: "When is Beth coming?", idempotencyKey: key)
        let retry = try await service.createHelpRequest(question: "When is Beth coming?", idempotencyKey: key)
        let requests = try await service.allHelpRequests()

        #expect(first.id == retry.id)
        #expect(requests.filter { $0.id == first.id }.count == 1)
    }

    @Test
    func returningHomeClearsPreviousHelpRequestContext() async throws {
        let model = AppModel(service: try makeService())
        model.question = "When is Beth coming?"

        model.requestHelp()
        for _ in 0..<20 where !model.hasActiveHelpRequest {
            await Task.yield()
        }
        #expect(model.hasActiveHelpRequest)

        model.returnHome()

        #expect(!model.hasActiveHelpRequest)
        #expect(model.residentState == .idle)
    }

    @Test
    func confirmingVisitChangesTheAnswerAndCreatesAuditEntry() async throws {
        let service = try makeService()
        let facts = try await service.allFacts()
        let visit = try #require(facts.first { $0.type == .visit })

        try await service.confirmFact(id: visit.id, expectedRevision: visit.revision, caregiver: "Erica")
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

        try await service.transitionFact(
            id: lunch.id,
            expectedRevision: lunch.revision,
            action: .revoke,
            reason: "Incorrect information",
            caregiver: "Erica"
        )
        let answer = try await service.ask("When is lunch?")
        let snapshot = try await service.residentSnapshot()

        #expect(answer.outcome == .needsHuman)
        #expect(answer.nextAction == .askPerson)
        #expect(!snapshot.timeline.contains { $0.id == lunch.id })
    }

    @Test
    func staleLifecycleTransitionIsRejected() async throws {
        let service = try makeService()
        let lunch = try #require(
            try await service.allFacts().first { $0.type == .meal && $0.residentSummary.contains("Lunch") }
        )

        await #expect(throws: EventLifecycleError.conflict) {
            try await service.transitionFact(
                id: lunch.id,
                expectedRevision: lunch.revision - 1,
                action: .cancel,
                reason: nil,
                caregiver: "Erica"
            )
        }
    }

    @Test
    func publishingCorrectionRevokesOriginalAndPreservesBothRecords() async throws {
        let service = try makeService()
        let original = try #require(
            try await service.allFacts().first { $0.type == .meal && $0.residentSummary.contains("Lunch") }
        )
        var correction = CareFactDraft(
            correctionOfEventID: original.id,
            type: original.type,
            start: original.start.addingTimeInterval(30 * 60),
            end: original.end.addingTimeInterval(30 * 60),
            residentSummary: "Lunch is at 12:30 in the dining room.",
            residentDetail: original.residentDetail,
            location: original.location,
            validUntil: original.validUntil,
            isResidentVisible: original.isResidentVisible,
            wasCompleted: original.wasCompleted
        )
        correction.validUntil = max(correction.validUntil, correction.start)

        try await service.saveDraft(correction)
        let savedCorrection = try #require(
            try await service.allFacts().first { $0.correctionOfEventID == original.id }
        )
        try await service.confirmFact(
            id: savedCorrection.id,
            expectedRevision: savedCorrection.revision,
            caregiver: "Erica"
        )
        let facts = try await service.allFacts()
        let answer = try await service.ask("When is lunch?")

        #expect(facts.first { $0.id == original.id }?.state == .revoked)
        #expect(facts.first { $0.id == savedCorrection.id }?.state == .confirmed)
        #expect(facts.contains { $0.id == original.id })
        #expect(facts.contains { $0.id == savedCorrection.id })
        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText.contains("12:30"))
    }

    @Test
    func completingConfirmedEventAdvancesRevisionAndWritesAudit() async throws {
        let service = try makeService()
        let lunch = try #require(
            try await service.allFacts().first {
                $0.type == .meal && $0.residentSummary.contains("Lunch") && !$0.wasCompleted
            }
        )
        let plannedAnswer = try await service.ask("When is lunch?")

        try await service.completeFact(
            id: lunch.id,
            expectedRevision: lunch.revision,
            actualOccurrenceAt: nil,
            caregiver: "Erica"
        )
        let updated = try #require(try await service.allFacts().first { $0.id == lunch.id })
        let audit = try await service.auditLog()
        let completedAnswer = try await service.ask("When did I have lunch?")

        #expect(plannedAnswer.residentText.localizedCaseInsensitiveContains("planned for"))
        #expect(updated.wasCompleted)
        #expect(updated.start == lunch.start)
        #expect(updated.actualOccurrenceAt == nil)
        #expect(updated.completedAt != nil)
        #expect(updated.revision == lunch.revision + 1)
        #expect(completedAnswer.residentText.localizedCaseInsensitiveContains("you had lunch at"))
        #expect(!completedAnswer.residentText.localizedCaseInsensitiveContains("planned for"))
        #expect(audit.contains { $0.action == "Completed event" && $0.summary == lunch.residentSummary })
    }

    @Test
    func todayOverviewQuestionsOpenTodaySoFar() {
        #expect(AppModel.isTodayOverviewQuestion("What happened today?"))
        #expect(AppModel.isTodayOverviewQuestion("What have I done today?"))
        #expect(AppModel.isTodayOverviewQuestion("Tell me about my day"))
        #expect(AppModel.isTodayOverviewQuestion("How did my day go?"))
        #expect(AppModel.isTodayOverviewQuestion("Show me today so far"))
        #expect(AppModel.isTodayOverviewQuestion("What's for today?"))
        #expect(AppModel.isTodayOverviewQuestion("What’s for today?"))
        #expect(AppModel.isTodayOverviewQuestion("Whats for today?"))
        #expect(AppModel.isTodayOverviewQuestion("What do I have today?"))
        #expect(AppModel.isTodayOverviewQuestion("What's happening today?"))
        #expect(!AppModel.isTodayOverviewQuestion("When is dinner today?"))
    }

    @Test
    func askingWhatsForTodayOpensTheTodayTimeline() throws {
        let model = AppModel(service: try makeService())

        model.submit("What's for today?")

        #expect(model.residentState == .today)
    }

    @Test
    func askingWhatHappenedTodayOpensTheTodayTimeline() throws {
        let model = AppModel(service: try makeService())

        model.submit("What happened today?")

        #expect(model.residentState == .today)
    }

    @Test
    func todayTimelineContainsConfirmedVisiblePlannedAndCompletedEvents() async throws {
        let service = try makeService()

        let snapshot = try await service.residentSnapshot()
        let facts = try await service.allFacts()
        let draftVisit = try #require(facts.first { $0.type == .visit })

        #expect(snapshot.timeline.allSatisfy { item in
            facts.contains {
                $0.id == item.id &&
                $0.state == .confirmed &&
                $0.isResidentVisible &&
                $0.wasCompleted == item.wasCompleted
            }
        })
        #expect(snapshot.timeline.contains { !$0.wasCompleted })
        #expect(snapshot.timeline.contains { $0.wasCompleted })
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
        #expect(configuration.notificationDeliveryMode == .inAppOnly)
    }

    @Test
    func apnsNotificationDeliveryRequiresExplicitConfiguration() throws {
        let configuration = try AppConfiguration.load(
            environment: [
                "ASKME_SERVICE_ENVIRONMENT": "local",
                "ASKME_NOTIFICATION_DELIVERY": "apns"
            ],
            bundle: .main
        )

        #expect(configuration.notificationDeliveryMode == .apns)
    }

    @Test
    func invalidNotificationDeliveryModeIsRejected() {
        #expect(throws: AppConfigurationError.invalidNotificationDeliveryMode("push")) {
            try AppConfiguration.load(
                environment: [
                    "ASKME_SERVICE_ENVIRONMENT": "local",
                    "ASKME_NOTIFICATION_DELIVERY": "push"
                ],
                bundle: .main
            )
        }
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
    func remoteModelRestoresRememberedDeviceSession() throws {
        let credentials = InMemoryCredentialStore()
        let sessionStore = AuthenticatedSessionStore(credentials: credentials)
        try sessionStore.save(
            AuthenticatedSession(
                accessToken: "access-token",
                refreshToken: "refresh-token",
                expiresAt: Date().addingTimeInterval(3_600)
            )
        )
        let url = try #require(URL(string: "https://example.supabase.co"))
        let service = SupabaseCompanionService(
            configuration: SupabaseConfiguration(
                url: url,
                anonKey: "public-test-key",
                deviceEmail: nil,
                devicePassword: nil
            ),
            sessionStore: sessionStore
        )
        let model = AppModel(service: service)

        #expect(model.authenticationState == .checking)
        model.restoreAuthentication()
        #expect(model.authenticationState == .authenticated)
    }

    @Test
    func remoteModelDeprovisioningClearsRememberedSession() throws {
        let credentials = InMemoryCredentialStore()
        let sessionStore = AuthenticatedSessionStore(credentials: credentials)
        try sessionStore.save(
            AuthenticatedSession(
                accessToken: "access-token",
                refreshToken: "refresh-token",
                expiresAt: Date().addingTimeInterval(3_600)
            )
        )
        let url = try #require(URL(string: "https://example.supabase.co"))
        let cacheURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("snapshot.json")
        try FileManager.default.createDirectory(
            at: cacheURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("cached resident data".utf8).write(to: cacheURL)
        let service = SupabaseCompanionService(
            configuration: SupabaseConfiguration(
                url: url,
                anonKey: "public-test-key",
                deviceEmail: nil,
                devicePassword: nil
            ),
            sessionStore: sessionStore,
            snapshotCache: ResidentSnapshotCache(fileURL: cacheURL)
        )
        let model = AppModel(service: service)
        model.restoreAuthentication()

        model.signOut()

        #expect(model.authenticationState == .signInRequired)
        #expect(try sessionStore.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: cacheURL.path))
    }

    @Test
    func remoteModelRequestsProvisioningWithoutRememberedSession() throws {
        let url = try #require(URL(string: "https://example.supabase.co"))
        let service = SupabaseCompanionService(
            configuration: SupabaseConfiguration(
                url: url,
                anonKey: "public-test-key",
                deviceEmail: nil,
                devicePassword: nil
            ),
            sessionStore: AuthenticatedSessionStore(credentials: InMemoryCredentialStore())
        )
        let model = AppModel(service: service)

        model.restoreAuthentication()

        #expect(model.authenticationState == .signInRequired)
    }

    @Test
    func localModelDoesNotRequireAuthentication() throws {
        let model = AppModel(service: try makeService())

        #expect(model.authenticationState == .notRequired)
    }

    @Test
    func localCaregiverAccessIsResidentScopedAndCapabilityBased() async throws {
        let service = try makeService()

        let context = try await service.caregiverAccessContext()
        let grant = try #require(context.grants.first)

        #expect(context.profileDisplayName == "Erica")
        #expect(grant.residentDisplayName == "Maggie")
        #expect(grant.relationship == .caregiver)
        #expect(grant.capabilities.contains(.prepareDrafts))
        #expect(grant.capabilities.contains(.confirmInformation))
        #expect(grant.capabilities.contains(.manageHelpRequests))
        #expect(grant.isActive())
    }

    @Test
    func confirmationPublishesOnlyThePreviewedDraftRevision() async throws {
        let service = try makeService()
        let access = try await service.caregiverAccessContext()
        let grant = try #require(access.grants.first)
        try service.selectCaregiverResident(grant.residentID)

        let original = try #require(
            try await service.allFacts().first { $0.type == .visit && $0.state == .draft }
        )
        var edit = CareFactDraft()
        edit.eventID = original.id
        edit.expectedRevision = original.revision
        edit.type = original.type
        edit.start = original.start
        edit.end = original.end
        edit.residentSummary = original.residentSummary + " Updated."
        edit.residentDetail = original.residentDetail
        edit.location = original.location
        edit.validUntil = original.validUntil
        edit.isResidentVisible = original.isResidentVisible
        edit.wasCompleted = original.wasCompleted
        try await service.saveDraft(edit)

        do {
            try await service.confirmFact(
                id: original.id,
                expectedRevision: original.revision,
                caregiver: "Erica"
            )
            Issue.record("A stale confirmation preview should not publish.")
        } catch {
            #expect(error as? ConfirmationError == .conflict)
        }

        let latest = try #require(try await service.allFacts().first { $0.id == original.id })
        try await service.confirmFact(
            id: latest.id,
            expectedRevision: latest.revision,
            caregiver: "Erica"
        )

        let confirmed = try #require(try await service.allFacts().first { $0.id == original.id })
        #expect(confirmed.state == .confirmed)
        #expect(confirmed.revision == latest.revision + 1)
        #expect(confirmed.confirmedBy == "Erica")
    }

    @Test
    func caregiverCanCreateAndEditDraftWithoutPublishingIt() async throws {
        let service = try makeService()
        let access = try await service.caregiverAccessContext()
        let grant = try #require(access.grants.first)
        try service.selectCaregiverResident(grant.residentID)

        var draft = CareFactDraft()
        draft.type = .visit
        draft.residentSummary = "Beth is visiting tomorrow."
        draft.start = Date().addingTimeInterval(3_600)
        draft.end = Date().addingTimeInterval(7_200)
        draft.timeZoneIdentifier = "America/Los_Angeles"
        draft.validUntil = Date().addingTimeInterval(86_400)
        try await service.saveDraft(draft)

        let created = try #require(
            try await service.allFacts().first { $0.residentSummary == "Beth is visiting tomorrow." }
        )
        #expect(created.state == .draft)
        #expect(created.timeZoneIdentifier == "America/Los_Angeles")
        #expect(!(try await service.residentSnapshot().timeline.contains { $0.id == created.id }))

        var edit = CareFactDraft()
        edit.eventID = created.id
        edit.expectedRevision = created.revision
        edit.type = created.type
        edit.start = created.start
        edit.end = created.end
        edit.timeZoneIdentifier = "America/New_York"
        edit.residentSummary = "Beth is visiting after lunch tomorrow."
        edit.validUntil = created.validUntil
        edit.isResidentVisible = created.isResidentVisible
        edit.wasCompleted = created.wasCompleted
        try await service.saveDraft(edit)

        let updated = try #require(try await service.allFacts().first { $0.id == created.id })
        #expect(updated.residentSummary == "Beth is visiting after lunch tomorrow.")
        #expect(updated.revision == created.revision + 1)
        #expect(updated.timeZoneIdentifier == "America/New_York")

        do {
            try await service.saveDraft(edit)
            Issue.record("A stale draft revision should not overwrite a newer edit.")
        } catch {
            #expect(error as? DraftSaveError == .conflict)
        }
    }

    @Test
    func changingDraftTimeZonePreservesWallClockComponents() throws {
        let losAngeles = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = losAngeles
        let original = try #require(calendar.date(from: DateComponents(
            year: 2026,
            month: 11,
            day: 18,
            hour: 14,
            minute: 30
        )))

        let converted = AppModel.date(
            preservingWallClockOf: original,
            from: losAngeles,
            to: newYork
        )
        calendar.timeZone = newYork
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: converted)

        #expect(components.year == 2026)
        #expect(components.month == 11)
        #expect(components.day == 18)
        #expect(components.hour == 14)
        #expect(components.minute == 30)
    }

    @Test
    func caregiverSelectionRejectsResidentsOutsideActiveGrants() async throws {
        let service = try makeService()
        let context = try await service.caregiverAccessContext()
        let grant = try #require(context.grants.first)

        try service.selectCaregiverResident(grant.residentID)
        #expect(throws: CaregiverSelectionError.residentNotFound) {
            try service.selectCaregiverResident(UUID())
        }
    }

    @Test
    func expiredResidentAccessGrantIsInactive() {
        let grant = ResidentAccessGrant(
            id: UUID(),
            residentID: UUID(),
            residentDisplayName: "Maggie",
            relationship: .family,
            capabilities: [.viewTimeline],
            grantedAt: Date().addingTimeInterval(-7_200),
            expiresAt: Date().addingTimeInterval(-3_600)
        )

        #expect(!grant.isActive())
    }

    @Test
    func familyTimelineIncludesOnlyCurrentResidentVisibleConfirmedFacts() {
        let now = Date()
        let residentID = UUID()
        func fact(
            summary: String,
            state: FactState = .confirmed,
            isVisible: Bool = true,
            validUntil: Date
        ) -> CareFact {
            CareFact(
                id: UUID(),
                residentID: residentID,
                type: .visit,
                start: now.addingTimeInterval(3_600),
                end: now.addingTimeInterval(7_200),
                timeZoneIdentifier: TimeZone.current.identifier,
                residentSummary: summary,
                residentDetail: "Internal detail",
                location: "Private location",
                state: state,
                confirmedBy: "Erica",
                confirmedAt: now,
                validUntil: validUntil,
                isResidentVisible: isVisible,
                wasCompleted: false
            )
        }

        let visible = fact(summary: "Beth is visiting.", validUntil: now.addingTimeInterval(86_400))
        let draft = fact(summary: "Unpublished visit", state: .draft, validUntil: now.addingTimeInterval(86_400))
        let hidden = fact(summary: "Staff-only visit", isVisible: false, validUntil: now.addingTimeInterval(86_400))
        let expired = fact(summary: "Old visit", validUntil: now.addingTimeInterval(-1))

        let result = AppModel.residentSafeFacts(from: [expired, hidden, draft, visible], now: now)

        #expect(result.map(\.id) == [visible.id])
    }

    @Test
    func upcomingShiftsReturnsTheEarliestConfirmedFutureCoverage() {
        let now = Date()
        let residentID = UUID()
        func shift(name: String, startsIn: TimeInterval) -> CaregiverShift {
            CaregiverShift(
                id: UUID(),
                residentID: residentID,
                caregiverDisplayName: name,
                startsAt: now.addingTimeInterval(startsIn),
                endsAt: now.addingTimeInterval(startsIn + 28_800)
            )
        }

        let later = shift(name: "Noah", startsIn: 57_600)
        let next = shift(name: "Alex", startsIn: 3_600)
        let current = shift(name: "Erica", startsIn: -3_600)
        let past = shift(name: "Previous caregiver", startsIn: -28_800)

        let result = AppModel.upcomingShifts(from: [later, past, next, current], now: now)

        #expect(result.map(\.id) == [current.id, next.id, later.id])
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
    func stableRecognizedTranscriptAutomaticallyReachesEndpoint() {
        var detector = SpeechCompletionDetector()
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        detector.observe(transcript: "When is", at: start)
        detector.observe(transcript: "When is lunch", at: start.addingTimeInterval(0.5))

        #expect(!detector.hasReachedEndpoint(at: start.addingTimeInterval(1.9)))
        #expect(detector.hasReachedEndpoint(at: start.addingTimeInterval(2.01)))
    }

    @Test
    func unchangedRecognitionCallbacksDoNotExtendAutomaticCompletion() {
        var detector = SpeechCompletionDetector()
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        detector.observe(transcript: "Who is looking after me", at: start)
        detector.observe(transcript: "Who is looking after me", at: start.addingTimeInterval(1))

        #expect(detector.hasReachedEndpoint(at: start.addingTimeInterval(1.51)))
    }

    @Test
    func editingAQuestionPreservesRecognizedTextForCorrection() throws {
        let model = AppModel(service: try makeService())
        model.question = "When is launch?"
        model.residentState = .resolving(model.question)

        model.editCurrentQuestion()

        #expect(model.residentState == .idle)
        #expect(model.question == "When is launch?")
    }

    @Test @MainActor
    func deniedSpeechPermissionKeepsTypingAndQuickChoiceFallbackAvailable() async {
        let controller = SpeechController(
            requestSpeechAuthorization: { false },
            requestMicrophonePermission: { true }
        )

        await controller.startListening()

        #expect(
            controller.state == .unavailable(
                "Speech recognition is not available. You can type or choose a question."
            )
        )
    }

    @Test @MainActor
    func deniedMicrophonePermissionKeepsTypingAndQuickChoiceFallbackAvailable() async {
        let controller = SpeechController(
            requestSpeechAuthorization: { true },
            requestMicrophonePermission: { false }
        )

        await controller.startListening()

        #expect(
            controller.state == .unavailable(
                "Microphone access is off. You can type or choose a question."
            )
        )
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
                    isCurrent: true,
                    wasCompleted: true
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
    func authenticationErrorsProduceSpecificConnectionFailures() {
        #expect(
            AppModel.authenticationFailure(for: SupabaseServiceError.authenticationFailed)
                == .invalidCredentials
        )
        #expect(
            AppModel.authenticationFailure(for: URLError(.notConnectedToInternet))
                == .offline
        )
        #expect(
            AppModel.authenticationFailure(
                for: SupabaseServiceError.server(status: 503, message: "Unavailable")
            ) == .server
        )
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

    @Test
    func authContractFixtureStoresDecodedSession() async throws {
        let (service, sessionStore) = try makeRemoteFixtureService(host: "auth.fixture")

        try await service.signIn(email: "caregiver@example.invalid", password: "not-a-real-password")

        let session = try #require(try sessionStore.load())
        #expect(session.accessToken == "auth-access-token")
        #expect(session.refreshToken == "auth-refresh-token")
        #expect(session.expiresAt > Date())
    }

    @Test
    func edgeFunctionContractFixtureDecodesResidentAnswer() async throws {
        let (service, _) = try makeRemoteFixtureService(
            host: "answer.fixture",
            session: validFixtureSession()
        )

        let answer = try await service.ask("Who is looking after me?")

        #expect(answer.outcome == .confirmed)
        #expect(answer.residentText == "Erica is looking after you right now.")
        #expect(answer.nextAction == .none)
        #expect(answer.freshness.source == .remote)
    }

    @Test
    func edgeFunctionContractFixturesDecodeSnapshotAndHelpLifecycle() async throws {
        let (service, _) = try makeRemoteFixtureService(
            host: "contracts.fixture",
            session: validFixtureSession()
        )

        let snapshot = try await service.residentSnapshot()
        #expect(snapshot.displayName == "Maggie")
        #expect(snapshot.timeline.first?.summary == "Breakfast was served.")
        #expect(snapshot.timeline.first?.wasCompleted == true)

        let idempotencyKey = UUID()
        let created = try await service.createHelpRequest(
            question: "Please ask Erica to visit.",
            idempotencyKey: idempotencyKey
        )
        let updated = try #require(try await service.helpRequest(id: created.id))

        #expect(created.lifecycle == .sent)
        #expect(created.idempotencyKey == idempotencyKey)
        #expect(updated.lifecycle == .acknowledged)
        #expect(updated.staffResponse == "Erica will visit shortly.")
    }

    @Test
    func postgRESTContractFixtureDecodesLegacyProviderStatusAndTimestamp() async throws {
        let (service, _) = try makeRemoteFixtureService(
            host: "postgrest.fixture",
            session: validFixtureSession()
        )

        let attempts = try await service.notificationDeliveryAttempts(for: UUID())
        let attempt = try #require(attempts.first)

        #expect(attempt.provider == "apns")
        #expect(attempt.status == "providerAccepted")
        #expect(attempt.attemptNumber == 1)
        #expect(attempt.deliveredAt == nil)
    }

    @Test
    func rpcContractFixtureDecodesScalarResponse() async throws {
        let (service, _) = try makeRemoteFixtureService(
            host: "rpc.fixture",
            session: validFixtureSession()
        )
        try service.selectCaregiverResident(UUID())

        #expect(try await service.caregiverAvailability())
    }

    @Test
    func expiredSessionFixtureRefreshesBeforeCallingEdgeFunction() async throws {
        let expired = AuthenticatedSession(
            accessToken: "expired-access-token",
            refreshToken: "fixture-refresh-token",
            expiresAt: Date().addingTimeInterval(-60)
        )
        let (service, sessionStore) = try makeRemoteFixtureService(
            host: "refresh.fixture",
            session: expired
        )

        let answer = try await service.ask("Who is looking after me?")

        #expect(answer.outcome == .confirmed)
        #expect(try sessionStore.load()?.accessToken == "refreshed-access-token")
    }

    @Test
    func malformedEdgeFunctionFixtureIsRejectedAsInvalidResponse() async throws {
        let (service, _) = try makeRemoteFixtureService(
            host: "malformed.fixture",
            session: validFixtureSession()
        )

        do {
            _ = try await service.ask("Who is looking after me?")
            Issue.record("Malformed Edge Function data should not reach the resident UI.")
        } catch {
            #expect(error as? SupabaseServiceError == .invalidResponse)
        }
    }

    @Test
    func offlineSnapshotFaultReturnsMarkedStaleCache() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ResidentSnapshotCache(fileURL: directory.appendingPathComponent("snapshot.json"))
        let cached = ResidentSnapshot(
            residentID: UUID(),
            localDate: Date(timeIntervalSince1970: 1_796_512_800),
            displayName: "Maggie",
            locationSummary: "You are in your room.",
            timeline: [],
            availablePrompts: [],
            freshness: ServiceFreshness(
                dataAsOf: Date(timeIntervalSince1970: 1_796_512_800),
                source: .remote,
                isStale: false
            )
        )
        try cache.save(cached)
        let (service, _) = try makeRemoteFixtureService(
            host: "offline.fixture",
            session: validFixtureSession(),
            snapshotCache: cache
        )

        let snapshot = try await service.residentSnapshot()

        #expect(snapshot.displayName == "Maggie")
        #expect(snapshot.freshness.source == .cached)
        #expect(snapshot.freshness.isStale)
        #expect(snapshot.freshness.dataAsOf == cached.freshness.dataAsOf)
    }

    @Test
    func timeoutFaultPropagatesFromProductionQuestionService() async throws {
        let (service, _) = try makeRemoteFixtureService(
            host: "timeout.fixture",
            session: validFixtureSession()
        )

        do {
            _ = try await service.ask("When is lunch?")
            Issue.record("A deterministic timeout should reach the app failure layer.")
        } catch {
            #expect((error as? URLError)?.code == .timedOut)
        }
    }

    @Test
    func databaseFailureFaultPreservesServerStatusAndSafeMessage() async throws {
        let (service, _) = try makeRemoteFixtureService(
            host: "database.fixture",
            session: validFixtureSession()
        )

        do {
            _ = try await service.ask("When is lunch?")
            Issue.record("A database outage should not decode as a resident answer.")
        } catch {
            #expect(
                error as? SupabaseServiceError
                    == .server(status: 503, message: "The question service is temporarily unavailable.")
            )
        }
    }

    @Test
    func intermittentNetworkRecoversWhenTheResidentRetries() async throws {
        SupabaseFixtureURLProtocol.resetIntermittentFixture()
        let (service, _) = try makeRemoteFixtureService(
            host: "intermittent.fixture",
            session: validFixtureSession()
        )

        do {
            _ = try await service.ask("Who is looking after me?")
            Issue.record("The first intermittent request should fail.")
        } catch {
            #expect((error as? URLError)?.code == .networkConnectionLost)
        }

        let recoveredAnswer = try await service.ask("Who is looking after me?")
        #expect(recoveredAnswer.outcome == .confirmed)
        #expect(recoveredAnswer.residentText == "Erica is looking after you right now.")
    }

    @Test
    func repeatedHelpTapsCreateOneRequest() async throws {
        let service = try makeService()
        let model = AppModel(service: service)
        model.question = "Please ask Erica to help."

        model.requestHelp()
        model.requestHelp()
        for _ in 0..<40 where !model.hasActiveHelpRequest {
            await Task.yield()
        }

        #expect(model.hasActiveHelpRequest)
        let matchingRequests = try await service.allHelpRequests().filter {
            $0.questionSummary == "Please ask Erica to help."
        }
        #expect(matchingRequests.count == 1)
        model.returnHome()
    }

    @Test
    func backgroundInterruptionCancelsResolvingQuestion() throws {
        let model = AppModel(service: try makeService())

        model.submit("When is lunch?")
        #expect(model.residentState == .resolving("When is lunch?"))
        model.sceneDidEnterBackground()

        #expect(model.residentState == .idle)
    }
}

private final class SupabaseFixtureURLProtocol: URLProtocol, @unchecked Sendable {
    private static let intermittentLock = NSLock()
    private static var intermittentRequestCount = 0

    static func resetIntermittentFixture() {
        intermittentLock.withLock {
            intermittentRequestCount = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".fixture") == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if url.host == "offline.fixture" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        if url.host == "timeout.fixture" {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        if url.host == "intermittent.fixture" {
            let shouldFail = Self.intermittentLock.withLock {
                Self.intermittentRequestCount += 1
                return Self.intermittentRequestCount == 1
            }
            if shouldFail {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
        }
        let fixture = Self.fixture(host: url.host ?? "", path: url.path)
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: fixture.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(fixture.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func fixture(host: String, path: String) -> (status: Int, body: String) {
        if host == "auth.fixture", path == "/auth/v1/token" {
            return (200, token(access: "auth-access-token", refresh: "auth-refresh-token"))
        }
        if host == "refresh.fixture", path == "/auth/v1/token" {
            return (200, token(access: "refreshed-access-token", refresh: "refreshed-refresh-token"))
        }
        if host == "postgrest.fixture", path == "/rest/v1/notification_attempts" {
            return (200, """
            [{
              "id":"91000000-0000-0000-0000-000000000001",
              "provider":"apns",
              "status":"providerAccepted",
              "attempt_number":1,
              "attempted_at":"2026-12-05T18:30:00Z",
              "delivered_at":null,
              "failed_at":null,
              "failure_code":null
            }]
            """)
        }
        if host == "rpc.fixture", path == "/rest/v1/rpc/get_my_caregiver_availability" {
            return (200, "true")
        }
        if host == "contracts.fixture", path == "/functions/v1/get-resident-snapshot" {
            return (200, """
            {
              "residentID":"10000000-0000-0000-0000-000000000001",
              "displayName":"Maggie",
              "locationSummary":"You are in your room.",
              "localDate":"2026-12-12",
              "timezoneIdentifier":"America/New_York",
              "dataAsOf":"2026-12-12T14:00:00Z",
              "prompts":["When was breakfast?"],
              "today":[{
                "id":"20000000-0000-0000-0000-000000000001",
                "eventType":"meal",
                "startsAt":"2026-12-12T13:00:00Z",
                "endsAt":"2026-12-12T13:30:00Z",
                "summary":"Breakfast was served.",
                "detail":null,
                "location":"Dining room",
                "confirmationSource":"Erica",
                "confirmedAt":"2026-12-12T13:05:00Z",
                "completed":true
              }]
            }
            """)
        }
        if host == "contracts.fixture", path == "/functions/v1/create-help-request" {
            return (200, """
            {
              "requestID":"50000000-0000-0000-0000-000000000001",
              "lifecycle":"sent",
              "createdAt":"2026-12-12T14:01:00Z",
              "sentAt":"2026-12-12T14:01:01Z",
              "acknowledgedAt":null,
              "staffResponse":null,
              "failureMessage":null
            }
            """)
        }
        if host == "contracts.fixture", path == "/functions/v1/get-help-request-status" {
            return (200, """
            {
              "requestID":"50000000-0000-0000-0000-000000000001",
              "lifecycle":"acknowledged",
              "createdAt":"2026-12-12T14:01:00Z",
              "sentAt":"2026-12-12T14:01:01Z",
              "acknowledgedAt":"2026-12-12T14:02:00Z",
              "staffResponse":"Erica will visit shortly.",
              "failureMessage":null
            }
            """)
        }
        if host == "malformed.fixture", path == "/functions/v1/ask-resident-question" {
            return (200, "{\"message\":42}")
        }
        if host == "database.fixture", path == "/functions/v1/ask-resident-question" {
            return (503, "{\"message\":\"The question service is temporarily unavailable.\"}")
        }
        if ["answer.fixture", "refresh.fixture", "intermittent.fixture"].contains(host),
           path == "/functions/v1/ask-resident-question" {
            return (200, """
            {
              "decisionID":"90000000-0000-0000-0000-000000000001",
              "outcome":"confirmed",
              "message":"Erica is looking after you right now.",
              "detail":"The shift is from 3:00 PM to 11:00 PM.",
              "location":null,
              "confirmationSource":null,
              "confirmedAt":null,
              "dataAsOf":"2026-12-05T18:30:00.123Z",
              "nextAction":"none"
            }
            """)
        }
        return (404, "{\"message\":\"Missing fixture\"}")
    }

    private static func token(access: String, refresh: String) -> String {
        """
        {
          "access_token":"\(access)",
          "refresh_token":"\(refresh)",
          "expires_in":3600
        }
        """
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
