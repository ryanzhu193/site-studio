import SwiftUI
import UIKit

@main
struct SiteStudioApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var studio: Studio
    @StateObject private var localModel = LocalModelStore()
    @StateObject private var inbox = Inbox()

    init() {
        let settings = AppSettings()
        _settings = StateObject(wrappedValue: settings)
        _studio = StateObject(wrappedValue: Studio(settings: settings))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(studio)
                .environmentObject(localModel)
                .environmentObject(inbox)
                .tint(Theme.ink)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var localModel: LocalModelStore
    @EnvironmentObject var inbox: Inbox
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            HomeView(openSettings: { tab = 2 })
                .tabItem { Label("Make a change", systemImage: "pencil.and.outline") }
                .tag(0)
            WebsiteView()
                .tabItem { Label("Website", systemImage: "globe") }
                .badge(studio.pending.count)
                .tag(1)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(2)
        }
        .onOpenURL { url in
            if url.scheme == ShareInbox.scheme { inbox.collectShared(studio: studio, from: url) }
            else { inbox.receive(url, studio: studio) }
            tab = 0
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            inbox.collectShared(studio: studio)
            if inbox.attachment != nil || inbox.link != nil { tab = 0 }
        }
        .task {
            await AppExpiry.scheduleReminder()
            if !settings.hasGitHub { tab = 2 }
            await studio.loadSite()
            await studio.refreshPending()
        }
        .onChange(of: localModel.isDownloaded) { _, _ in studio.objectWillChange.send() }
        .onChange(of: settings.engine) { _, _ in studio.objectWillChange.send() }
        .onChange(of: settings.geminiKey) { _, _ in studio.objectWillChange.send() }
        .alert("Something went wrong", isPresented: Binding(get: { studio.errorMessage != nil }, set: { if !$0 { studio.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(studio.errorMessage ?? "")
        }
    }
}

enum Theme {
    // Each colour has a light and a dark version; iPhone picks the one that matches Light or Dark Mode.
    static let cream = adaptive(light: (0.965, 0.937, 0.894), dark: (0.110, 0.094, 0.082))
    static let paper = adaptive(light: (0.984, 0.969, 0.945), dark: (0.165, 0.145, 0.125))
    static let tan = adaptive(light: (0.776, 0.682, 0.561), dark: (0.620, 0.540, 0.440))
    static let ink = adaptive(light: (0.165, 0.141, 0.125), dark: (0.945, 0.914, 0.867))
    static let soft = adaptive(light: (0.42, 0.37, 0.33), dark: (0.74, 0.68, 0.61))

    private static func adaptive(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }

    static func heading(_ size: CGFloat = 30) -> Font { .system(size: size, weight: .light, design: .serif) }
}

// The dark pill button used on the website.
struct PillButtonStyle: ButtonStyle {
    var prominent = true
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .padding(.horizontal, 22).padding(.vertical, 13)
            .frame(maxWidth: .infinity)
            .foregroundStyle(prominent ? Theme.paper : Theme.ink)
            .background(Capsule().fill(prominent ? Theme.ink : Color.clear))
            .overlay(Capsule().stroke(Theme.ink, lineWidth: prominent ? 0 : 1))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
    }
}

extension View {
    func studioBackground() -> some View {
        self.scrollContentBackground(.hidden)
            .background(Theme.cream.ignoresSafeArea())
            .foregroundStyle(Theme.ink)
    }
}
