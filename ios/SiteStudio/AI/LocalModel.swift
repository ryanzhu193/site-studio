import Foundation
import UIKit
#if canImport(llama)
import llama
#endif

// A small AI model that Ryan downloads once and that then runs entirely on the device,
// using its processor (CPU). Made for the iPad, which has no Apple Intelligence.
// It is slower than Apple's model, but free, private and works offline.
enum LocalModelInfo {
    static let displayName = "Qwen 2.5 (1.5B), about 1.1 GB"
    static let url = URL(string: "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf")!
    static let minimumBytes: Int64 = 900_000_000

    static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("site-studio-model.gguf")
    }

    static var isDownloaded: Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        return size >= minimumBytes
    }

    static var isBuiltIn: Bool {
        #if canImport(llama)
        return true
        #else
        return false
        #endif
    }
}

// Downloads the model file, showing progress.
@MainActor
final class LocalModelStore: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var progress: Double?
    @Published var error: String?
    @Published var isDownloaded = LocalModelInfo.isDownloaded

    private var session: URLSession?
    private var task: URLSessionDownloadTask?

    func download() {
        guard task == nil else { return }
        error = nil
        progress = 0
        UIApplication.shared.isIdleTimerDisabled = true // keep the screen on while downloading
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        self.session = session
        task = session.downloadTask(with: LocalModelInfo.url)
        task?.resume()
    }

    func cancel() {
        task?.cancel()
        finish()
    }

    func delete() {
        try? FileManager.default.removeItem(at: LocalModelInfo.fileURL)
        isDownloaded = false
        LocalEngine.shared.unload()
    }

    private func finish() {
        task = nil
        progress = nil
        session?.finishTasksAndInvalidate()
        session = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let fraction = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        MainActor.assumeIsolated { self.progress = fraction }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file disappears when this function returns, so move it now.
        let target = LocalModelInfo.fileURL
        try? FileManager.default.removeItem(at: target)
        var moveError: Error?
        do {
            try FileManager.default.moveItem(at: location, to: target)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var t = target
            try? t.setResourceValues(values)
        } catch { moveError = error }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        MainActor.assumeIsolated {
            if let moveError { self.error = "Couldn't save the AI: \(moveError.localizedDescription)" }
            else if status >= 400 || !LocalModelInfo.isDownloaded {
                try? FileManager.default.removeItem(at: target)
                self.error = "The download didn't finish properly (error \(status)). Please try again on Wi-Fi."
            }
            self.isDownloaded = LocalModelInfo.isDownloaded
            self.finish()
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, (error as NSError).code != NSURLErrorCancelled else { return }
        MainActor.assumeIsolated {
            self.error = "The download stopped: \(error.localizedDescription) Tap Download to try again."
            self.finish()
        }
    }
}

// Runs the downloaded model. One request at a time, away from the screen's thread.
final class LocalEngine: @unchecked Sendable {
    static let shared = LocalEngine()
    private let queue = DispatchQueue(label: "local-ai", qos: .userInitiated)

    #if canImport(llama)
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private static var backendReady = false
    #endif

    func unload() {
        queue.async {
            #if canImport(llama)
            if let c = self.context { llama_free(c) }
            if let m = self.model { llama_model_free(m) }
            self.context = nil
            self.model = nil
            #endif
        }
    }

    /// Generates text after the prompt. With a grammar, the answer is forced into that shape.
    func generate(system: String, user: String, grammar: String?, maxTokens: Int) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try self.run(system: system, user: user, grammar: grammar, maxTokens: maxTokens)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func run(system: String, user: String, grammar: String?, maxTokens: Int) throws -> String {
        #if canImport(llama)
        try load()
        guard let model, let context, let vocab = llama_model_get_vocab(model) else { throw StudioError("The on-device AI didn't start.") }
        llama_memory_clear(llama_get_memory(context), true)

        // Qwen's chat format.
        let prompt = "<|im_start|>system\n\(system)<|im_end|>\n<|im_start|>user\n\(user)<|im_end|>\n<|im_start|>assistant\n"
        var tokens = [llama_token](repeating: 0, count: prompt.utf8.count + 16)
        let count = llama_tokenize(vocab, prompt, Int32(prompt.utf8.count), &tokens, Int32(tokens.count), true, true)
        guard count > 0 else { throw StudioError("The on-device AI couldn't read the request.") }
        tokens = Array(tokens.prefix(Int(count)))
        let room = Int(llama_n_ctx(context)) - maxTokens
        guard tokens.count < room else {
            throw StudioError("This request is too long for the on-device AI. Use a form, or turn on Google Gemini for it.")
        }

        // Read the prompt in chunks.
        let chunk = 256
        var start = 0
        while start < tokens.count {
            let end = min(start + chunk, tokens.count)
            var part = Array(tokens[start..<end])
            let rc = part.withUnsafeMutableBufferPointer { buf in
                llama_decode(context, llama_batch_get_one(buf.baseAddress, Int32(buf.count)))
            }
            guard rc == 0 else { throw StudioError("The on-device AI stopped while reading (code \(rc)).") }
            start = end
        }

        guard let chain = llama_sampler_chain_init(llama_sampler_chain_default_params()) else { throw StudioError("The on-device AI didn't start.") }
        defer { llama_sampler_free(chain) }
        if let grammar {
            guard let g = llama_sampler_init_grammar(vocab, grammar, "root") else { throw StudioError("The on-device AI's answer form is invalid.") }
            llama_sampler_chain_add(chain, g)
        }
        llama_sampler_chain_add(chain, llama_sampler_init_greedy())

        var bytes: [UInt8] = []
        var piece = [CChar](repeating: 0, count: 256)
        for _ in 0..<maxTokens {
            var next = llama_sampler_sample(chain, context, -1)
            if llama_vocab_is_eog(vocab, next) { break }
            let n = llama_token_to_piece(vocab, next, &piece, Int32(piece.count), 0, false)
            if n > 0 { bytes.append(contentsOf: piece.prefix(Int(n)).map { UInt8(bitPattern: $0) }) }
            let rc = llama_decode(context, llama_batch_get_one(&next, 1))
            guard rc == 0 else { throw StudioError("The on-device AI stopped while answering (code \(rc)).") }
        }
        return String(decoding: bytes, as: UTF8.self)
        #else
        throw StudioError("This version of the app was built without the on-device AI.")
        #endif
    }

    #if canImport(llama)
    private func load() throws {
        if context != nil { return }
        guard LocalModelInfo.isDownloaded else { throw StudioError("Download the on-device AI in Settings first.") }
        if !Self.backendReady { llama_backend_init(); Self.backendReady = true }
        var mp = llama_model_default_params()
        mp.n_gpu_layers = 0 // the processor only: older iPad graphics chips aren't supported
        guard let m = llama_model_load_from_file(LocalModelInfo.fileURL.path, mp) else {
            throw StudioError("The on-device AI file couldn't be opened. Delete it in Settings and download it again.")
        }
        var cp = llama_context_default_params()
        cp.n_ctx = 4096
        cp.n_batch = 256
        cp.n_ubatch = 256
        let threads = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        cp.n_threads = threads
        cp.n_threads_batch = threads
        cp.offload_kqv = false
        cp.op_offload = false
        guard let c = llama_init_from_model(m, cp) else {
            llama_model_free(m)
            throw StudioError("There isn't enough free memory for the on-device AI. Close other apps and try again.")
        }
        model = m
        context = c
    }
    #endif
}

struct LocalInterpreter: Interpreter {
    var name: String { "On-device AI (downloaded)" }

    /// A grammar (action.gbnf) that forces the answer into exactly the form's fields, as JSON.
    /// Tested with llama.cpp's grammar checker; keep its list of kinds in step with ActionKind.
    static let actionGrammar: String = {
        guard let url = Bundle.main.url(forResource: "action", withExtension: "gbnf"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }()

    func interpret(request: String, brief: String, today: String, attachments: [Attachment]) async throws -> ActionDraft {
        let system = Prompts.instructions + " Kinds: " + Prompts.kinds + ", unsupported. Answer with the JSON form only."
        let text = try await LocalEngine.shared.generate(system: system,
                                                         user: Prompts.request(request, brief: brief, today: today, attachments: attachments),
                                                         grammar: Self.actionGrammar.isEmpty ? nil : Self.actionGrammar, maxTokens: 400)
        guard let data = text.data(using: .utf8), var draft = try? JSONDecoder().decode(ActionDraft.self, from: data) else {
            throw StudioError("The on-device AI's answer came back garbled. Please try again, or choose a change from the list.")
        }
        if draft.label.isEmpty { draft.label = draft.title }
        return draft
    }

    func rewrite(text: String, instruction: String) async throws -> String {
        let out = try await LocalEngine.shared.generate(system: Prompts.rewriteInstructions,
                                                        user: "TEXT: \(text)\n\nINSTRUCTION: \(instruction)",
                                                        grammar: nil, maxTokens: 500)
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? text : trimmed
    }
}
