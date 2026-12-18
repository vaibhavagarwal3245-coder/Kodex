import SwiftUI

@main
struct ATHARVCodeApp: App {
    @StateObject private var store = ProjectStore()
    @StateObject private var console = ConsoleModel()
    @StateObject private var execution = ExecutionService()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // A program that exits while we still write to its stdin must not kill the app.
        signal(SIGPIPE, SIG_IGN)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(console)
                .environmentObject(execution)
                .preferredColorScheme(.dark)
                .task {
                    if SelfTest.isRequested { await SelfTest.runAndExit() }
                }
        }
        .onChange(of: scenePhase) { phase in
            // Debounced autosave could be lost if iPadOS suspends the app right after typing.
            if phase != .active { store.flushAllPendingSaves() }
        }
    }
}
