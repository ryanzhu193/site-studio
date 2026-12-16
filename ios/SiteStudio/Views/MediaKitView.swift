import SwiftUI
import PDFKit

// Media kit: edit a biography and the app rebuilds its Word file and PDF
// in the same layout, and updates the word count on the Media Kit page.
struct MediaKitView: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        List {
            Section {
                if studio.site == nil {
                    ProgressView()
                } else if studio.kitBios.isEmpty {
                    Text("No biographies with both a Word file and a PDF were found on the Media Kit page.").foregroundStyle(Theme.soft)
                }
                ForEach(studio.kitBios) { bio in
                    NavigationLink { BioEditorView(bio: bio) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(bio.label)
                            Text("\(bio.pdf) · \(bio.docx)").font(.caption).foregroundStyle(Theme.soft)
                        }
                    }
                }
            } header: { Text("Biographies") } footer: {
                Text("Edit the text and the app makes the new Word file and PDF for you, in the same look as now. The About page has its own text and isn't changed.")
            }
            if let kit = studio.repertoireKit {
                Section {
                    NavigationLink { RepertoireEditorView() } label: { Text("Edit the repertoire") }
                    NavigationLink { RepertoireRebuildView(kit: kit) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Rebuild from the Repertoire page")
                            Text("\(kit.pdf) · \(kit.docx)").font(.caption).foregroundStyle(Theme.soft)
                        }
                    }
                } header: { Text("Repertoire list") } footer: {
                    Text("Editing the repertoire here changes the Repertoire page and rebuilds the PDF and Word file to match. Use Rebuild if the page was changed some other way.")
                }
            }
        }
        .studioBackground()
        .navigationTitle("Media kit")
        .navigationBarTitleDisplayMode(.inline)
        .task { await studio.loadSite() }
    }
}

struct BioEditorView: View {
    @EnvironmentObject var studio: Studio
    @Environment(\.dismiss) private var dismiss
    let bio: KitBio

    @State private var docx: String?
    @State private var original: [String] = []
    @State private var paras: [Para] = []
    private var paragraphs: [String] { paras.map(\.text) }

    struct Para: Identifiable { let id = UUID(); var text: String }
    @State private var draft: BioDraft?
    @State private var showPDF = false
    @State private var status: String?
    @State private var errorText: String?
    @State private var saved: PullRequest?

    private var changed: Bool { paragraphs.map(trimmed) != original }
    private func trimmed(_ s: String) -> String { s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }

    var body: some View {
        List {
            if docx == nil && errorText == nil {
                Section { HStack { ProgressView(); Text("Downloading the Word file…") } }
            }
            if docx != nil {
                Section {
                    Text("\(studio.countWords(paragraphs)) words").font(.headline)
                    if changed { Text("Was \(studio.countWords(original)) words.").font(.caption).foregroundStyle(Theme.soft) }
                }
                ForEach(Array(paras.enumerated()), id: \.element.id) { i, para in
                    Section {
                        TextEditor(text: Binding(get: { para.text }, set: { new in
                            if let k = paras.firstIndex(where: { $0.id == para.id }) { paras[k].text = new }
                        }))
                            .frame(minHeight: 120)
                            .scrollContentBackground(.hidden)
                    } header: {
                        HStack {
                            Text("Paragraph \(i + 1)")
                            Spacer()
                            if paras.count > 1 {
                                Button(role: .destructive) { paras.removeAll { $0.id == para.id } } label: { Image(systemName: "trash") }
                                    .accessibilityLabel("Remove paragraph \(i + 1)")
                            }
                        }
                    }
                }
                Section {
                    Button { paras.append(Para(text: "")) } label: { Label("Add a paragraph", systemImage: "plus") }
                    if changed { Button("Undo my edits") { paras = original.map { Para(text: $0) } } }
                }
                Section {
                    Button("Preview the new PDF") { build() }
                        .buttonStyle(PillButtonStyle())
                        .disabled(!changed || status != nil)
                } footer: {
                    Text("Nothing goes live yet. You'll see the PDF first, then save it as a proposed change to publish from the Website tab.")
                }
            }
            if let status { Section { HStack { ProgressView(); Text(status) } } }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            if let saved {
                Section {
                    Label("Saved as a proposed change.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Link("Open it on GitHub", destination: saved.url)
                } footer: { Text("Publish it from the Website tab when you're ready.") }
            }
        }
        .studioBackground()
        .navigationTitle(bio.label)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .sheet(isPresented: $showPDF) {
            if let draft {
                NavigationStack {
                    VStack(spacing: 0) {
                        PDFPreview(data: draft.pdf)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(draft.update.title).font(.subheadline.weight(.semibold))
                            Text("Saves the new PDF and Word file under the same names, so existing links keep working\(draft.mediaKitHTML == nil ? "." : ", and changes the Media Kit page to say \(draft.update.words) words.")")
                                .font(.caption).foregroundStyle(Theme.soft)
                            Button("Save as a proposed change") { save(draft) }
                                .buttonStyle(PillButtonStyle())
                                .frame(maxWidth: .infinity)
                        }
                        .padding()
                    }
                    .navigationTitle("New PDF")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Back") { showPDF = false } } }
                }
            }
        }
    }

    private func load() async {
        guard docx == nil else { return }
        do {
            let (file, text) = try await studio.loadBio(bio)
            original = text.paragraphs
            paras = text.paragraphs.map { Para(text: $0) }
            docx = file
        } catch { errorText = error.localizedDescription }
    }

    private func build() {
        guard let docx else { return }
        Task {
            status = "Making the PDF"
            defer { status = nil }
            do {
                draft = try await studio.makeBioDraft(bio, docx: docx, paragraphs: paragraphs)
                errorText = nil
                showPDF = true
            } catch { errorText = error.localizedDescription }
        }
    }

    private func save(_ draft: BioDraft) {
        showPDF = false
        Task {
            do {
                saved = try await studio.proposeBio(draft) { s in Task { @MainActor in status = s } }
                status = nil
                original = paragraphs.map(trimmed)
            } catch {
                status = nil
                errorText = error.localizedDescription
            }
        }
    }
}

struct PDFPreview: UIViewRepresentable {
    var data: Data
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.backgroundColor = .secondarySystemBackground
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        view.document = PDFDocument(data: data)
    }
}

// Rebuilds the Repertoire List PDF and Word file from the live Repertoire page.
struct RepertoireRebuildView: View {
    @EnvironmentObject var studio: Studio
    let kit: KitFile
    @State private var draft: RepertoireDraft?
    @State private var status: String?
    @State private var errorText: String?
    @State private var saved: PullRequest?

    var body: some View {
        VStack(spacing: 0) {
            if let draft {
                PDFPreview(data: draft.pdf)
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(draft.update.composers) composers, \(draft.update.works) works, in the same layout as now.")
                        .font(.subheadline)
                    if let saved {
                        Label("Saved as a proposed change.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Link("Open it on GitHub", destination: saved.url)
                    } else {
                        Button("Save as a proposed change") { save(draft) }
                            .buttonStyle(PillButtonStyle())
                            .frame(maxWidth: .infinity)
                            .disabled(status != nil)
                    }
                    if let status { HStack { ProgressView(); Text(status).font(.footnote) } }
                    if let errorText { Text(errorText).font(.footnote).foregroundStyle(.red) }
                }
                .padding()
            } else if let errorText {
                Text(errorText).foregroundStyle(.red).padding()
                Spacer()
            } else {
                Spacer()
                HStack { ProgressView(); Text(status ?? "Rebuilding the repertoire list…") }
                Spacer()
            }
        }
        .studioBackground()
        .navigationTitle("Repertoire list")
        .navigationBarTitleDisplayMode(.inline)
        .task { await build() }
    }

    private func build() async {
        guard draft == nil else { return }
        await studio.loadSite(force: true)
        guard let page = studio.site?.text["repertoire.html"] else { errorText = "The Repertoire page wasn't found."; return }
        do { draft = try await studio.rebuildRepertoire(page: page) } catch { errorText = error.localizedDescription }
    }

    private func save(_ draft: RepertoireDraft) {
        Task {
            do {
                saved = try await studio.proposeRepertoire(draft) { s in Task { @MainActor in status = s } }
            } catch { errorText = error.localizedDescription }
            status = nil
        }
    }
}
