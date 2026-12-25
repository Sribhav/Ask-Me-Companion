import Foundation

enum AppMode: String {
    case resident
    case caregiver

    private static let savedModeKey = "AskMeCompanion.appMode"

    static var current: AppMode {
        resolve(arguments: ProcessInfo.processInfo.arguments, defaults: .standard)
    }

    static func resolve(arguments: [String], defaults: UserDefaults) -> AppMode {
        guard let index = arguments.firstIndex(of: "-appMode"),
              arguments.indices.contains(index + 1),
              let mode = AppMode(rawValue: arguments[index + 1].lowercased()) else {
            guard let savedMode = defaults.string(forKey: savedModeKey),
                  let mode = AppMode(rawValue: savedMode) else {
                return .resident
            }
            return mode
        }
        defaults.set(mode.rawValue, forKey: savedModeKey)
        return mode
    }
}

enum FactType: String, Codable, CaseIterable, Identifiable {
    case meal
    case activity
    case visit
    case call
    case medication
    case appointment
    case personalItem
    case sleep
    case dailyCare
    case personLocation
    case currentLocation
    case staffStatus

    var id: Self { self }

    var title: String {
        switch self {
        case .meal: "Meal"
        case .activity: "Activity"
        case .visit: "Visit"
        case .call: "Call"
        case .medication: "Medication"
        case .appointment: "Appointment"
        case .personalItem: "Personal item"
        case .sleep: "Sleep"
        case .dailyCare: "Daily care"
        case .personLocation: "Person location"
        case .currentLocation: "Current location"
        case .staffStatus: "Staff status"
        }
    }

    var symbolName: String {
        switch self {
        case .meal: "fork.knife"
        case .activity: "leaf.fill"
        case .visit: "person.2.fill"
        case .call: "video.fill"
        case .medication: "pills.fill"
        case .appointment: "calendar.badge.clock"
        case .personalItem: "eyeglasses"
        case .sleep: "bed.double.fill"
        case .dailyCare: "figure.dress.line.vertical.figure"
        case .personLocation: "person.crop.circle.badge.questionmark"
        case .currentLocation: "location.fill"
        case .staffStatus: "person.crop.circle.badge.checkmark"
        }
    }
}

enum FactState: String, Codable {
    case draft
    case confirmed
    case cancelled
    case expired
    case revoked
}

enum EventLifecycleAction: String, Codable, CaseIterable, Identifiable {
    case cancel = "cancelled"
    case expire = "expired"
    case revoke = "revoked"

    var id: Self { self }
}

struct CareFact: Identifiable, Codable, Equatable {
    let id: UUID
    var residentID: UUID
    var type: FactType
    var start: Date
    var end: Date
    var timeZoneIdentifier: String
    var residentSummary: String
    var residentDetail: String?
    var location: String?
    var state: FactState
    var confirmedBy: String?
    var confirmedAt: Date?
    var validUntil: Date
    var isResidentVisible: Bool
    var wasCompleted: Bool
    var actualOccurrenceAt: Date? = nil
    var completedAt: Date? = nil
    var revision: Int = 1
    var correctionOfEventID: UUID?

    var timeZone: TimeZone {
        TimeZone(identifier: timeZoneIdentifier) ?? .current
    }
}

struct ConfirmationReviewIssue: Identifiable, Equatable {
    enum Kind: Equatable {
        case expired
        case pastIncomplete
        case overlapping
    }

    let kind: Kind
    let relatedFactID: UUID?
    let relatedSummary: String?

    var id: String {
        "\(String(describing: kind))-\(relatedFactID?.uuidString ?? "none")"
    }

    var preventsConfirmation: Bool {
        kind == .expired
    }
}

struct Prompt: Identifiable, Codable, Equatable {
    let id: UUID
    let text: String
}

struct ResidentVisibleEvent: Identifiable, Codable, Equatable {
    let id: UUID
    let type: FactType
    let time: Date
    let summary: String
    let confirmedBy: String
    let confirmedAt: Date
    let isCurrent: Bool
    let wasCompleted: Bool
}

typealias TimelineItem = ResidentVisibleEvent

enum ServiceDataSource: String, Codable, Equatable {
    case local
    case remote
    case cached
}

struct ServiceFreshness: Codable, Equatable {
    let dataAsOf: Date
    let source: ServiceDataSource
    let isStale: Bool
}

struct ResidentSnapshot: Codable, Equatable {
    let residentID: UUID
    let localDate: Date
    let displayName: String
    let locationSummary: String
    let timeline: [TimelineItem]
    let availablePrompts: [Prompt]
    let freshness: ServiceFreshness

    var dataAsOf: Date { freshness.dataAsOf }
}

enum AnswerOutcome: String, Codable {
    case confirmed
    case needsHuman
}

enum AnswerReason: String, Codable {
    case exactMatch
    case missingFact
    case unconfirmedFact
    case conflictingFacts
    case staleFact
    case clinicalQuestion
    case serviceUnavailable
}

enum ResidentNextAction: String, Codable, Equatable {
    case none
    case askPerson
    case tryAgain
}

/// The complete answer contract that may be decoded and displayed by the resident app.
/// Internal rule results, matched record identifiers, and staff reasoning are deliberately absent.
struct ResidentAnswer: Codable, Equatable {
    let decisionID: UUID
    let outcome: AnswerOutcome
    let residentText: String
    let residentDetail: String?
    let location: String?
    let confirmationSource: String?
    let confirmationTime: Date?
    let freshness: ServiceFreshness
    let nextAction: ResidentNextAction
}

/// Staff-only decision information used by the local verifier and persisted audit records.
struct StaffAnswerDecision: Equatable {
    let residentAnswer: ResidentAnswer
    let selectedFactID: UUID?
    let reason: AnswerReason
}

enum HelpRequestLifecycle: String, Codable, CaseIterable {
    case created
    case routing
    case sent
    case acknowledged
    case responding
    case transferred
    case closed
    case failed
}

struct CaregiverShift: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let residentID: UUID
    let caregiverDisplayName: String
    let startsAt: Date
    let endsAt: Date
}

struct HelpRecipient: Identifiable, Codable, Equatable {
    let id: UUID
    let displayName: String
    let role: String
}

struct HelpRequestStatus: Identifiable, Codable, Equatable {
    let id: UUID
    let residentID: UUID
    let questionSummary: String
    let idempotencyKey: UUID
    var lifecycle: HelpRequestLifecycle
    var recipients: [HelpRecipient]
    let createdAt: Date
    var sentAt: Date?
    var acknowledgedAt: Date?
    var closedAt: Date?
    var failureReason: String?
    var staffResponse: String?
    var updatedAt: Date
}

struct NotificationDeliveryAttempt: Identifiable, Codable, Equatable {
    let id: UUID
    let provider: String
    let status: String
    let attemptNumber: Int
    let attemptedAt: Date
    let deliveredAt: Date?
    let failedAt: Date?
    let failureCode: String?
}

struct HelpTransferTarget: Identifiable, Codable, Equatable {
    let id: UUID
    let displayName: String
    let role: String
    let isAvailable: Bool
}

struct HelpRequestReceipt: Codable, Equatable {
    let requestID: UUID
    let lifecycle: HelpRequestLifecycle
    let createdAt: Date
    let updatedAt: Date
}

struct AuditEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let timestamp: Date
    let actor: String
    let action: String
    let summary: String
}

enum AuditDateRange: String, CaseIterable, Identifiable, Equatable {
    case all
    case today
    case sevenDays

    var id: Self { self }
}

struct StaffDecisionHistoryItem: Identifiable, Codable, Equatable {
    let id: UUID
    let residentID: UUID
    let question: String
    let normalizedIntent: String
    let outcome: AnswerOutcome
    let reason: AnswerReason
    let selectedFactID: UUID?
    let matchedFactIDs: [UUID]
    let residentText: String
    let decidedAt: Date

    var needsResolution: Bool { outcome == .needsHuman }
}

enum AccessRelationship: String, Codable, Equatable {
    case residentDevice = "resident_device"
    case caregiver
    case family
    case administrator = "admin"
}

enum ResidentCapability: String, Codable, CaseIterable, Hashable, Identifiable {
    case viewTimeline = "view_timeline"
    case prepareDrafts = "prepare_drafts"
    case confirmInformation = "confirm_information"
    case manageHelpRequests = "manage_help_requests"
    case administerAccess = "administer_access"

    var id: Self { self }

    var title: String {
        switch self {
        case .viewTimeline: "View timeline"
        case .prepareDrafts: "Prepare drafts"
        case .confirmInformation: "Confirm information"
        case .manageHelpRequests: "Manage help requests"
        case .administerAccess: "Administer access"
        }
    }
}

struct ResidentAccessGrant: Identifiable, Codable, Equatable {
    let id: UUID
    let residentID: UUID
    let residentDisplayName: String
    let relationship: AccessRelationship
    let capabilities: Set<ResidentCapability>
    let grantedAt: Date
    let expiresAt: Date?

    func isActive(at date: Date = Date()) -> Bool {
        expiresAt.map { $0 > date } ?? true
    }
}

struct CaregiverAccessContext: Codable, Equatable {
    let profileDisplayName: String
    let grants: [ResidentAccessGrant]
}

enum AccountRegistrationOutcome: Equatable {
    case authenticated
    case emailConfirmationRequired
}

enum ResidentAccessAction: String, CaseIterable, Identifiable {
    case suspend
    case resume
    case revoke

    var id: Self { self }
}

struct ManagedResidentAccess: Identifiable, Equatable {
    let id: UUID
    let userID: UUID
    let displayName: String
    let relationship: AccessRelationship
    let capabilities: Set<ResidentCapability>
    let acceptedAt: Date?
    let expiresAt: Date?
    let suspendedAt: Date?
    let revokedAt: Date?
}

struct AccessInvitation: Identifiable, Equatable {
    let id: UUID
    let invitedEmail: String
    let relationship: AccessRelationship
    let capabilities: Set<ResidentCapability>
    let createdAt: Date
    let expiresAt: Date
    let acceptedAt: Date?
    let revokedAt: Date?
}

struct CreatedAccessInvitation: Equatable {
    let token: String
    let email: String
    let relationship: AccessRelationship
    let expiresAt: Date
}

enum CaregiverSelectionError: Error, Equatable {
    case residentNotFound
}

enum DraftSaveError: Error, Equatable {
    case invalidDraft
    case conflict
}

enum ConfirmationError: Error, Equatable {
    case invalidState
    case conflict
}

enum EventLifecycleError: Error, Equatable {
    case invalidState
    case conflict
}

enum EventPhotoUploadError: Error, Equatable {
    case consentRequired
    case invalidPhoto
    case unauthorized
    case unavailable
}

struct ImageClassificationCandidate: Equatable, Sendable {
    let identifier: String
    let confidence: Float
}

enum ImageQuestionPolicyResult: Equatable, Sendable {
    case identified(String)
    case needsHuman(String)
}

enum ImageQuestionPolicy {
    static let minimumConfidence: Float = 0.85

    static func evaluate(_ candidates: [ImageClassificationCandidate]) -> ImageQuestionPolicyResult {
        guard let best = candidates.max(by: { $0.confidence < $1.confidence }),
              best.confidence >= minimumConfidence else {
            return .needsHuman("I’m not sure what this is. I can ask a caregiver to look with you.")
        }

        let identifier = best.identifier.lowercased()
        let sensitiveTerms = [
            "person", "people", "human", "face", "child", "man", "woman",
            "medicine", "medication", "pill", "tablet", "syringe", "wound", "injury"
        ]
        guard !sensitiveTerms.contains(where: identifier.contains) else {
            return .needsHuman("I can’t safely identify a person, medicine, or health concern from a picture. I can ask a caregiver to help.")
        }

        let label = best.identifier
            .split(separator: ",", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? best.identifier
        return .identified(label)
    }
}

struct CareFactDraft: Equatable {
    var eventID: UUID?
    var expectedRevision: Int?
    var correctionOfEventID: UUID?
    var type: FactType = .meal
    var start = Date()
    var end = Date().addingTimeInterval(3_600)
    var timeZoneIdentifier = TimeZone.current.identifier
    var residentSummary = ""
    var residentDetail: String?
    var location: String?
    var validUntil = Date().addingTimeInterval(86_400)
    var isResidentVisible = true
    var wasCompleted = false

    var timeZone: TimeZone {
        TimeZone(identifier: timeZoneIdentifier) ?? .current
    }
}
