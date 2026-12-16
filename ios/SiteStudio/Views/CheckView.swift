import SwiftUI

// "Check my site": a fixed list of checks (free, offline, same answer every time),
// outside links, and optional proofreading by Google Gemini. Fixes become a normal
// change that you preview and save, then publish from the Website tab.
struct CheckView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var studio: Studio
    @State private var items: [CheckItem] = []
    @State private var linkItems: [CheckItem] = []
    @State private var proofItems: [CheckItem] = []
    @State private var checkingLinks = false
    @State private var proofreading = false
    @State private var texts: [String: String] = [:]
    @State private var result: ApplyResult?
    @State private var showPreview = false
    @State private var errorText: String?
    @State private var ran = false

    private var all: [CheckItem] { items + linkItems + proofItems }
    private var needsFixing: [CheckItem] { all.filter { $0.level == "problem" } }
    private var worthALook: [CheckItem] { all.filter { $0.level == "warning" } }
    private var safeFixes: [CheckItem] { all.filter { $0.safe && !$0.fix.isEmpty } }

    var body: some View {
        List {
            Section {
                if !ran { ProgressView() }
                else if needsFixing.isEmpty && worthALook.isEmpty {
                    Label("Everything checked looks right.", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                } else {
                    Text("\(needsFixing.count) to fix, \(worthALook.count) worth a look.")
                }
                if !safeFixes.isEmpty {
                    Button("Fix all safe ones (\(safeFixes.count))") { makeFix(safeFixes.map { ($0.fix, "") }) }
                }
                if checkingLinks { HStack { ProgressView(); Text("Checking outside links…").font(.footnote) } }
            } footer: {
                Text("Fixes don't go live straight away. You preview them, save them, and publish when you're happy.")
            }

            if !needsFixing.isEmpty { group("Needs fixing", needsFixing) }
            if !worthALook.isEmpty { group("Worth a look", worthALook) }

            Section {
                if studio.hasGeminiKey {
                    Button {
                        Task { await proofread() }
                    } label: { HStack { Label("Proofread with Google Gemini", systemImage: "text.magnifyingglass"); if proofreading { Spacer(); ProgressView() } } }
                    .disabled(proofreading)
                } else {
                    Text("Add a free Google Gemini key in Settings to proofread for typos.").foregroundStyle(Theme.soft)
                }
            } header: { Text("Typos and wording") } footer: {
                Text("Proofreading needs a bigger AI than the one on your phone, so it goes online to Google. It only lists suggestions; it changes nothing.")
            }

            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
        }
        .studioBackground()
        .navigationTitle("Check my site")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showPreview) {
            if let result {
                PreviewView(draft: fixDraft, result: result, attachments: [], request: "Site check fixes", onFinished: { showPreview = false; Task { await run() } })
            }
        }
        .refreshable { await studio.loadSite(force: true); await run() }
        .task { if !ran { await run() } }
    }

    private var fixDraft: ActionDraft { var d = ActionDraft(); d.kind = "siteCheck"; return d }

    private func group(_ title: String, _ list: [CheckItem]) -> some View {
        Section(title) {
            ForEach(list) { item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.area).font(.caption.weight(.semibold)).textCase(.uppercase).foregroundStyle(Theme.soft)
                        if !item.page.isEmpty { Text(pageName(item.page)).font(.caption).foregroundStyle(Theme.soft) }
                    }
                    Text(item.message).font(.subheadline)
                    if item.needsText {
                        TextField("Describe the photo", text: Binding(get: { texts[item.fix] ?? "" }, set: { texts[item.fix] = $0 }))
                            .textFieldStyle(.roundedBorder)
                        Button("Add this description") { makeFix([(item.fix, texts[item.fix] ?? "")]) }
                            .disabled((texts[item.fix] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                    } else if !item.fix.isEmpty {
                        Button("Fix this") { makeFix([(item.fix, "")]) }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func run() async {
        if studio.site == nil { await studio.loadSite() }
        items = studio.checkSite().filter { $0.level != "ok" }
        ran = true
        checkingLinks = true
        linkItems = await studio.checkOutsideLinks()
        checkingLinks = false
    }

    private func makeFix(_ fixes: [(String, String)]) {
        do {
            let r = try studio.fixSite(fixes.map { (id: $0.0, text: $0.1) })
            if r.errors.isEmpty { result = r; showPreview = true; errorText = nil }
            else { errorText = r.errors.joined(separator: " ") }
        } catch { errorText = error.localizedDescription }
    }

    private func proofread() async {
        proofreading = true
        defer { proofreading = false }
        do {
            let gemini = GeminiInterpreter(apiKey: settings.geminiKey, preferredModel: settings.geminiModel)
            proofItems = try await gemini.proofread(studio.summary?.textBlocks ?? [])
            if proofItems.isEmpty { errorText = nil }
        } catch { errorText = error.localizedDescription }
    }
}
