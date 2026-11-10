import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    enum ResidentOperation: Equatable {
        case snapshot
        case question
        case helpRequest
    }

    enum ResidentFailureKind: Equatable {
        case offline
        case timedOut
        case authentication
        case server
        case invalidResponse
        case unavailable
    }

    struct ResidentFailure: Equatable {
        let kind: ResidentFailureKind
        let operation: ResidentOperation
    }

    enum ResidentSnapshotState: Equatable {
        case idle
        case loading
        case ready
        case empty
        case failed(ResidentFailure)
    }

    enum ResidentState: Equatable {
        case idle
        case capturing
        case resolving(String)
        case answer(ResidentAnswer)
        case today
        case waiting(HelpRequestStatus)
        case failure(ResidentFailure)
    }

    let service: any CompanionService
    var snapshot: ResidentSnapshot?
    var snapshotState: ResidentSnapshotState = .idle
    var residentState: ResidentState = .idle
    var question = ""
    var facts: [CareFact] = []
    var requests: [HelpRequestStatus] = []
    var auditEntries: [AuditEntry] = []
    var factDraft = CareFactDraft()

    private var helpIdempotencyKey: UUID?
    private var activeRequestID: UUID?
    private var isHelpRequestInFlight = false
    private var residentLoadTask: Task<Void, Never>?
    private var questionTask: Task<Void, Never>?
    private var helpRequestTask: Task<Void, Never>?
    private var helpStatusRefreshTask: Task<Void, Never>?
    private var helpPollingTask: Task<Void, Never>?

    var hasActiveHelpRequest: Bool {
        activeRequestID != nil
    }

    init(service: any CompanionService) {
        self.service = service
    }

    func loadResident(showFailure: Bool = true) {
        residentLoadTask?.cancel()
        if snapshot == nil {
            snapshotState = .loading
        }
        residentLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let loadedSnapshot = try await service.residentSnapshot()
                guard !Task.isCancelled else { return }
                snapshot = loadedSnapshot
                snapshotState = loadedSnapshot.timeline.isEmpty ? .empty : .ready
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let failure = Self.failure(for: error, operation: .snapshot)
                snapshotState = .failed(failure)
                guard showFailure, snapshot == nil else { return }
                residentState = .failure(failure)
            }
        }
    }

    func beginCapturing() {
        guard residentState == .idle else { return }
        residentState = .capturing
    }

    func updateTranscript(_ transcript: String) {
        question = transcript
        if residentState == .idle && !transcript.isEmpty {
            residentState = .capturing
        }
    }

    func submit(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        questionTask?.cancel()
        stopHelpPolling()
        question = trimmed
        if Self.isTodayOverviewQuestion(trimmed) {
            showToday()
            return
        }
        residentState = .resolving(trimmed)
        questionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let answer = try await service.ask(trimmed)
                guard !Task.isCancelled else { return }
                residentState = .answer(answer)
                if answer.nextAction == .askPerson,
                   Self.shouldAutomaticallyEscalate(trimmed) {
                    sendAutomaticHelpRequest(question: trimmed)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                residentState = .failure(Self.failure(for: error, operation: .question))
            }
        }
    }

    func showToday() {
        loadResident(showFailure: false)
        residentState = .today
    }

    func requestHelp() {
        if case .waiting = residentState { return }
        guard !isHelpRequestInFlight else { return }

        helpRequestTask?.cancel()
        stopHelpPolling()
        isHelpRequestInFlight = true
        let key = helpIdempotencyKey ?? UUID()
        helpIdempotencyKey = key
        let summary = question.isEmpty ? "Maggie requested help." : question

        helpRequestTask = Task { [weak self] in
            guard let self else { return }
            defer { isHelpRequestInFlight = false }
            do {
                let status = try await service.createHelpRequest(
                    question: summary,
                    idempotencyKey: key
                )
                guard !Task.isCancelled else { return }
                activeRequestID = status.id
                residentState = .waiting(status)
                startHelpPolling(requestID: status.id)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                residentState = .failure(Self.failure(for: error, operation: .helpRequest))
            }
        }
    }

    func refreshHelpStatus() {
        guard let activeRequestID else { return }
        helpStatusRefreshTask?.cancel()
        helpStatusRefreshTask = Task { [weak self] in
            guard let self else { return }
            await refreshHelpStatus(requestID: activeRequestID)
        }
    }

    func sceneDidBecomeActive() {
        loadResident(showFailure: snapshot == nil)
        if let activeRequestID {
            startHelpPolling(requestID: activeRequestID)
        }
    }

    func sceneDidEnterBackground() {
        residentLoadTask?.cancel()
        questionTask?.cancel()
        helpRequestTask?.cancel()
        helpStatusRefreshTask?.cancel()
        stopHelpPolling()

        if case .resolving = residentState {
            residentState = .idle
        }
    }

    func returnHome() {
        cancelResidentTasks()
        question = ""
        helpIdempotencyKey = nil
        activeRequestID = nil
        residentState = .idle
        loadResident()
    }

    func retry(_ failure: ResidentFailure) {
        switch failure.operation {
        case .snapshot:
            residentState = .idle
            loadResident()
        case .question:
            submit(question)
        case .helpRequest:
            requestHelp()
        }
    }

    static func failure(for error: any Error, operation: ResidentOperation) -> ResidentFailure {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
                 .cannotFindHost, .dnsLookupFailed, .internationalRoamingOff:
                return ResidentFailure(kind: .offline, operation: operation)
            case .timedOut:
                return ResidentFailure(kind: .timedOut, operation: operation)
            default:
                return ResidentFailure(kind: .unavailable, operation: operation)
            }
        }

        if let serviceError = error as? SupabaseServiceError {
            switch serviceError {
            case .deviceProvisioningRequired, .authenticationFailed:
                return ResidentFailure(kind: .authentication, operation: operation)
            case .invalidResponse:
                return ResidentFailure(kind: .invalidResponse, operation: operation)
            case .server:
                return ResidentFailure(kind: .server, operation: operation)
            case .caregiverOperationUnavailable:
                return ResidentFailure(kind: .unavailable, operation: operation)
            }
        }

        return ResidentFailure(kind: .unavailable, operation: operation)
    }

    func loadCaregiver() {
        Task {
            facts = (try? await service.allFacts()) ?? []
            requests = (try? await service.allHelpRequests()) ?? []
            auditEntries = (try? await service.auditLog()) ?? []
        }
    }

    func saveDraft() {
        guard !factDraft.residentSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let draft = factDraft
        Task {
            try? await service.saveDraft(draft)
            factDraft = CareFactDraft()
            loadCaregiver()
        }
    }

    func confirm(_ fact: CareFact) {
        Task {
            try? await service.confirmFact(id: fact.id, caregiver: "Erica")
            loadCaregiver()
        }
    }

    func revoke(_ fact: CareFact) {
        Task {
            try? await service.revokeFact(id: fact.id, caregiver: "Erica")
            loadCaregiver()
        }
    }

    func update(_ request: HelpRequestStatus, to lifecycle: HelpRequestLifecycle) {
        Task {
            try? await service.updateHelpRequest(
                id: request.id,
                lifecycle: lifecycle,
                response: lifecycle == .acknowledged ? "Erica is checking now." : nil
            )
            loadCaregiver()
        }
    }

    func restoreDemoData() {
        Task {
            try? await service.restoreDemoData()
            loadCaregiver()
        }
    }

    private func sendAutomaticHelpRequest(question: String) {
        guard !isHelpRequestInFlight, activeRequestID == nil else { return }

        isHelpRequestInFlight = true
        let key = helpIdempotencyKey ?? UUID()
        helpIdempotencyKey = key
        helpRequestTask = Task { [weak self] in
            guard let self else { return }
            defer { isHelpRequestInFlight = false }
            do {
                let status = try await service.createHelpRequest(
                    question: question,
                    idempotencyKey: key
                )
                guard !Task.isCancelled else { return }
                activeRequestID = status.id
            } catch {
                // The answer remains visible. The resident can retry escalation explicitly.
            }
        }
    }

    static func isTodayOverviewQuestion(_ question: String) -> Bool {
        let normalized = question
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.contains("today") else { return false }
        return [
            "what have i done", "what did i do", "done so far",
            "today so far", "show me today"
        ].contains { normalized.contains($0) }
    }

    private static func shouldAutomaticallyEscalate(_ question: String) -> Bool {
        let normalized = question.lowercased()
        return [
            "dinner", "supper", "wake", "woke", "call", "called",
            "medicine", "medication", "pill", "dose"
        ].contains { normalized.contains($0) }
    }

    private func startHelpPolling(requestID: UUID) {
        helpPollingTask?.cancel()
        helpPollingTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard !Task.isCancelled,
                      activeRequestID == requestID,
                      case .waiting = residentState else {
                    return
                }
                guard let status = try? await service.helpRequest(id: requestID) else {
                    continue
                }
                guard !Task.isCancelled, activeRequestID == requestID else { return }
                residentState = .waiting(status)
                if status.lifecycle == .closed || status.lifecycle == .failed {
                    return
                }
            }
        }
    }

    private func refreshHelpStatus(requestID: UUID) async {
        guard let status = try? await service.helpRequest(id: requestID),
              !Task.isCancelled,
              activeRequestID == requestID else {
            return
        }
        residentState = .waiting(status)
        if status.lifecycle == .closed || status.lifecycle == .failed {
            stopHelpPolling()
        }
    }

    private func stopHelpPolling() {
        helpPollingTask?.cancel()
        helpPollingTask = nil
    }

    private func cancelResidentTasks() {
        residentLoadTask?.cancel()
        questionTask?.cancel()
        helpRequestTask?.cancel()
        helpStatusRefreshTask?.cancel()
        stopHelpPolling()
        residentLoadTask = nil
        questionTask = nil
        helpRequestTask = nil
        helpStatusRefreshTask = nil
        isHelpRequestInFlight = false
    }
}
