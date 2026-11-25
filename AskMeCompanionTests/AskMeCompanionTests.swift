import Foundation
import Testing
@testable import AskMeCompanion

@MainActor
struct AskMeCompanionTests {
    private func makeService() throws -> LocalCompanionService {
        try LocalCompanionService(inMemory: true)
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
            start: original.start,
            end: original.end,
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

        try await service.completeFact(
            id: lunch.id,
            expectedRevision: lunch.revision,
            caregiver: "Erica"
        )
        let updated = try #require(try await service.allFacts().first { $0.id == lunch.id })
        let audit = try await service.auditLog()

        #expect(updated.wasCompleted)
        #expect(updated.revision == lunch.revision + 1)
        #expect(audit.contains { $0.action == "Completed event" && $0.summary == lunch.residentSummary })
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
