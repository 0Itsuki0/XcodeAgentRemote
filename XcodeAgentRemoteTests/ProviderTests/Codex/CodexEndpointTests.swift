import Foundation
import Testing
@testable import XcodeAgentRemote

@Suite(.serialized)
struct CodexEndpointTests {
    private func events<Body: Encodable>(_ url: URL, body: Body) async throws -> [ChatEvent] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        try #require((response as? HTTPURLResponse)?.statusCode == 200)
        var result: [ChatEvent] = []
        var kind = ""
        for try await line in bytes.lines {
            if line.hasPrefix("event: ") { kind = String(line.dropFirst(7)) }
            if line.hasPrefix("data: ") {
                let data = Data(line.dropFirst(6).utf8)
                try #require(kind != "error", "\(String(decoding: data, as: UTF8.self))")
                result.append(try JSONDecoder().decode(ChatEvent.self, from: data))
            }
        }
        return result
    }

    @Test(.timeLimit(.minutes(3))) func createContinueAndAnswerNativePermission() async throws {
        let server = APIServer(watchingConversations: { [] }, watchConversation: { _ in }, stopWatchingConversation: { _ in })
        let port = try await server.start(port: 0)
        do {
            let base = URL(string: "http://127.0.0.1:\(port)")!
            let id = UUID().uuidString.lowercased()
            let project = ScenarioTestCommon.project
            let create = CreateConversationRequest(id: id, project: project, agent: CodexProvider.id, prompt: "Reply with only pong.")
            let first = try await events(base.appending(path: APIServerConstants.conversationsPath), body: create)
            #expect(first.contains { if case .assistantMessage(let text) = $0 { text.lowercased().contains("pong") } else { false } })
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let detailURL = base.appending(path: APIServerConstants.path(APIServerConstants.conversationPath, conversationID: id))
            let (detailData, detailResponse) = try await URLSession.shared.data(from: detailURL)
            try #require((detailResponse as? HTTPURLResponse)?.statusCode == 200)
            let conversation = try decoder.decode(XcodeConversationDetail.self, from: detailData)
            #expect(conversation.provider?.id == CodexProvider.id)
            let (providerData, _) = try await URLSession.shared.data(from: base.appending(path: APIServerConstants.providersPath))
            let providers = try decoder.decode([AgentProviderInfo].self, from: providerData)
            #expect(conversation.provider == providers.first { $0.id == CodexProvider.id })
            let file = FileManager.default.temporaryDirectory.appending(path: "CodexEndpoint-\(UUID().uuidString)")
            let url = base.appending(path: APIServerConstants.path(APIServerConstants.messagePath, conversationID: id))
            let waiting = try await events(url, body: MessageRequest.prompt(
                prompt: "Use exec_command to run exactly: touch \(file.path). If denied do not retry; reply DENIED.",
                project: project, permissionModeOverride: .manual, permissionTimeout: 30))
            let request = try #require(waiting.waitingForUser.last)
            let rest = try await events(url, body: MessageRequest.answer(.permission(toolUseID: request.toolUseID, allow: false)))
            #expect(!FileManager.default.fileExists(atPath: file.path))
            #expect(rest.contains { if case .assistantMessage(let text) = $0 { text.contains("DENIED") } else { false } })
            #expect(try ChatStore.history(conversationID: id).waitingForUser.isEmpty)
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }
    @Test func fetchExistingXcodeCodexConversation() async throws {
        // The Xcode-created conversation that returned 404: its stored provider key is gms, not codex.
        let id = "A4C7B03F-7668-4042-8FE9-9D25EB57C0F3"
        let project = try #require(ChatStore.listProjects().first { $0.conversations.contains { $0.id == id } })
        let chat = try #require(project.conversations.first { $0.id == id })
        #expect(chat.provider == CodexProvider.id)
        #expect(ChatStore.Chat.load(store: project.store, id: chat.id)?.agent == CodexProvider.id)
        let server = APIServer(watchingConversations: { [] }, watchConversation: { _ in }, stopWatchingConversation: { _ in })
        let port = try await server.start(port: 0)
        do {
            let base = URL(string: "http://127.0.0.1:\(port)")!
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let (providerData, _) = try await URLSession.shared.data(from: base.appending(path: APIServerConstants.providersPath))
            let providers = try decoder.decode([AgentProviderInfo].self, from: providerData)
            #expect(providers.first { $0.id == CodexProvider.id }?.supported == true)
            let (listData, _) = try await URLSession.shared.data(from: base.appending(path: APIServerConstants.projectsPath))
            let projects = try decoder.decode([XcodeProject].self, from: listData)
            #expect(projects.flatMap(\.conversations).first { $0.id == chat.id }?.provider == CodexProvider.id)
            let url = base.appending(path: APIServerConstants.path(APIServerConstants.conversationPath, conversationID: chat.id.lowercased()))
            let (data, response) = try await URLSession.shared.data(from: url)
            try #require((response as? HTTPURLResponse)?.statusCode == 200, "\(String(decoding: data, as: UTF8.self))")
            let detail = try decoder.decode(XcodeConversationDetail.self, from: data)
            #expect(detail.provider?.id == CodexProvider.id)
            #expect(detail.provider == providers.first { $0.id == CodexProvider.id })
            #expect(detail.id == chat.id)
            #expect(!detail.history.isEmpty)
            #expect(detail.history.contains { if case .userMessage = $0 { true } else { false } })
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }

    @Test func completedScenarioHistoriesDoNotOfferAnsweredRequestsAgain() async throws {
        // The user's failing Codex screenshot and the working Claude scenario D46C7D88.
        let cases: [(String, String)] = [
            ("53DFEA49-41C2-4539-B74C-B9E3C941EF33", CodexProvider.id),
            ("DF0088F0-1E22-4659-9D95-1C3725B95FBA", ClaudeProvider.id),
            ("673462C1-7F12-4DD8-ABD7-200B40BE4959", CodexProvider.id),
        ]
        let server = APIServer(watchingConversations: { [] }, watchConversation: { _ in }, stopWatchingConversation: { _ in })
        let port = try await server.start(port: 0)
        do {
            let base = URL(string: "http://127.0.0.1:\(port)")!
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            for (id, provider) in cases {
                let url = base.appending(path: APIServerConstants.path(APIServerConstants.conversationPath, conversationID: id))
                let (data, response) = try await URLSession.shared.data(from: url)
                try #require((response as? HTTPURLResponse)?.statusCode == 200)
                let detail = try decoder.decode(XcodeConversationDetail.self, from: data)
                #expect(detail.provider?.id == provider)
                #expect(detail.history.contains { if case .assistantMessage(let text) = $0 { text.contains("Green") } else { false } })
                #expect(detail.history.waitingForUser.isEmpty, "\(id): stale pending request after the answer")
                if id == "673462C1-7F12-4DD8-ABD7-200B40BE4959" {
                    #expect(detail.history.contains {
                        if case .toolResult(let result) = $0 { result.output == #"{"accepted":true}"# } else { false }
                    })
                    #expect(detail.history.contains {
                        if case .userMessage(let text) = $0 {
                            text.contains("Which color do you prefer?: Green") && text.contains("Which size do you prefer?: Large")
                        } else { false }
                    })
                }
                if let sessionID = detail.providerSessionID, provider == CodexProvider.id {
                    #expect(CodexProvider.pendingToolUse(sessionID: sessionID) == nil)
                }
                for request in detail.history.waitingForUser {
                    #expect(!RunningTurns.isWaitingForUser(toolUseID: request.toolUseID))
                }
            }
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }

    @Test(.timeLimit(.minutes(3))) func modelOverrideAppliesToNewAndExistingPrompts() async throws {
        let models = AgentProviders.info(for: CodexProvider.id).models.filter(\.isAvailable)
        try #require(models.count >= 2, "Two advertised Codex models are needed to verify switching models")
        let firstModel = models[0].resolvedModel
        let secondModel = models[1].resolvedModel
        #expect(firstModel != secondModel)
        let server = APIServer(watchingConversations: { [] }, watchConversation: { _ in }, stopWatchingConversation: { _ in })
        let port = try await server.start(port: 0)
        do {
            let base = URL(string: "http://127.0.0.1:\(port)")!
            let id = UUID().uuidString
            let project = ScenarioTestCommon.project
            _ = try await events(base.appending(path: APIServerConstants.conversationsPath),
                body: CreateConversationRequest(id: id, project: project, agent: CodexProvider.id,
                    prompt: "Reply with only pong."))
            let sessionID = try #require(try ChatStore.conversation(id: id).providerSessionID)
            func recordedModels() throws -> [String] {
                let file = try CodexProvider.transcriptFile(sessionID: sessionID)
                return try Data(contentsOf: file).split(separator: UInt8(ascii: "\n")).compactMap { line in
                    guard let entry = try? JSONDecoder().decode(JSONValue.self, from: Data(line)),
                          entry[codex: "type"] == .string("turn_context") else { return nil }
                    return entry[codex: "payload"][codex: "model"].codexString
                }
            }
            #expect(try recordedModels().last == firstModel)
            let url = base.appending(path: APIServerConstants.path(APIServerConstants.messagePath, conversationID: id))
            _ = try await events(url, body: MessageRequest.prompt(prompt: "Reply with only ping.", project: project, modelID: secondModel))
            #expect(try recordedModels().last == secondModel)
            _ = try await events(url, body: MessageRequest.prompt(prompt: "Reply with only pong.", project: project))
            let actualModels = try recordedModels()
            #expect(actualModels.count == 3)
            #expect(actualModels == [firstModel, secondModel, secondModel])
            #expect(try ChatStore.conversation(id: id).providerSessionID == sessionID)
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }

}
