import SwiftUI

// Edit the Repertoire page as lists: sections, composers, works and their movements.
// Saving goes through the usual preview, and the Repertoire List PDF and Word file
// are rebuilt to match.
struct RepertoireEditorView: View {
    @EnvironmentObject var studio: Studio
    @State private var sections: [RepSection] = []
    @State private var original: [RepSection] = []
    @State private var loaded = false
    @State private var errorText: String?
    @State private var result: ApplyResult?
    @State private var showPreview = false
    @State private var newComposer: [UUID: String] = [:]

    private var changed: Bool { strip(sections) != strip(original) }

    var body: some View {
        List {
            if !loaded { Section { ProgressView() } }
            ForEach($sections) { $section in
                Section {
                    ForEach($section.composers) { $composer in
                        NavigationLink { ComposerEditorView(composer: $composer) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(composer.name.isEmpty ? "New composer" : composer.name)
                                Text(composer.works.count == 1 ? "1 work" : "\(composer.works.count) works")
                                    .font(.caption).foregroundStyle(Theme.soft)
                            }
                        }
                    }
                    .onDelete { section.composers.remove(atOffsets: $0) }
                    .onMove { section.composers.move(fromOffsets: $0, toOffset: $1) }
                    HStack {
                        TextField("Add a composer (full name)", text: Binding(get: { newComposer[section.id] ?? "" }, set: { newComposer[section.id] = $0 }))
                        Button("Add") { addComposer(to: section.id) }
                            .disabled((newComposer[section.id] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: { Text(section.name) }
            }
            if loaded {
                Section {
                    Button("Preview changes") { preview() }
                        .buttonStyle(PillButtonStyle())
                        .disabled(!changed)
                    if changed { Button("Undo my edits") { sections = original } }
                } footer: {
                    Text("Swipe left on a composer to remove them, or tap Edit to reorder. When you save, the Repertoire List PDF and Word file in the media kit are rebuilt to match.")
                }
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
        }
        .studioBackground()
        .navigationTitle("Repertoire")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .navigationDestination(isPresented: $showPreview) {
            if let result {
                PreviewView(draft: draft, result: result, attachments: [], request: "Edited the repertoire list", onFinished: { showPreview = false; Task { await load(force: true) } })
            }
        }
        .task { await load(force: false) }
    }

    private var draft: ActionDraft { var d = ActionDraft(); d.kind = "editRepertoire"; return d }

    /// Compares content only (ids differ between reads).
    private func strip(_ s: [RepSection]) -> String {
        s.map { sec in sec.name + "|" + sec.composers.map { c in c.name + "{" + c.works.map { w in w.title + "[" + w.subs.map { ($0.book ? "#" : "") + $0.text }.joined(separator: ";") + "]" }.joined(separator: ",") + "}" }.joined() }.joined(separator: "\n")
    }

    private func load(force: Bool) async {
        if loaded && !force { return }
        await studio.loadSite(force: force)
        do {
            sections = try studio.repertoireSections()
            original = sections
            errorText = nil
        } catch { errorText = error.localizedDescription }
        loaded = true
    }

    private func addComposer(to id: UUID) {
        guard let i = sections.firstIndex(where: { $0.id == id }) else { return }
        let name = (newComposer[id] ?? "").trimmingCharacters(in: .whitespaces)
        studio.insertComposer(RepComposer(name: name, works: [RepWork(title: "", subs: [])]), into: &sections[i].composers)
        newComposer[id] = ""
    }

    private func preview() {
        do {
            result = try studio.repertoireResult(sections)
            errorText = nil
            showPreview = true
        } catch { errorText = error.localizedDescription }
    }
}

struct ComposerEditorView: View {
    @Binding var composer: RepComposer

    var body: some View {
        List {
            Section("Composer") {
                TextField("Full name", text: $composer.name)
            }
            ForEach($composer.works) { $work in
                Section {
                    TextField("Work, e.g. Ballade No. 1 in G minor, Op. 23", text: $work.title, axis: .vertical)
                    ForEach($work.subs) { $sub in
                        HStack {
                            TextField("Movement or piece", text: $sub.text, axis: .vertical)
                                .font(sub.book ? .body.bold() : .body)
                                .padding(.leading, 16)
                            Button { sub.book.toggle() } label: {
                                Image(systemName: sub.book ? "bold" : "textformat")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(sub.book ? "Book heading (tap for a normal line)" : "Normal line (tap for a book heading)")
                        }
                    }
                    .onDelete { work.subs.remove(atOffsets: $0) }
                    Button { work.subs.append(RepSub(text: "", book: false)) } label: {
                        Label("Add a movement or piece under it", systemImage: "plus").font(.footnote)
                    }
                    .buttonStyle(.borderless)
                    Button(role: .destructive) {
                        composer.works.removeAll { $0.id == work.id }
                    } label: { Label("Remove this work", systemImage: "trash").font(.footnote) }
                    .buttonStyle(.borderless)
                }
            }
            Section {
                Button { composer.works.append(RepWork(title: "", subs: [])) } label: { Label("Add a work", systemImage: "plus") }
            } footer: {
                Text("Write titles the way the page already does. Empty lines are left out. The bold button marks a heading such as \"Book I\".")
            }
        }
        .studioBackground()
        .navigationTitle(composer.name.isEmpty ? "New composer" : composer.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
