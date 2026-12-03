import SwiftUI

@main
struct MacCareApp: App {
    @State private var appState = AppState(container: Self.makeContainer())

    private static func makeContainer() -> DependencyContainer {
        #if DEBUG
        if UITestEnvironment.isActive {
            // Never fall back to the live container here: UI tests move items to the Trash, and
            // must only ever touch the fixture.
            do {
                return .uiTesting(fixture: try UITestFixture.make())
            } catch {
                fatalError("Couldn't create the UI test fixture: \(error)")
            }
        }
        #endif
        return .live()
    }

    var body: some Scene {
        WindowGroup("MacCare") {
            RootView()
                .environment(appState)
                .frame(minWidth: 960, minHeight: 620)
                #if DEBUG
                .onAppear { UITestEnvironment.arrangeWindow() }
                #endif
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
