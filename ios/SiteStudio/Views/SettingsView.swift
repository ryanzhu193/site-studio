import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var localModel: LocalModelStore
    @State private var confirmDeleteModel = false
    @State private var backupFile: URL?
    @State private var backingUp = false
    @State private var testing = false
    @State private var results: [String] = []
    @State private var confirmForget = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("github_pat_…", text: $settings.githubToken)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Website project", text: $settings.repo)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: {
                    Text("GitHub")
                } footer: {
                    Text("Paste the GitHub token from the setup steps. It is kept in this device's Keychain and only sent to GitHub.")
                }

                Section {
                    Picker("AI", selection: $settings.engine) {
                        ForEach(AIEngineChoice.allCases) { Text($0.label).tag($0) }
                    }
                    LabeledContent("Apple Intelligence", value: AppleAI.unavailableReason == nil ? "Ready" : "Not available")
                    if let reason = AppleAI.unavailableReason {
                        Text(reason).font(.footnote).foregroundStyle(Theme.soft)
                    }
                    LabeledContent("In use now", value: studio.interpreter.name)
                } header: {
                    Text("Understanding your requests")
                } footer: {
                    Text("Automatic uses Apple Intelligence when this device has it, then the downloaded AI if you've downloaded it, and forms otherwise. All of these are free and stay on the device. Google Gemini is only used when you turn on its switch for a request, or choose it here.")
                }

                if LocalModelInfo.isBuiltIn {
                    Section {
                        if localModel.isDownloaded {
                            LabeledContent("Downloaded AI", value: "Ready")
                            Button("Delete it to free 1.1 GB", role: .destructive) { confirmDeleteModel = true }
                        } else if let p = localModel.progress {
                            ProgressView(value: p) { Text("Downloading… \(Int(p * 100))%") }
                            Button("Stop download", role: .destructive) { localModel.cancel() }
                        } else {
                            Button("Download (\(LocalModelInfo.displayName))") { localModel.download() }
                        }
                        if let e = localModel.error { Text(e).font(.footnote).foregroundStyle(.red) }
                    } header: {
                        Text("AI that runs on this device (optional)")
                    } footer: {
                        Text("For the iPad, which has no Apple Intelligence. Download it once on Wi-Fi with the app open; keep the screen on. After that it is free, private and works offline, but slower: about half a minute to a minute per request.")
                    }
                }

                Section {
                    SecureField("AIza… or AQ.…", text: $settings.geminiKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !settings.geminiModel.isEmpty {
                        LabeledContent("Model", value: settings.geminiModel)
                    }
                } header: {
                    Text("Google Gemini (optional, free)")
                } footer: {
                    Text("Useful on the iPad, which has no Apple Intelligence. Get a free key at aistudio.google.com/apikey. Don't add billing. Google may use free-tier requests to improve its products.")
                }

                Section {
                    Button {
                        Task { await test() }
                    } label: {
                        HStack { Text("Test my keys"); if testing { Spacer(); ProgressView() } }
                    }
                    .disabled(testing)
                    ForEach(results, id: \.self) { Text($0).font(.footnote) }
                }

                Section {
                    if let backupFile {
                        ShareLink(item: backupFile) { Label("Save the backup (\(backupFile.lastPathComponent))", systemImage: "square.and.arrow.down") }
                    }
                    Button {
                        Task { await makeBackup() }
                    } label: { HStack { Label("Back up my website", systemImage: "externaldrive"); if backingUp { Spacer(); ProgressView() } } }
                    .disabled(backingUp || !settings.hasGitHub)
                } header: {
                    Text("Backup")
                } footer: {
                    Text("Makes one .zip file with every file of your website. Tap Save the backup, then Save to Files, and choose iCloud Drive to keep a copy away from GitHub.")
                }

                if let expiry = AppExpiry.date {
                    Section {
                        LabeledContent("Works until", value: expiry.formatted(date: .abbreviated, time: .shortened))
                    } header: { Text("SideStore") } footer: {
                        Text("Apps from SideStore need refreshing every 7 days. You'll get a reminder the day before. Open SideStore and tap Refresh All.")
                    }
                }

                Section {
                    Button("Forget my keys", role: .destructive) { confirmForget = true }
                } footer: {
                    Text("Site Studio \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                }
            }
            .studioBackground()
            .navigationTitle("Settings")
            .confirmationDialog("Delete the downloaded AI?", isPresented: $confirmDeleteModel) {
                Button("Delete", role: .destructive) { localModel.delete() }
            } message: {
                Text("You can download it again any time.")
            }
            .confirmationDialog("Remove both keys from this device?", isPresented: $confirmForget) {
                Button("Forget my keys", role: .destructive) { settings.forgetKeys(); results = [] }
            }
        }
    }

    private func makeBackup() async {
        backingUp = true
        defer { backingUp = false }
        do { backupFile = try await settings.github.backup() }
        catch { results = ["✗ Backup: \(error.localizedDescription)"] }
    }

    private func test() async {
        testing = true
        results = []
        defer { testing = false }
        if settings.hasGitHub {
            do {
                let name = try await settings.github.test()
                results.append("✓ GitHub: connected to \(name).")
                await studio.loadSite(force: true)
                await studio.refreshPending()
            } catch {
                results.append("✗ GitHub: \(error.localizedDescription)")
            }
        } else {
            results.append("✗ GitHub: paste your token first.")
        }
        if !settings.geminiKey.isEmpty {
            do {
                let models = try await GeminiInterpreter(apiKey: settings.geminiKey, preferredModel: "").listModels()
                if let first = models.first {
                    settings.geminiModel = first
                    results.append("✓ Gemini: key works (using \(first)).")
                } else {
                    results.append("✗ Gemini: the key works but no free models were offered.")
                }
            } catch {
                results.append("✗ Gemini: \(error.localizedDescription)")
            }
        }
        if localModel.isDownloaded { results.append("✓ Downloaded AI: ready on this device.") }
        if let reason = AppleAI.unavailableReason {
            results.append("Apple Intelligence: \(reason)")
        } else {
            results.append("✓ Apple Intelligence: ready on this device.")
        }
    }
}
