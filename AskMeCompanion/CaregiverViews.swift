import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct CaregiverRootView: View {
    @Bindable var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch model.caregiverAccessState {
            case .idle, .loading:
                ProgressView("Checking caregiver access…")
                    .controlSize(.large)
            case .ready:
                CaregiverDashboard(model: model)
            case .denied:
                InvitationAcceptanceView(model: model)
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
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, model.caregiverAccessState == .ready {
                model.loadCaregiver()
            } else if phase != .active {
                model.pauseCaregiverLiveUpdates()
            }
        }
    }

}

private struct InvitationAcceptanceView: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Caregiver access required", systemImage: "person.crop.circle.badge.xmark")
                        .font(.title2.bold())
                    Text("This signed-in account does not currently have caregiver access to a resident. Enter an invitation code, or switch accounts.")
                        .foregroundStyle(.secondary)
                    if let name = model.caregiverAccessContext?.profileDisplayName {
                        LabeledContent("Signed in as", value: name)
                    }
                }
                Section("Invitation") {
                    TextField("Invitation code", text: $model.invitationToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Accept invitation") { model.acceptInvitation() }
                        .disabled(
                            model.accessAdministrationState == .saving
                                || model.invitationToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                }
                if model.accessAdministrationState == .failed {
                    Section {
                        Label("The invitation is invalid, expired, or belongs to another account.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                Section {
                    Button("Sign out and switch account", role: .destructive) { model.signOut() }
                }
            }
            .navigationTitle("Access denied")
        }
    }
}

private struct CaregiverDashboard: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            CareTeamConsoleHeader(
                caregiverName: model.caregiverAccessContext?.profileDisplayName ?? "Caregiver",
                residentName: model.selectedAccessGrant?.residentDisplayName ?? "No resident selected",
                role: model.selectedAccessGrant?.relationship.rawValue.replacingOccurrences(of: "_", with: " ").capitalized ?? "Caregiver",
                liveStatus: model.caregiverLiveStatus,
                showsNotificationControls: model.arePushNotificationsEnabled,
                notificationState: model.notificationRegistrationState,
                isAvailable: Binding(
                    get: { model.isCaregiverAvailable },
                    set: model.setCaregiverAvailability
                ),
                onEnableNotifications: model.requestCaregiverNotifications
            )
            .fixedSize(horizontal: false, vertical: true)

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

private struct CareTeamConsoleHeader: View {
    let caregiverName: String
    let residentName: String
    let role: String
    let liveStatus: AppModel.CaregiverLiveStatus
    let showsNotificationControls: Bool
    let notificationState: AppModel.NotificationRegistrationState
    @Binding var isAvailable: Bool
    let onEnableNotifications: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Care Team Console", systemImage: "cross.case.fill")
                    .font(.headline)
                Spacer()
                CaregiverConnectionBadge(status: liveStatus)
            }
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(caregiverName)
                        .font(.subheadline.weight(.semibold))
                    Text("\(role) • Caring for \(residentName)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                }
                Spacer()
                if showsNotificationControls {
                    Button(action: onEnableNotifications) {
                        Label(notificationLabel, systemImage: notificationSymbol)
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .disabled(notificationState == .requesting || notificationState == .registered)
                    .accessibilityHint("Allows this device to receive caregiver help alerts")
                }
                Toggle("Available", isOn: $isAvailable)
                    .labelsHidden()
                    .accessibilityLabel("Available for new help requests")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal)
        .padding(.vertical, 12)
        .background(CompanionDesign.caregiverAccent)
    }

    private var notificationLabel: LocalizedStringResource {
        switch notificationState {
        case .idle: "Enable alerts"
        case .requesting: "Enabling"
        case .registered: "Alerts on"
        case .denied: "Alerts denied"
        case .failed: "Retry alerts"
        }
    }

    private var notificationSymbol: String {
        switch notificationState {
        case .registered: "bell.badge.fill"
        case .denied: "bell.slash.fill"
        default: "bell.fill"
        }
    }
}

private struct CaregiverConnectionBadge: View {
    let status: AppModel.CaregiverLiveStatus

    var body: some View {
        let label: LocalizedStringResource = switch status {
        case .connecting: "Connecting"
        case .live: "Live"
        case .paused: "Updates paused"
        }
        let symbol = status == .live ? "bolt.horizontal.circle.fill" : "exclamationmark.circle.fill"
        Label(label, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(.white.opacity(0.16), in: Capsule())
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
            if model.canAdministerAccess {
                Tab("Manage", systemImage: "person.badge.key.fill") {
                    NavigationStack { AccessManagementView(model: model) }
                }
            }
            if capabilities.contains(.viewTimeline) {
                Tab("Shifts", systemImage: "person.2.fill") {
                    NavigationStack {
                        ShiftScheduleView(shifts: model.upcomingShifts)
                    }
                }
            }
        }
    }
}

private struct ShiftScheduleView: View {
    let shifts: [CaregiverShift]

    var body: some View {
        Group {
            if let nextShift = shifts.first {
                let sectionTitle: LocalizedStringResource = nextShift.startsAt <= Date() ? "Current shift" : "Next shift"
                List {
                    Section(sectionTitle) {
                        NextShiftCard(
                            caregiverName: nextShift.caregiverDisplayName,
                            start: nextShift.startsAt,
                            end: nextShift.endsAt
                        )
                    }

                    if shifts.count > 1 {
                        Section("Later shifts") {
                            ForEach(shifts.dropFirst()) { shift in
                                ShiftRow(
                                    caregiverName: shift.caregiverDisplayName,
                                    start: shift.startsAt,
                                    end: shift.endsAt
                                )
                            }
                        }
                    }
                }
            } else {
                ContentUnavailableView(
                    "No upcoming shift",
                    systemImage: "person.2.fill",
                    description: Text("Scheduled caregiver coverage will appear here.")
                )
            }
        }
        .navigationTitle("Shift coverage")
    }
}

private struct NextShiftCard: View {
    let caregiverName: String
    let start: Date
    let end: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(caregiverName, systemImage: "person.crop.circle.badge.checkmark")
                .font(.title3.weight(.semibold))

            LabeledContent("Starts") {
                Text(start, format: .dateTime.weekday().month().day().hour().minute())
            }
            LabeledContent("Ends") {
                Text(end, format: .dateTime.weekday().month().day().hour().minute())
            }
        }
        .padding(.vertical, 6)
    }
}

private struct ShiftRow: View {
    let caregiverName: String
    let start: Date
    let end: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(caregiverName)
                .font(.headline)
            Text(start, format: .dateTime.weekday().month().day().hour().minute())
            Text("Until \(end, format: .dateTime.hour().minute())")
                .font(.subheadline)
                .foregroundStyle(.secondary)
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
    @State private var showingDeactivationConfirmation = false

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
                        Button("Sign out") {
                            showingSignOutConfirmation = true
                        }
                        Button("Deactivate account", role: .destructive) {
                            showingDeactivationConfirmation = true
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
        .confirmationDialog(
            "Deactivate this account?",
            isPresented: $showingDeactivationConfirmation,
            titleVisibility: .visible
        ) {
            Button("Deactivate account", role: .destructive) { model.deactivateAccount() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This immediately revokes this account’s resident access and connected resident devices. It cannot be undone in the app.")
        }
    }
}

private struct AccessManagementView: View {
    @Bindable var model: AppModel
    @State private var email = ""
    @State private var relationship: AccessRelationship = .family
    @State private var showingPhotoConsentConfirmation = false
    @State private var showingImageQuestionConsentConfirmation = false

    private var capabilities: Set<ResidentCapability> {
        switch relationship {
        case .residentDevice, .family:
            [.viewTimeline]
        case .caregiver:
            [.viewTimeline, .prepareDrafts, .confirmInformation, .manageHelpRequests]
        case .administrator:
            Set(ResidentCapability.allCases)
        }
    }

    var body: some View {
        List {
            if model.canAdministerPhotoConsent {
                Section("Resident photo permission") {
                    LabeledContent("Event photo uploads") {
                        Text(model.isPhotoConsentEnabled ? "Enabled" : "Not enabled")
                            .foregroundStyle(model.isPhotoConsentEnabled ? .green : .secondary)
                    }

                    Text(
                        model.isPhotoConsentEnabled
                            ? "Caregivers can upload event photos. Turn this off to revoke active photo authorizations."
                            : "Enable this only after the resident or authorized representative agrees to event photo uploads."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                    Button(model.isPhotoConsentEnabled ? "Disable photo uploads" : "Enable photo uploads") {
                        showingPhotoConsentConfirmation = true
                    }
                    .disabled(model.photoConsentState == .saving || model.photoConsentState == .loading)

                    if model.photoConsentState == .failed {
                        Text("The photo permission could not be updated. Please try again.")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }

            if model.canAdministerImageQuestionConsent {
                Section("Image-question permission") {
                    LabeledContent("AI image questions") {
                        Text(model.isImageQuestionConsentEnabled ? "Authorized" : "Not authorized")
                            .foregroundStyle(model.isImageQuestionConsentEnabled ? .green : .secondary)
                    }

                    Text("This permission is separate from event photos. Image capture remains unavailable until the image-identification feature and its safety review are complete.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Button(model.isImageQuestionConsentEnabled ? "Revoke image-question permission" : "Authorize image questions") {
                        showingImageQuestionConsentConfirmation = true
                    }
                    .disabled(model.imageQuestionConsentState == .saving || model.imageQuestionConsentState == .loading)

                    if model.imageQuestionConsentState == .failed {
                        Text("The image-question permission could not be updated. Please try again.")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }

            AccessInvitationCreationSection(
                email: $email,
                relationship: $relationship,
                isSaving: model.accessAdministrationState == .saving,
                onCreate: {
                    model.createAccessInvitation(
                        email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                        relationship: relationship,
                        capabilities: capabilities
                    )
                    email = ""
                }
            )

            if let created = model.createdAccessInvitation {
                Section("Share this invitation once") {
                    Text(created.token)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                    ShareLink(
                        item: "Ask Me Companion invitation for \(created.email): \(created.token)",
                        subject: Text("Ask Me Companion invitation")
                    )
                    Button("Hide invitation") { model.clearCreatedAccessInvitation() }
                }
            }

            Section("Current access") {
                if model.managedAccess.isEmpty {
                    Text("No access grants are available.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.managedAccess) { access in
                        ManagedAccessRow(
                            access: access,
                            onAction: { action in model.updateResidentAccess(access, action: action) }
                        )
                    }
                }
            }

            Section("Invitations") {
                if model.accessInvitations.isEmpty {
                    Text("No invitations have been created.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.accessInvitations) { invitation in
                        AccessInvitationRow(
                            invitation: invitation,
                            onRevoke: { model.revokeAccessInvitation(invitation) }
                        )
                    }
                }
            }
        }
        .navigationTitle("Manage access")
        .confirmationDialog(
            model.isPhotoConsentEnabled ? "Disable photo uploads?" : "Confirm photo permission?",
            isPresented: $showingPhotoConsentConfirmation,
            titleVisibility: .visible
        ) {
            if model.isPhotoConsentEnabled {
                Button("Disable photo uploads", role: .destructive) {
                    model.setPhotoConsentEnabled(false)
                }
            } else {
                Button("Enable photo uploads") {
                    model.setPhotoConsentEnabled(true)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                model.isPhotoConsentEnabled
                    ? "This stops new uploads and revokes active photo authorizations."
                    : "Confirm that the resident or their authorized representative agreed to event photo uploads."
            )
        }
        .confirmationDialog(
            model.isImageQuestionConsentEnabled ? "Revoke image-question permission?" : "Authorize AI image questions?",
            isPresented: $showingImageQuestionConsentConfirmation,
            titleVisibility: .visible
        ) {
            Button(model.isImageQuestionConsentEnabled ? "Revoke permission" : "Authorize image questions") {
                model.setImageQuestionConsentEnabled(!model.isImageQuestionConsentEnabled)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                model.isImageQuestionConsentEnabled
                    ? "This revokes permission for future image-question processing and any active authorizations for that purpose."
                    : "Confirm that the resident or authorized representative agreed to images being processed specifically to answer resident questions."
            )
        }
    }
}

private struct AccessInvitationCreationSection: View {
    @Binding var email: String
    @Binding var relationship: AccessRelationship
    let isSaving: Bool
    let onCreate: () -> Void

    var body: some View {
        Section("Invite someone") {
            TextField("Email", text: $email)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                .autocorrectionDisabled()
            Picker("Relationship", selection: $relationship) {
                Text("Family").tag(AccessRelationship.family)
                Text("Caregiver").tag(AccessRelationship.caregiver)
                Text("Administrator").tag(AccessRelationship.administrator)
                Text("Resident device").tag(AccessRelationship.residentDevice)
            }
            Button("Create invitation", action: onCreate)
                .disabled(isSaving || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

private struct ManagedAccessRow: View {
    let access: ManagedResidentAccess
    let onAction: (ResidentAccessAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(access.displayName).font(.headline)
            Text(access.relationship.rawValue.replacingOccurrences(of: "_", with: " ").capitalized)
                .foregroundStyle(.secondary)
            Menu("Manage") {
                if access.suspendedAt == nil && access.revokedAt == nil {
                    Button("Suspend") { onAction(.suspend) }
                } else if access.suspendedAt != nil && access.revokedAt == nil {
                    Button("Resume") { onAction(.resume) }
                }
                if access.revokedAt == nil {
                    Button("Revoke", role: .destructive) { onAction(.revoke) }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct AccessInvitationRow: View {
    let invitation: AccessInvitation
    let onRevoke: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(invitation.invitedEmail).font(.headline)
            Text(invitation.relationship.rawValue.replacingOccurrences(of: "_", with: " ").capitalized)
                .foregroundStyle(.secondary)
            Text(invitation.expiresAt, format: .dateTime.month().day().hour().minute())
                .font(.footnote)
                .foregroundStyle(.secondary)
            if invitation.acceptedAt == nil && invitation.revokedAt == nil && invitation.expiresAt > .now {
                Button("Revoke invitation", role: .destructive, action: onRevoke)
            }
        }
        .padding(.vertical, 4)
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
    @State private var usesActualOccurrenceTime = false
    @State private var actualOccurrenceAt: Date

    init(model: AppModel, fact: CareFact) {
        self.model = model
        self.fact = fact
        _actualOccurrenceAt = State(initialValue: min(fact.start, Date()))
    }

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
                    Text("Marking this complete changes its Today status from Planned to Completed and allows past-tense questions to use this confirmed record.")
                        .foregroundStyle(.secondary)
                }
                Section("When it happened") {
                    Toggle("Use a different actual time", isOn: $usesActualOccurrenceTime)
                    if usesActualOccurrenceTime {
                        DatePicker(
                            "Actual time",
                            selection: $actualOccurrenceAt,
                            in: ...Date(),
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        Text("Use the time the event actually happened, not the time it was documented.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("The scheduled time will be used as the occurrence time. The documentation time is stored separately.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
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
                    Button("Mark complete") {
                        model.complete(
                            fact,
                            actualOccurrenceAt: usesActualOccurrenceTime ? actualOccurrenceAt : nil
                        )
                    }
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
                NavigationLink {
                    HelpRequestDetailView(model: model, requestID: request.id)
                } label: {
                    HelpRequestRow(
                        question: request.questionSummary,
                        lifecycle: request.lifecycle,
                        updatedAt: request.updatedAt
                    )
                }
            }
        }
        .navigationTitle("Help requests")
        .refreshable { model.loadCaregiver() }
    }
}

private struct HelpRequestRow: View {
    let question: String
    let lifecycle: HelpRequestLifecycle
    let updatedAt: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(question)
                .font(.headline)
            HStack {
                Text(lifecycle.rawValue.capitalized)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(CompanionDesign.caregiverAccent)
                Spacer()
                Text(updatedAt, format: .relative(presentation: .named))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct HelpRequestDetailView: View {
    @Bindable var model: AppModel
    let requestID: UUID
    @State private var response = ""
    @State private var showingTransferConfirmation = false

    private var request: HelpRequestStatus? {
        model.requests.first { $0.id == requestID }
    }

    var body: some View {
        List {
            if let request {
                HelpRequestSummarySection(request: request)
                HelpRequestLifecycleSection(request: request)

                Section("Caregiver actions") {
                    if canAcknowledge(request.lifecycle) {
                        Button("Acknowledge request") { model.acknowledge(request) }
                            .buttonStyle(.borderedProminent)
                    }

                    if request.lifecycle == .acknowledged || request.lifecycle == .responding {
                        TextField("Write a resident-safe response", text: $response, axis: .vertical)
                        Button("Send response") { model.respond(to: request, with: response) }
                            .disabled(response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if request.lifecycle != .closed {
                        Button("Transfer request") { showingTransferConfirmation = true }
                        Button("Close request", role: .destructive) { model.close(request) }
                            .disabled(request.lifecycle == .created || request.lifecycle == .routing || request.lifecycle == .sent)
                    }
                }

                HelpRequestStaffSection(
                    request: request,
                    deliveryAttempts: model.notificationDeliveryAttempts[request.id] ?? []
                )
            } else {
                ContentUnavailableView("Request unavailable", systemImage: "questionmark.folder")
            }
        }
        .navigationTitle("Request details")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaPadding(.bottom, 56)
        .refreshable { model.loadCaregiver() }
        .confirmationDialog(
            "Choose where to transfer this request",
            isPresented: $showingTransferConfirmation,
            titleVisibility: .visible
        ) {
            if let request {
                ForEach(model.helpTransferTargets) { target in
                    Button(target.isAvailable ? target.displayName : "\(target.displayName) — unavailable") {
                        model.transfer(request, to: target)
                    }
                    .disabled(!target.isAvailable)
                }
                Button("Shared care-team queue") { model.transferToCareTeam(request) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Request could not be updated", isPresented: actionFailedBinding) {
            Button("OK") { model.resetHelpRequestActionState() }
        } message: {
            Text("Check the connection and try again.")
        }
    }

    private var actionFailedBinding: Binding<Bool> {
        Binding(
            get: { model.helpRequestActionState == .failed },
            set: { if !$0 { model.resetHelpRequestActionState() } }
        )
    }

    private func canAcknowledge(_ lifecycle: HelpRequestLifecycle) -> Bool {
        [.created, .routing, .sent, .transferred].contains(lifecycle)
    }
}

private struct HelpRequestSummarySection: View {
    let request: HelpRequestStatus

    var body: some View {
        Section("Resident request") {
            Text(request.questionSummary)
                .font(.title3.weight(.semibold))
            if let response = request.staffResponse {
                LabeledContent("Caregiver response", value: response)
            }
        }
    }
}

private struct HelpRequestLifecycleSection: View {
    let request: HelpRequestStatus

    var body: some View {
        Section("Status") {
            LabeledContent("Current", value: request.lifecycle.rawValue.capitalized)
            LabeledContent("Created") {
                Text(request.createdAt, format: .dateTime.month().day().hour().minute())
            }
            if let acknowledgedAt = request.acknowledgedAt {
                LabeledContent("Acknowledged") {
                    Text(acknowledgedAt, format: .dateTime.month().day().hour().minute())
                }
            }
            if let closedAt = request.closedAt {
                LabeledContent("Closed") {
                    Text(closedAt, format: .dateTime.month().day().hour().minute())
                }
            }
        }
    }
}

private struct HelpRequestStaffSection: View {
    let request: HelpRequestStatus
    let deliveryAttempts: [NotificationDeliveryAttempt]

    var body: some View {
        Section {
            if request.recipients.isEmpty {
                Text("No individual caregiver assignment")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(request.recipients) { recipient in
                    LabeledContent(recipient.displayName, value: recipient.role.capitalized)
                }
            }
            if let failureReason = request.failureReason {
                LabeledContent("Delivery issue", value: failureReason)
            }
            if deliveryAttempts.isEmpty {
                Text("No external delivery attempts")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(deliveryAttempts) { attempt in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(attempt.provider.uppercased())
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(attempt.status.displayDeliveryStatus)
                                .font(.subheadline)
                        }
                        Text("Attempt \(attempt.attemptNumber) · \(attempt.attemptedAt, format: .dateTime.month().day().hour().minute())")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let failureCode = attempt.failureCode {
                            Text("Provider code: \(failureCode)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        } header: {
            Label("Staff only", systemImage: "lock.fill")
        } footer: {
            Text("Provider acceptance and delivery attempts never count as caregiver acknowledgement.")
        }
    }
}

private extension String {
    var displayDeliveryStatus: String {
        switch self {
        case "providerAccepted": "Accepted by provider"
        case "retrying": "Retry scheduled"
        default: replacingOccurrences(of: "_", with: " ").capitalized
        }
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
