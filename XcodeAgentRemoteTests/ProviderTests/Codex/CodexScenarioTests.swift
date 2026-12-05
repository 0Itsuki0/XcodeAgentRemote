import Foundation
import Synchronization
import Testing
@testable import XcodeAgentRemote

/// Real Codex turns through the same send/answer/history/card path as Claude's scenarios.
@Suite(.serialized)
struct CodexScenarioTests {
    private static let project = ScenarioTestCommon.project

    private func collect(_ stream: AsyncThrowingStream<ChatEvent, Error>) async throws -> [ChatEvent] {
        var events: [ChatEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    private func send(
        _ prompt: String, to target: MessageTarget,
        answering: (ChatEvent.UserRequest) -> ChatEvent.UserResponse
    ) async throws -> [ChatEvent] {
        var events: [ChatEvent] = []
        var stream = XcodeChat.sendMessage(prompt, to: target, permissionModeOverride: .manual, permissionTimeout: 30)
        while true {
            events += try await collect(stream)
            guard let waiting = events.waitingForUser.last else { return events }
            let answer = answering(waiting)
            events.append(.userResponse(answer))
            stream = XcodeChat.answerUserRequest(answer, permissionTimeout: 30)
        }
    }

    private func reply(_ events: [ChatEvent]) -> String {
        events.compactMap { if case .assistantMessage(let text) = $0 { text } else { nil } }.joined(separator: "\n")
    }

    @Test(.timeLimit(.minutes(5))) func nativeCommandPermissionHistoryAndContinuation() async throws {
        let id = UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appending(path: "CodexScenarios-\(id)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let allowed = folder.appending(path: "allowed")
        let firstPrompt = "Use exec_command to run exactly: touch \(allowed.path). Then reply DONE."
        let first = try await send(firstPrompt,
            to: .newConversation(project: Self.project, agent: CodexProvider.id, name: "Codex scenario \(id)", id: id),
            answering: { .permission(toolUseID: $0.toolUseID, allow: true) })
        #expect(FileManager.default.fileExists(atPath: allowed.path))
        #expect(reply(first).contains("DONE"))
        let chat = try ChatStore.conversation(id: id)
        let sessionID = try #require(chat.providerSessionID)
        #expect(sessionID != id.lowercased())
        #expect(chat.provider?.id == CodexProvider.id)
        #expect(try CodexProvider.transcriptFile(sessionID: sessionID.uppercased()) == CodexProvider.transcriptFile(sessionID: sessionID))
        #expect(CodexProvider.workingDirectory(sessionID: sessionID)?.standardizedFileURL == Self.project.deletingLastPathComponent().standardizedFileURL)
        let denied = folder.appending(path: "denied")
        let second = try await send(
            "Use exec_command to run exactly: touch \(denied.path). If denied, do not retry or use another tool; reply DENIED.",
            to: .conversation(id: id, project: Self.project),
            answering: { .permission(toolUseID: $0.toolUseID, allow: false) })
        #expect(!FileManager.default.fileExists(atPath: denied.path))
        #expect(reply(second).contains("DENIED"))
        #expect(second.contains { if case .userResponse(.permission(_, false, _)) = $0 { true } else { false } })
        #expect(!second.contains { if case .toolResult = $0 { true } else { false } })
        let third = try await send("Reply with only the word pong.",
            to: .conversationInStore(id: id.lowercased(), store: chat.project.store.lastPathComponent),
            answering: { .permission(toolUseID: $0.toolUseID, allow: false) })
        #expect(reply(third).lowercased().contains("pong"))
        let history = try ChatStore.history(conversationID: id)
        #expect(history.filter { if case .userMessage = $0 { true } else { false } }.count == 3)
        #expect(history.filter { if case .userRequest(.permission) = $0 { true } else { false } }.count == 2)
        #expect(history.filter { if case .userResponse(.permission) = $0 { true } else { false } }.count == 2)
        #expect(history.filter { if case .toolResult = $0 { true } else { false } }.count == 1)
        #expect(history.waitingForUser.isEmpty)
        let plist = try Data(contentsOf: chat.project.store.appending(path: id).appending(path: "conversation.plist"))
        for event in first + second {
            if case .userRequest(let request) = event {
                #expect(plist.range(of: Data(request.toolUseID.utf8)) != nil)
            }
        }
        #expect(!RunningSessions.contains(sessionID))
    }

    @Test(.timeLimit(.minutes(5))) func nativeQuestionsAndDecline() async throws {
        let id = UUID().uuidString
        let first = try await send(
            "Use request_user_input_async to ask which color I prefer, with Red, Green, Blue as the options. Wait for my answer, then reply with only that color.",
            to: .newConversation(project: Self.project, agent: CodexProvider.id, id: id),
            answering: { request in
                guard case .questions(let id, let questions) = request else { return .permission(toolUseID: request.toolUseID, allow: false) }
                return .questions(toolUseID: id, answers: Dictionary(uniqueKeysWithValues: questions.map { ($0.question, ["Green"]) }))
            })
        #expect(reply(first).contains("Green"))
        #expect(first.contains { if case .userRequest(.questions) = $0 { true } else { false } })
        #expect(!first.contains { if case .toolUse(let use) = $0 { CodexProvider.alwaysWaitsForUser(use) } else { false } })
        let second = try await send(
            "Use request_user_input_async to ask which size I want, Small or Large. If I decline, do not ask again; reply DECLINED.",
            to: .conversation(id: id, project: Self.project),
            answering: { .declineQuestions(toolUseID: $0.toolUseID, message: "I decline to answer. Reply DECLINED.") })
        #expect(reply(second).contains("DECLINED"))
        let history = try ChatStore.history(conversationID: id)
        #expect(history.contains { if case .userResponse(.questions(_, let answers)) = $0 { answers.values.contains(["Green"]) } else { false } })
        #expect(history.contains { if case .userResponse(.declineQuestions) = $0 { true } else { false } })
        #expect(history.waitingForUser.isEmpty)
    }

    @Test(.timeLimit(.minutes(5))) func nativePatchAndTimeout() async throws {
        let id = UUID().uuidString
        let file = FileManager.default.temporaryDirectory.appending(path: "CodexPatch-\(id).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        let events = try await send("Use apply_patch to create \(file.path) containing exactly hello followed by a newline. Then reply DONE.",
            to: .newConversation(project: Self.project, agent: CodexProvider.id, id: id),
            answering: { .permission(toolUseID: $0.toolUseID, allow: true) })
        #expect(try String(contentsOf: file, encoding: .utf8) == "hello\n")
        #expect(events.contains { if case .toolUse(let use) = $0 { use.name == "apply_patch" } else { false } })
        let timeoutFile = FileManager.default.temporaryDirectory.appending(path: "CodexTimeout-\(id)")
        let stream = XcodeChat.sendMessage(
            "Use exec_command to run exactly: touch \(timeoutFile.path). If denied, do not retry; reply DENIED.",
            to: .conversation(id: id, project: Self.project), permissionModeOverride: .manual, permissionTimeout: 1)
        let waiting = try await collect(stream)
        let request = try #require(waiting.waitingForUser.last)
        for _ in 0..<100 {
            if !RunningTurns.isWaiting(for: request.toolUseID) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!FileManager.default.fileExists(atPath: timeoutFile.path))
        let history = try ChatStore.history(conversationID: id)
        #expect(!history.contains { if case .userResponse(let response) = $0 { response.toolUseID == request.toolUseID } else { false } })
        #expect(history.waitingForUser.isEmpty)
    }
    @Test(.timeLimit(.minutes(5))) func stoppedRequestsResumeWithTheirAnswers() async throws {
        let id = UUID().uuidString
        _ = try await send("Reply with only pong.", to: .newConversation(project: Self.project, agent: CodexProvider.id, id: id),
            answering: { .permission(toolUseID: $0.toolUseID, allow: false) })
        let target = MessageTarget.conversation(id: id, project: Self.project)
        let sessionID = try #require(try ChatStore.conversation(id: id).providerSessionID)
        for allow in [true, false] {
            let file = FileManager.default.temporaryDirectory.appending(path: "CodexStopped-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: file) }
            let waiting = try await collect(XcodeChat.sendMessage(
                "Use exec_command to run exactly: touch \(file.path). If denied do not retry; reply DENIED. Otherwise reply DONE.",
                to: target, permissionModeOverride: .manual, permissionTimeout: 120))
            let request = try #require(waiting.waitingForUser.last)
            #expect(PendingToolUses.contains(request.toolUseID, agent: CodexProvider.agent))
            #expect(try ChatStore.history(conversationID: id).waitingForUser.last?.toolUseID == request.toolUseID)
            await #expect {
                _ = try await collect(XcodeChat.sendMessage("Reply pong.", to: target))
            } throws: { error in
                if case XcodeChatError.conversationRunning = error { true } else { false }
            }
            let pid = try #require(CodexProvider.processIDs.withLock { $0[sessionID.lowercased()] })
            _ = try #require(CommandExecutor.runCommand(["/bin/kill", "-9", String(pid)]))
            for _ in 0..<100 {
                if !RunningSessions.contains(sessionID) { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(!RunningSessions.contains(sessionID))
            #expect(try ChatStore.history(conversationID: id).waitingForUser.last?.toolUseID == request.toolUseID)
            let resumed = try await collect(XcodeChat.answerUserRequest(
                .permission(toolUseID: request.toolUseID, allow: allow), permissionTimeout: 30))
            #expect(resumed.waitingForUser.isEmpty)
            #expect(FileManager.default.fileExists(atPath: file.path) == allow)
            #expect(try ChatStore.history(conversationID: id).waitingForUser.isEmpty)
            #expect(!PendingToolUses.contains(request.toolUseID, agent: CodexProvider.agent))
        }
    }

    @Test(.timeLimit(.minutes(5))) func nativePlanChoicesAndSeveralQuestions() async throws {
        let id = UUID().uuidString
        let target = MessageTarget.conversation(id: id, project: Self.project)
        let approved = try await send(
            "Present a one-step plan to run echo planned. Use request_user_input_async to ask whether I approve it, with Approve and Reject as options. Wait for my answer. If approved, run it with exec_command and reply with the output.",
            to: .newConversation(project: Self.project, agent: CodexProvider.id, id: id),
            answering: { request in
                if case .questions(let toolID, let questions) = request {
                    return .questions(toolUseID: toolID, answers: Dictionary(uniqueKeysWithValues: questions.map { ($0.question, ["Approve"]) }))
                }
                return .permission(toolUseID: request.toolUseID, allow: true)
            })
        #expect(approved.contains { if case .toolResult(let result) = $0 { result.output.contains("planned") } else { false } })
        let rejected = try await send(
            "Present a one-step plan to run echo first. Use request_user_input_async to ask whether I approve it, with Approve and Reject as options. Wait for my answer. If rejected, do not run commands; reply with my feedback.",
            to: target,
            answering: { request in
                guard case .questions(let toolID, let questions) = request else { return .permission(toolUseID: request.toolUseID, allow: false) }
                return .questions(toolUseID: toolID, answers: Dictionary(uniqueKeysWithValues: questions.map { ($0.question, ["Reject. Run echo second instead, but do not execute it now."]) }))
            })
        #expect(reply(rejected).contains("echo second"))
        #expect(!rejected.contains { if case .toolUse(let use) = $0 { use.name == "exec_command" } else { false } })
        let several = try await send(
            "Use request_user_input_async with two questions in the same call: which color I prefer (Red, Green, Blue) and which size I prefer (Small, Large). Wait for both answers and reply with only the chosen color and size.",
            to: target,
            answering: { request in
                guard case .questions(let toolID, let questions) = request else { return .permission(toolUseID: request.toolUseID, allow: false) }
                return .questions(toolUseID: toolID, answers: Dictionary(uniqueKeysWithValues: questions.map {
                    ($0.question, [$0.options.contains { $0.label == "Green" } ? "Green" : "Large"])
                }))
            })
        #expect(reply(several).contains("Green"))
        #expect(reply(several).contains("Large"))
        #expect(try ChatStore.history(conversationID: id).waitingForUser.isEmpty)
    }

    @Test(.timeLimit(.minutes(3))) func firstMessageStartsAnEmptyCodexChat() async throws {
        let id = UUID().uuidString
        let provisionalID = CodexProvider.newSessionID()
        let store = ChatStore.storeDirectory(forProject: Self.project)
        let chat = try ChatStore.Chat.create(store: store, id: id,
            modelDefinition: .init(modelIdentifier: CodexProvider.modelIdentifier, storedProviderIdentifier: CodexProvider.storedProviderIdentifier),
            sessionID: provisionalID, name: "Empty Codex scenario")
        try chat.save()
        #expect(try ChatStore.history(conversationID: id).isEmpty)
        _ = try await send("Reply with only pong.", to: .conversation(id: id, project: Self.project),
            answering: { .permission(toolUseID: $0.toolUseID, allow: false) })
        let started = try ChatStore.conversation(id: id)
        #expect(started.providerSessionID != provisionalID)
        #expect(started.history.contains(.userMessage("Reply with only pong.")))
        #expect(started.history.contains { if case .assistantMessage(let text) = $0 { text.lowercased().contains("pong") } else { false } })
    }

    @Test(.timeLimit(.minutes(3))) func stoppedNativeQuestionIsAnsweredInPlace() async throws {
        let id = UUID().uuidString
        let target = MessageTarget.conversation(id: id, project: Self.project)
        _ = try await send("Reply with only pong.", to: .newConversation(project: Self.project, agent: CodexProvider.id, id: id),
            answering: { .permission(toolUseID: $0.toolUseID, allow: false) })
        let sessionID = try #require(try ChatStore.conversation(id: id).providerSessionID)
        let events = try await collect(XcodeChat.sendMessage(
            "Use request_user_input_async to ask which color I prefer: Red, Green, Blue. Wait for my answer, then reply with only the chosen color.",
            to: target, permissionModeOverride: .manual, permissionTimeout: 120))
        guard case .questions(let toolID, let questions)? = events.waitingForUser.last else {
            Issue.record("Codex did not ask its native question"); return
        }
        let pid = try #require(CodexProvider.processIDs.withLock { $0[sessionID.lowercased()] })
        _ = try #require(CommandExecutor.runCommand(["/bin/kill", "-9", String(pid)]))
        for _ in 0..<100 {
            if !RunningSessions.contains(sessionID) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(try ChatStore.history(conversationID: id).waitingForUser.last?.toolUseID == toolID)
        let answer = ChatEvent.UserResponse.questions(toolUseID: toolID,
            answers: Dictionary(uniqueKeysWithValues: questions.map { ($0.question, ["Green"]) }))
        let resumed = try await collect(XcodeChat.answerUserRequest(answer, permissionTimeout: 30))
        #expect(reply(resumed).contains("Green"))
        let history = try ChatStore.history(conversationID: id)
        #expect(history.waitingForUser.isEmpty)
        #expect(history.contains(.userResponse(answer)))
        #expect(!PendingToolUses.contains(toolID, agent: CodexProvider.agent))
        // Fetch again without the app-session events, as after restarting the server.
        CodexProvider.remembered.withLock { $0[sessionID.lowercased()] = nil }
        let reloaded = try ChatStore.history(conversationID: id)
        #expect(reloaded.waitingForUser.isEmpty)
        #expect(CodexProvider.pendingToolUse(sessionID: sessionID) == nil)
        #expect(reloaded.last == .assistantMessage("Green"))
    }

}
