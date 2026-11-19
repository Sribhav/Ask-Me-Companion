import SwiftUI

@main
struct MyApp: App {
    @State private var model: AppModel?
    private let mode = AppMode.current
    private let startupError: String?

    init() {
        do {
            let configuration = try AppConfiguration.loadForCurrentProcess()
            let service = try AppDependencyFactory.makeService(configuration: configuration)
            _model = State(initialValue: AppModel(service: service))
            startupError = nil
        } catch {
            _model = State(initialValue: nil)
            startupError = error.localizedDescription
        }
    }

    var body: some Scene {
        WindowGroup {
            if let model {
                ContentView(model: model, mode: mode)
            } else {
                ConfigurationIssueView(message: startupError ?? "The app could not be configured.")
            }
        }
    }
}

private struct ConfigurationIssueView: View {
    let message: String

    var body: some View {
        ContentUnavailableView(
            "Configuration needed",
            systemImage: "gearshape.fill",
            description: Text(message)
        )
    }
}
