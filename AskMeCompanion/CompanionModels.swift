import Foundation

enum AppMode: String {
    case resident
    case caregiver

    static var current: AppMode {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-appMode"),
              arguments.indices.contains(index + 1),
              let mode = AppMode(rawValue: arguments[index + 1].lowercased()) else {
            return .resident
        }
        return mode
    }
}

enum FactType: String, Codable, CaseIterable, Identifiable {
    case meal
    case activity
    case visit
    case call
    case medication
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
        case .currentLocation: "location.fill"
        case .staffStatus: "person.crop.circle.badge.checkmark"
        }
    }
}

enum FactState: String, Codable {
    case draft
    case confirmed
    case revoked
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

struct CareFactDraft {
    var type: FactType = .meal
    var start = Date()
    var end = Date().addingTimeInterval(3_600)
    var residentSummary = ""
    var residentDetail: String?
    var location: String?
    var validUntil = Date().addingTimeInterval(86_400)
    var isResidentVisible = true
    var wasCompleted = false
}
