import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct CaregiverRootView: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            switch model.caregiverAccessState {
            case .idle, .loading:
                ProgressView("Checking caregiver access…")
                    .controlSize(.large)
            case .ready:
                CaregiverDashboard(model: model)
            case .denied:
                ContentUnavailableView(
                    "Caregiver access required",
                    systemImage: "person.badge.shield.checkmark",
                    description: Text("This signed-in account does not have an active caregiver or family grant for a resident.")
                )
            case .failed:
                ContentUnavailableView {
                    Label("Couldn’t load access", systemImage: "exclamationmark.triangle.fill")
                } description: {
                    Text("Check the connection and try again.")
                } actions: {
                    Button("Try again") { model.loadCaregiver() }
                }
            }
        }
        .tint(CompanionDesign.caregiverAccent)
        .task {
            if model.caregiverAccessState == .idle {
                model.loadCaregiver()
            }
        }
    }

}

private struct CaregiverDashboard: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if model.activeCaregiverGrants.count > 1 {
                ResidentSelectionBar(
                    grants: model.activeCaregiverGrants,
                    selectedGrantID: model.selectedAccessGrant?.id,
                    onSelect: model.selectCaregiverResident
                )
            }

            CaregiverTabView(model: model)
        }
    }
}

private struct ResidentSelectionBar: View {
    let grants: [ResidentAccessGrant]
    let selectedGrantID: UUID?
    let onSelect: (ResidentAccessGrant) -> Void

    var body: some View {
        HStack {
            Label("Resident", systemImage: "person.crop.circle")
                .foregroundStyle(.secondary)
            Spacer()
            Menu {
                ForEach(grants) { grant in
                    Button {
                        onSelect(grant)
                    } label: {
                        if grant.id == selectedGrantID {
                            Label(grant.residentDisplayName, systemImage: "checkmark")
                        } else {
                            Text(grant.residentDisplayName)
                        }
                    }
                }
            } label: {
                Text(grants.first { $0.id == selectedGrantID }?.residentDisplayName ?? "Select resident")
                    .fontWeight(.semibold)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
        .accessibilityElement(children: .contain)
    }
}

private struct CaregiverTabView: View {
    @Bindable var model: AppModel

    var body: some View {
        let capabilities = model.selectedAccessGrant?.capabilities ?? []
        TabView {
            if capabilities.contains(.viewTimeline) {
                Tab("Timeline", systemImage: "calendar") {
                    NavigationStack { FamilyTimelineView(model: model) }
                }
            }
            if capabilities.contains(.prepareDrafts) || capabilities.contains(.confirmInformation) {
                Tab("Facts", systemImage: "calendar.badge.checkmark") {
                    NavigationStack { FactsView(model: model) }
                }
            }
            if capabilities.contains(.manageHelpRequests) {
                Tab("Requests", systemImage: "person.2.badge.gearshape") {
                    NavigationStack { RequestsView(model: model) }
                }
            }
            if capabilities.contains(.confirmInformation) {
                Tab("Decisions", systemImage: "checklist") {
                    NavigationStack { DecisionHistoryView(model: model) }
                }
            }
            if capabilities.contains(.confirmInformation) || capabilities.contains(.manageHelpRequests) {
                Tab("Audit", systemImage: "list.bullet.clipboard") {
                    NavigationStack { AuditView(model: model) }
                }
            }
            Tab("Access", systemImage: "person.text.rectangle") {
                NavigationStack { AccessSummaryView(model: model) }
            }
            if model.supportsDeviceAuthentication && capabilities.contains(.administerAccess) {
                Tab("Device", systemImage: "ipad.and.iphone") {
                    NavigationStack { DeviceManagementView(model: model) }
                }
            }
        }
    }
}

private struct FamilyTimelineView: View {
    let model: AppModel

    var body: some View {
        Group {
            if model.residentSafeFacts.isEmpty {
                ContentUnavailableView(
                    "No shared information",
                    systemImage: "calendar",
                    description: Text("Confirmed information shared with the resident will appear here.")
                )
            } else {
                List(model.residentSafeFacts) { fact in
                    FamilyTimelineRow(
                        type: fact.type,
                        summary: fact.residentSummary,
                        start: fact.start,
                        timeZone: fact.timeZone,
                        wasCompleted: fact.wasCompleted,
                        confirmedBy: fact.confirmedBy
                    )
                }
            }
        }
        .navigationTitle("Shared timeline")
    }
}

private struct FamilyTimelineRow: View {
    let type: FactType
    let summary: String
    let start: Date
    let timeZone: TimeZone
    let wasCompleted: Bool
    let confirmedBy: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(type.title, systemImage: type.symbolName)
                .font(.headline)
            Text(summary)
                .font(.title3)
            Text(start, format: .dateTime.weekday().month().day().hour().minute())
                .foregroundStyle(.secondary)
            if wasCompleted {
                Label("Completed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            if let confirmedBy {
                Text("Confirmed by \(confirmedBy)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .environment(\.timeZone, timeZone)
    }
}

private struct DecisionHistoryView: View {
    @Bindable var model: AppModel
    @State private var selection: DecisionHistorySelection = .unresolved

    var body: some View {
        List {
            Section {
                Picker("Decision history", selection: $selection) {
                    Text("Needs review").tag(DecisionHistorySelection.unresolved)
                    Text("All decisions").tag(DecisionHistorySelection.all)
                }
                .pickerStyle(.segmented)
            }

            if selection == .unresolved {
                if model.unresolvedDecisions.isEmpty {
                    ContentUnavailableView(
                        "No unresolved questions",
                        systemImage: "checkmark.circle",
                        description: Text("Questions needing a person will appear here.")
                    )
                } else {
                    ForEach(model.unresolvedDecisions) { decision in
                        DecisionHistoryLink(decision: decision)
                    }
                }
            } else {
                if model.decisionHistory.isEmpty {
                    ContentUnavailableView(
                        "No decision history",
                        systemImage: "clock.arrow.circlepath"
                    )
                } else {
                    ForEach(model.decisionHistory) { decision in
                        DecisionHistoryLink(decision: decision)
                    }
                }
            }
        }
        .navigationTitle("Resident questions")
        .refreshable { model.loadCaregiver() }
    }
}

private enum DecisionHistorySelection: Hashable {
    case unresolved
    case all
}

private struct DecisionHistoryLink: View {
    let decision: StaffDecisionHistoryItem

    var body: some View {
        NavigationLink {
            DecisionHistoryDetailView(decision: decision)
        } label: {
            DecisionHistoryRow(
                question: decision.question,
                outcome: decision.outcome,
                reason: decision.reason,
                decidedAt: decision.decidedAt
            )
        }
    }
}

private struct DecisionHistoryRow: View {
    let question: String
    let outcome: AnswerOutcome
    let reason: AnswerReason
    let decidedAt: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(question)
                .font(.headline)
            HStack {
                DecisionReasonLabel(reason: reason)
                Spacer()
                Text(decidedAt, format: .relative(presentation: .named))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Label(
                outcome == .confirmed ? "Answered from confirmed information" : "Needs a person",
                systemImage: outcome == .confirmed ? "checkmark.shield.fill" : "person.crop.circle.badge.questionmark"
            )
            .font(.footnote)
            .foregroundStyle(outcome == .confirmed ? .green : .orange)
        }
        .padding(.vertical, 4)
    }
}

private struct DecisionReasonLabel: View {
    let reason: AnswerReason

    var body: some View {
        switch reason {
        case .exactMatch: Text("Confirmed match")
        case .missingFact: Text("Missing information")
        case .unconfirmedFact: Text("Awaiting confirmation")
        case .conflictingFacts: Text("Conflicting information")
        case .staleFact: Text("Information expired")
        case .clinicalQuestion: Text("Clinical question")
        case .serviceUnavailable: Text("Service unavailable")
        }
    }
}

private struct DecisionHistoryDetailView: View {
    let decision: StaffDecisionHistoryItem

    var body: some View {
        List {
            Section("Resident question") {
                Text(decision.question)
                Text(decision.decidedAt, format: .dateTime.month().day().year().hour().minute())
                    .foregroundStyle(.secondary)
            }
            Section("Resident response") {
                Text(decision.residentText)
                LabeledContent("Outcome") {
                    Text(decision.outcome == .confirmed ? "Confirmed answer" : "Needs a person")
                }
            }
            Section("Staff-only decision details") {
                LabeledContent("Reason") {
                    DecisionReasonLabel(reason: decision.reason)
                }
                LabeledContent("Normalized intent", value: decision.normalizedIntent)
                LabeledContent("Matched records", value: decision.matchedFactIDs.count.formatted())
            }
        }
        .navigationTitle("Decision details")
    }
}

private struct AccessSummaryView: View {
    @Bindable var model: AppModel
    @State private var showingSignOutConfirmation = false

    var body: some View {
        List {
            if let context = model.caregiverAccessContext,
               let grant = model.selectedAccessGrant {
                Section("Signed in") {
                    LabeledContent("Account", value: context.profileDisplayName)
                    LabeledContent("Resident", value: grant.residentDisplayName)
                    LabeledContent("Relationship", value: grant.relationship.rawValue.replacingOccurrences(of: "_", with: " ").capitalized)
                }

                Section("Authorized capabilities") {
                    ForEach(ResidentCapability.allCases) { capability in
                        Label(
                            capability.title,
                            systemImage: grant.capabilities.contains(capability)
                                ? "checkmark.circle.fill"
                                : "minus.circle"
                        )
                        .foregroundStyle(grant.capabilities.contains(capability) ? .green : .secondary)
                    }
                }

                if model.supportsDeviceAuthentication {
                    Section {
                        Button("Sign out", role: .destructive) {
                            showingSignOutConfirmation = true
                        }
                    }
                }
            }
        }
        .navigationTitle("Access")
        .confirmationDialog(
            "Sign out of this account?",
            isPresented: $showingSignOutConfirmation,
            titleVisibility: .visible
        ) {
            Button("Sign out", role: .destructive) { model.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The saved session will be removed from this device.")
        }
    }
}

private struct DeviceManagementView: View {
    @Bindable var model: AppModel
    @State private var showingDisconnectConfirmation = false

    var body: some View {
        List {
            Section("Connection") {
                Label("This device is connected", systemImage: "checkmark.shield.fill")
                    .foregroundStyle(.green)
                Text("The authorization session is stored securely in Keychain and restored when the app opens.")
                    .foregroundStyle(.secondary)
            }

            Section("Remove access") {
                Button("Disconnect this device", role: .destructive) {
                    showingDisconnectConfirmation = true
                }
                Text("Disconnecting removes the saved session from this device. A caregiver or administrator must connect it again before resident information is available.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Resident device")
        .confirmationDialog(
            "Disconnect this resident device?",
            isPresented: $showingDisconnectConfirmation,
            titleVisibility: .visible
        ) {
            Button("Disconnect device", role: .destructive) {
                model.signOut()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The saved authorization session will be removed from this device.")
        }
    }
}

private struct FactsView: View {
    @Bindable var model: AppModel
    @State private var showingDraftEditor = false
    @State private var confirmationPreview: CareFact?
    @State private var lifecycleRequest: EventLifecycleRequest?
    @State private var completionTarget: CareFact?
    @State private var photoTarget: CareFact?

    var body: some View {
        List {
            ForEach(model.facts) { fact in
                FactRow(
                    fact: fact,
                    canEdit: model.canPrepareDrafts,
                    canConfirm: model.canConfirmInformation,
                    onEdit: {
                        model.prepareToEdit(fact)
                        showingDraftEditor = true
                    },
                    onConfirm: {
                        model.prepareToConfirm(fact)
                        confirmationPreview = fact
                    },
                    onCorrect: {
                        model.prepareCorrection(of: fact)
                        showingDraftEditor = true
                    },
                    onComplete: {
                        model.finishEventLifecycle()
                        completionTarget = fact
                    },
                    onAddPhoto: model.canUploadEventPhotos ? {
                        model.finishEventPhotoUpload()
                        photoTarget = fact
                    } : nil,
                    onLifecycle: { action in
                        model.finishEventLifecycle()
                        lifecycleRequest = EventLifecycleRequest(fact: fact, action: action)
                    }
                )
            }
        }
        .navigationTitle("Confirmed information")
        .toolbar {
            if model.canPrepareDrafts {
                ToolbarItem(placement: .primaryAction) {
                    Button("New draft", systemImage: "plus") {
                        model.prepareNewDraft()
                        showingDraftEditor = true
                    }
                }
            }
        }
        .sheet(isPresented: $showingDraftEditor, onDismiss: model.finishDraftEditing) {
            DraftEditorView(model: model)
        }
        .sheet(item: $confirmationPreview, onDismiss: model.finishConfirmation) { fact in
            ConfirmationPreviewView(model: model, fact: fact)
        }
        .sheet(item: $lifecycleRequest, onDismiss: model.finishEventLifecycle) { request in
            EventLifecycleView(model: model, request: request)
        }
        .sheet(item: $completionTarget, onDismiss: model.finishEventLifecycle) { fact in
            CompletionConfirmationView(model: model, fact: fact)
        }
        .sheet(item: $photoTarget, onDismiss: model.finishEventPhotoUpload) { fact in
            EventPhotoUploadView(model: model, fact: fact)
        }
    }
}

private struct FactRow: View {
    let fact: CareFact
    let canEdit: Bool
    let canConfirm: Bool
    let onEdit: () -> Void
    let onConfirm: () -> Void
    let onCorrect: () -> Void
    let onComplete: () -> Void
    let onAddPhoto: (() -> Void)?
    let onLifecycle: (EventLifecycleAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(fact.type.title)
                    .font(.headline)
                Spacer()
                Text(fact.state.rawValue.capitalized)
                    .foregroundStyle(fact.state == .confirmed ? .green : .secondary)
            }
            Text(fact.residentSummary)
                .font(.title3)
            Text(fact.start, format: .dateTime.weekday().hour().minute())
                .foregroundStyle(.secondary)
            if let person = fact.confirmedBy, let time = fact.confirmedAt {
                Text("Confirmed by \(person) \(time, format: .relative(presentation: .named))")
                    .font(.footnote)
            }
            ViewThatFits {
                HStack { actionButtons }
                VStack(alignment: .leading) { actionButtons }
            }
        }
        .padding(.vertical, 6)
        .environment(\.timeZone, fact.timeZone)
    }

    @ViewBuilder
    private var actionButtons: some View {
        if fact.state == .draft && canEdit {
            Button("Edit draft", action: onEdit)
                .buttonStyle(.bordered)
        }
        if fact.state == .draft && canConfirm {
            Button("Preview and confirm", action: onConfirm)
                .buttonStyle(.borderedProminent)
        }
        if fact.state == .confirmed && canEdit {
            Button("Create correction", action: onCorrect)
                .buttonStyle(.bordered)
        }
        if fact.state == .confirmed && !fact.wasCompleted && canConfirm {
            Button("Mark complete", action: onComplete)
                .buttonStyle(.borderedProminent)
        }
        if fact.state == .confirmed, let onAddPhoto {
            Button("Add photo", systemImage: "photo.badge.plus", action: onAddPhoto)
                .buttonStyle(.bordered)
        }
        if (fact.state == .draft || fact.state == .confirmed) && canConfirm {
            Menu("More") {
                Button("Cancel event") { onLifecycle(.cancel) }
                Button("Mark expired") { onLifecycle(.expire) }
                Button("Revoke", role: .destructive) { onLifecycle(.revoke) }
            }
        }
    }
}

private struct EventPhotoUploadView: View {
    @Bindable var model: AppModel
    let fact: CareFact
    @State private var selection: PhotosPickerItem?
    @State private var photoData: Data?
    @State private var mimeType = "image/jpeg"
    @State private var selectionFailed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Event") {
                    Text(fact.residentSummary)
                }
                Section("Photo consent") {
                    Text("Upload is allowed only when the resident has an active photo-consent record. The server verifies consent again before storing anything.")
                        .font(.footnote)
                }
                Section("Photo") {
                    PhotosPicker(selection: $selection, matching: .images) {
                        Label(photoData == nil ? "Choose photo" : "Choose another photo", systemImage: "photo")
                    }
                    if let photoData {
                        LabeledContent("Selected size", value: photoData.formattedByteCount)
                    }
                    if selectionFailed {
                        Label("This photo could not be read or is larger than 5 MB.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                EventPhotoUploadStatusSection(state: model.eventPhotoUploadState)
            }
            .navigationTitle("Add event photo")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(model.eventPhotoUploadState == .uploading)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Upload") {
                        guard let photoData else { return }
                        model.uploadEventPhoto(to: fact, data: photoData, mimeType: mimeType)
                    }
                    .disabled(photoData == nil || model.eventPhotoUploadState == .uploading)
                }
            }
        }
        .interactiveDismissDisabled(model.eventPhotoUploadState == .uploading)
        .onChange(of: selection) { _, item in
            Task { await load(item) }
        }
        .onChange(of: model.eventPhotoUploadState) { _, state in
            if state == .uploaded { dismiss() }
        }
    }

    private func load(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        let data = try? await item.loadTransferable(type: Data.self)
        guard let data, !data.isEmpty, data.count <= 5_242_880 else {
            photoData = nil
            selectionFailed = true
            return
        }
        photoData = data
        mimeType = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
        selectionFailed = false
    }
}

private struct EventPhotoUploadStatusSection: View {
    let state: AppModel.EventPhotoUploadState

    var body: some View {
        switch state {
        case .idle, .uploaded:
            EmptyView()
        case .uploading:
            Section { ProgressView("Uploading securely…") }
        case .consentRequired:
            Section {
                Label("Active resident photo consent is required before upload.", systemImage: "hand.raised.fill")
                    .foregroundStyle(.orange)
            }
        case .failed:
            Section {
                Label("The photo could not be uploaded. Check the connection and try again.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
    }
}

private extension Data {
    var formattedByteCount: String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }
}

private struct CompletionConfirmationView: View {
    @Bindable var model: AppModel
    let fact: CareFact
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Event") {
                    Text(fact.residentSummary)
                    LabeledContent("Scheduled") {
                        Text(fact.start, format: .dateTime.weekday().month().day().hour().minute())
                    }
                    LabeledContent("Current revision", value: fact.revision.formatted())
                }
                Section {
                    Text("Marking this complete adds it to Today So Far and allows past-tense questions to use this confirmed record.")
                        .foregroundStyle(.secondary)
                }
                if model.eventLifecycleState == .conflict {
                    Label("This event changed. Close this screen and review the latest version.", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                        .foregroundStyle(.orange)
                } else if model.eventLifecycleState == .failed {
                    Label("The completion could not be saved. Check the connection and try again.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .navigationTitle("Mark complete")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(model.eventLifecycleState == .updating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Mark complete") { model.complete(fact) }
                        .disabled(
                            model.eventLifecycleState == .updating
                                || model.eventLifecycleState == .conflict
                        )
                }
            }
        }
        .interactiveDismissDisabled(model.eventLifecycleState == .updating)
        .onChange(of: model.eventLifecycleState) { _, state in
            if state == .completed { dismiss() }
        }
    }
}

private struct EventLifecycleRequest: Identifiable {
    let fact: CareFact
    let action: EventLifecycleAction

    var id: String { "\(fact.id.uuidString)-\(action.rawValue)" }
}

private struct EventLifecycleView: View {
    @Bindable var model: AppModel
    let request: EventLifecycleRequest
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Information") {
                    Text(request.fact.residentSummary)
                    LabeledContent("Current revision", value: request.fact.revision.formatted())
                }
                Section("Reason") {
                    TextField("Optional note for the audit log", text: $reason, axis: .vertical)
                }
                if model.eventLifecycleState == .conflict {
                    Label("This information changed. Close this screen and review the latest version.", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                        .foregroundStyle(.orange)
                } else if model.eventLifecycleState == .failed {
                    Label("The change could not be saved. Check the connection and try again.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .navigationTitle(request.action.title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(model.eventLifecycleState == .updating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(request.action.buttonTitle, role: request.action == .revoke ? .destructive : nil) {
                        model.transition(request.fact, action: request.action, reason: reason)
                    }
                    .disabled(model.eventLifecycleState == .updating || model.eventLifecycleState == .conflict)
                }
            }
        }
        .interactiveDismissDisabled(model.eventLifecycleState == .updating)
        .onChange(of: model.eventLifecycleState) { _, state in
            if state == .completed { dismiss() }
        }
    }
}

private extension EventLifecycleAction {
    var title: String {
        switch self {
        case .cancel: "Cancel event"
        case .expire: "Mark information expired"
        case .revoke: "Revoke information"
        }
    }

    var buttonTitle: String {
        switch self {
        case .cancel: "Cancel event"
        case .expire: "Mark expired"
        case .revoke: "Revoke"
        }
    }
}

private struct ConfirmationPreviewView: View {
    @Bindable var model: AppModel
    let fact: CareFact
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ConfirmationResidentPreviewSection(fact: fact)
                ConfirmationScheduleSection(fact: fact)
                ConfirmationReviewIssuesSection(issues: model.confirmationReviewIssues)
                ConfirmationProvenanceSection(
                    caregiverName: model.caregiverAccessContext?.profileDisplayName,
                    revision: fact.revision
                )

                if model.confirmationState == .conflict {
                    Section {
                        Label(
                            "This draft changed after the preview opened. Close this preview and review the latest version.",
                            systemImage: "arrow.trianglehead.2.clockwise.rotate.90"
                        )
                        .foregroundStyle(.orange)
                    }
                } else if model.confirmationState == .failed {
                    Section {
                        Label(
                            "The information could not be confirmed. Check the connection and try again.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Confirm information")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(model.confirmationState == .publishing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        model.confirm(fact)
                    } label: {
                        if model.confirmationState == .publishing {
                            ProgressView()
                        } else {
                            Text(model.confirmationReviewIssues.isEmpty ? "Confirm" : "Confirm anyway")
                        }
                    }
                    .disabled(
                        model.confirmationState == .publishing
                            || model.confirmationState == .conflict
                            || model.confirmationHasBlockingIssue
                    )
                }
            }
        }
        .interactiveDismissDisabled(model.confirmationState == .publishing)
        .onChange(of: model.confirmationState) { _, state in
            if state == .published {
                dismiss()
            }
        }
    }
}

private struct ConfirmationReviewIssuesSection: View {
    let issues: [ConfirmationReviewIssue]

    var body: some View {
        if !issues.isEmpty {
            Section("Review required") {
                ForEach(issues) { issue in
                    ConfirmationReviewIssueRow(issue: issue)
                }
            }
        }
    }
}

private struct ConfirmationReviewIssueRow: View {
    let issue: ConfirmationReviewIssue

    var body: some View {
        switch issue.kind {
        case .expired:
            Label(
                "This information expired before it could be confirmed. Update the Valid until date before publishing.",
                systemImage: "clock.badge.exclamationmark"
            )
            .foregroundStyle(.red)
        case .pastIncomplete:
            Label(
                "This event is scheduled in the past but is not marked complete.",
                systemImage: "calendar.badge.exclamationmark"
            )
            .foregroundStyle(.orange)
        case .overlapping:
            Label(
                "Overlaps active information: \(issue.relatedSummary ?? "another event"). Review both records to avoid conflicting answers.",
                systemImage: "rectangle.stack.badge.exclamationmark"
            )
            .foregroundStyle(.orange)
        }
    }
}

private struct ConfirmationResidentPreviewSection: View {
    let fact: CareFact

    var body: some View {
        Section("Resident preview") {
            Text(fact.residentSummary)
                .font(.title3)
            if let detail = fact.residentDetail, !detail.isEmpty {
                Text(detail)
            }
            if let location = fact.location, !location.isEmpty {
                Label(location, systemImage: "location")
            }
            if fact.isResidentVisible {
                Label("Visible to the resident after confirmation", systemImage: "eye")
                    .foregroundStyle(.green)
            } else {
                Label("Hidden from the resident", systemImage: "eye.slash")
                    .foregroundStyle(.orange)
            }
        }
    }
}

private struct ConfirmationScheduleSection: View {
    let fact: CareFact

    var body: some View {
        Section("Schedule") {
            LabeledContent("Starts") {
                Text(fact.start, format: .dateTime.weekday().month().day().hour().minute())
            }
            LabeledContent("Ends") {
                Text(fact.end, format: .dateTime.weekday().month().day().hour().minute())
            }
            LabeledContent("Valid until") {
                Text(fact.validUntil, format: .dateTime.weekday().month().day().hour().minute())
            }
            LabeledContent("Time zone", value: fact.timeZoneIdentifier.replacingOccurrences(of: "_", with: " "))
            LabeledContent("Status", value: fact.wasCompleted ? "Completed" : "Upcoming")
        }
        .environment(\.timeZone, fact.timeZone)
    }
}

private struct ConfirmationProvenanceSection: View {
    let caregiverName: String?
    let revision: Int

    var body: some View {
        Section("Confirmation") {
            if let caregiverName {
                LabeledContent("Confirmed by", value: caregiverName)
            }
            LabeledContent("Draft revision", value: revision.formatted())
            Text("Confirming publishes this exact revision. If the draft changed after this preview opened, publishing will be stopped.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

private struct DraftEditorView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                DraftScheduleSection(model: model)
                DraftWordingSection(model: model)

                if model.draftSaveState == .conflict {
                    Section {
                        Label(
                            "This draft changed after you opened it. Close the editor, reload, and try again.",
                            systemImage: "arrow.trianglehead.2.clockwise.rotate.90"
                        )
                        .foregroundStyle(.orange)
                    }
                } else if model.draftSaveState == .failed {
                    Section {
                        Label(
                            "The draft could not be saved. Check the dates and connection, then try again.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(.orange)
                    }
                }

                Section {
                    Text("Saving keeps this information as a draft. It will not appear to the resident until it is deliberately confirmed.")
                        .font(.footnote)
                }
            }
            .navigationTitle(
                model.factDraft.correctionOfEventID != nil
                    ? "Correct information"
                    : (model.factDraft.eventID == nil ? "New draft" : "Edit draft")
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(model.draftSaveState == .saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        model.saveDraft()
                    } label: {
                        if model.draftSaveState == .saving {
                            ProgressView()
                        } else {
                            Text("Save draft")
                        }
                    }
                    .disabled(
                        model.draftSaveState == .saving
                            || model.factDraft.residentSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || model.factDraft.end < model.factDraft.start
                            || model.factDraft.validUntil < model.factDraft.start
                    )
                }
            }
        }
        .onChange(of: model.draftSaveState) { _, state in
            if state == .saved {
                dismiss()
            }
        }
    }
}

private struct DraftScheduleSection: View {
    @Bindable var model: AppModel

    var body: some View {
        Section("Event") {
            Picker("Type", selection: $model.factDraft.type) {
                ForEach(FactType.allCases) { type in
                    Text(type.title).tag(type)
                }
            }
            Picker(
                "Time zone",
                selection: Binding(
                    get: { model.factDraft.timeZoneIdentifier },
                    set: model.changeDraftTimeZone
                )
            ) {
                ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { identifier in
                    Text(identifier.replacingOccurrences(of: "_", with: " "))
                        .tag(identifier)
                }
            }
            DatePicker("Starts", selection: $model.factDraft.start)
            DatePicker("Ends", selection: $model.factDraft.end)
            DatePicker("Valid until", selection: $model.factDraft.validUntil)
            Toggle("Resident visible after confirmation", isOn: $model.factDraft.isResidentVisible)
            Toggle("Completed", isOn: $model.factDraft.wasCompleted)
        }
        .environment(\.timeZone, model.factDraft.timeZone)
    }
}

private struct DraftWordingSection: View {
    @Bindable var model: AppModel

    var body: some View {
        Section("Resident-facing wording") {
            TextField(
                "What the resident will see",
                text: $model.factDraft.residentSummary,
                axis: .vertical
            )
            Text(
                model.factDraft.residentSummary.isEmpty
                    ? "Enter wording before saving."
                    : model.factDraft.residentSummary
            )
            .foregroundStyle(model.factDraft.residentSummary.isEmpty ? .secondary : .primary)
        }
    }
}

private struct RequestsView: View {
    @Bindable var model: AppModel

    var body: some View {
        List {
            if model.requests.isEmpty {
                ContentUnavailableView("No help requests", systemImage: "checkmark.circle")
            }
            ForEach(model.requests) { request in
                VStack(alignment: .leading, spacing: 10) {
                    Text(request.questionSummary)
                        .font(.headline)
                    Text(request.lifecycle.rawValue.capitalized)
                        .foregroundStyle(.secondary)
                    Text(request.updatedAt, format: .relative(presentation: .named))
                        .font(.footnote)
                    HStack {
                        Button("Acknowledge") { model.update(request, to: .acknowledged) }
                            .buttonStyle(.borderedProminent)
                            .disabled(request.lifecycle == .acknowledged || request.lifecycle == .closed)
                        Button("Close") { model.update(request, to: .closed) }
                            .buttonStyle(.bordered)
                        Menu("More") {
                            Button("Mark delivery failed", role: .destructive) { model.update(request, to: .failed) }
                            Button("Transfer to care team") { model.update(request, to: .sent) }
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .navigationTitle("Help requests")
        .refreshable { model.loadCaregiver() }
    }
}

private struct AuditView: View {
    @Bindable var model: AppModel

    var body: some View {
        List {
            AuditFilterSection(model: model)

            if model.filteredAuditEntries.isEmpty {
                ContentUnavailableView(
                    "No matching activity",
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("Change or clear the filters to see more activity.")
                )
            } else {
                ForEach(model.filteredAuditEntries) { entry in
                    AuditEntryRow(
                        action: entry.action,
                        summary: entry.summary,
                        actor: entry.actor,
                        timestamp: entry.timestamp
                    )
                }
            }
        }
        .navigationTitle("Recent activity")
        .refreshable { model.loadCaregiver() }
    }
}

private struct AuditFilterSection: View {
    @Bindable var model: AppModel

    var body: some View {
        Section("Filters") {
            Picker("Actor", selection: $model.auditActorFilter) {
                Text("All actors").tag("")
                ForEach(model.availableAuditActors, id: \.self) { actor in
                    Text(actor).tag(actor)
                }
            }
            Picker("Action", selection: $model.auditActionFilter) {
                Text("All actions").tag("")
                ForEach(model.availableAuditActions, id: \.self) { action in
                    Text(action).tag(action)
                }
            }
            Picker("Date", selection: $model.auditDateRange) {
                Text("Any time").tag(AuditDateRange.all)
                Text("Today").tag(AuditDateRange.today)
                Text("Last 7 days").tag(AuditDateRange.sevenDays)
            }
        }
    }
}

private struct AuditEntryRow: View {
    let action: String
    let summary: String
    let actor: String
    let timestamp: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(action)
                .font(.headline)
            Text(summary)
            Text("\(actor) · \(timestamp, format: .dateTime.month().day().hour().minute())")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
