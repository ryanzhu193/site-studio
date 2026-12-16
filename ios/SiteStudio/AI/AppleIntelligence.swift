import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// Apple's on-device AI (Apple Intelligence). Free, private, works offline.
// Needs iOS 26 or later on a device that supports Apple Intelligence (iPhone 15 Pro or newer, M-chip iPads).
enum AppleAI {
    /// nil when it's ready; otherwise a plain-English reason it can't be used.
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return nil
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible: return "This device doesn't support Apple Intelligence."
                case .appleIntelligenceNotEnabled: return "Apple Intelligence is turned off. Turn it on in Settings, then Apple Intelligence & Siri."
                case .modelNotReady: return "Apple Intelligence is still downloading. Try again later."
                @unknown default: return "Apple Intelligence isn't available right now."
                }
            @unknown default:
                return "Apple Intelligence isn't available right now."
            }
        }
        return "Apple Intelligence needs iOS 26 or later."
        #else
        return "This version of the app was built without Apple Intelligence."
        #endif
    }

    static var isAvailable: Bool { unavailableReason == nil }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
enum GenKind {
    case addPerformance, editPerformance, removePerformance, movePastPerformances
    case addRecording, removeRecording
    case editText, replacePhoto
    case addDocument, updateDocument
    case unsupported
}

@available(iOS 26.0, *)
@Generable
struct GenAction {
    var kind: GenKind
    @Guide(description: "Id copied from the lists, or empty")
    var target: String
    @Guide(description: "YYYY-MM-DD, or empty")
    var date: String
    var city: String
    var venue: String
    @Guide(description: "Pieces in order", .maximumCount(16))
    var programme: [String]
    @Guide(description: "Orchestra & Conductor, or empty")
    var ensemble: String
    @Guide(description: "Ticket or YouTube link, or empty")
    var link: String
    @Guide(description: "Video title or download name, or empty")
    var title: String
    @Guide(description: "Composers in the video, or empty")
    var composers: String
    @Guide(description: "For text changes: what to change")
    var instruction: String
    @Guide(description: "Attached file name to use, or empty")
    var file: String
    @Guide(description: "Media kit section, or empty")
    var group: String
    @Guide(description: "Short note for Ryan, or empty")
    var note: String
}

@available(iOS 26.0, *)
@Generable
struct GenText {
    @Guide(description: "The new text")
    var text: String
}

@available(iOS 26.0, *)
struct AppleInterpreter: Interpreter {
    var name: String { "Apple Intelligence" }

    func interpret(request: String, brief: String, today: String, attachments: [Attachment]) async throws -> ActionDraft {
        let session = LanguageModelSession(instructions: Prompts.instructions)
        do {
            let prompt = Prompts.request(request, brief: brief, today: today, attachments: attachments)
            let response = try await session.respond(to: prompt, generating: GenAction.self)
            return Self.draft(from: response.content)
        } catch let error as LanguageModelSession.GenerationError {
            throw StudioError(Self.explain(error))
        }
    }

    func rewrite(text: String, instruction: String) async throws -> String {
        let session = LanguageModelSession(instructions: Prompts.rewriteInstructions)
        do {
            let response = try await session.respond(to: "TEXT: \(text)\n\nINSTRUCTION: \(instruction)", generating: GenText.self)
            return response.content.text
        } catch let error as LanguageModelSession.GenerationError {
            throw StudioError(Self.explain(error))
        }
    }

    static func draft(from g: GenAction) -> ActionDraft {
        var d = ActionDraft()
        d.kind = String(describing: g.kind)
        d.target = g.target
        d.date = g.date
        d.city = g.city
        d.venue = g.venue
        d.programme = g.programme
        d.ensemble = g.ensemble
        if g.kind == .addRecording { d.url = g.link } else { d.ticketsUrl = g.link }
        d.title = g.title
        d.label = g.title
        d.subtitle = g.composers
        d.instruction = g.instruction
        d.file = g.file
        d.group = g.group
        d.note = g.note
        return d
    }

    static func explain(_ error: LanguageModelSession.GenerationError) -> String {
        switch error {
        case .exceededContextWindowSize:
            return "That was too much for the on-device AI to read at once. Try a shorter request, or choose the change from the list."
        case .guardrailViolation:
            return "Apple's AI declined this request. Try wording it differently, or choose the change from the list."
        case .unsupportedLanguageOrLocale:
            return "Apple's AI doesn't support this language setting yet."
        default:
            return "Apple's AI couldn't understand that. Try again, or choose the change from the list."
        }
    }
}
#endif
