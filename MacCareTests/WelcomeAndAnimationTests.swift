import AppKit
import Foundation
import SwiftUI
import Lottie
import Testing
@testable import MacCare

@Suite("Animations")
@MainActor
struct AnimationTests {
    @Test func everyAnimationIsInTheApp() throws {
        for item in MacCareAnimation.allCases {
            let animation = try #require(item.animation, "\(item.fileName).json is in the app bundle")
            #expect(animation.size == CGSize(width: 200, height: 200), "\(item) is drawn at 200 × 200")
            #expect(animation.duration > 0.5, "\(item) has frames to play")
        }
    }

    @Test func everyFeatureHasItsOwnAnimation() {
        for item in SidebarItem.allCases {
            #expect(MacCareAnimation(rawValue: item.rawValue) != nil, "\(item) has an animation named after it")
            #expect(item.animation.rawValue == item.rawValue)
        }
    }

    @Test func onlyTheSuccessCheckPlaysOnce() {
        #expect(MacCareAnimation.allCases.filter(\.playsOnce) == [.success])
    }

    /// macOS works out a window's minimum size by offering its content almost no width. A status
    /// view must not answer with a huge height, or the window's content is pushed off screen.
    @Test func statusViewStaysShortWhenNarrow() {
        let description = String(repeating: "MacCare finds files that are safe to remove. ", count: 6)
        let host = NSHostingController(rootView: AnimatedStatusView("Scan to Find Files", animation: .storageAnalyzer, description: description) {
            Button("Scan") {}
        })
        let narrowest = host.sizeThatFits(in: .zero)
        #expect(narrowest.height < 500, "Minimum height is \(narrowest.height)")
    }
}

@Suite("Welcome guide")
@MainActor
struct WelcomeTests {
    @Test func preferencesSavedBeforeTheGuideExistedHaventSeenIt() throws {
        let old = Data(#"{"appearance":"dark","showInMenuBar":false}"#.utf8)
        let preferences = try JSONDecoder().decode(UserPreferences.self, from: old)
        #expect(!preferences.hasSeenWelcome)
        #expect(preferences.appearance == .dark, "Other settings still load")

        var seen = UserPreferences()
        seen.hasSeenWelcome = true
        let roundTrip = try JSONDecoder().decode(UserPreferences.self, from: JSONEncoder().encode(seen))
        #expect(roundTrip.hasSeenWelcome)
    }

    @Test func finishingTheGuideRemembersIt() async throws {
        let tmp = try TemporaryDirectory()
        let app = await TestApp(home: tmp.url, locations: [])
        app.state.showsWelcome = true

        app.state.finishWelcome()
        #expect(!app.state.showsWelcome)
        #expect(app.state.settings.preferences.hasSeenWelcome)
        await app.state.settings.waitForSaves()

        // Opening it again from the Help menu and closing it changes nothing else.
        app.state.showsWelcome = true
        app.state.finishWelcome()
        #expect(!app.state.showsWelcome)
        #expect(app.state.settings.preferences.hasSeenWelcome)
    }

    @Test func restoringDefaultSettingsDoesntBringTheGuideBack() async {
        var seen = UserPreferences()
        seen.hasSeenWelcome = true
        seen.appearance = .dark
        let repository = InMemoryPreferencesRepository(seen)
        let settings = SettingsModel(repository: repository, errors: ErrorCenter())
        await settings.load()

        settings.resetToDefaults()
        await settings.waitForSaves()
        #expect(settings.preferences.appearance == .system)
        #expect(settings.preferences.hasSeenWelcome)
    }

    @Test func pagesGoInOrder() {
        #expect(WelcomePage.welcome.previous == nil)
        #expect(WelcomePage.welcome.next == .privacy)
        #expect(WelcomePage.ready.next == nil)
        #expect(WelcomePage.allCases.map(\.title).allSatisfy { !$0.isEmpty })
    }
}
