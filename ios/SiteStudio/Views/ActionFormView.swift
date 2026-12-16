import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// The form for one kind of change. The AI fills it in first when Ryan described the change;
// he checks it here, then sees a preview.
struct ActionFormView: View {
    @EnvironmentObject var studio: Studio
    @State var draft: ActionDraft
    @State var attachments: [Attachment]
    var request: String
    var onFinished: () -> Void

    @State private var result: ApplyResult?
    @State private var showPreview = false
    @State private var problems: [String] = []
    @State private var photoItem: PhotosPickerItem?
    @State private var importing = false
    @State private var textPage = ""
    @State private var rewriteInstruction = ""
    @State private var rewriting = false

    init(draft: ActionDraft, attachments: [Attachment], request: String, onFinished: @escaping () -> Void) {
        _draft = State(initialValue: draft)
        _attachments = State(initialValue: attachments)
        self.request = request
        self.onFinished = onFinished
    }

    private var kind: ActionKind? { ActionKind(rawValue: draft.kind) }
    private var summary: SiteSummary? { studio.summary }

    var body: some View {
        Form {
            if !draft.note.isEmpty {
                Section { Text(draft.note).font(.subheadline).foregroundStyle(Theme.soft) }
            }
            switch kind {
            case .addPerformance, .editPerformance: performanceFields
            case .removePerformance: performancePicker("Concert to remove")
            case .movePastPerformances:
                Section {
                    Text("Concerts whose date has passed move from Upcoming to Past. Their ticket links are taken off, and Past is kept newest first.")
                }
            case .addRecording: recordingFields
            case .removeRecording: recordingPicker
            case .editText: textFields
            case .replacePhoto: photoFields
            case .addDocument: addDocumentFields
            case .updateDocument: updateDocumentFields
            case nil: Section { Text("Unknown change.") }
            }

            if !problems.isEmpty {
                Section {
                    ForEach(problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }
            }

            Section {
                Button("Preview the change") { preview() }
                    .buttonStyle(PillButtonStyle())
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
        }
        .studioBackground()
        .navigationTitle(kind?.label ?? "Change")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showPreview) {
            if let result { PreviewView(draft: draft, result: result, attachments: attachments, request: request, onFinished: onFinished) }
        }
        .onAppear(perform: setUp)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let a = studio.photoAttachment(from: data, suggestedName: "photo") {
                    attachments.append(a)
                    draft.file = a.name
                }
                photoItem = nil
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .data]) { result in
            if let url = try? result.get(), let a = studio.fileAttachment(from: url) {
                attachments.append(a)
                draft.file = a.name
            }
        }
    }

    // MARK: Concerts

    private var allPerformances: [Performance] {
        (summary?.performances?.upcoming ?? []) + (summary?.performances?.past ?? [])
    }

    private func performanceLabel(_ p: Performance) -> String {
        [p.date, p.city, p.venue].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func performancePicker(_ title: String) -> some View {
        Section(title) {
            Picker(title, selection: $draft.target) {
                Text("Choose…").tag("")
                if let u = summary?.performances?.upcoming, !u.isEmpty {
                    Section("Upcoming") { ForEach(u) { Text(performanceLabel($0)).tag($0.id) } }
                }
                if let p = summary?.performances?.past, !p.isEmpty {
                    Section("Past") { ForEach(p) { Text(performanceLabel($0)).tag($0.id) } }
                }
            }
            .pickerStyle(.navigationLink)
        }
    }

    private var dateBinding: Binding<Date> {
        Binding(
            get: {
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.dateFormat = "yyyy-MM-dd"
                return f.date(from: draft.date) ?? Date()
            },
            set: { draft.date = $0.isoDay }
        )
    }

    private var programmeBinding: Binding<String> {
        Binding(get: { draft.programme.joined(separator: "\n") },
                set: { draft.programme = $0.components(separatedBy: "\n") })
    }

    @ViewBuilder private var performanceFields: some View {
        if kind == .editPerformance {
            performancePicker("Concert to change")
                .onChange(of: draft.target) { _, id in
                    guard let p = allPerformances.first(where: { $0.id == id }) else { return }
                    draft.date = studio.isoDate(p.date)
                    draft.city = p.city
                    draft.venue = p.venue
                    draft.programme = p.programme
                    draft.ensemble = p.ensemble
                    draft.ticketsUrl = p.ticketsUrl
                }
        }
        Section("When and where") {
            DatePicker("Date", selection: dateBinding, displayedComponents: .date)
            TextField("City (for example: London)", text: $draft.city)
            TextField("Venue (for example: Wigmore Hall)", text: $draft.venue)
        }
        Section {
            TextField("Orchestra & conductor, if any", text: $draft.ensemble)
        } footer: {
            Text("Shown in italics, for example: Orchestre de Paris & Klaus Mäkelä")
        }
        Section {
            TextEditor(text: programmeBinding).frame(minHeight: 110)
        } header: {
            Text("Programme")
        } footer: {
            Text("One piece per line, for example: Beethoven: Sonata, Op. 13 (Pathétique). Type *** on a line for the interval.")
        }
        Section {
            TextField("Ticket link (optional)", text: $draft.ticketsUrl)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
        } footer: {
            Text("Past concerts never show a ticket link.")
        }
    }

    // MARK: Videos

    @ViewBuilder private var recordingFields: some View {
        Section {
            TextField("YouTube link", text: $draft.url)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button {
                if let link = Clipboard.youTubeLink() { draft.url = link } else { problems = ["There's no YouTube link on the clipboard. In YouTube, tap Share, then Copy link."] }
            } label: { Label("Paste the link I copied", systemImage: "doc.on.clipboard") }
        } footer: {
            Text("In the YouTube app, tap Share, then Copy link, and paste it here.")
        }
        Section("Shown under the video") {
            TextField("Title (for example: Chopin: Ballade No. 1)", text: $draft.title)
            TextField("Second line (optional)", text: $draft.subtitle)
        }
    }

    private var recordingPicker: some View {
        Section("Video to remove") {
            Picker("Video", selection: $draft.target) {
                Text("Choose…").tag("")
                ForEach(summary?.recordings ?? []) { Text($0.title).tag($0.id) }
            }
            .pickerStyle(.navigationLink)
        }
    }

    // MARK: Text

    private var textBlocks: [TextBlock] { (summary?.textBlocks ?? []).filter { textPage.isEmpty || $0.page == textPage } }

    @ViewBuilder private var textFields: some View {
        Section("Which text") {
            Picker("Page", selection: $textPage) {
                Text("All pages").tag("")
                ForEach(summary?.pages ?? [], id: \.self) { Text(pageName($0)).tag($0) }
            }
            Picker("Text", selection: $draft.target) {
                Text("Choose…").tag("")
                ForEach(textBlocks) { b in
                    Text("\(pageName(b.page)): \(String(b.text.prefix(70)))").tag(b.id)
                }
            }
            .pickerStyle(.navigationLink)
            .onChange(of: draft.target) { old, id in
                guard old != id, let b = summary?.textBlocks.first(where: { $0.id == id }) else { return }
                draft.text = b.inner
            }
        }
        if !draft.target.isEmpty {
            Section {
                TextEditor(text: $draft.text).frame(minHeight: 150)
            } header: {
                Text("New wording")
            } footer: {
                Text("Edit the text directly. Words between <em> and </em> show in italics.")
            }
            if studio.canDescribe {
                Section("Or ask the AI to rewrite it") {
                    TextField("For example: make it shorter", text: $rewriteInstruction, axis: .vertical)
                    Button {
                        Task { await rewrite() }
                    } label: {
                        HStack { Text("Rewrite"); if rewriting { Spacer(); ProgressView() } }
                    }
                    .disabled(rewriting || rewriteInstruction.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func rewrite() async {
        rewriting = true
        defer { rewriting = false }
        do { draft.text = try await studio.rewrite(draft.text, instruction: rewriteInstruction) }
        catch { problems = [error.localizedDescription] }
    }

    // MARK: Photos

    @ViewBuilder private var photoFields: some View {
        Section("Photo to replace") {
            Picker("Photo", selection: $draft.target) {
                Text("Choose…").tag("")
                ForEach(summary?.photos ?? []) { p in
                    Text("\(pageName(p.page)): \(p.alt.isEmpty ? p.src : p.alt)").tag(p.id)
                }
            }
            .pickerStyle(.navigationLink)
        }
        Section("New photo") {
            attachedFileRow
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label(draft.file.isEmpty ? "Choose a photo" : "Choose a different photo", systemImage: "photo.badge.plus")
            }
            TextField("Describe the photo for blind visitors (optional)", text: $draft.alt, axis: .vertical)
        }
    }

    // MARK: Media Kit

    @ViewBuilder private var attachedFileRow: some View {
        if let a = attachments.first(where: { $0.name == draft.file }) {
            Label(a.name, systemImage: a.isPhoto ? "photo" : "doc").foregroundStyle(Theme.soft)
        }
    }

    @ViewBuilder private var addDocumentFields: some View {
        Section("Download") {
            TextField("Name (for example: Biography, long)", text: $draft.label)
            Picker("Group", selection: $draft.group) {
                ForEach(summary?.documentGroups ?? ["Documents"], id: \.self) { Text($0).tag($0) }
            }
        }
        Section("File") {
            attachedFileRow
            Button { importing = true } label: { Label(draft.file.isEmpty ? "Choose a file (PDF)" : "Choose a different file", systemImage: "paperclip") }
        }
    }

    @ViewBuilder private var updateDocumentFields: some View {
        Section("Download to replace") {
            Picker("Download", selection: $draft.target) {
                Text("Choose…").tag("")
                ForEach(summary?.documents ?? []) { d in
                    Text("\(d.label) (\(d.files.map(\.label).joined(separator: ", ")))").tag(d.id)
                }
            }
            .pickerStyle(.navigationLink)
        }
        Section {
            attachedFileRow
            Button { importing = true } label: { Label(draft.file.isEmpty ? "Choose the new file" : "Choose a different file", systemImage: "paperclip") }
        } header: {
            Text("New file")
        } footer: {
            Text("The new file keeps the same web address, so old links still work.")
        }
    }

    // MARK: Steps

    private func setUp() {
        if kind == .addDocument && draft.group.isEmpty { draft.group = summary?.documentGroups.first ?? "Documents" }
        if (kind == .addPerformance) && draft.date.isEmpty { draft.date = Date().isoDay }
        if kind == .editText, let b = summary?.textBlocks.first(where: { $0.id == draft.target }) {
            textPage = b.page
            if draft.text.isEmpty { draft.text = b.inner }
        }
    }

    private func preview() {
        draft.programme = draft.programme.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        do {
            let r = try studio.apply(draft, attachments: attachments)
            if r.errors.isEmpty {
                problems = []
                result = r
                showPreview = true
            } else {
                problems = r.errors
            }
        } catch {
            problems = [error.localizedDescription]
        }
    }
}
