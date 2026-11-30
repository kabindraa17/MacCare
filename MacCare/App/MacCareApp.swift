import SwiftUI

@main
struct MacCareApp: App {
    @State private var appState = AppState(container: .live())

    var body: some Scene {
        WindowGroup("MacCare") {
            RootView()
                .environment(appState)
                .frame(minWidth: 960, minHeight: 620)
        }
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { appState.selection = .settings }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}
