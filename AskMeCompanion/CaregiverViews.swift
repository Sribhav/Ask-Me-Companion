import SwiftUI

struct CaregiverRootView: View {
    @Bindable var model: AppModel

    var body: some View {
        TabView {
            Tab("Facts", systemImage: "calendar.badge.checkmark") {
                NavigationStack { FactsView(model: model) }
            }
            Tab("Requests", systemImage: "person.2.badge.gearshape") {
                NavigationStack { RequestsView(model: model) }
            }
            Tab("Audit", systemImage: "list.bullet.clipboard") {
                NavigationStack { AuditView(model: model) }
            }
        }
        .tint(CompanionDesign.caregiverAccent)
        .task { model.loadCaregiver() }
    }
}

private struct FactsView: View {
    @Bindable var model: AppModel
    @State private var showingNewFact = false
    @State private var showingResetConfirmation = false

    var body: some View {
        List {
            Section {
                Label("Fictional prototype data only", systemImage: "exclamationmark.shield.fill")
                    .foregroundStyle(.orange)
            }
            ForEach(model.facts) { fact in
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
                    HStack {
                        if fact.state == .draft {
                            Button("Preview and confirm") { model.confirm(fact) }
                                .buttonStyle(.borderedProminent)
                        }
                        if fact.state != .revoked {
                            Button("Revoke", role: .destructive) { model.revoke(fact) }
                                .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .navigationTitle("Confirmed information")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New fact", systemImage: "plus") { showingNewFact = true }
            }
            ToolbarItem(placement: .topBarLeading) {
                Button("Reset demo") { showingResetConfirmation = true }
            }
        }
        .sheet(isPresented: $showingNewFact) {
            NewFactView(model: model)
        }
        .confirmationDialog("Restore the canonical fictional demo?", isPresented: $showingResetConfirmation) {
            Button("Restore demo", role: .destructive) { model.restoreDemoData() }
        }
    }
}

private struct NewFactView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Event") {
                    Picker("Type", selection: $model.factDraft.type) {
                        ForEach(FactType.allCases) { type in Text(type.title).tag(type) }
                    }
                    DatePicker("Starts", selection: $model.factDraft.start)
                    DatePicker("Ends", selection: $model.factDraft.end)
                    DatePicker("Valid until", selection: $model.factDraft.validUntil)
                    Toggle("Resident visible", isOn: $model.factDraft.isResidentVisible)
                    Toggle("Completed", isOn: $model.factDraft.wasCompleted)
                }
                Section("Resident-facing wording") {
                    TextField("What Maggie will see", text: $model.factDraft.residentSummary, axis: .vertical)
                    Text(model.factDraft.residentSummary.isEmpty ? "Enter wording before saving." : model.factDraft.residentSummary)
                        .foregroundStyle(model.factDraft.residentSummary.isEmpty ? .secondary : .primary)
                }
                Section {
                    Text("This saves an unconfirmed draft. Confirm it deliberately from the facts list.")
                        .font(.footnote)
                }
            }
            .navigationTitle("New draft")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save draft") {
                        model.saveDraft()
                        dismiss()
                    }
                    .disabled(model.factDraft.residentSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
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
        List(model.auditEntries) { entry in
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.action)
                    .font(.headline)
                Text(entry.summary)
                Text("\(entry.actor) · \(entry.timestamp, format: .dateTime.month().day().hour().minute())")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Recent activity")
        .refreshable { model.loadCaregiver() }
    }
}
