import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// First screen: describe a change in your own words, or pick one from the list.
struct HomeView: View {
    var openSettings: () -> Void
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var inbox: Inbox

    @State private var request = ""
    @State private var attachments: [Attachment] = []
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var working = false
    @State private var draft: ActionDraft?
    @State private var showForm = false
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("What would you like to change?")
                        .font(Theme.heading(30))
                        .foregroundStyle(Theme.ink)
                        .padding(.top, 8)

                    if let shared = inbox.attachment { sharedCard(shared) }
                    if let link = inbox.link { linkCard(link) }
                    if settings.hasGitHub, studio.site != nil, let finished = studio.finishedConcerts {
                        VStack(alignment: .leading, spacing: 10) {
                            Label(finished.message, systemImage: "calendar.badge.clock").font(.subheadline)
                            Button("Move to Past") {
                                var d = ActionDraft(); d.kind = ActionKind.movePastPerformances.rawValue
                                draft = d; showForm = true
                            }
                            .buttonStyle(PillButtonStyle(prominent: false))
                        }
                        .card()
                    }
                    if !settings.hasGitHub {
                        setupCard
                    } else {
                        if !studio.canDescribe && !studio.useGeminiNow { noAICard }
                        if studio.canDescribe || studio.offersGeminiSwitch { describeCard }
                        chooseList
                    }
                    if let status = studio.loadingStatus {
                        HStack(spacing: 8) { ProgressView(); Text(status) }
                            .font(.footnote).foregroundStyle(Theme.soft)
                    }
                }
                .padding(20)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .studioBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Site Studio")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showForm) {
                if let draft { ActionFormView(draft: draft, attachments: attachments, request: request, onFinished: reset) }
            }
            .refreshable { await studio.loadSite(force: true) }
        }
    }

    private func sharedCard(_ a: Attachment) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("You shared \(a.name). What is it for?", systemImage: a.isPhoto ? "photo" : "doc")
                .font(.subheadline)
            let kinds: [ActionKind] = a.isPhoto ? [.replacePhoto, .addDocument] : [.addDocument, .updateDocument]
            ForEach(kinds) { k in
                Button(k.label) { start(k, with: a) }.buttonStyle(PillButtonStyle(prominent: false))
            }
            Button("Describe it in my own words") {
                attachments.append(a); inbox.attachment = nil; typing = true
            }
            .font(.subheadline)
            Button("Ignore it", role: .cancel) { inbox.attachment = nil }.font(.subheadline)
        }
        .card()
    }

    private func linkCard(_ link: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(ShareInbox.isYouTube(link) ? "You shared a YouTube video." : "You shared a link.", systemImage: "link")
                .font(.subheadline)
            Text(link).font(.caption).foregroundStyle(Theme.soft).lineLimit(2)
            if ShareInbox.isYouTube(link) {
                Button(ActionKind.addRecording.label) {
                    var d = ActionDraft()
                    d.kind = ActionKind.addRecording.rawValue
                    d.url = link
                    inbox.link = nil
                    attachments = []
                    draft = d
                    showForm = true
                }
                .buttonStyle(PillButtonStyle(prominent: false))
            }
            Button("Describe it in my own words") {
                request = request.isEmpty ? link + " " : request + "\n" + link
                inbox.link = nil
                typing = true
            }
            .font(.subheadline)
            Button("Ignore it", role: .cancel) { inbox.link = nil }.font(.subheadline)
        }
        .card()
    }

    private func start(_ kind: ActionKind, with a: Attachment) {
        var d = ActionDraft()
        d.kind = kind.rawValue
        d.file = a.name
        attachments = [a]
        inbox.attachment = nil
        draft = d
        showForm = true
    }

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("First, connect the app to your website. It takes about five minutes, once.")
                .foregroundStyle(Theme.ink)
            Button("Open Settings", action: openSettings).buttonStyle(PillButtonStyle())
        }
        .card()
    }

    private var noAICard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Describing changes in your own words needs AI.").font(.subheadline.weight(.semibold))
            Text(AppleAI.unavailableReason.map { "\($0) Pick a change from the list below. To describe changes in your own words, download the on-device AI in Settings, or add a free Google Gemini key." } ?? "Pick a change from the list below.")
                .font(.subheadline).foregroundStyle(Theme.soft)
        }
        .card()
    }

    private var describeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topLeading) {
                if request.isEmpty {
                    Text("For example: Add a recital on 14 March 2027 at Wigmore Hall, London. Programme: Beethoven Sonata Op. 13, Chopin Ballade No. 1.")
                        .foregroundStyle(Theme.soft.opacity(0.7))
                        .padding(.horizontal, 5).padding(.vertical, 8)
                }
                TextEditor(text: $request)
                    .focused($typing)
                    .frame(minHeight: 130)
                    .scrollContentBackground(.hidden)
            }
            .font(.body)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.paper))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.tan.opacity(0.6)))
            .accessibilityLabel("Describe the change")

            if !attachments.isEmpty {
                ForEach(attachments) { a in
                    HStack {
                        Image(systemName: a.isPhoto ? "photo" : "doc")
                        Text(a.name).font(.footnote).lineLimit(1)
                        Spacer()
                        Button { attachments.removeAll { $0.name == a.name } } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("Remove \(a.name)")
                    }
                    .foregroundStyle(Theme.soft)
                }
            }

            if studio.offersGeminiSwitch {
                Toggle(isOn: $studio.useGeminiNow) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use Google Gemini").font(.subheadline)
                        Text("For bigger or trickier requests. Free, but goes online to Google.")
                            .font(.caption).foregroundStyle(Theme.soft)
                    }
                }
            }

            HStack(spacing: 12) {
                PhotosPicker(selection: $photoItems, maxSelectionCount: 4, matching: .images) {
                    Label("Photo", systemImage: "photo.badge.plus")
                }
                Button { importing = true } label: { Label("File", systemImage: "paperclip") }
                Spacer()
                Text(studio.interpreter.name).font(.caption).foregroundStyle(Theme.soft)
            }
            .font(.subheadline)

            Button {
                Task { await go() }
            } label: {
                if working { ProgressView().tint(Theme.paper) } else { Text("Continue") }
            }
            .buttonStyle(PillButtonStyle())
            .disabled(working || !studio.canDescribe || request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .safeAreaInset(edge: .bottom) {
            if working && studio.interpreter is LocalInterpreter {
                Text("The on-device AI is thinking. This can take up to a minute.")
                    .font(.caption).foregroundStyle(Theme.soft).padding(.top, 6)
            }
        }
        .card()
        .onChange(of: photoItems) { _, items in
            Task {
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let a = studio.photoAttachment(from: data, suggestedName: "photo") {
                        attachments.append(a)
                    }
                }
                photoItems = []
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .image, .data], allowsMultipleSelection: true) { result in
            for url in (try? result.get()) ?? [] {
                if let a = studio.fileAttachment(from: url) { attachments.append(a) }
            }
        }
    }

    private var chooseList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(studio.canDescribe ? "Or choose a change" : "Choose a change")
                .font(.footnote.weight(.semibold)).textCase(.uppercase).tracking(1.2)
                .foregroundStyle(Theme.soft)
            VStack(spacing: 0) {
                ForEach(ActionKind.allCases) { kind in
                    Button {
                        var d = ActionDraft()
                        d.kind = kind.rawValue
                        draft = d
                        showForm = true
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: kind.symbol).frame(width: 26)
                            Text(kind.label)
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.tan)
                        }
                        .padding(.vertical, 13).padding(.horizontal, 14)
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(Theme.ink)
                    if kind != ActionKind.allCases.last { Divider().padding(.leading, 54) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.paper))
            .disabled(studio.site == nil)
        }
    }

    private func go() async {
        typing = false
        working = true
        defer { working = false }
        do {
            draft = try await studio.interpret(request, attachments: attachments)
            showForm = true
        } catch {
            studio.errorMessage = error.localizedDescription
        }
    }

    private func reset() {
        showForm = false
        studio.useGeminiNow = false
        request = ""
        attachments = []
        draft = nil
    }
}

extension View {
    func card() -> some View {
        self.padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.paper))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.tan.opacity(0.35)))
    }
}
