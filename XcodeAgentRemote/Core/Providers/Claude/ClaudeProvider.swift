//
//  ClaudeProvider.swift
//  XcodeAgentRemote
//
//  Created by Itsuki on 2026/11/15.
//

import Foundation

nonisolated enum ClaudeProvider {}

// MARK: - Provider

nonisolated extension ClaudeProvider: AgentProvider {
    static let agent = "claude"
    static let displayName = "Claude Agent"

    /// Xcode's config folder for its Claude agent (`CLAUDE_CONFIG_DIR`).
    static let configDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appending(
            path: "Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig"
        )

    /// `<config>/projects/<project-dir>/<sessionID>.jsonl`
    static func transcriptFile(sessionID: String) throws(XcodeChatError) -> URL
    {
        let projects = configDirectory.appending(path: "projects")
        let folders =
            (try? FileManager.default.contentsOfDirectory(
                at: projects,
                includingPropertiesForKeys: nil
            )) ?? []

        let url = folders.lazy.compactMap {
            ChatStore.item(named: sessionID, suffix: ".jsonl", in: $0)
        }.first

        guard let url else {
            throw XcodeChatError.transcriptMissing(sessionID: sessionID)
        }
        return url

    }

    /// A session's events, with the requests to the user (`ChatEvent.userRequest`) the transcript shows.
    static func history(sessionID: String) throws -> [ChatEvent]
    {
        let transcript = try transcriptFile(sessionID: sessionID)
        let events = try SessionHistory.load(contentsOf: transcript).flatMap(
            \.chatEvents
        )
        return addingUserRequests(
            to: events,
            transcript: try Data(contentsOf: transcript),
            sessionID: sessionID
        )
    }

    /// The `cwd` recorded in the session's transcript.
    static func workingDirectory(sessionID: String) -> URL? {
        guard let transcript = try? transcriptFile(sessionID: sessionID),
            let data = try? Data(contentsOf: transcript)
        else { return nil }
        for line in data.split(separator: UInt8(ascii: "\n")) {
            if let cwd =
                (try? JSONDecoder().decode(TranscriptCWD.self, from: Data(line)))?
                .cwd
            {
                return URL(filePath: cwd, directoryHint: .isDirectory)
            }
        }
        return nil
    }

    static func selectedModel(sessionID: String) -> AgentModel? {
        guard let transcript = try? transcriptFile(sessionID: sessionID),
            let data = try? Data(contentsOf: transcript)
        else { return nil }
        return selectedModel(
            in: data,
            models: AgentProviders.info(for: id).models
        )
    }

    /// The model of the latest main-chain assistant message (`message.model`), skipping `<synthetic>` ones.
    static func selectedModel(in data: Data, models: [AgentModel]) -> AgentModel? {
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard
                let entry = try? JSONDecoder().decode(
                    TranscriptModel.self,
                    from: Data(line)
                ),
                entry.type == "assistant",
                entry.isSidechain != true,
                let model = entry.message?.model,
                model != "<synthetic>"
            else { continue }
            return models.first { $0.id == model || $0.resolvedModel == model }
        }
        return nil
    }
}
