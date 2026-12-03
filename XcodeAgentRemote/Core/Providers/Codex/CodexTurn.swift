import Foundation
import Synchronization

nonisolated extension CodexProvider {
    static let processIDs = Mutex<[String: Int32]>([:])

    static func runTurn(_ request: TurnRequest) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await runAgent(request, continuation: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func runAgent(
        _ request: TurnRequest,
        continuation: AsyncThrowingStream<ChatEvent, Error>.Continuation
    ) async throws {
        let state = ProcessState()
        let process = try CommandExecutor.runCommandStream(
            ["xcrun", "mcpbridge", "run-agent", "codex", "app-server",
             "-c", "mcp_servers.xcode-tools.command=\"/usr/bin/xcrun\"",
             "-c", "mcp_servers.xcode-tools.args=[\"mcpbridge\"]"],
            in: request.workingDirectory,
            onExit: { state.didExit($0) })
        defer {
            process.closeInput()
            processIDs.withLock { $0 = $0.filter { $0.value != process.processIdentifier } }
        }

        func send(_ message: RPCMessage) throws {
            process.writeLine(try JSONEncoder().encode(message))
        }
        func call(_ id: String, _ method: String, _ params: [String: JSONValue]) throws {
            try send(RPCMessage(id: .string(id), method: method, params: .object(params)))
        }

        try await withTaskCancellationHandler {
            try call("initialize", "initialize", [
                "clientInfo": .object(["name": .string("XcodeAgentRemote"), "version": .string("1.0")]),
                "capabilities": .object(["experimentalApi": .bool(true)]),
            ])
            var sessionID = request.sessionID
            var turnID = ""
            var completed = false
            var uses: [String: ChatEvent.ToolUse] = [:]
            var repeatAnswer = request.repeatedAnswer
            var repeated: [String: ChatEvent.UserResponse] = [:]
            var rawUses: [String: ChatEvent.ToolUse] = [:]

            func emit(_ event: ChatEvent) {
                remember(event, sessionID: sessionID, turnID: turnID)
                continuation.yield(event)
            }
            func open(_ use: ChatEvent.ToolUse) {
                guard uses[use.id] == nil else { return }
                uses[use.id] = use
                if let earlier = repeatAnswer, !earlier.answer.isDeny, isSameCall(earlier.toolUse, use) {
                    repeated[use.id] = earlier.answer.answering(use.id)
                    repeatAnswer = nil
                    request.records.setRepeatedEarlierToolUse()
                }
                emit(.toolUse(use))
            }
            func steer(_ text: String) throws {
                try call("steer-\(UUID().uuidString)", "turn/steer", [
                    "threadId": .string(sessionID), "expectedTurnId": .string(turnID),
                    "input": .array([.object(["type": .string("text"), "text": .string(text)])]),
                ])
            }
            func ask(_ use: ChatEvent.ToolUse, rpcID: JSONValue?) async throws {
                let userRequest: ChatEvent.UserRequest = alwaysWaitsForUser(use)
                    ? .questions(toolUseID: use.id, questions(use)) : .permission(use)
                PendingToolUses.add(use.id, agent: agent)
                emit(.userRequest(userRequest))
                let answer: ChatEvent.UserResponse?
                if let earlier = repeated[use.id] {
                    answer = earlier
                } else {
                    let exited = state.state.withLock { value in
                        value.waitingID = use.id
                        return value.exited
                    }
                    answer = exited ? nil : await PendingUserRequestHandler.shared.waitForAnswer(
                        toolUseID: use.id, timeout: request.permissionTimeout)
                    state.state.withLock { $0.waitingID = nil }
                }
                // A killed agent cannot settle the request. Keep its pending mark for answerUserRequest's resume.
                guard !state.state.withLock({ $0.exited }) else { return }
                if let answer { emit(.userResponse(answer)) }
                repeated[use.id] = nil
                if answer?.isDeny != false { request.records.setDenied(toolUseID: use.id) }
                PendingToolUses.remove(use.id, agent: agent)
                if let rpcID {
                    let result = response(to: use, answer: answer)
                    try send(RPCMessage(id: rpcID, result: .object(result)))
                    if alwaysWaitsForUser(use) {
                        emit(.toolResult(.init(toolUseID: use.id,
                            output: JSONValue.object(result).jsonString ?? "", isError: answer == nil || answer?.isDeny == true)))
                    }
                    if case .permission(_, false, let message?) = answer { try steer(message) }
                    if case .declineQuestions(_, let message?) = answer { try steer(message) }
                } else {
                    let text: String
                    switch answer {
                    case .questions(_, let answers):
                        text = answers.sorted { $0.key < $1.key }
                            .map { "\($0.key): \($0.value.joined(separator: ", "))" }.joined(separator: "\n")
                    case .declineQuestions(_, let message): text = message ?? "I decline to answer."
                    default: text = "No answer to this request within \(Int(request.permissionTimeout)) seconds."
                    }
                    try steer(text)
                    emit(.toolResult(.init(toolUseID: use.id, output: text, isError: answer == nil || answer?.isDeny == true)))
                }
            }

            reading: for try await line in process.outputLines {
                try Task.checkCancellation()
                guard let message = try? JSONDecoder().decode(RPCMessage.self, from: line) else { continue }
                if let error = message.error {
                    throw XcodeChatError.agentFailed(message: error[codex: "message"].codexString ?? error.jsonString ?? "Codex RPC error")
                }
                if message.id == .string("initialize"), message.result != nil {
                    try send(RPCMessage(method: "initialized"))
                    var params: [String: JSONValue] = [
                        "cwd": .string(request.workingDirectory.path),
                        "approvalPolicy": .string(request.permissionMode == .manual ? "untrusted" : "on-request"),
                        "approvalsReviewer": .string(request.permissionMode == .auto ? "auto_review" : "user"),
                        "sandbox": .string(request.permissionMode == .manual ? "read-only" : "workspace-write"),
                        "experimentalRawEvents": .bool(true),
                    ]
                    if request.permissionMode == .dontAsk { params["approvalPolicy"] = .string("never") }
                    if request.permissionMode == .bypassPermissions {
                        params["approvalPolicy"] = .string("never")
                        params["sandbox"] = .string("danger-full-access")
                    }
                    if let prompt = XcodeChat.xcodeSystemPrompt() { params["developerInstructions"] = .string(prompt) }
                    if request.resume { params["threadId"] = .string(sessionID.lowercased()) }
                    try call("thread", request.resume ? "thread/resume" : "thread/start", params)
                    continue
                }
                if message.id == .string("thread"), let result = message.result {
                    guard let assignedID = result[codex: "thread"][codex: "id"].codexString else {
                        throw XcodeChatError.agentFailed(message: "Codex returned no thread id")
                    }
                    sessionID = assignedID
                    try request.sessionStarted?(sessionID)
                    processIDs.withLock { $0[sessionID.lowercased()] = process.processIdentifier }
                    var turnParams: [String: JSONValue] = [
                        "threadId": .string(sessionID),
                        "input": .array([.object(["type": .string("text"), "text": .string(request.prompt)])]),
                    ]
                    if let modelID = request.modelID { turnParams["model"] = .string(modelID) }
                    try call("turn", "turn/start", turnParams)
                    continue
                }
                if message.id == .string("turn"), let result = message.result,
                   let id = result[codex: "turn"][codex: "id"].codexString {
                    turnID = id
                    remember(.userMessage(request.prompt), sessionID: sessionID, turnID: turnID)
                    continue
                }
                let params = message.params ?? .null
                switch message.method {
                case "item/started", "item/completed":
                    let item = params[codex: "item"]
                    let isComplete = message.method == "item/completed"
                    switch item[codex: "type"].codexString {
                    case "agentMessage" where !item[codex: "questions"].codexArray.isEmpty:
                        if !isComplete, let id = item[codex: "id"].codexString {
                            let use = ChatEvent.ToolUse(id: id, name: "request_user_input_async",
                                input: ["questions": item[codex: "questions"]])
                            open(use)
                            try await ask(use, rpcID: nil)
                        }
                    case "agentMessage" where isComplete, "plan" where isComplete:
                        if let text = item[codex: "text"].codexString, !text.isEmpty { emit(.assistantMessage(text)) }
                    case "reasoning" where isComplete:
                        let text = item[codex: "summary"].codexArray.compactMap(\.codexString).joined(separator: "\n")
                        if !text.isEmpty { emit(.intermediate(text)) }
                    case "commandExecution", "fileChange", "mcpToolCall", "dynamicToolCall", "webSearch":
                        guard let use = itemToolUse(item) else { break }
                        if !isComplete {
                            open(use)
                            if use.name == "apply_patch", let path = filePaths(use).first {
                                request.records.setFileBefore(try? String(contentsOfFile: path, encoding: .utf8), toolUseID: use.id)
                            }
                        } else {
                            open(use)
                            if use.name == "apply_patch", let path = filePaths(use).first {
                                request.records.setFileAfter(try? String(contentsOfFile: path, encoding: .utf8), toolUseID: use.id)
                            }
                            if let answer = repeated.removeValue(forKey: use.id) { emit(.userResponse(answer)) }
                            PendingToolUses.remove(use.id, agent: agent)
                            emit(.toolResult(itemResult(item, id: use.id)))
                        }
                    default: break
                    }
                case "item/commandExecution/requestApproval", "item/fileChange/requestApproval", "item/tool/requestUserInput":
                    guard let id = params[codex: "itemId"].codexString else { break }
                    let use = uses[id] ?? ChatEvent.ToolUse(id: id,
                        name: message.method == "item/tool/requestUserInput" ? "request_user_input" : "exec_command",
                        input: params.codexObject)
                    open(use)
                    try await ask(use, rpcID: message.id)
                case "rawResponseItem/completed":
                    let item = params[codex: "item"]
                    for event in responseEvents(item) {
                        switch event {
                        case .toolUse(let use) where !["exec", "exec_command", "apply_patch", "request_user_input_async"].contains(use.name):
                            // Structured native items above own command/file/MCP calls. Raw events supply tools
                            // such as request_user_input and code-mode's asynchronous questions.
                            if use.name.hasPrefix("mcp__") { continue }
                            rawUses[use.id] = use
                            open(use)
                        case .toolResult(let result) where rawUses[result.toolUseID] != nil:
                            if let use = rawUses[result.toolUseID], !alwaysWaitsForUser(use) { emit(event) }
                        default: break
                        }
                    }
                case "turn/completed":
                    completed = true
                    if params[codex: "turn"][codex: "status"] == .string("failed") {
                        throw XcodeChatError.agentFailed(message:
                            params[codex: "turn"][codex: "error"][codex: "message"].codexString ?? "Codex turn failed")
                    }
                    break reading
                default:
                    if let id = message.id, message.method != nil {
                        try send(RPCMessage(id: id, error: .object([
                            "code": .number(-32601), "message": .string("Unsupported Codex request: \(message.method ?? "")"),
                        ])))
                    }
                }
            }
            processIDs.withLock { $0[sessionID.lowercased()] = nil }
            process.closeInput()
            await process.waitUntilExit()
            try Task.checkCancellation()
            if !completed {
                throw XcodeChatError.agentFailed(message: state.state.withLock { $0.error } ?? "Codex exited before completing its turn")
            }
        } onCancel: {
            process.terminate()
        }
    }

    static func response(to use: ChatEvent.ToolUse, answer: ChatEvent.UserResponse?) -> [String: JSONValue] {
        if alwaysWaitsForUser(use) {
            var answered: [String: JSONValue] = [:]
            for question in use.input["questions"]?.codexArray ?? [] {
                guard let id = question[codex: "id"].codexString,
                      let text = question[codex: "question"].codexString else { continue }
                let labels: [String]
                if case .questions(_, let answers) = answer { labels = answers[text] ?? [] } else { labels = [] }
                answered[id] = .object(["answers": .array(labels.map(JSONValue.string))])
            }
            return ["answers": .object(answered)]
        }
        return ["decision": .string(answer?.isAllowedPermission == true ? "accept" : "decline")]
    }

    static func itemToolUse(_ item: JSONValue) -> ChatEvent.ToolUse? {
        guard let id = item[codex: "id"].codexString else { return nil }
        let name: String
        switch item[codex: "type"].codexString {
        case "commandExecution": name = "exec_command"
        case "fileChange": name = "apply_patch"
        case "mcpToolCall": name = "mcp__\(item[codex: "server"].codexString ?? "")__\(item[codex: "tool"].codexString ?? "")"
        case "dynamicToolCall": name = item[codex: "tool"].codexString ?? "dynamicToolCall"
        case "webSearch": name = "web_search"
        default: return nil
        }
        return .init(id: id, name: name, input: item.codexObject.filter { !["id", "type", "status", "aggregatedOutput", "exitCode", "durationMs", "result", "error"].contains($0.key) })
    }

    static func itemResult(_ item: JSONValue, id: String) -> ChatEvent.ToolResult {
        let status = item[codex: "status"].codexString
        let failed = status == "failed" || status == "declined"
            || (item[codex: "exitCode"] != .null && item[codex: "exitCode"] != .number(0))
        let output = item[codex: "aggregatedOutput"].codexString
            ?? item[codex: "error"][codex: "message"].codexString
            ?? (item[codex: "result"] == .null ? nil : item[codex: "result"].jsonString)
            ?? (item[codex: "contentItems"] == .null ? nil : contentText(item[codex: "contentItems"]))
            ?? (item[codex: "results"] == .null ? nil : item[codex: "results"].jsonString)
            ?? (status == "declined" ? "The user denied this tool use." : status ?? "")
        return .init(toolUseID: id, output: output, isError: failed)
    }

    static func filePaths(_ use: ChatEvent.ToolUse) -> [String] {
        (use.input["changes"]?.codexArray ?? []).compactMap { $0[codex: "path"].codexString }
    }
}
