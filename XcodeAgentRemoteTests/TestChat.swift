//
//  TestChat.swift
//  XcodeAgentRemoteTests
//
//  `.testChat`: setup / teardown of a chat for each test that needs an existing one (`TestScoping`).
//  As a test trait it scopes that test; as a suite trait, each test of the suite (each with its own chat).
//  - setup: a new empty Claude chat in Demo10's store (`ScenarioTestCommon.project`), as if created in Xcode with
//    nothing sent yet: no agent runs; its first message starts its session. The test reads its id (`TestChat.id()`).
//    `.startedTestChat`: its session is started too, with a first (real) turn, for tests that need its transcript.
//  - teardown: everything the test left of it is deleted: its agent's transcript, its git snapshots, and the chat
//    (its folder, manifest entry and navigator state).
//

#if os(macOS)
    import Foundation
    import Testing
    @testable import XcodeAgentRemote

    struct TestChat: TestTrait, SuiteTrait, TestScoping {
        @TaskLocal private static var current: String?

        /// Setup runs a first turn, so the chat's session and transcript exist.
        var started = false

        /// The chat of the running test (in a `.testChat` scope).
        static func id() throws -> String {
            try #require(current, "the test has no .testChat trait")
        }

        var isRecursive: Bool { true }

        /// Each test function gets its own chat; the suite itself has none.
        func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
            testCase == nil ? nil : self
        }

        func provideScope(
            for test: Test,
            testCase: Test.Case?,
            performing function: @concurrent @Sendable () async throws -> Void
        ) async throws {
            let store = ChatStore.storeDirectory(forProject: ScenarioTestCommon.project)
            let id = ChatStore.newUUID()
            try ChatStore.Chat.create(
                store: store,
                id: id,
                modelDefinition: ChatStore.AgentModel(modelIdentifier: "claude-code", storedProviderIdentifier: ClaudeProvider.storedProviderIdentifier),
                sessionID: ClaudeProvider.newSessionID(),
                name: "Test chat \(test.name)"
            ).save()
            defer { Self.delete(id: id, store: store) }
            if started {
                for try await _ in XcodeChat.sendMessage(
                    "Reply with only the word pong.",
                    to: .conversation(id: id, project: ScenarioTestCommon.project),
                    permissionModeOverride: nil
                ) {}
            }
            try await Self.$current.withValue(id) { try await function() }
        }

        /// Teardown: the chat's transcript, its snapshots, then the chat. Best effort: whatever is missing is skipped.
        private static func delete(id: String, store: URL) {
            if let sessionID = ChatStore.Chat.load(store: store, id: id)?.sessionID,
                let provider = try? ChatStore.provider(store: store, conversationID: id),
                let transcript = try? provider.transcriptFile(sessionID: sessionID)
            {
                try? FileManager.default.removeItem(at: transcript)
            }
            let turns =
                (ChatStore.readPlist(at: store.appending(path: "\(id)/conversation.plist")) as? [String: Any])?[
                    "transcriptMessages"] as? [[String: Any]] ?? []
            for snapshot in turns.flatMap({ [$0["snapshotIdBefore"], $0["snapshotIdAfter"]] }).compactMap({ $0 as? String }) {
                try? FileManager.default.removeItem(at: store.appending(path: "Snapshots/\(snapshot).plist"))
            }
            try? ChatStore.delete(conversationID: id, store: store)
        }
    }

    extension Trait where Self == TestChat {
        /// A chat of Demo10 for the test, deleted after it (`TestChat`).
        static var testChat: Self { Self() }

        /// A chat of Demo10 with its session started (a first turn), deleted after the test (`TestChat`).
        static var startedTestChat: Self { Self(started: true) }
    }
#endif
