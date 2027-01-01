import ArgumentParser
import BureauAgent
import BureauCLIKit
import BureauCore
import BureauKit
import Foundation

/// The same tools `bureau mcp` serves, for an agent that would rather run commands.
let agentCommands: [any ParsableCommand.Type] = {
    var all: [any ParsableCommand.Type] = [CatchUp.self, Start.self, Ask.self, AddProject.self, AddTodos.self, Tidy.self, Images.self, ToolCommand.self]
    #if canImport(CryptoKit)
    all.append(SkillsCommand.self)
    #endif
    return all + [MCPCommand.self]
}()

@MainActor
private func openOnlyAgent(_ common: Common) async throws -> AgentTools {
    guard let agent = try await openAgent(common, refreshes: false) else { throw CLIError.usage("That's for agents. Say which one with --agent <name>.") }
    return agent
}

/// Prints all of what a tool said, and fails if it did only part of what was asked.
func printAnswer(_ value: Value, json: Bool) {
    out(json ? JSONOutput.string(value) : Outline.text(value))
    if case .object(let f) = value, f["done"] == false { exit(1) }
}

/// What's piped in, for a command that needs it.
private func needsPiped(_ what: String) throws -> String {
    guard let text = pipedText(), !text.allSatisfy(\.isWhitespace) else { throw CLIError.usage("Pipe in \(what).") }
    return text
}

struct CatchUp: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(commandName: "catch-up", abstract: "What's waiting for you, the owner's rules, their Today and what changed. Start here.")
    @OptionGroup var common: Common

    @Option(help: "At a later check-in, the `next_since` of your last one: shows only what's new. Or 24h, 7d or a day.")
    var since: String?

    @MainActor func execute() async throws {
        var fields: Fields = [:]
        fields["since"] = since.map(Value.string)
        printAnswer(try await openOnlyAgent(common).call("catch_up", fields), json: common.json)
    }
}

struct Start: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(abstract: "Say you're working on a to-do you were given, or how it's going. Prints it in full, with the owner's reply.")
    @OptionGroup var common: Common

    @Argument(help: "The to-do's id.")
    var id: String

    @Argument(help: "One short line for the owner.")
    var progress: [String]

    @Flag(help: "Go on although another conversation of yours was at it just now.")
    var takeOver = false

    @MainActor func execute() async throws {
        var a: Fields = ["id": .string(id), "progress": .string(progress.joined(separator: " "))]
        if takeOver { a["take_over"] = true }
        printAnswer(try await openOnlyAgent(common).call("start_todo", a), json: common.json)
    }
}

struct Ask: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(abstract: "Ask the owner what you need to know to go on with a to-do. It notifies them; the answer comes in catch-up.")
    @OptionGroup var common: Common

    @Argument(help: "The to-do's id.")
    var id: String

    @Argument(help: "The question.")
    var question: [String]

    @MainActor func execute() async throws {
        printAnswer(try await openOnlyAgent(common).call("ask", ["id": .string(id), "question": .string(question.joined(separator: " "))]), json: common.json)
    }
}

private let format = """
    Pipe in Markdown, or JSON with the fields `bureau tool` shows:

    # Title
    What it's for.
    ## Heading
    - A to-do
      when: fri
      due: 2027-01-05
      repeat: every 2 weeks
      tags: errand, home
      A line of notes.
      - A step
    """

struct AddProject: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(commandName: "add-project", abstract: "Add a whole project in one go, from what's piped in.",
                                                    discussion: format + "\n\nIf it fails, run it again: nothing is added twice.")
    @OptionGroup var common: Common

    @Option(help: "The area to put it in, by name or id.")
    var area: String?

    @MainActor func execute() async throws {
        var fields = try ToDoText.read(needsPiped("the project"))
        if let area { fields["area"] = .string(area) }
        printAnswer(try await openOnlyAgent(common).call("add_project", fields), json: common.json)
    }
}

struct AddTodos: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(commandName: "add-todos", abstract: "Add several to-dos to a list that's there, from what's piped in.",
                                                    discussion: format + "\n\nWithout the title. If it fails, run it again: nothing is added twice.")
    @OptionGroup var common: Common

    @Option(help: "The project or area, by name or id. The Inbox without it.")
    var list: String?

    @MainActor func execute() async throws {
        var fields = try ToDoText.read(needsPiped("the to-dos"))
        if fields["title"] != nil { throw CLIError.usage("With a # title it's a project: use `bureau add-project`.") }
        if let list { fields["list"] = .string(list) }
        printAnswer(try await openOnlyAgent(common).call("add_todos", fields), json: common.json)
    }
}

struct Tidy: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(
        abstract: "Date, prioritize, tag and file one to-do. For several at once: `bureau tool tidy '{\"changes\": […]}'`.")
    @OptionGroup var common: Common

    @Argument(help: "The to-do's id.")
    var id: String

    @Option(help: "Day to do it, or anytime; \"\" clears it.")
    var when: String?

    @Option(help: "Day it's due; \"\" clears it.")
    var deadline: String?

    @Option(name: .customLong("tag"), help: "All its tags; repeat for more.")
    var tags: [String] = []

    @Option(name: .customLong("repeat"), help: "How it comes round, such as every 2 weeks on mon; \"\" stops it.")
    var repeats: String?

    @Option(help: "high, medium, low or none.")
    var priority: String?

    @Option(help: "Project or area to move it to, or inbox.")
    var list: String?

    @Option(help: "A heading in its project; \"\" takes it out of one.")
    var heading: String?

    @MainActor func execute() async throws {
        var change: Fields = ["id": .string(id)]
        for (key, value) in [("when", when), ("deadline", deadline), ("list", list), ("heading", heading), ("repeat", repeats), ("priority", priority)] { change[key] = value.map(Value.string) }
        if !tags.isEmpty { change["tags"] = .array(tags.map(Value.string)) }
        printAnswer(try await openOnlyAgent(common).call("tidy", ["changes": .array([.object(change)])]), json: common.json)
    }
}

struct Images: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(abstract: "Save the images in a note or to-do, or a handwritten page's picture, to a folder.")
    @OptionGroup var common: Common

    @Argument(help: "The note's or to-do's id.")
    var id: String

    @Option(help: "The folder to save them in.")
    var to: String

    @Option(help: "Start at this image, counting from 1.")
    var from: Int = 1

    @MainActor func execute() async throws {
        printAnswer(try await save(openOnlyAgent(common).answer("view_images", ["id": .string(id), "from": .int(Int64(from))]), to: to), json: common.json)
    }

    /// The answer with where each picture went. Never over a file that's there.
    static func save(_ answer: ToolAnswer, to folder: String) throws -> Value {
        guard !answer.pictures.isEmpty, case .object(var f) = answer.value else { return answer.value }
        let folder = URL(filePath: folder, directoryHint: .isDirectory)
        var files: [Value] = []
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for picture in answer.pictures {
                let end = ["image/png": "png", "image/gif": "gif", "image/webp": "webp"][picture.mime] ?? "jpg"
                var n = 1
                while FileManager.default.fileExists(atPath: folder.appending(path: "image-\(n).\(end)").path) { n += 1 }
                let file = folder.appending(path: "image-\(n).\(end)")
                try picture.data.write(to: file, options: .withoutOverwriting)
                files.append(.string(file.path))
            }
        } catch { throw CLIError.failure("The images couldn't be saved in that folder.") }
        f["files"] = .array(files)
        return .object(f)
    }

    private func save(_ answer: ToolAnswer, to folder: String) throws -> Value { try Self.save(answer, to: folder) }
}

struct ToolCommand: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(
        commandName: "tool", abstract: "Use any of the tools `bureau mcp` serves. Alone, lists those you may use.",
        discussion: "The arguments are a JSON object, given after the name or piped in with -. `bureau tool <name> --help-tool` shows what it takes.")
    @OptionGroup var common: Common

    @Argument(help: "The tool's name.")
    var name: String?

    @Argument(help: "Its arguments as JSON, or - to read them from what's piped in.")
    var arguments: String?

    @Flag(help: "Show what the tool takes instead of using it.")
    var helpTool = false

    @Option(help: "For view_images: the folder to save them in.")
    var to: String?

    @MainActor func execute() async throws {
        let agent = try await openOnlyAgent(common)
        guard let name, !helpTool else {
            let tools = try await agent.tools().filter { name == nil || $0.name == name }
            guard !tools.isEmpty else { throw CLIError(.notFound, "There's no such tool, or this agent may not use it.") }
            if common.json || name != nil { return out(JSONOutput.string(Value.array(tools.map { .object(["name": .string($0.name), "description": .string($0.description), "takes": $0.input]) }))) }
            return out(tools.map { "\($0.name): \($0.description)" }.joined(separator: "\n"))
        }
        guard try await agent.offers(name) else { throw CLIError(.notFound, "There's no such tool, or this agent may not use it. `bureau tool` lists them.") }
        if name == "view_images", to == nil { throw CLIError.usage("Say which folder to save them in with --to.") }
        let fields = try arguments.map { try ToDoText.json($0 == "-" ? needsPiped("the arguments") : $0) } ?? [:]
        let answer = try await agent.answer(name, fields)
        printAnswer(try to.map { try Images.save(answer, to: $0) } ?? answer.value, json: common.json)
    }
}
