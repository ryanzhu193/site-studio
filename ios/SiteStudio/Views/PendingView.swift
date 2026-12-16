import SwiftUI

// Changes that were saved but not published yet.
struct PendingView: View {
    @EnvironmentObject var studio: Studio
    @State private var busy: Int?
    @State private var confirmDiscard: PullRequest?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                if let message {
                    Section { Text(message).font(.subheadline) }
                }
                if studio.pending.isEmpty {
                    Section {
                        Text("Nothing is waiting. Changes you save but don't publish show up here.")
                            .foregroundStyle(Theme.soft)
                    }
                }
                ForEach(studio.pending) { pr in
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(pr.title).foregroundStyle(Theme.ink)
                            if let d = pr.created {
                                Text("Saved \(d.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(Theme.soft)
                            }
                        }
                        Button {
                            Task { await publish(pr) }
                        } label: {
                            HStack { Label("Publish", systemImage: "arrow.up.circle"); if busy == pr.number { Spacer(); ProgressView() } }
                        }
                        Link(destination: pr.url) { Label("See it on GitHub", systemImage: "safari") }
                        Button(role: .destructive) { confirmDiscard = pr } label: { Label("Discard", systemImage: "trash") }
                    }
                    .disabled(busy != nil)
                }
            }
            .studioBackground()
            .navigationTitle("Waiting")
            .refreshable { await studio.refreshPending() }
            .task { await studio.refreshPending() }
            .confirmationDialog("Discard this change?", isPresented: Binding(get: { confirmDiscard != nil }, set: { if !$0 { confirmDiscard = nil } }), presenting: confirmDiscard) { pr in
                Button("Discard", role: .destructive) { Task { await discard(pr) } }
            } message: { _ in
                Text("It is closed without changing the website.")
            }
        }
    }

    private func publish(_ pr: PullRequest) async {
        busy = pr.number
        defer { busy = nil }
        do {
            try await studio.publish(pr)
            message = "Published \"\(pr.title)\". The website updates in about two minutes."
        } catch {
            message = error.localizedDescription
        }
    }

    private func discard(_ pr: PullRequest) async {
        busy = pr.number
        defer { busy = nil }
        do {
            try await studio.discard(pr)
            message = "Discarded \"\(pr.title)\"."
        } catch {
            message = error.localizedDescription
        }
    }
}
