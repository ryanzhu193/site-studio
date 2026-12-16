import SwiftUI

@main
struct SiteStudioApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var studio: Studio
    @StateObject private var localModel = LocalModelStore()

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
                .tint(Theme.ink)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var localModel: LocalModelStore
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
        .task {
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
    static let cream = Color(red: 0.965, green: 0.937, blue: 0.894)
    static let paper = Color(red: 0.984, green: 0.969, blue: 0.945)
    static let tan = Color(red: 0.776, green: 0.682, blue: 0.561)
    static let ink = Color(red: 0.165, green: 0.141, blue: 0.125)
    static let soft = Color(red: 0.42, green: 0.37, blue: 0.33)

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
        self.scrollContentBackground(.hidden).background(Theme.cream.ignoresSafeArea())
    }
}
