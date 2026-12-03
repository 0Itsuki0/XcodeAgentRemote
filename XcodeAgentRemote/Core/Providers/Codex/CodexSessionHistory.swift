import Foundation
import Synchronization

nonisolated extension CodexProvider {
    static func remember(_ event: ChatEvent, sessionID: String, turnID: String) {
        remembered.withLock { sessions in
            let key = sessionID.lowercased()
            if sessions[key]?.contains(where: { $0.id == turnID }) != true {
                sessions[key, default: []].append(RememberedTurn(id: turnID, events: []))
            }
            guard let index = sessions[key]?.firstIndex(where: { $0.id == turnID }) else { return }
            switch event {
            case .toolUse(let toolUse):
                sessions[key]![index].toolUses[toolUse.id] = toolUse
            case .userRequest(let request):
                sessions[key]![index].events.removeAll {
                    if case .toolUse(let use) = $0 { use.id == request.toolUseID } else { false }
                }
            case .toolResult(let result):
                let answer = sessions[key]![index].events.compactMap { event -> ChatEvent.UserResponse? in
                    if case .userResponse(let answer) = event, answer.toolUseID == result.toolUseID { answer } else { nil }
                }.last
                if let answer, !answer.isAllowedPermission { return }
            default: break
            }
            sessions[key]![index].events.append(event)
        }
    }

    static func history(sessionID: String) throws -> [ChatEvent] {
        let cached = remembered.withLock { $0[sessionID.lowercased()] ?? [] }
        let file = try transcriptFile(sessionID: sessionID)
        let turns = parseHistory(try Data(contentsOf: file))
        let nativeIDs = Set(turns.map(\.id))
        let combined = turns.map { turn in cached.first { $0.id == turn.id } ?? turn }
            + cached.filter { !nativeIDs.contains($0.id) }
        return historyEvents(combined)
    }

    /// An unanswered call from a previous turn is historical, not an actionable request. Codex can resume
    /// with the answer as a new user message without writing a result for the interrupted question.
    static func historyEvents(_ turns: [RememberedTurn]) -> [ChatEvent] {
        let settled = Set(turns.flatMap(\.events).compactMap { event -> String? in
            switch event {
            case .toolResult(let result): result.toolUseID
            case .userResponse(let response): response.toolUseID
            default: nil
            }
        })
        return turns.enumerated().flatMap { index, turn in
            turn.events.map { event in
                if index < turns.count - 1, case .userRequest(let request) = event,
                   !settled.contains(request.toolUseID), let use = turn.toolUses[request.toolUseID] {
                    return .toolUse(use)
                }
                return event
            }
        }
    }

    /// User-authored response items and legacy user_message events exclude injected environment/developer messages.
    /// response_item supplies assistant text and canonical function/custom tool calls without double-counting events.
    static func parseHistory(_ data: Data) -> [RememberedTurn] {
        var turns: [RememberedTurn] = []
        var current = RememberedTurn(id: "", events: [])
        var canonicalUserMessage: String?
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let entry = try? JSONDecoder().decode(JSONValue.self, from: Data(line)) else { continue }
            let payload = entry[codex: "payload"]
            if entry[codex: "type"] == .string("event_msg") {
                if payload[codex: "type"] == .string("task_started") {
                    if !current.events.isEmpty { turns.append(current) }
                    current = RememberedTurn(id: payload[codex: "turn_id"].codexString ?? "", events: [])
                    canonicalUserMessage = nil
                } else if payload[codex: "type"] == .string("user_message"),
                          let text = payload[codex: "message"].codexString {
                    if canonicalUserMessage != text { current.events.append(.userMessage(text)) }
                    canonicalUserMessage = nil
                }
                continue
            }
            guard entry[codex: "type"] == .string("response_item") else { continue }
            if payload[codex: "role"] == .string("user"),
               payload[codex: "internal_chat_message_metadata_passthrough"][codex: "content_item_kinds"]
                .codexArray.contains(.string("user.text")) {
                let text = contentText(payload[codex: "content"])
                current.events.append(.userMessage(text))
                canonicalUserMessage = text
            }
            for event in responseEvents(payload) {
                switch event {
                case .toolUse(let use):
                    current.toolUses[use.id] = use
                    if alwaysWaitsForUser(use) {
                        current.events.append(.userRequest(.questions(toolUseID: use.id, questions(use))))
                    } else {
                        current.events.append(event)
                    }
                case .toolResult(let result):
                    if let use = current.toolUses[result.toolUseID], alwaysWaitsForUser(use),
                       let answer = questionAnswer(result.output, to: use) {
                        current.events.append(.userResponse(answer))
                    } else {
                        current.events.append(event)
                    }
                default: current.events.append(event)
                }
            }
        }
        if !current.events.isEmpty { turns.append(current) }
        return turns
    }

    static func responseEvents(_ item: JSONValue) -> [ChatEvent] {
        switch item[codex: "type"].codexString {
        case "message" where item[codex: "role"] == .string("assistant"):
            let text = contentText(item[codex: "content"])
            return text.isEmpty ? [] : [.assistantMessage(text)]
        case "reasoning":
            let text = contentText(item[codex: "summary"])
            return text.isEmpty ? [] : [.intermediate(text)]
        case "function_call", "custom_tool_call":
            guard let id = item[codex: "call_id"].codexString,
                  let name = item[codex: "name"].codexString else { return [] }
            let input: [String: JSONValue]
            if let arguments = item[codex: "arguments"].codexString,
               let parsed = try? JSONDecoder().decode([String: JSONValue].self, from: Data(arguments.utf8)) {
                input = parsed
            } else {
                input = ["input": item[codex: "input"]]
            }
            return [.toolUse(.init(id: id, name: name, input: input))]
        case "function_call_output", "custom_tool_call_output":
            guard let id = item[codex: "call_id"].codexString else { return [] }
            let output = contentText(item[codex: "output"])
            return [.toolResult(.init(toolUseID: id, output: output,
                isError: output.hasPrefix("Script failed") || output.hasPrefix("Script error:")))]
        default: return []
        }
    }

    static func contentText(_ content: JSONValue) -> String {
        content.codexString ?? content.codexArray.compactMap { $0[codex: "text"].codexString }.joined(separator: "\n")
    }

    static func questionAnswer(_ output: String, to use: ChatEvent.ToolUse) -> ChatEvent.UserResponse? {
        guard let result = try? JSONDecoder().decode(JSONValue.self, from: Data(output.utf8)),
              case .object(let answers) = result[codex: "answers"] else { return nil }
        var chosen: [String: [String]] = [:]
        for question in use.input["questions"]?.codexArray ?? [] {
            guard let id = question[codex: "id"].codexString,
                  let text = question[codex: "question"].codexString else { continue }
            chosen[text] = answers[id]?[codex: "answers"].codexArray.compactMap(\.codexString) ?? []
        }
        return .questions(toolUseID: use.id, answers: chosen)
    }

    static func pendingToolUse(sessionID: String) -> ChatEvent.ToolUse? {
        guard let request = try? history(sessionID: sessionID).waitingForUser.last else { return nil }
        let cached = remembered.withLock { $0[sessionID.lowercased()] ?? [] }
        if let use = cached.reversed().compactMap({ $0.toolUses[request.toolUseID] }).first { return use }
        guard let file = try? transcriptFile(sessionID: sessionID), let data = try? Data(contentsOf: file) else { return nil }
        return parseHistory(data).reversed().compactMap { $0.toolUses[request.toolUseID] }.first
    }

    static func removeToolUse(_ toolUseID: String, sessionID: String) throws {
        remembered.withLock { sessions in
            let key = sessionID.lowercased()
            for index in (sessions[key] ?? []).indices {
                sessions[key]![index].events.removeAll { event in
                    switch event {
                    case .toolUse(let use): use.id == toolUseID
                    case .toolResult(let result): result.toolUseID == toolUseID
                    case .userRequest(let request): request.toolUseID == toolUseID
                    case .userResponse(let answer): answer.toolUseID == toolUseID
                    default: false
                    }
                }
                sessions[key]![index].toolUses[toolUseID] = nil
            }
        }
        PendingToolUses.remove(toolUseID, agent: agent)
    }

    static func removeStoppedResult(of toolUseID: String, sessionID: String) throws -> Bool {
        // A killed app-server leaves its request unanswered. Its enclosing code-mode call is a different call:
        // never delete that call's output or mistake a declined command for an interruption.
        false
    }

    static func replaceResumeInterruption(with answer: ChatEvent.UserResponse, prompt: String, sessionID: String) throws -> Bool {
        let replaced = remembered.withLock { sessions in
            let key = sessionID.lowercased()
            guard let turnIndex = sessions[key]?.firstIndex(where: { $0.events.contains {
                if case .userRequest(let request) = $0 { request.toolUseID == answer.toolUseID } else { false }
            } }) else { return false }
            guard let eventIndex = sessions[key]![turnIndex].events.firstIndex(where: {
                if case .userRequest(let request) = $0 { request.toolUseID == answer.toolUseID } else { false }
            }) else { return false }
            sessions[key]![turnIndex].events.insert(.userResponse(answer), at: eventIndex + 1)
            if let last = sessions[key]?.indices.last {
                sessions[key]![last].events.removeAll { $0 == .userMessage(prompt) }
            }
            return true
        }
        PendingToolUses.remove(answer.toolUseID, agent: agent)
        return replaced
    }
}
