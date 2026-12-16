import SwiftUI

// Shows the page as it will look, then saves the change as a proposal (a pull request)
// and offers to publish it.
struct PreviewView: View {
    @EnvironmentObject var studio: Studio
    var draft: ActionDraft
    var result: ApplyResult
    var attachments: [Attachment]
    var request: String
    var onFinished: () -> Void

    enum Mode: String, CaseIterable { case new = "New", current = "Current", changes = "Exact changes" }
    @State private var mode: Mode = .new
    @State private var page = ""
    @State private var saving = false
    @State private var status = ""
    @State private var proposal: PullRequest?
    @State private var published = false
    @State private var errorText: String?
    @State private var rebuildRepertoire = true
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(result.summary).font(.subheadline).foregroundStyle(Theme.ink)
                ForEach(result.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle").font(.footnote).foregroundStyle(Theme.soft)
                }
                ForEach(studio.newProblems(result), id: \.self) { p in
                    Label("This change would cause a problem: \(p)", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.red)
                }
                Picker("Show", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            .padding(14)

            Group {
                if mode == .changes {
                    WebView(html: studio.diffHTML(result: result))
                } else {
                    WebView(html: studio.previewHTML(page: page, result: result, attachments: attachments, showNew: mode == .new),
                            baseURL: URL(string: studio.site?.rawBase ?? ""),
                            onNavigate: { page = $0 })
                }
            }
            .overlay(Rectangle().stroke(Theme.tan.opacity(0.4)))

            footer.padding(14).background(Theme.cream)
        }
        .background(Theme.cream.ignoresSafeArea())
        .navigationTitle(pageName(page))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if result.pages.count > 1 || mode != .changes {
                Menu {
                    ForEach(studio.summary?.pages ?? [page], id: \.self) { p in
                        Button(pageName(p) + (result.pages.contains(p) ? " (changed)" : "")) { page = p }
                    }
                } label: { Label("Page", systemImage: "doc.text") }
            }
        }
        .onAppear { if page.isEmpty { page = result.pages.first ?? "index.html" } }
        .interactiveDismissDisabled(saving)
    }

    @ViewBuilder private var footer: some View {
        VStack(spacing: 10) {
            if let errorText {
                Text(errorText).font(.footnote).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
            if published {
                Label("Published. The website updates in about two minutes.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Button("Done", action: onFinished).buttonStyle(PillButtonStyle())
            } else if let proposal {
                Text("Saved as a proposed change. Nothing is on the live site yet.")
                    .font(.footnote).foregroundStyle(Theme.soft).frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    Task { await publish(proposal) }
                } label: {
                    if saving { ProgressView().tint(Theme.paper) } else { Text("Publish now") }
                }
                .buttonStyle(PillButtonStyle())
                .disabled(saving)
                HStack(spacing: 10) {
                    Button("See it on GitHub") { openURL(proposal.url) }.buttonStyle(PillButtonStyle(prominent: false))
                    Button("Publish later", action: onFinished).buttonStyle(PillButtonStyle(prominent: false))
                }
            } else {
                if result.changes["repertoire.html"]?.text != nil && studio.repertoireKit != nil {
                    Toggle("Also update the Repertoire List PDF and Word file", isOn: $rebuildRepertoire)
                        .font(.footnote).tint(Theme.ink)
                }
                Button {
                    Task { await save() }
                } label: {
                    if saving { HStack { ProgressView().tint(Theme.paper); Text(status) } } else { Text("Save this change") }
                }
                .buttonStyle(PillButtonStyle())
                .disabled(saving)
                Text("Saving doesn't touch the live site. You can publish straight after, or later from the Website tab.")
                    .font(.caption).foregroundStyle(Theme.soft)
            }
        }
    }

    private func save() async {
        saving = true
        errorText = nil
        defer { saving = false }
        do {
            var result = result
            if rebuildRepertoire, studio.repertoireKit != nil, let page = result.changes["repertoire.html"]?.text {
                status = "Rebuilding the repertoire list"
                let rep = try await studio.rebuildRepertoire(page: page)
                result.changes.merge(rep.changes) { _, new in new }
                result.summary += " The Repertoire List PDF and Word file were rebuilt to match."
            }
            proposal = try await studio.propose(draft, result: result, request: request) { s in
                Task { @MainActor in status = s }
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func publish(_ pr: PullRequest) async {
        saving = true
        errorText = nil
        defer { saving = false }
        do {
            try await studio.publish(pr)
            published = true
        } catch {
            errorText = error.localizedDescription
        }
    }
}
