import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel
    let mode: AppMode

    var body: some View {
        switch mode {
        case .resident:
            ResidentRootView(model: model)
        case .caregiver:
            CaregiverRootView(model: model)
        }
    }
}

@MainActor
private enum PreviewFactory {
    static func model() -> AppModel {
        do {
            return AppModel(service: try LocalCompanionService(inMemory: true))
        } catch {
            fatalError("Unable to create preview database: \(error)")
        }
    }
}

#Preview("Resident") {
    ContentView(model: PreviewFactory.model(), mode: .resident)
}

#Preview("Caregiver") {
    ContentView(model: PreviewFactory.model(), mode: .caregiver)
}
