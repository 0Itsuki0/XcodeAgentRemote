//
//  AgentProvider.swift
//  XcodeAgentRemote
//
//  Created by Itsuki on 2026/11/19.
//

import Foundation

/// One agent Xcode can run (Claude, Codex, ...): where its sessions live and how to read them.
/// Implemented per provider in `Providers/`.
nonisolated protocol AgentProvider: SendableMetatype {
    /// The executable name accepted by `xcrun mcpbridge run-agent`.
    static var agent: String { get }
    /// The name Xcode shows for the agent, e.g. "Claude Agent".
    static var displayName: String { get }
    /// Xcode's stored provider key, which can differ from its executable name.
    static var storedProviderIdentifier: String { get }
    /// A session's events, from the agent's own session storage.
    static func history(sessionID: String) throws -> [ChatEvent]
    /// The folder the agent ran a session in, if the session records it.
    static func workingDirectory(sessionID: String) -> URL?
    /// The session's most recently selected model, if recorded and known.
    static func selectedModel(sessionID: String) -> AgentModel?

    // MARK: - Running a turn (XcodeChat/XcodeChat.swift)

    /// `chatModelDefinitionIdentifier.modelIdentifier` of the agent's chats, e.g. "claude-code".
    static var modelIdentifier: String { get }
    /// A session id for a new chat. A provider that assigns its own id reports it through `TurnRequest.sessionStarted`.
    static func newSessionID() -> String
    /// File that stores the transcript for a session
    static func transcriptFile(sessionID: String) throws(XcodeChatError) -> URL
    /// Runs one turn of the agent in `request.workingDirectory` and streams its events (not the prompt).
    /// If the agent asks the user (permission to use a tool, questions, a plan), waits for the answer to that tool use
    /// (`PendingUserRequestHandler.waitForAnswer`); no answer is a deny. Records the file content around its
    /// file-changing tool uses, and the ones it denied, in `request.records`.
    /// Throws `XcodeChatError.agentFailed` (after all events) if the agent reports an error.
    /// Cancelling (stopping the iteration) stops the agent.
    static func runTurn(_ request: TurnRequest) -> AsyncThrowingStream<
        ChatEvent, Error
    >
    /// The session's tool use that waits for the user's answer: its last tool use, if it has no result and is a
    /// request (a question / plan, or marked waiting: `PendingToolUses`); nil if there is none.
    static func pendingToolUse(sessionID: String) -> ChatEvent.ToolUse?
    /// Removes a tool use and its result from the session's transcript (an earlier tool use the agent repeated).
    static func removeToolUse(_ toolUseID: String, sessionID: String) throws
    /// Removes the result the agent wrote for a tool use when it was stopped while the tool ran (Xcode's project
    /// closed), and the interrupted text after it if any, so the tool use is left without a result. A result the tool
    /// produced itself (it finished before the stop) stays. Returns whether there was one to remove.
    static func removeStoppedResult(of toolUseID: String, sessionID: String)
        throws -> Bool
    /// For an answer given by resuming the session (its tool use had no result): removes what the agent wrote on
    /// resuming (its interrupted result, and the agent's reply to it), and makes the resume prompt the tool use's result,
    /// the user's answer. Returns whether there was an interrupted result.
    static func replaceResumeInterruption(
        with answer: ChatEvent.UserResponse,
        prompt: String,
        sessionID: String
    ) throws -> Bool
    /// Whether the tool use always waits for the user (a question, a plan, …), whatever the settings: it is shown as its
    /// request (`ChatEvent.userRequest`), not as a tool use.
    static func alwaysWaitsForUser(_ toolUse: ChatEvent.ToolUse) -> Bool
    /// Whether two tool uses are the same call (the same tool, with the same input that matters).
    static func isSameCall(
        _ toolUse: ChatEvent.ToolUse,
        _ other: ChatEvent.ToolUse
    ) -> Bool
    /// The card Xcode shows for one of the agent's tool uses; nil if it never finished (no result).
    static func card(
        for toolUse: ChatEvent.ToolUse,
        result: ChatEvent.ToolResult?,
        record: ToolUseRecords.Record?
    ) -> ChatCard.Card?
}

nonisolated extension AgentProvider {
    static var storedProviderIdentifier: String { agent }
    /// Xcode's id for the agent (`AgentProviderInfo.id`): its chat model identifier.
    static var id: String { modelIdentifier }
}

/// The providers implemented so far.
nonisolated enum AgentProviders {
    static let all: [any AgentProvider.Type] = [ClaudeProvider.self, CodexProvider.self]

    /// The provider of an agent, by its id (`AgentProviderInfo.id`); nil if this app doesn't implement it.
    static func provider(for id: String) -> (any AgentProvider.Type)? {
        all.first { $0.id == id }
    }

    /// Every agent Xcode has: the built-in agents it has models cached for, then the custom ACP agents.
    static func infos() -> [AgentProviderInfo] {
        XcodeAgentConfiguration.gatewayModelAgentIDs().map { info(for: $0) }
            + XcodeAgentConfiguration.acpAgents().map { info(for: $0.id, name: $0.name) }
    }

    /// An agent's info: its provider if this app implements it, and the models Xcode has cached for it.
    /// `name`: the name Xcode shows, if known (a custom ACP agent's); else the provider's, else the id.
    static func info(for id: String, name: String? = nil) -> AgentProviderInfo {
        let models = XcodeAgentConfiguration.gatewayModels(of: id)
        let provider = provider(for: id)
        return AgentProviderInfo(
            id: id,
            name: name ?? provider?.displayName ?? id,
            supported: provider != nil,
            models: models?.models ?? [],
            defaultModel: models?.defaultModel,
            supportsCustomModelIdentifier: models?.supportsCustomModelIdentifier ?? false)
    }
}
