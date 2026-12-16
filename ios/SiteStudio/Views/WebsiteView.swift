import SwiftUI

// The "Website" tab: what's live, changes waiting to be published (from this app or anyone else,
// Claude included), past changes with Undo, and tidying up old branches.
struct WebsiteView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var studio: Studio
    @State private var pages: PagesStatus?
    @State private var pagesChecked = false
    @State private var history: [SiteCommit] = []
    @State private var branches: [BranchInfo] = []
    @State private var loading = false
    @State private var message: String?
    @State private var tidying = false

    private var finished: [BranchInfo] { branches.filter { $0.finished && !$0.hasOpenChange } }

    var body: some View {
        NavigationStack {
            List {
                if let message {
                    Section { Text(message).font(.subheadline) }
                }
                if !settings.hasGitHub {
                    Section { Text("Add your GitHub token in Settings first.").foregroundStyle(Theme.soft) }
                } else {
                    Section {
                        NavigationLink { CheckView() } label: { Label("Check my site", systemImage: "checkmark.shield") }
                        NavigationLink { MediaKitView() } label: { Label("Media kit: bios and repertoire", systemImage: "doc.richtext") }
                    } footer: { Text("Check looks for broken links, house-rule slips, finished concerts and more. Media kit lets you edit the bios and repertoire, and rebuilds their PDFs and Word files.") }
                    liveSection
                    waitingSection
                    historySection
                    tidySection
                }
            }
            .studioBackground()
            .navigationTitle("Website")
            .refreshable { await refresh() }
            .task { await refresh() }
            .overlay { if loading && history.isEmpty { ProgressView() } }
        }
    }

    // MARK: Sections

    private var liveSection: some View {
        Section {
            if let pages {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(pages.detail)
                        if let d = pages.date {
                            Text("Last published \(d.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(Theme.soft)
                        }
                    }
                } icon: {
                    switch pages.state {
                    case .live: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    case .building: Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
                    case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    case .unknown: Image(systemName: "questionmark.circle")
                    }
                }
            } else if let last = history.first {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Latest change: \(last.title)")
                    if let d = last.date { Text(d.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(Theme.soft) }
                }
            }
            if let url = studio.site?.liveURL { Link(destination: url) { Label("Open the website", systemImage: "safari") } }
        } header: {
            Text("Live website")
        } footer: {
            if pages == nil && pagesChecked {
                Text("To see whether each publish worked, give your GitHub token one more permission: Pages, Read-only. Step 7 of the setup steps shows how.")
            }
        }
    }

    private var waitingSection: some View {
        Section {
            if studio.pending.isEmpty {
                Text("Nothing is waiting to be published.").foregroundStyle(Theme.soft)
            }
            ForEach(studio.pending) { pr in
                NavigationLink {
                    PullDetailView(pr: pr, onDone: { msg in message = msg; Task { await refresh() } })
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(pr.title)
                        if let d = pr.created { Text("Saved \(d.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(Theme.soft) }
                    }
                }
            }
        } header: {
            Text("Waiting to be published")
        } footer: {
            Text("Includes changes made in this app and ones Claude proposed. Tap one to preview, publish or discard it.")
        }
    }

    private var historySection: some View {
        Section {
            ForEach(history.prefix(15)) { c in
                NavigationLink {
                    CommitView(commit: c, onDone: { msg in message = msg; Task { await refresh() } })
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(c.title).lineLimit(2)
                        if let d = c.date { Text(d.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(Theme.soft) }
                    }
                }
            }
        } header: {
            Text("Recent changes")
        } footer: {
            Text("Tap a change to see which files it touched, or to undo it.")
        }
    }

    private var tidySection: some View {
        Section {
            if finished.isEmpty {
                Text("Nothing to tidy up.").foregroundStyle(Theme.soft)
            } else {
                Button {
                    Task { await tidy() }
                } label: {
                    HStack { Text("Remove \(finished.count) finished branch\(finished.count == 1 ? "" : "es")"); if tidying { Spacer(); ProgressView() } }
                }
                .disabled(tidying)
            }
            let others = branches.filter { !$0.finished && !$0.hasOpenChange }
            if !others.isEmpty {
                Text("\(others.count) other branch\(others.count == 1 ? " has" : "es have") changes that were never published, so I've left \(others.count == 1 ? "it" : "them") alone.")
                    .font(.footnote).foregroundStyle(Theme.soft)
            }
        } header: {
            Text("Tidy up")
        } footer: {
            Text("A branch is a working copy made for one change. Once its change is published, it's no longer needed.")
        }
    }

    // MARK: Steps

    private func refresh() async {
        loading = true
        defer { loading = false }
        let gh = settings.github
        await studio.refreshPending()
        if studio.site == nil { await studio.loadSite() }
        pages = await gh.pagesStatus()
        pagesChecked = true
        do { history = try await gh.history() } catch { message = error.localizedDescription }
        branches = (try? await gh.branches()) ?? branches
    }

    private func tidy() async {
        tidying = true
        defer { tidying = false }
        let names = finished.map(\.name)
        for n in names { await settings.github.deleteBranch(n) }
        message = "Removed \(names.count) finished branch\(names.count == 1 ? "" : "es")."
        branches = (try? await settings.github.branches()) ?? []
    }
}

// One waiting change: what it changes, a preview, and Publish or Discard.
struct PullDetailView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var studio: Studio
    var pr: PullRequest
    var onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var detail: PullDetail?
    @State private var result: ApplyResult?
    @State private var busy = false
    @State private var errorText: String?
    @State private var confirmDiscard = false

    var body: some View {
        List {
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            if let detail {
                Section {
                    if !detail.author.isEmpty { LabeledContent("Made by", value: detail.author) }
                    ForEach(detail.files) { f in Label(f.path, systemImage: icon(f.status)) }
                } header: { Text("Files it changes") }
                if let result {
                    let problems = studio.newProblems(result)
                    if !problems.isEmpty {
                        Section {
                            ForEach(problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.footnote) }
                        } header: { Text("Check before publishing") } footer: { Text("This change would cause these problems. You can still publish it, but it's worth fixing first.") }
                    }
                    Section {
                        NavigationLink("See the preview") { ChangePreview(result: result) }
                    } footer: { Text("Shows the changed pages as they will look, and the exact changes.") }
                }
                if !detail.body.isEmpty {
                    Section("Notes") { Text(String(detail.body.prefix(1500))).font(.footnote) }
                }
                Section {
                    Button {
                        Task { await publish() }
                    } label: { HStack { Text("Publish now"); if busy { Spacer(); ProgressView() } } }
                    Button("Discard", role: .destructive) { confirmDiscard = true }
                    Link(destination: pr.url) { Label("See it on GitHub", systemImage: "safari") }
                }
                .disabled(busy)
            } else {
                ProgressView()
            }
        }
        .studioBackground()
        .navigationTitle(pr.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .confirmationDialog("Discard this change?", isPresented: $confirmDiscard) {
            Button("Discard", role: .destructive) { Task { await discard() } }
        } message: { Text("It is closed without changing the website.") }
    }

    private func icon(_ status: String) -> String {
        switch status { case "added": return "plus.circle"; case "removed": return "minus.circle"; default: return "pencil.circle" }
    }

    private func load() async {
        do {
            let d = try await settings.github.pullDetail(pr)
            detail = d
            if studio.site == nil { await studio.loadSite() }
            let texts = try await settings.github.textFiles(d.files.filter { $0.status != "removed" }.map(\.path), at: d.headSha)
            var changes: [String: FileChange] = [:]
            for (p, t) in texts { changes[p] = FileChange(text: t, base64: nil, attachment: nil) }
            if !changes.isEmpty {
                let pages = changes.keys.filter { $0.hasSuffix(".html") }.sorted()
                result = ApplyResult(changes: changes, summary: pr.title, errors: [], notes: [], pages: pages.isEmpty ? ["index.html"] : pages)
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func publish() async {
        busy = true
        defer { busy = false }
        do {
            try await studio.publish(pr)
            onDone("Published \"\(pr.title)\". The website updates in about two minutes.")
            dismiss()
        } catch { errorText = error.localizedDescription }
    }

    private func discard() async {
        busy = true
        defer { busy = false }
        do {
            try await studio.discard(pr)
            onDone("Discarded \"\(pr.title)\".")
            dismiss()
        } catch { errorText = error.localizedDescription }
    }
}

// The preview of a waiting change: New page, Current page, Exact changes.
struct ChangePreview: View {
    @EnvironmentObject var studio: Studio
    var result: ApplyResult
    @State private var mode = 0
    @State private var page = ""

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $mode) {
                Text("New").tag(0); Text("Current").tag(1); Text("Exact changes").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(12)
            if mode == 2 {
                WebView(html: studio.diffHTML(result: result))
            } else {
                WebView(html: studio.previewHTML(page: page, result: result, attachments: [], showNew: mode == 0),
                        baseURL: URL(string: studio.site?.rawBase ?? ""), onNavigate: { page = $0 })
            }
        }
        .background(Theme.cream.ignoresSafeArea())
        .navigationTitle(pageName(page))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if page.isEmpty { page = result.pages.first ?? "index.html" } }
    }
}

// One past change, with Undo.
struct CommitView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var studio: Studio
    var commit: SiteCommit
    var onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var files: [ChangedFile] = []
    @State private var busy = false
    @State private var errorText: String?
    @State private var confirmUndo = false

    var body: some View {
        List {
            Section {
                Text(commit.message).font(.subheadline)
                if let d = commit.date { LabeledContent("When", value: d.formatted(date: .abbreviated, time: .shortened)) }
                if !commit.author.isEmpty { LabeledContent("By", value: commit.author) }
            }
            Section("Files it changed") {
                if files.isEmpty { ProgressView() }
                ForEach(files) { f in Text(f.path) }
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            Section {
                Button {
                    confirmUndo = true
                } label: { HStack { Label("Undo this change", systemImage: "arrow.uturn.backward"); if busy { Spacer(); ProgressView() } } }
                .disabled(busy)
                if let url = commit.url { Link(destination: url) { Label("See it on GitHub", systemImage: "safari") } }
            } footer: {
                Text("Undo makes a new change that puts these files back as they were. It waits in \"Waiting to be published\" until you publish it.")
            }
        }
        .studioBackground()
        .navigationTitle(commit.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { files = (try? await settings.github.commitFiles(commit.sha)) ?? [] }
        .confirmationDialog("Undo \"\(commit.title)\"?", isPresented: $confirmUndo) {
            Button("Make an undo change") { Task { await undo() } }
        } message: { Text("Nothing changes on the website until you publish it.") }
    }

    private func undo() async {
        busy = true
        defer { busy = false }
        do {
            let pr = try await settings.github.proposeUndo(commit)
            await studio.refreshPending()
            onDone("Made \"\(pr.title)\". It's waiting below; tap it to preview and publish.")
            dismiss()
        } catch { errorText = error.localizedDescription }
    }
}
