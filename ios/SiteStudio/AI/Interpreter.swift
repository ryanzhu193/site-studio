import Foundation

// An "interpreter" turns Ryan's plain-English request into an ActionDraft
// (a filled-in form). The editing itself is always done by the tested engine.
protocol Interpreter {
    var name: String { get }
    func interpret(request: String, brief: String, today: String, attachments: [Attachment]) async throws -> ActionDraft
    /// Rewrites one short piece of text following Ryan's instruction.
    func rewrite(text: String, instruction: String) async throws -> String
}

enum Prompts {
    static let kinds = ActionKind.allCases.map(\.rawValue).joined(separator: ", ")

    static let instructions = """
    You fill in one form for a change to the website of Ryan Zhu, a concert pianist. \
    Choose the kind of change. For changes to something already on the site, copy its id exactly from the lists. \
    Never invent facts: leave a field empty when Ryan didn't give it. Dates are YYYY-MM-DD. \
    Each programme piece is "Composer: Title"; write sonatas as "Composer: Sonata, Op. 13 (Pathétique)" with no key. \
    An orchestra and conductor go in ensemble, as "Orchestra & Conductor". \
    For text changes, put what Ryan wants changed in instruction. \
    If the request can't be done with these kinds, use kind unsupported and explain briefly in note.
    """

    static func request(_ request: String, brief: String, today: String, attachments: [Attachment]) -> String {
        var s = "Today is \(today).\n\nWHAT IS ON THE SITE:\n\(brief)\n"
        if !attachments.isEmpty {
            s += "\nATTACHED FILES: " + attachments.map(\.name).joined(separator: ", ") + "\n"
        }
        s += "\nRYAN'S REQUEST: \(request)"
        return s
    }

    static let rewriteInstructions = """
    You edit one short piece of text on a pianist's website. Follow the instruction exactly and change nothing else. \
    Never invent facts. Keep simple tags such as <em> and <a href="..."> that are already there. Return only the new text.
    """
}

// Used when no AI is available: Ryan fills in the forms himself.
struct NoInterpreter: Interpreter {
    var name: String { "Forms only" }
    func interpret(request: String, brief: String, today: String, attachments: [Attachment]) async throws -> ActionDraft {
        throw StudioError("No AI is set up on this device. Choose a change from the list instead.")
    }
    func rewrite(text: String, instruction: String) async throws -> String {
        throw StudioError("No AI is set up on this device. Type the new text instead.")
    }
}
