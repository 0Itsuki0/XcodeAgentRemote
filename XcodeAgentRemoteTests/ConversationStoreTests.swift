//
//  ConversationStoreTests.swift
//  XcodeAgentRemoteTests
//
//  Xcode-side chat metadata, on a temporary store (no real chat store is changed):
//  - `ChatStore.markRead` / `markUnread` and `POST /conversations/:conversationID/read`
//  - `ChatStore.rename` and `POST /conversations/:conversationID/rename`
//  - `ChatStore.delete` and `DELETE /conversations/:conversationID`
//  These endpoints are tested for an unknown chat only.
//  And `POST /conversations` refused before any agent runs (unknown project, invalid id, existing id); the existing
//  chat is created in Demo10's real store for the test and deleted after it (`.testChat`).
//

#if os(macOS)
    import Foundation
    import Testing
    @testable import XcodeAgentRemote

    struct ConversationStoreTests {
        private let chat = "29EB8160-662B-464F-8DBA-153BB4964C11"
        private let other = "381527EB-4F59-4DD0-9866-959E7AA375B8"
        private let groupID = "0D4A3E2B-0000-4000-8000-000000000001"
        private let unknown = "00000000-0000-0000-0000-000000000000"

        // MARK: - Store

        /// A store like Xcode's with two unread chats: `chat` is in a group, `other` at the root. The navigator file is
        /// binary, its chat states a flat `[id, state, ...]` list.
        private func makeStore() throws -> URL {
            let store = FileManager.default.temporaryDirectory.appending(path: "conversation-store-\(UUID().uuidString)")
            var manifest: [Any] = []
            for id in [chat, other] {
                let folder = store.appending(path: id)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let metadata: [String: Any] = ["id": id, "name": "name \(id)", "conversationType": "assistant"]
                try write(["id": id, "name": "name \(id)", "assistantKind": "agent"], to: folder.appending(path: "conversation.plist"))
                try write(metadata, to: folder.appending(path: "metadata.plist"))
                manifest.append(metadata)
            }
            try write(manifest, to: store.appending(path: "CodingAssistantManifest.plist"))
            let navigator: [String: Any] = [
                "groups": [["id": groupID, "name": "Group", "memberConversationIDs": [chat]]],
                "navigatorConversations": [
                    other, ["isArchived": false, "isUnread": true],
                    chat, ["isArchived": false, "isUnread": true, "subtitle": "Q&A"],
                ],
                "rootNodeOrder": [groupID, other],
                "version": 1,
            ]
            try write(navigator, to: navigatorFile(store), format: .binary)
            return store
        }

        private func navigatorFile(_ store: URL) -> URL {
            store.appending(path: "CodingAssistantNavigator.plist")
        }

        private func write(_ plist: Any, to url: URL, format: PropertyListSerialization.PropertyListFormat = .xml) throws {
            try PropertyListSerialization.data(fromPropertyList: plist, format: format, options: 0).write(to: url)
        }

        private func read(_ url: URL) throws -> (plist: Any, format: PropertyListSerialization.PropertyListFormat) {
            var format = PropertyListSerialization.PropertyListFormat.xml
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: &format)
            return (plist, format)
        }

        private func navigator(_ store: URL) throws -> (plist: [String: Any], format: PropertyListSerialization.PropertyListFormat) {
            let (plist, format) = try read(navigatorFile(store))
            return (plist as? [String: Any] ?? [:], format)
        }

        private func manifestNames(_ store: URL) throws -> [String: String] {
            let manifest = try read(store.appending(path: "CodingAssistantManifest.plist")).plist as? [[String: Any]] ?? []
            return Dictionary(uniqueKeysWithValues: manifest.map { ($0["id"] as! String, $0["name"] as! String) })
        }

        // MARK: - Mark read / unread

        @Test func marksOnlyThatChatRead() throws {
            let store = try makeStore()
            defer { try? FileManager.default.removeItem(at: store) }

            // Found whatever the case of its id.
            try ChatStore.markRead(conversationID: chat.lowercased(), store: store)

            let (plist, format) = try navigator(store)
            #expect(format == .binary)
            let states = plist["navigatorConversations"] as? [Any] ?? []
            #expect(states.count == 4)
            let otherState = states[1] as? [String: Any]
            let readState = states[3] as? [String: Any]
            #expect(otherState?["isUnread"] as? Bool == true)
            #expect(readState?["isUnread"] as? Bool == false)
            #expect(readState?["isArchived"] as? Bool == false)
            #expect(readState?["subtitle"] as? String == "Q&A")
            #expect(plist["rootNodeOrder"] as? [String] == [groupID, other])
            #expect(plist["version"] as? Int == 1)
        }

        @Test func marksOnlyThatChatUnread() throws {
            let store = try makeStore()
            defer { try? FileManager.default.removeItem(at: store) }
            try ChatStore.markRead(conversationID: chat, store: store)
            try ChatStore.markRead(conversationID: other, store: store)

            try ChatStore.markUnread(conversationID: chat, store: store)

            let (plist, format) = try navigator(store)
            #expect(format == .binary)
            let states = plist["navigatorConversations"] as? [Any] ?? []
            #expect((states[1] as? [String: Any])?["isUnread"] as? Bool == false)
            let state = states[3] as? [String: Any]
            #expect(state?["isUnread"] as? Bool == true)
            #expect(state?["subtitle"] as? String == "Q&A")
        }

        /// A store without a navigator file (best effort: nothing to mark, no error).
        @Test func markWithoutNavigatorFileIsNoError() throws {
            let store = FileManager.default.temporaryDirectory.appending(path: "conversation-store-\(UUID().uuidString)")
            try ChatStore.markUnread(conversationID: chat, store: store)
            #expect(!FileManager.default.fileExists(atPath: store.path))
        }

        @Test func markUnknownChatChangesNothing() throws {
            let store = try makeStore()
            defer { try? FileManager.default.removeItem(at: store) }
            let before = try Data(contentsOf: navigatorFile(store))
            try ChatStore.markRead(conversationID: unknown, store: store)
            #expect(try Data(contentsOf: navigatorFile(store)) == before)
        }

        // MARK: - Rename

        @Test func renamesOnlyThatChat() throws {
            let store = try makeStore()
            defer { try? FileManager.default.removeItem(at: store) }

            // Found whatever the case of its id.
            try ChatStore.rename(conversationID: chat.lowercased(), to: "New name", store: store)

            let conversation = try read(store.appending(path: "\(chat)/conversation.plist")).plist as? [String: Any]
            #expect(conversation?["name"] as? String == "New name")
            #expect(conversation?["assistantKind"] as? String == "agent")
            let metadata = try read(store.appending(path: "\(chat)/metadata.plist")).plist as? [String: Any]
            #expect(metadata?["name"] as? String == "New name")
            #expect(metadata?["conversationType"] as? String == "assistant")
            #expect(try manifestNames(store) == [chat: "New name", other: "name \(other)"])
            let otherConversation = try read(store.appending(path: "\(other)/conversation.plist")).plist as? [String: Any]
            #expect(otherConversation?["name"] as? String == "name \(other)")
        }

        @Test func renameUnknownChatThrows() throws {
            let store = try makeStore()
            defer { try? FileManager.default.removeItem(at: store) }
            #expect(throws: XcodeChatError.self) {
                try ChatStore.rename(conversationID: unknown, to: "x", store: store)
            }
        }

        // MARK: - Delete

        @Test func deletesOnlyThatChat() throws {
            let store = try makeStore()
            defer { try? FileManager.default.removeItem(at: store) }

            try ChatStore.delete(conversationID: chat.lowercased(), store: store)

            #expect(!FileManager.default.fileExists(atPath: store.appending(path: chat).path))
            #expect(FileManager.default.fileExists(atPath: store.appending(path: "\(other)/conversation.plist").path))
            #expect(try manifestNames(store) == [other: "name \(other)"])

            let (plist, format) = try navigator(store)
            #expect(format == .binary)
            let states = plist["navigatorConversations"] as? [Any] ?? []
            #expect(states.count == 2)
            #expect(states.first as? String == other)
            #expect((states.last as? [String: Any])?["isUnread"] as? Bool == true)
            #expect(plist["rootNodeOrder"] as? [String] == [groupID, other])
            let group = (plist["groups"] as? [[String: Any]])?.first
            #expect(group?["memberConversationIDs"] as? [String] == [])
            #expect(group?["name"] as? String == "Group")
            #expect(plist["version"] as? Int == 1)
        }

        @Test func deleteUnknownChatThrowsAndChangesNothing() throws {
            let store = try makeStore()
            defer { try? FileManager.default.removeItem(at: store) }
            let manifest = store.appending(path: "CodingAssistantManifest.plist")
            let before = (try Data(contentsOf: manifest), try Data(contentsOf: navigatorFile(store)))
            #expect(throws: XcodeChatError.self) {
                try ChatStore.delete(conversationID: unknown, store: store)
            }
            #expect(try Data(contentsOf: manifest) == before.0)
            #expect(try Data(contentsOf: navigatorFile(store)) == before.1)
        }

        // MARK: - Endpoints

        /// The status of a request (for the unknown chat, if `path` has a chat id), on a server started for it.
        private func status(method: String, path: String, body: Data? = nil) async throws -> Int? {
            let server = APIServer(
                watchingConversations: { [] },
                watchConversation: { _ in },
                stopWatchingConversation: { _ in }
            )
            let port = try await server.start(port: 0)
            defer { Task { await server.stop() } }
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)")!.appending(
                path: APIServerConstants.path(path, conversationID: unknown)))
            request.httpMethod = method
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode
        }

        @Test func readEndpointUnknownChatIs404() async throws {
            #expect(try await status(method: "POST", path: APIServerConstants.readPath) == 404)
        }

        @Test func renameEndpointUnknownChatIs404() async throws {
            let body = try JSONEncoder().encode(RenameConversationRequest(name: "x"))
            #expect(try await status(method: "POST", path: APIServerConstants.renamePath, body: body) == 404)
        }

        @Test func deleteEndpointUnknownChatIs404() async throws {
            #expect(try await status(method: "DELETE", path: APIServerConstants.conversationPath) == 404)
        }

        // MARK: - Create (`POST /conversations`): refused before any agent runs

        private func createStatus(id: String, project: URL = ScenarioTestCommon.project) async throws -> Int? {
            let body = try JSONEncoder().encode(
                CreateConversationRequest(id: id, project: project, agent: ClaudeProvider.id, prompt: "hi", permissionModeOverride: .auto))
            return try await status(method: "POST", path: APIServerConstants.conversationsPath, body: body)
        }

        @Test func createInUnknownProjectIs404() async throws {
            #expect(try await createStatus(id: UUID().uuidString, project: URL(filePath: "/nonexistent/App.xcodeproj")) == 404)
        }

        @Test func createWithInvalidIDIs400() async throws {
            #expect(try await createStatus(id: "not-a-uuid") == 400)
        }

        /// An existing chat's id (`.testChat`), in another case than Xcode's.
        @Test(.testChat) func createWithExistingIDIs409() async throws {
            #expect(try await createStatus(id: TestChat.id().lowercased()) == 409)
        }
    }
#endif
