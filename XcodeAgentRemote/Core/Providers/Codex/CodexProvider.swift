import Foundation

nonisolated enum CodexProvider {}

nonisolated extension CodexProvider: AgentProvider {
    static let agent = "codex"
    static let displayName = "Codex"
    static let storedProviderIdentifier = "gms"
    static let modelIdentifier = "codex"
    static let configDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Developer/Xcode/CodingAssistant/codex")

    /// A temporary chat id until thread/start returns Codex's own UUIDv7.
    static func newSessionID() -> String { UUID().uuidString.lowercased() }

    static func transcriptFile(sessionID: String) throws(XcodeChatError) -> URL {
        for directory in ["sessions", "archived_sessions"] {
            guard let files = FileManager.default.enumerator(
                at: configDirectory.appending(path: directory),
                includingPropertiesForKeys: nil
            ) else { continue }
            for case let file as URL in files where file.pathExtension == "jsonl" {
                if file.lastPathComponent.lowercased().hasSuffix("-\(sessionID.lowercased()).jsonl") {
                    return file
                }
            }
        }
        throw .transcriptMissing(sessionID: sessionID)
    }

    static func workingDirectory(sessionID: String) -> URL? {
        guard let file = try? transcriptFile(sessionID: sessionID),
              let data = try? Data(contentsOf: file) else { return nil }
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let entry = try? JSONDecoder().decode(JSONValue.self, from: Data(line)),
                  entry[codex: "type"] == .string("session_meta"),
                  let cwd = entry[codex: "payload"][codex: "cwd"].codexString else { continue }
            return URL(filePath: cwd, directoryHint: .isDirectory)
        }
        return nil
    }

    static func selectedModel(sessionID: String) -> AgentModel? {
        guard let file = try? transcriptFile(sessionID: sessionID),
              let data = try? Data(contentsOf: file) else { return nil }
        return selectedModel(in: data, models: AgentProviders.info(for: id).models)
    }

    static func selectedModel(in data: Data, models: [AgentModel]) -> AgentModel? {
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let entry = try? JSONDecoder().decode(JSONValue.self, from: Data(line)),
                  entry[codex: "type"] == .string("turn_context"),
                  let model = entry[codex: "payload"][codex: "model"].codexString else { continue }
            return models.first { $0.id == model || $0.resolvedModel == model }
        }
        return nil
    }

    static func alwaysWaitsForUser(_ toolUse: ChatEvent.ToolUse) -> Bool {
        ["request_user_input", "request_user_input_async"].contains(toolUse.name)
    }

    static func isSameCall(_ toolUse: ChatEvent.ToolUse, _ other: ChatEvent.ToolUse) -> Bool {
        guard toolUse.name == other.name else { return false }
        switch toolUse.name {
        case "exec_command":
            return toolUse.input["command"] == other.input["command"]
                && toolUse.input["cwd"] == other.input["cwd"]
        case "request_user_input", "request_user_input_async":
            return questions(toolUse).map(\.question) == questions(other).map(\.question)
        default:
            return toolUse.input.filter { $0.key != "description" }
                == other.input.filter { $0.key != "description" }
        }
    }

    static func questions(_ toolUse: ChatEvent.ToolUse) -> [ChatEvent.UserRequest.Question] {
        (toolUse.input["questions"]?.codexArray ?? []).map { question in
            .init(
                question: question[codex: "question"].codexString
                    ?? question[codex: "title"].codexString ?? "",
                header: question[codex: "header"].codexString,
                options: question[codex: "options"].codexArray.map { option in
                    .init(label: option.codexString ?? option[codex: "label"].codexString ?? "",
                          description: option[codex: "description"].codexString)
                },
                multiSelect: false)
        }
    }
}
