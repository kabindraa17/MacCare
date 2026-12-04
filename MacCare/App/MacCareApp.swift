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
        // One main window: the menu bar and notifications bring it back instead of adding more.
        WindowGroup("MacCare", id: AppState.mainWindowID) {
            RootView()
                .environment(appState)
                .frame(minWidth: 960, minHeight: 620)
                #if DEBUG
                .onAppear { UITestEnvironment.arrangeWindow() }
                #endif
        }
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .help) {
                Button("Welcome to MacCare") {
                    appState.showsWelcome = true
                    appState.openMainWindowAction?()
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { appState.selection = .settings }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }

        MenuBarExtra(isInserted: showsMenuBarExtra) {
            MenuBarContentView()
                .environment(appState)
        } label: {
            MenuBarLabel()
                .environment(appState)
        }
        .menuBarExtraStyle(.window)
    }

    /// Follows the setting, which also turns off when you drag the icon out of the menu bar.
    private var showsMenuBarExtra: Binding<Bool> {
        let settings = appState.settings
        return Binding(
            get: { settings.isLoaded && settings.preferences.showInMenuBar },
            set: { shown in settings.update { $0.showInMenuBar = shown } }
        )
    }
}
