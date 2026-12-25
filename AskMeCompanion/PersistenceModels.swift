import Foundation
import SwiftData

@Model
final class ResidentRecord {
    @Attribute(.unique) var id: UUID
    var displayName: String
    var timeZoneIdentifier: String
    var locationSummary: String
    var isActive: Bool

    init(id: UUID, displayName: String, timeZoneIdentifier: String, locationSummary: String, isActive: Bool) {
        self.id = id
        self.displayName = displayName
        self.timeZoneIdentifier = timeZoneIdentifier
        self.locationSummary = locationSummary
        self.isActive = isActive
    }
}

@Model
final class EventRecord {
    @Attribute(.unique) var id: UUID
    var residentID: UUID
    var typeRawValue: String
    var start: Date
    var end: Date
    var timeZoneIdentifier: String
    var residentSummary: String
    var residentDetail: String?
    var location: String?
    var stateRawValue: String
    var validUntil: Date
    var isResidentVisible: Bool
    var wasCompleted: Bool
    var actualOccurrenceAt: Date?
    var completedAt: Date?
    var revision: Int
    var revokedAt: Date?
    var correctionOfEventID: UUID?

    init(
        id: UUID,
        residentID: UUID,
        type: FactType,
        start: Date,
        end: Date,
        timeZoneIdentifier: String,
        residentSummary: String,
        residentDetail: String? = nil,
        location: String? = nil,
        state: FactState,
        validUntil: Date,
        isResidentVisible: Bool,
        wasCompleted: Bool,
        actualOccurrenceAt: Date? = nil,
        completedAt: Date? = nil,
        revision: Int = 1,
        revokedAt: Date? = nil,
        correctionOfEventID: UUID? = nil
    ) {
        self.id = id
        self.residentID = residentID
        typeRawValue = type.rawValue
        self.start = start
        self.end = end
        self.timeZoneIdentifier = timeZoneIdentifier
        self.residentSummary = residentSummary
        self.residentDetail = residentDetail
        self.location = location
        stateRawValue = state.rawValue
        self.validUntil = validUntil
        self.isResidentVisible = isResidentVisible
        self.wasCompleted = wasCompleted
        self.actualOccurrenceAt = actualOccurrenceAt
        self.completedAt = completedAt
        self.revision = revision
        self.revokedAt = revokedAt
        self.correctionOfEventID = correctionOfEventID
    }
}

@Model
final class ConfirmationRecord {
    @Attribute(.unique) var id: UUID
    var eventID: UUID
    var residentID: UUID
    var sourceType: String
    var sourceDisplayName: String
    var confirmedAt: Date
    var externalReference: String?

    init(id: UUID = UUID(), eventID: UUID, residentID: UUID, sourceType: String, sourceDisplayName: String, confirmedAt: Date, externalReference: String? = nil) {
        self.id = id
        self.eventID = eventID
        self.residentID = residentID
        self.sourceType = sourceType
        self.sourceDisplayName = sourceDisplayName
        self.confirmedAt = confirmedAt
        self.externalReference = externalReference
    }
}

@Model
final class DecisionRecord {
    @Attribute(.unique) var id: UUID
    var residentID: UUID
    var question: String
    var normalizedIntent: String
    var outcomeRawValue: String
    var selectedEventID: UUID?
    var residentText: String
    var internalReasonRawValue: String
    var decidedAt: Date
    var dataAsOf: Date

    init(id: UUID, residentID: UUID, question: String, normalizedIntent: String, outcome: AnswerOutcome, selectedEventID: UUID?, residentText: String, internalReason: AnswerReason, decidedAt: Date, dataAsOf: Date) {
        self.id = id
        self.residentID = residentID
        self.question = question
        self.normalizedIntent = normalizedIntent
        outcomeRawValue = outcome.rawValue
        self.selectedEventID = selectedEventID
        self.residentText = residentText
        internalReasonRawValue = internalReason.rawValue
        self.decidedAt = decidedAt
        self.dataAsOf = dataAsOf
    }
}

@Model
final class DecisionCheckRecord {
    @Attribute(.unique) var id: UUID
    var decisionID: UUID
    var sequence: Int
    var verificationType: String
    var result: String
    var matchedRecordIDs: String
    var staffDetail: String

    init(decisionID: UUID, sequence: Int, verificationType: String, result: String, matchedRecordIDs: [UUID], staffDetail: String) {
        id = UUID()
        self.decisionID = decisionID
        self.sequence = sequence
        self.verificationType = verificationType
        self.result = result
        self.matchedRecordIDs = matchedRecordIDs.map(\.uuidString).joined(separator: ",")
        self.staffDetail = staffDetail
    }
}

@Model
final class HelpRequestRecord {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var idempotencyKey: UUID
    var residentID: UUID
    var questionSummary: String
    var lifecycleRawValue: String
    var recipientNames: String
    var createdAt: Date
    var sentAt: Date?
    var acknowledgedAt: Date?
    var closedAt: Date?
    var failureReason: String?
    var staffResponse: String?
    var updatedAt: Date

    init(id: UUID, idempotencyKey: UUID, residentID: UUID, questionSummary: String, lifecycle: HelpRequestLifecycle, recipientNames: [String], createdAt: Date) {
        self.id = id
        self.idempotencyKey = idempotencyKey
        self.residentID = residentID
        self.questionSummary = questionSummary
        lifecycleRawValue = lifecycle.rawValue
        self.recipientNames = recipientNames.joined(separator: "|")
        self.createdAt = createdAt
        updatedAt = createdAt
    }
}

@Model
final class AuditRecord {
    @Attribute(.unique) var id: UUID
    var timestamp: Date
    var actor: String
    var action: String
    var summary: String

    init(id: UUID = UUID(), timestamp: Date = Date(), actor: String, action: String, summary: String) {
        self.id = id
        self.timestamp = timestamp
        self.actor = actor
        self.action = action
        self.summary = summary
    }
}
