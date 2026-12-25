import Foundation
import SwiftData

enum CaregiverDataChange: Equatable, Sendable {
    case connected
    case facts
    case decisions
    case requests
    case audit
    case access
    case connectionLost
}

@MainActor
protocol CaregiverChangeStreamingService: AnyObject {
    func caregiverChanges() -> AsyncStream<CaregiverDataChange>
    func stopCaregiverChanges()
}

enum APNsEnvironment: String, Codable, Sendable {
    case sandbox
    case production
}

@MainActor
protocol NotificationEndpointService: AnyObject {
    func registerNotificationEndpoint(
        deviceToken: String,
        environment: APNsEnvironment,
        bundleID: String
    ) async throws
    func revokeNotificationEndpoint(deviceToken: String) async throws
}

@MainActor
protocol NotificationDeliveryAttemptService: AnyObject {
    func notificationDeliveryAttempts(for requestID: UUID) async throws -> [NotificationDeliveryAttempt]
}

@MainActor
protocol HelpRequestTransferService: AnyObject {
    func eligibleHelpTransferTargets() async throws -> [HelpTransferTarget]
    func transferHelpRequest(id: UUID, to targetUserID: UUID, reason: String?) async throws
}

@MainActor
protocol DeviceAuthenticationService: AnyObject {
    func hasStoredSession() throws -> Bool
    func signIn(email: String, password: String) async throws
    func register(email: String, password: String, displayName: String) async throws -> AccountRegistrationOutcome
    func requestPasswordReset(email: String) async throws
    func completePasswordRecovery(email: String, token: String, newPassword: String) async throws
    func deactivateAccount() async throws
    func signOut() throws
}

@MainActor
protocol AccessAdministrationService: AnyObject {
    func acceptAccessInvitation(token: String, deviceIdentifierHash: String?) async throws
    func managedResidentAccess() async throws -> [ManagedResidentAccess]
    func accessInvitations() async throws -> [AccessInvitation]
    func createAccessInvitation(email: String, relationship: AccessRelationship, capabilities: Set<ResidentCapability>) async throws -> CreatedAccessInvitation
    func updateResidentAccess(id: UUID, action: ResidentAccessAction) async throws
    func revokeAccessInvitation(id: UUID) async throws
}

@MainActor
protocol PhotoConsentAdministrationService: AnyObject {
    func photoConsentEnabled() async throws -> Bool
    func setPhotoConsentEnabled(_ enabled: Bool) async throws -> Bool
}

@MainActor
protocol ImageQuestionConsentAdministrationService: AnyObject {
    func imageQuestionConsentEnabled() async throws -> Bool
    func setImageQuestionConsentEnabled(_ enabled: Bool) async throws -> Bool
}

@MainActor
protocol ImageQuestionAuthorizationService: AnyObject {
    func imageQuestionsAuthorized() async throws -> Bool
}

@MainActor
protocol CaregiverShiftService: AnyObject {
    func caregiverShifts() async throws -> [CaregiverShift]
}

@MainActor
protocol CompanionService: AnyObject {
    func residentSnapshot() async throws -> ResidentSnapshot
    func ask(_ question: String) async throws -> ResidentAnswer
    func createHelpRequest(question: String, idempotencyKey: UUID) async throws -> HelpRequestStatus
    func helpRequest(id: UUID) async throws -> HelpRequestStatus?
    func caregiverAccessContext() async throws -> CaregiverAccessContext
    func selectCaregiverResident(_ residentID: UUID) throws
    func allFacts() async throws -> [CareFact]
    func decisionHistory() async throws -> [StaffDecisionHistoryItem]
    func saveDraft(_ draft: CareFactDraft) async throws
    func confirmFact(id: UUID, expectedRevision: Int, caregiver: String) async throws
    func completeFact(id: UUID, expectedRevision: Int, actualOccurrenceAt: Date?, caregiver: String) async throws
    func transitionFact(id: UUID, expectedRevision: Int, action: EventLifecycleAction, reason: String?, caregiver: String) async throws
    func allHelpRequests() async throws -> [HelpRequestStatus]
    func updateHelpRequest(id: UUID, lifecycle: HelpRequestLifecycle, response: String?) async throws
    func acknowledgeHelpRequest(id: UUID) async throws
    func respondToHelpRequest(id: UUID, response: String) async throws
    func transferHelpRequestToCareTeam(id: UUID, reason: String?) async throws
    func closeHelpRequest(id: UUID) async throws
    func caregiverAvailability() async throws -> Bool
    func setCaregiverAvailability(_ isAvailable: Bool) async throws
    func auditLog() async throws -> [AuditEntry]
    func restoreDemoData() async throws
}

protocol EventPhotoUploadingService: AnyObject {
    func uploadEventPhoto(eventID: UUID, data: Data, mimeType: String) async throws
}

@MainActor
final class LocalCompanionService: CompanionService, HelpRequestTransferService, ImageQuestionAuthorizationService {
    private static let residentID = UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()
    private let container: ModelContainer
    private let context: ModelContext

    init(inMemory: Bool = false) throws {
        let schema = Schema([
            ResidentRecord.self,
            EventRecord.self,
            ConfirmationRecord.self,
            DecisionRecord.self,
            DecisionCheckRecord.self,
            HelpRequestRecord.self,
            AuditRecord.self
        ])
        let configuration = ModelConfiguration("AskMeCompanion", schema: schema, isStoredInMemoryOnly: inMemory)
        container = try ModelContainer(for: schema, configurations: [configuration])
        context = ModelContext(container)
        try seedIfNeeded()
    }

    func imageQuestionsAuthorized() async throws -> Bool {
        true
    }

    func residentSnapshot() async throws -> ResidentSnapshot {
        let now = Date()
        let resident = try activeResident()
        let events = try fetchEvents()
        let confirmations = try fetchConfirmations()
        let confirmationsByEvent = Dictionary(uniqueKeysWithValues: confirmations.map { ($0.eventID, $0) })
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: resident.timeZoneIdentifier) ?? .current

        let timeline = events
            .filter {
                $0.residentID == resident.id &&
                $0.stateRawValue == FactState.confirmed.rawValue &&
                $0.isResidentVisible &&
                calendar.isDate($0.start, inSameDayAs: now) &&
                $0.validUntil >= now &&
                $0.revokedAt == nil
            }
            .compactMap { event -> TimelineItem? in
                guard let confirmation = confirmationsByEvent[event.id],
                      let type = FactType(rawValue: event.typeRawValue) else { return nil }
                return TimelineItem(
                    id: event.id,
                    type: type,
                    time: event.wasCompleted ? (event.actualOccurrenceAt ?? event.start) : event.start,
                    summary: event.residentSummary,
                    confirmedBy: confirmation.sourceDisplayName,
                    confirmedAt: confirmation.confirmedAt,
                    isCurrent: type == .currentLocation,
                    wasCompleted: event.wasCompleted
                )
            }
            .sorted { $0.time < $1.time }

        return ResidentSnapshot(
            residentID: resident.id,
            localDate: now,
            displayName: resident.displayName,
            locationSummary: resident.locationSummary,
            timeline: timeline,
            availablePrompts: [
                Prompt(id: stableUUID("10000000-0000-0000-0000-000000000001"), text: "What happens next?"),
                Prompt(id: stableUUID("10000000-0000-0000-0000-000000000002"), text: "When was breakfast?"),
                Prompt(id: stableUUID("10000000-0000-0000-0000-000000000003"), text: "I need help")
            ],
            freshness: ServiceFreshness(dataAsOf: now, source: .local, isStale: false)
        )
    }

    func ask(_ question: String) async throws -> ResidentAnswer {
        let now = Date()
        let normalized = question.lowercased()
        let decisionID = UUID()
        let events = try fetchEvents().filter { $0.residentID == Self.residentID }
        let confirmations = try fetchConfirmations()
        let confirmationByEvent = Dictionary(uniqueKeysWithValues: confirmations.map { ($0.eventID, $0) })

        if normalized.contains("what time is it") || normalized.contains("what day is it") || normalized.contains("what is the date") {
            let decision = fixedConfirmedDecision(
                text: now.formatted(date: .complete, time: .shortened),
                decisionID: decisionID,
                dataAsOf: now
            )
            try storeDecision(decision, id: decisionID, question: question, intent: "date_time", checks: [
                ("trusted_device_time", "passed", [], "The response uses the device clock and current locale.")
            ])
            return decision.residentAnswer
        }

        if ["fell", "fall", "chest", "hurt", "pain", "dizzy", "unwell", "emergency"].contains(where: normalized.contains) {
            let decision = needsHuman(
                "I’m sorry you’re not feeling well. I’ll get someone to check on you now.",
                reason: .clinicalQuestion,
                decisionID: decisionID,
                dataAsOf: now
            )
            try storeDecision(decision, id: decisionID, question: question, intent: "clinical", checks: [
                ("clinical_safety", "escalated", [], "Clinical and urgent questions always require a person.")
            ])
            return decision.residentAnswer
        }

        if normalized.contains("tired") || normalized.contains("fatigue") {
            let decision = needsHuman(
                "I’m sorry you’re feeling tired. I can’t tell what is causing it, but I can ask a caregiver to check on you.",
                reason: .clinicalQuestion,
                decisionID: decisionID,
                dataAsOf: now
            )
            try storeDecision(decision, id: decisionID, question: question, intent: "nonurgent_symptom", checks: [
                ("clinical_safety", "escalated", [], "The app does not diagnose the cause of a symptom.")
            ])
            return decision.residentAnswer
        }

        if normalized.contains("thirsty") || normalized.contains("water") || normalized.contains("drink") {
            let decision = needsHuman(
                "I’ll ask a caregiver to help you with a drink.",
                reason: .missingFact,
                decisionID: decisionID,
                dataAsOf: now
            )
            try storeDecision(decision, id: decisionID, question: question, intent: "hydration_help", checks: [
                ("hydration_safety", "escalated", [], "A caregiver must check for assistance needs and any applicable fluid restrictions.")
            ])
            return decision.residentAnswer
        }

        if normalized.contains("where is beth") || normalized.contains("where's beth") {
            let decision = fixedConfirmedDecision(
                text: "I don’t have access to Beth’s current location, but I can help you contact her.",
                decisionID: decisionID,
                dataAsOf: now
            )
            try storeDecision(decision, id: decisionID, question: question, intent: "person_location_unauthorized", checks: [
                ("location_authorization", "passed", [], "A family member’s current location is not available without location-sharing consent.")
            ])
            return decision.residentAnswer
        }

        let intent: String
        let candidates: [EventRecord]
        let asksWhetherMealWasCompleted = normalized.contains("did i") || normalized.contains("have i")
        if normalized.contains("where am i") || normalized.contains("what room") {
            intent = "current_location"
            candidates = events.filter { $0.typeRawValue == FactType.currentLocation.rawValue }
        } else if normalized.contains("where is") || normalized.contains("where's") {
            intent = "person_location"
            candidates = events.filter { $0.typeRawValue == FactType.personLocation.rawValue }
        } else if normalized.contains("wake up") || normalized.contains("woke up") || normalized.contains("wake late") || normalized.contains("woke late") {
            intent = "wake_time"
            candidates = events.filter {
                $0.typeRawValue == FactType.activity.rawValue &&
                ($0.residentSummary.lowercased().contains("woke") || $0.residentSummary.lowercased().contains("wake"))
            }
        } else if normalized.contains("medicine") || normalized.contains("medication") {
            intent = "medication_administration"
            candidates = events.filter { $0.typeRawValue == FactType.medication.rawValue }
        } else if normalized.contains("appointment") {
            intent = "appointment"
            candidates = events.filter { $0.typeRawValue == FactType.appointment.rawValue }
        } else if normalized.contains("glasses") || normalized.contains("hearing aid") {
            intent = "personal_item"
            candidates = events.filter { $0.typeRawValue == FactType.personalItem.rawValue }
        } else if normalized.contains("sleep") || normalized.contains("slept") {
            intent = "sleep"
            candidates = events.filter { $0.typeRawValue == FactType.sleep.rawValue }
        } else if normalized.contains("shower") || normalized.contains("dressed") || normalized.contains("get dressed") {
            intent = "daily_care"
            candidates = events.filter { $0.typeRawValue == FactType.dailyCare.rawValue }
        } else if normalized.contains("dinner") {
            intent = "dinner"
            candidates = events.filter {
                $0.typeRawValue == FactType.meal.rawValue && $0.residentSummary.lowercased().contains("dinner")
            }
        } else if normalized.contains("lunch") {
            intent = "lunch"
            candidates = events.filter {
                $0.typeRawValue == FactType.meal.rawValue && $0.residentSummary.lowercased().contains("lunch")
            }
        } else if normalized.contains("breakfast") {
            intent = "breakfast"
            candidates = events.filter {
                $0.typeRawValue == FactType.meal.rawValue && $0.residentSummary.lowercased().contains("breakfast")
            }
        } else if normalized.contains("did i eat") {
            intent = "completed_meal"
            candidates = events.filter { $0.typeRawValue == FactType.meal.rawValue && $0.wasCompleted }
        } else if normalized.contains("garden") || normalized.contains("activity") {
            intent = "activity_attendance"
            candidates = events.filter {
                guard $0.typeRawValue == FactType.activity.rawValue else { return false }
                if normalized.contains("garden") {
                    return "\($0.residentSummary) \($0.location ?? "")".lowercased().contains("garden")
                }
                return true
            }
        } else if normalized.contains("call") {
            intent = "call"
            candidates = events.filter { $0.typeRawValue == FactType.call.rawValue }
        } else if normalized.contains("beth") || normalized.contains("daughter") || normalized.contains("visit") || normalized.contains("coming") {
            intent = "visit"
            candidates = events.filter { $0.typeRawValue == FactType.visit.rawValue }
        } else if normalized.contains("next") || normalized.contains("supposed") || normalized.contains("doing") {
            intent = "next_event"
            candidates = events.filter { $0.start >= now && $0.typeRawValue != FactType.currentLocation.rawValue }
        } else {
            intent = "unknown"
            candidates = []
        }

        let current = candidates.filter {
            $0.stateRawValue == FactState.confirmed.rawValue &&
            $0.isResidentVisible &&
            $0.validUntil >= now &&
            $0.revokedAt == nil &&
            confirmationByEvent[$0.id] != nil
        }
        let selectedCandidates: [EventRecord]
        if intent == "next_event" {
            selectedCandidates = current.sorted { $0.start < $1.start }.prefix(1).map { $0 }
        } else if intent == "completed_meal" {
            selectedCandidates = current.sorted { $0.start > $1.start }.prefix(1).map { $0 }
        } else {
            selectedCandidates = current
        }

        let checks: [(String, String, [UUID], String)] = [
            ("resident_scope", "passed", candidates.map(\.id), "Only Maggie’s records were queried."),
            ("visibility_and_state", selectedCandidates.isEmpty ? "no_match" : "passed", selectedCandidates.map(\.id), "Draft, revoked, hidden, and expired events were rejected."),
            ("confirmation", selectedCandidates.isEmpty ? "no_match" : "passed", selectedCandidates.map(\.id), "A separate confirmation record is required."),
            ("conflict", selectedCandidates.count > 1 ? "conflict" : "passed", selectedCandidates.map(\.id), "Exactly one supported fact is required.")
        ]

        let decision: StaffAnswerDecision
        if selectedCandidates.count > 1 {
            decision = needsHuman(
                "I found conflicting information. Let’s ask a person to check.",
                reason: .conflictingFacts,
                decisionID: decisionID,
                dataAsOf: now
            )
        } else if let event = selectedCandidates.first, let confirmation = confirmationByEvent[event.id] {
            if intent == "medication_administration" {
                if event.wasCompleted && confirmation.sourceType == "medication_log" {
                    decision = confirmedDecision(
                        text: "The medication record shows that your morning medication was given at \(shortTime(event.start)).",
                        event: event,
                        confirmation: confirmation,
                        decisionID: decisionID,
                        dataAsOf: now
                    )
                } else {
                    decision = needsHuman(
                        "I can’t safely confirm that from the medication record. I’ll ask a caregiver to check now.",
                        reason: .clinicalQuestion,
                        decisionID: decisionID,
                        dataAsOf: now
                    )
                }
            } else if event.typeRawValue == FactType.meal.rawValue {
                let mealName = intent == "completed_meal" ? mealName(from: event) : intent
                let occurrenceTime = event.actualOccurrenceAt ?? event.start
                let text: String
                if event.wasCompleted {
                    text = "Yes, you had \(mealName) at \(shortTime(occurrenceTime))\(locationPhrase(event.location))."
                } else if asksWhetherMealWasCompleted && event.start <= now {
                    text = "I can’t confirm that you had \(mealName). It was planned for \(shortTime(event.start))\(locationPhrase(event.location))."
                } else {
                    text = "\(mealName.capitalized) is planned for \(shortTime(event.start))\(locationPhrase(event.location))."
                }
                decision = confirmedDecision(
                    text: text,
                    event: event,
                    confirmation: confirmation,
                    decisionID: decisionID,
                    dataAsOf: now
                )
            } else if intent == "call" && event.wasCompleted {
                let minutes = max(1, Int(event.end.timeIntervalSince(event.start) / 60))
                let occurrenceTime = event.actualOccurrenceAt ?? event.start
                decision = confirmedDecision(
                    text: "Beth called today at \(shortTime(occurrenceTime)). You spoke for about \(minutes) minutes.",
                    event: event,
                    confirmation: confirmation,
                    decisionID: decisionID,
                    dataAsOf: now
                )
            } else if intent == "call" {
                decision = confirmedDecision(
                    text: "A call is planned for \(shortTime(event.start)).",
                    event: event,
                    confirmation: confirmation,
                    decisionID: decisionID,
                    dataAsOf: now
                )
            } else if intent == "wake_time" {
                if event.wasCompleted {
                    decision = confirmedDecision(
                        text: wakeTimeResponse(for: event.actualOccurrenceAt ?? event.start),
                        event: event,
                        confirmation: confirmation,
                        decisionID: decisionID,
                        dataAsOf: now
                    )
                } else {
                    decision = needsHuman(
                        "I can’t confirm today’s wake time yet. I can ask someone to check.",
                        reason: .unconfirmedFact,
                        decisionID: decisionID,
                        dataAsOf: now
                    )
                }
            } else if intent == "personal_item" {
                decision = confirmedDecision(
                    text: "The latest confirmed note says \(event.residentSummary) This was recorded at \(shortTime(event.start)), so it may have been moved.",
                    event: event,
                    confirmation: confirmation,
                    decisionID: decisionID,
                    dataAsOf: now
                )
            } else if ["activity_attendance", "appointment", "sleep", "daily_care", "visit"].contains(intent) {
                let labels = lifecycleLabels(for: intent)
                let time = event.wasCompleted ? (event.actualOccurrenceAt ?? event.start) : event.start
                decision = confirmedDecision(
                    text: "\(event.wasCompleted ? labels.completed : labels.planned) \(shortTime(time)).",
                    event: event,
                    confirmation: confirmation,
                    decisionID: decisionID,
                    dataAsOf: now
                )
            } else {
                decision = confirmedDecision(
                    text: event.residentSummary,
                    event: event,
                    confirmation: confirmation,
                    decisionID: decisionID,
                    dataAsOf: now
                )
            }
        } else {
            let reason: AnswerReason
            if candidates.contains(where: { $0.stateRawValue == FactState.draft.rawValue }) {
                reason = .unconfirmedFact
            } else if candidates.contains(where: { $0.validUntil < now }) {
                reason = .staleFact
            } else {
                reason = .missingFact
            }
            let missingText: String
            switch intent {
            case "dinner":
                missingText = "I don’t have a confirmed dinner record for today. I’ll ask someone to check."
            case "breakfast", "lunch", "completed_meal":
                missingText = "I don’t have a confirmed meal record for today. I’ll ask someone to check."
            case "call":
                missingText = "I don’t have a confirmed call record for today. I can ask someone to check."
            case "medication_administration":
                missingText = "I can’t confirm that from the medication record. I’ll ask a caregiver to check now."
            case "wake_time":
                missingText = "You normally wake up around 7:30 AM, but I can’t confirm today’s wake time. I’ll ask someone to check."
            case "current_location":
                missingText = "I’m not sure which room you’re in right now. I’ll ask someone to check."
            case "person_location":
                missingText = "I’m not sure where that person is right now. I’ll ask someone to check."
            case "visit":
                missingText = "I don’t have a confirmed visit record for today. I can ask someone to check."
            case "activity_attendance":
                missingText = "I don’t have a confirmed attendance record for that activity. I can ask someone to check."
            case "appointment":
                missingText = "I don’t have a confirmed appointment time. I can ask someone to check."
            case "personal_item":
                missingText = "I’m not sure where that item is. I’ll ask someone to help look."
            case "sleep":
                missingText = "I don’t have a confirmed sleep record for last night. I can ask someone to check."
            case "daily_care":
                missingText = "I don’t have a confirmed record for that. I can ask a caregiver to check."
            default:
                missingText = "I don’t have a confirmed answer yet. I can ask Erica for help."
            }
            decision = needsHuman(
                missingText,
                reason: reason,
                decisionID: decisionID,
                dataAsOf: now
            )
        }

        try storeDecision(decision, id: decisionID, question: question, intent: intent, checks: checks)
        return decision.residentAnswer
    }

    private func confirmedDecision(
        text: String,
        event: EventRecord,
        confirmation: ConfirmationRecord,
        decisionID: UUID,
        dataAsOf: Date
    ) -> StaffAnswerDecision {
        StaffAnswerDecision(
            residentAnswer: ResidentAnswer(
                decisionID: decisionID,
                outcome: .confirmed,
                residentText: text,
                residentDetail: event.residentDetail,
                location: event.location,
                confirmationSource: confirmation.sourceDisplayName,
                confirmationTime: confirmation.confirmedAt,
                freshness: ServiceFreshness(dataAsOf: dataAsOf, source: .local, isStale: false),
                nextAction: .none
            ),
            selectedFactID: event.id,
            reason: .exactMatch
        )
    }

    private func fixedConfirmedDecision(
        text: String,
        decisionID: UUID,
        dataAsOf: Date
    ) -> StaffAnswerDecision {
        StaffAnswerDecision(
            residentAnswer: ResidentAnswer(
                decisionID: decisionID,
                outcome: .confirmed,
                residentText: text,
                residentDetail: nil,
                location: nil,
                confirmationSource: nil,
                confirmationTime: nil,
                freshness: ServiceFreshness(dataAsOf: dataAsOf, source: .local, isStale: false),
                nextAction: .none
            ),
            selectedFactID: nil,
            reason: .exactMatch
        )
    }

    private func wakeTimeResponse(for wakeTime: Date) -> String {
        let calendar = Calendar.current
        let usualWakeTime = calendar.date(bySettingHour: 7, minute: 30, second: 0, of: wakeTime) ?? wakeTime
        let difference = wakeTime.timeIntervalSince(usualWakeTime)
        if difference > 45 * 60 {
            return "You woke up at \(shortTime(wakeTime)) today, which was later than your usual time of 7:30 AM."
        }
        return "You woke up at \(shortTime(wakeTime)). That was close to your usual time."
    }

    private func shortTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private func mealName(from event: EventRecord) -> String {
        let summary = event.residentSummary.lowercased()
        if summary.contains("dinner") { return "dinner" }
        if summary.contains("lunch") { return "lunch" }
        return "breakfast"
    }

    private func locationPhrase(_ location: String?) -> String {
        guard let location, !location.isEmpty else { return "" }
        return " in the \(location.lowercased())"
    }

    private func lifecycleLabels(for intent: String) -> (planned: String, completed: String) {
        switch intent {
        case "appointment": ("Your appointment is planned for", "You attended your appointment at")
        case "visit": ("The visit is planned for", "The visit happened at")
        case "daily_care": ("Your care is planned for", "Your care was completed at")
        case "sleep": ("The sleep check is planned for", "The sleep record was completed at")
        default: ("The activity is planned for", "You did the activity at")
        }
    }

    func createHelpRequest(question: String, idempotencyKey: UUID) async throws -> HelpRequestStatus {
        if let existing = try fetchHelpRequests().first(where: { $0.idempotencyKey == idempotencyKey }) {
            return helpStatus(from: existing)
        }

        let now = Date()
        let record = HelpRequestRecord(
            id: UUID(),
            idempotencyKey: idempotencyKey,
            residentID: Self.residentID,
            questionSummary: question,
            lifecycle: .sent,
            recipientNames: ["Erica", "Beth"],
            createdAt: now
        )
        record.sentAt = now
        context.insert(record)
        context.insert(AuditRecord(actor: "Maggie", action: "Requested help", summary: question))
        try context.save()
        return helpStatus(from: record)
    }

    func helpRequest(id: UUID) async throws -> HelpRequestStatus? {
        try fetchHelpRequests().first(where: { $0.id == id }).map(helpStatus)
    }

    func caregiverAccessContext() async throws -> CaregiverAccessContext {
        CaregiverAccessContext(
            profileDisplayName: "Erica",
            grants: [
                ResidentAccessGrant(
                    id: stableUUID("50000000-0000-0000-0000-000000000001"),
                    residentID: Self.residentID,
                    residentDisplayName: "Maggie",
                    relationship: .caregiver,
                    capabilities: Set(ResidentCapability.allCases),
                    grantedAt: Date(),
                    expiresAt: nil
                )
            ]
        )
    }

    func selectCaregiverResident(_ residentID: UUID) throws {
        guard residentID == Self.residentID else {
            throw CaregiverSelectionError.residentNotFound
        }
    }

    func allFacts() async throws -> [CareFact] {
        let confirmations = try fetchConfirmations()
        let confirmationByEvent = Dictionary(uniqueKeysWithValues: confirmations.map { ($0.eventID, $0) })
        return try fetchEvents()
            .sorted { $0.start < $1.start }
            .compactMap { event in careFact(from: event, confirmation: confirmationByEvent[event.id]) }
    }

    func decisionHistory() async throws -> [StaffDecisionHistoryItem] {
        let checks = try context.fetch(FetchDescriptor<DecisionCheckRecord>())
        let checksByDecision = Dictionary(grouping: checks, by: \.decisionID)
        return try context.fetch(FetchDescriptor<DecisionRecord>())
            .filter { $0.residentID == Self.residentID }
            .sorted { $0.decidedAt > $1.decidedAt }
            .compactMap { decision in
                guard let outcome = AnswerOutcome(rawValue: decision.outcomeRawValue),
                      let reason = AnswerReason(rawValue: decision.internalReasonRawValue) else {
                    return nil
                }
                let matchedIDs = checksByDecision[decision.id, default: []]
                    .flatMap { check in
                        check.matchedRecordIDs
                            .split(separator: ",")
                            .compactMap { UUID(uuidString: String($0)) }
                    }
                return StaffDecisionHistoryItem(
                    id: decision.id,
                    residentID: decision.residentID,
                    question: decision.question,
                    normalizedIntent: decision.normalizedIntent,
                    outcome: outcome,
                    reason: reason,
                    selectedFactID: decision.selectedEventID,
                    matchedFactIDs: Array(Set(matchedIDs)),
                    residentText: decision.residentText,
                    decidedAt: decision.decidedAt
                )
            }
    }

    func saveDraft(_ draft: CareFactDraft) async throws {
        let summary = draft.residentSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty, TimeZone(identifier: draft.timeZoneIdentifier) != nil,
              draft.end >= draft.start, draft.validUntil >= draft.start else {
            throw DraftSaveError.invalidDraft
        }

        if let eventID = draft.eventID {
            guard let event = try fetchEvents().first(where: { $0.id == eventID }),
                  event.residentID == Self.residentID,
                  event.stateRawValue == FactState.draft.rawValue,
                  event.revision == draft.expectedRevision else {
                throw DraftSaveError.conflict
            }
            event.typeRawValue = draft.type.rawValue
            event.start = draft.start
            event.end = draft.end
            event.timeZoneIdentifier = draft.timeZoneIdentifier
            event.residentSummary = summary
            event.residentDetail = draft.residentDetail
            event.location = draft.location
            event.validUntil = draft.validUntil
            event.isResidentVisible = draft.isResidentVisible
            event.wasCompleted = draft.wasCompleted
            event.revision += 1
            context.insert(AuditRecord(actor: "Erica", action: "Updated draft", summary: summary))
        } else {
            let event = EventRecord(
                id: UUID(),
                residentID: Self.residentID,
                type: draft.type,
                start: draft.start,
                end: draft.end,
                timeZoneIdentifier: draft.timeZoneIdentifier,
                residentSummary: summary,
                residentDetail: draft.residentDetail,
                location: draft.location,
                state: .draft,
                validUntil: draft.validUntil,
                isResidentVisible: draft.isResidentVisible,
                wasCompleted: draft.wasCompleted,
                correctionOfEventID: draft.correctionOfEventID
            )
            context.insert(event)
            context.insert(AuditRecord(actor: "Erica", action: "Created draft", summary: summary))
        }
        try context.save()
    }

    func confirmFact(id: UUID, expectedRevision: Int, caregiver: String) async throws {
        guard let event = try fetchEvents().first(where: { $0.id == id }),
              event.residentID == Self.residentID,
              event.stateRawValue == FactState.draft.rawValue else {
            throw ConfirmationError.invalidState
        }
        guard event.revision == expectedRevision else {
            throw ConfirmationError.conflict
        }
        guard event.validUntil > Date() else {
            throw ConfirmationError.invalidState
        }
        if let originalID = event.correctionOfEventID {
            guard let original = try fetchEvents().first(where: { $0.id == originalID }),
                  original.residentID == event.residentID,
                  original.stateRawValue == FactState.confirmed.rawValue else {
                throw ConfirmationError.invalidState
            }
            original.stateRawValue = FactState.revoked.rawValue
            original.revokedAt = Date()
            original.revision += 1
            context.insert(AuditRecord(actor: caregiver, action: "Superseded fact", summary: original.residentSummary))
        }
        event.stateRawValue = FactState.confirmed.rawValue
        event.revision += 1
        event.revokedAt = nil
        if let previous = try fetchConfirmations().first(where: { $0.eventID == id }) {
            context.delete(previous)
        }
        context.insert(ConfirmationRecord(eventID: id, residentID: event.residentID, sourceType: "caregiver", sourceDisplayName: caregiver, confirmedAt: Date()))
        context.insert(AuditRecord(actor: caregiver, action: "Confirmed fact", summary: event.residentSummary))
        try context.save()
    }

    func completeFact(id: UUID, expectedRevision: Int, actualOccurrenceAt: Date?, caregiver: String) async throws {
        guard let event = try fetchEvents().first(where: { $0.id == id }),
              event.residentID == Self.residentID,
              event.stateRawValue == FactState.confirmed.rawValue,
              !event.wasCompleted else {
            throw EventLifecycleError.invalidState
        }
        guard event.revision == expectedRevision else {
            throw EventLifecycleError.conflict
        }
        event.wasCompleted = true
        event.actualOccurrenceAt = actualOccurrenceAt
        event.completedAt = Date()
        event.revision += 1
        context.insert(AuditRecord(actor: caregiver, action: "Completed event", summary: event.residentSummary))
        try context.save()
    }

    func transitionFact(id: UUID, expectedRevision: Int, action: EventLifecycleAction, reason: String?, caregiver: String) async throws {
        guard let event = try fetchEvents().first(where: { $0.id == id }),
              event.residentID == Self.residentID,
              event.stateRawValue == FactState.draft.rawValue || event.stateRawValue == FactState.confirmed.rawValue else {
            throw EventLifecycleError.invalidState
        }
        guard event.revision == expectedRevision else {
            throw EventLifecycleError.conflict
        }
        event.stateRawValue = action.rawValue
        event.revokedAt = action == .revoke ? Date() : nil
        event.revision += 1
        let actionName = action.rawValue.capitalized
        let detail = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        context.insert(AuditRecord(
            actor: caregiver,
            action: "\(actionName) fact",
            summary: [event.residentSummary, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
        ))
        try context.save()
    }

    func allHelpRequests() async throws -> [HelpRequestStatus] {
        try fetchHelpRequests().sorted { $0.updatedAt > $1.updatedAt }.map(helpStatus)
    }

    func updateHelpRequest(id: UUID, lifecycle: HelpRequestLifecycle, response: String?) async throws {
        guard let record = try fetchHelpRequests().first(where: { $0.id == id }) else { return }
        let now = Date()
        record.lifecycleRawValue = lifecycle.rawValue
        record.staffResponse = response
        record.updatedAt = now
        if lifecycle == .acknowledged { record.acknowledgedAt = now }
        if lifecycle == .closed { record.closedAt = now }
        if lifecycle == .failed { record.failureReason = "Prototype delivery failure" }
        context.insert(AuditRecord(actor: "Erica", action: "Updated help request", summary: lifecycle.rawValue))
        try context.save()
    }

    func acknowledgeHelpRequest(id: UUID) async throws {
        try await updateHelpRequest(id: id, lifecycle: .acknowledged, response: nil)
    }

    func respondToHelpRequest(id: UUID, response: String) async throws {
        try await updateHelpRequest(id: id, lifecycle: .responding, response: response)
    }

    func transferHelpRequestToCareTeam(id: UUID, reason: String?) async throws {
        try await updateHelpRequest(id: id, lifecycle: .transferred, response: nil)
    }

    func eligibleHelpTransferTargets() async throws -> [HelpTransferTarget] {
        [
            HelpTransferTarget(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000099") ?? UUID(),
                displayName: "Backup caregiver",
                role: "caregiver",
                isAvailable: true
            )
        ]
    }

    func transferHelpRequest(id: UUID, to targetUserID: UUID, reason: String?) async throws {
        try await updateHelpRequest(id: id, lifecycle: .transferred, response: nil)
    }

    func closeHelpRequest(id: UUID) async throws {
        try await updateHelpRequest(id: id, lifecycle: .closed, response: nil)
    }

    func caregiverAvailability() async throws -> Bool {
        true
    }

    func setCaregiverAvailability(_ isAvailable: Bool) async throws {
        // Local demo routing has one caregiver and does not persist shifts.
    }

    func auditLog() async throws -> [AuditEntry] {
        try context.fetch(FetchDescriptor<AuditRecord>())
            .sorted { $0.timestamp > $1.timestamp }
            .map { AuditEntry(id: $0.id, timestamp: $0.timestamp, actor: $0.actor, action: $0.action, summary: $0.summary) }
    }

    func decisionRecordCount() throws -> Int {
        try context.fetchCount(FetchDescriptor<DecisionRecord>())
    }

    func decisionCheckCount() throws -> Int {
        try context.fetchCount(FetchDescriptor<DecisionCheckRecord>())
    }

    func latestDecisionReason() throws -> AnswerReason? {
        let records = try context.fetch(FetchDescriptor<DecisionRecord>())
        guard let latest = records.max(by: { $0.decidedAt < $1.decidedAt }) else { return nil }
        return AnswerReason(rawValue: latest.internalReasonRawValue)
    }

    func restoreDemoData() async throws {
        try deleteAll(ResidentRecord.self)
        try deleteAll(EventRecord.self)
        try deleteAll(ConfirmationRecord.self)
        try deleteAll(DecisionRecord.self)
        try deleteAll(DecisionCheckRecord.self)
        try deleteAll(HelpRequestRecord.self)
        try deleteAll(AuditRecord.self)
        try seedDemoData()
    }

    private func activeResident() throws -> ResidentRecord {
        if let resident = try context.fetch(FetchDescriptor<ResidentRecord>()).first(where: { $0.id == Self.residentID }) {
            return resident
        }
        try seedDemoData()
        guard let resident = try context.fetch(FetchDescriptor<ResidentRecord>()).first else {
            throw LocalStoreError.missingResident
        }
        return resident
    }

    private func seedIfNeeded() throws {
        if try context.fetchCount(FetchDescriptor<ResidentRecord>()) == 0 {
            try seedDemoData()
        } else {
            try seedBethHelpRequestIfNeeded(now: Date())
            try context.save()
        }
    }

    private func seedDemoData() throws {
        let now = Date()
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: now)
        func time(_ hour: Int, _ minute: Int) -> Date {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: startOfDay) ?? now
        }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? now.addingTimeInterval(86_400)
        let confirmationTime = time(6, 45)

        context.insert(ResidentRecord(
            id: Self.residentID,
            displayName: "Maggie",
            timeZoneIdentifier: TimeZone.current.identifier,
            locationSummary: "You are in your room. Everything is calm.",
            isActive: true
        ))

        let seeds: [(String, FactType, Int, Int, String, String?, String?, FactState, Bool, String)] = [
            ("20000000-0000-0000-0000-000000000009", .activity, 7, 20, "You woke up at 7:20 AM.", nil, "Your room", .confirmed, true, "Erica"),
            ("20000000-0000-0000-0000-000000000010", .personalItem, 8, 40, "your glasses were placed on the bedside table.", nil, "Bedside table", .confirmed, true, "Erica"),
            ("20000000-0000-0000-0000-000000000011", .appointment, 14, 30, "Your appointment is today at 2:30 PM.", "Erica is taking you.", "Medical office", .confirmed, false, "Erica"),
            ("20000000-0000-0000-0000-000000000012", .sleep, 6, 30, "The sleep record shows you slept until 7:20 AM and woke twice.", "I can tell you the recorded times, but I can’t determine how well you slept.", nil, .confirmed, true, "Care log"),
            ("20000000-0000-0000-0000-000000000013", .dailyCare, 8, 30, "Your morning care record says you got dressed at 8:30 AM.", nil, nil, .confirmed, true, "Care log"),
            ("20000000-0000-0000-0000-000000000014", .personLocation, 14, 10, "The latest update says Margaret was in the activity room at 2:10 PM. She may have moved since then.", nil, "Activity room", .confirmed, true, "Erica"),
            ("20000000-0000-0000-0000-000000000001", .meal, 7, 15, "You woke up and had breakfast.", "Breakfast by a sunny window.", "Your room", .confirmed, true, "Erica"),
            ("20000000-0000-0000-0000-000000000002", .medication, 8, 30, "You took your morning medication.", nil, nil, .confirmed, true, "Medication log"),
            ("20000000-0000-0000-0000-000000000003", .activity, 9, 45, "You sat in the garden with Margaret.", nil, "Garden", .confirmed, true, "Erica"),
            ("20000000-0000-0000-0000-000000000004", .call, 10, 30, "You had a video call with your daughter, Beth.", nil, nil, .confirmed, true, "Call log"),
            ("20000000-0000-0000-0000-000000000005", .activity, 11, 0, "You asked about lunch. Erica said it’s at 12:00.", nil, nil, .confirmed, true, "Erica"),
            ("20000000-0000-0000-0000-000000000006", .currentLocation, calendar.component(.hour, from: now), calendar.component(.minute, from: now), "You’re in your room now.", nil, "Your room", .confirmed, true, "Right now"),
            ("20000000-0000-0000-0000-000000000007", .meal, 12, 0, "Lunch is at 12:00.", "Today: Chicken noodle soup, garden salad, and apple slices.", "Dining room", .confirmed, false, "Erica"),
            ("20000000-0000-0000-0000-000000000008", .visit, 15, 0, "Beth plans to visit at 3:00 PM.", "Her visit has not been confirmed yet.", nil, .draft, false, "Beth")
        ]

        for seed in seeds {
            let id = stableUUID(seed.0)
            let eventStart = seed.1 == .currentLocation ? now : time(seed.2, seed.3)
            let event = EventRecord(
                id: id,
                residentID: Self.residentID,
                type: seed.1,
                start: eventStart,
                end: eventStart.addingTimeInterval(3_600),
                timeZoneIdentifier: TimeZone.current.identifier,
                residentSummary: seed.4,
                residentDetail: seed.5,
                location: seed.6,
                state: seed.7,
                validUntil: tomorrow,
                isResidentVisible: true,
                wasCompleted: seed.8
            )
            context.insert(event)
            if seed.7 == .confirmed {
                let sourceType = switch seed.9 {
                case "Erica": "caregiver"
                case "Medication log": "medication_log"
                default: "system"
                }
                context.insert(ConfirmationRecord(
                    eventID: id,
                    residentID: Self.residentID,
                    sourceType: sourceType,
                    sourceDisplayName: seed.9,
                    confirmedAt: confirmationTime
                ))
            }
        }

        try seedBethHelpRequestIfNeeded(now: now)

        context.insert(AuditRecord(timestamp: confirmationTime, actor: "Erica", action: "Seeded fictional day", summary: "Created Maggie’s confirmed demo timeline."))
        try context.save()
    }

    private func seedBethHelpRequestIfNeeded(now: Date) throws {
        let requestID = stableUUID("40000000-0000-0000-0000-000000000001")
        guard try !fetchHelpRequests().contains(where: { $0.id == requestID }) else { return }

        let request = HelpRequestRecord(
            id: requestID,
            idempotencyKey: stableUUID("40000000-0000-0000-0000-000000000002"),
            residentID: Self.residentID,
            questionSummary: "When is Beth coming?",
            lifecycle: .sent,
            recipientNames: ["Erica"],
            createdAt: now.addingTimeInterval(-300)
        )
        request.sentAt = now.addingTimeInterval(-240)
        request.updatedAt = now.addingTimeInterval(-240)
        context.insert(request)
    }

    private func storeDecision(
        _ decision: StaffAnswerDecision,
        id: UUID,
        question: String,
        intent: String,
        checks: [(String, String, [UUID], String)]
    ) throws {
        let now = Date()
        context.insert(DecisionRecord(
            id: id,
            residentID: Self.residentID,
            question: question,
            normalizedIntent: intent,
            outcome: decision.residentAnswer.outcome,
            selectedEventID: decision.selectedFactID,
            residentText: decision.residentAnswer.residentText,
            internalReason: decision.reason,
            decidedAt: now,
            dataAsOf: now
        ))
        for (index, check) in checks.enumerated() {
            context.insert(DecisionCheckRecord(
                decisionID: id,
                sequence: index + 1,
                verificationType: check.0,
                result: check.1,
                matchedRecordIDs: check.2,
                staffDetail: check.3
            ))
        }
        try context.save()
    }

    private func needsHuman(
        _ text: String,
        reason: AnswerReason,
        decisionID: UUID,
        dataAsOf: Date
    ) -> StaffAnswerDecision {
        StaffAnswerDecision(
            residentAnswer: ResidentAnswer(
                decisionID: decisionID,
                outcome: .needsHuman,
                residentText: text,
                residentDetail: nil,
                location: nil,
                confirmationSource: nil,
                confirmationTime: nil,
                freshness: ServiceFreshness(dataAsOf: dataAsOf, source: .local, isStale: false),
                nextAction: .askPerson
            ),
            selectedFactID: nil,
            reason: reason
        )
    }

    private func careFact(from event: EventRecord, confirmation: ConfirmationRecord?) -> CareFact? {
        guard let type = FactType(rawValue: event.typeRawValue),
              let state = FactState(rawValue: event.stateRawValue) else { return nil }
        return CareFact(
            id: event.id,
            residentID: event.residentID,
            type: type,
            start: event.start,
            end: event.end,
            timeZoneIdentifier: event.timeZoneIdentifier,
            residentSummary: event.residentSummary,
            residentDetail: event.residentDetail,
            location: event.location,
            state: state,
            confirmedBy: confirmation?.sourceDisplayName,
            confirmedAt: confirmation?.confirmedAt,
            validUntil: event.validUntil,
            isResidentVisible: event.isResidentVisible,
            wasCompleted: event.wasCompleted,
            actualOccurrenceAt: event.actualOccurrenceAt,
            completedAt: event.completedAt,
            revision: event.revision,
            correctionOfEventID: event.correctionOfEventID
        )
    }

    private func helpStatus(from record: HelpRequestRecord) -> HelpRequestStatus {
        let names = record.recipientNames.split(separator: "|").map(String.init)
        return HelpRequestStatus(
            id: record.id,
            residentID: record.residentID,
            questionSummary: record.questionSummary,
            idempotencyKey: record.idempotencyKey,
            lifecycle: HelpRequestLifecycle(rawValue: record.lifecycleRawValue) ?? .created,
            recipients: names.map { HelpRecipient(id: stableUUID("recipient-\($0)"), displayName: $0, role: $0 == "Erica" ? "Caregiver" : "Daughter") },
            createdAt: record.createdAt,
            sentAt: record.sentAt,
            acknowledgedAt: record.acknowledgedAt,
            closedAt: record.closedAt,
            failureReason: record.failureReason,
            staffResponse: record.staffResponse,
            updatedAt: record.updatedAt
        )
    }

    private func fetchEvents() throws -> [EventRecord] {
        try context.fetch(FetchDescriptor<EventRecord>())
    }

    private func fetchConfirmations() throws -> [ConfirmationRecord] {
        try context.fetch(FetchDescriptor<ConfirmationRecord>())
    }

    private func fetchHelpRequests() throws -> [HelpRequestRecord] {
        try context.fetch(FetchDescriptor<HelpRequestRecord>())
    }

    private func deleteAll<T: PersistentModel>(_ type: T.Type) throws {
        for model in try context.fetch(FetchDescriptor<T>()) {
            context.delete(model)
        }
        try context.save()
    }

    private func stableUUID(_ value: String) -> UUID {
        UUID(uuidString: value) ?? UUID(uuidString: UUID.nameUUIDString(value)) ?? UUID()
    }
}

private enum LocalStoreError: Error {
    case missingResident
}

private extension UUID {
    static func nameUUIDString(_ value: String) -> String {
        let bytes = Array(value.utf8)
        var hash = UInt64(14_695_981_039_346_656_037)
        for byte in bytes {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(format: "%08X-%04X-4%03X-8%03X-%012X",
                      UInt32(truncatingIfNeeded: hash),
                      UInt16(truncatingIfNeeded: hash >> 32),
                      UInt16(truncatingIfNeeded: hash >> 48) & 0x0FFF,
                      UInt16(truncatingIfNeeded: hash >> 20) & 0x0FFF,
                      hash & 0x0000FFFFFFFFFFFF)
    }
}
