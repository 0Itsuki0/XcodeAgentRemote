//
//  ChatGatewayModels.swift
//  XcodeAgentRemote
//
//  The models each provider's agent offers, as Xcode caches them.
//

import Foundation

nonisolated extension XcodeAgentConfiguration {

    /// Xcode's cache of the models an agent reported: `com.apple.dt.Xcode` → `IDEChatGatewayModels.<Xcode's id for
    /// the agent>`, JSON data (`{"models": [...], "defaultModel": {...}, "supportsCustomModelIdentifier": true}`).
    struct GatewayModels: Decodable, Sendable {
        var models: [AgentModel]
        var defaultModel: AgentModel?
        var supportsCustomModelIdentifier: Bool?
    }

    private static let domain = "com.apple.dt.Xcode"
    private static let gatewayModelsKeyPrefix = "IDEChatGatewayModels."

    /// The built-in agents Xcode has models cached for: the `<id>` of every `IDEChatGatewayModels.<id>` key.
    static func gatewayModelAgentIDs() -> [String] {
        CFPreferencesAppSynchronize(domain as CFString)  // re-read: Xcode may have refreshed it since
        let keys =
            CFPreferencesCopyKeyList(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? []
        return keys.filter { $0.hasPrefix(gatewayModelsKeyPrefix) }
            .map { String($0.dropFirst(gatewayModelsKeyPrefix.count)) }
            .sorted()
    }

    /// The models Xcode has cached for a built-in agent (`AgentProviderInfo.id`); nil if it has none.
    static func gatewayModels(of agentID: String) -> GatewayModels? {
        CFPreferencesAppSynchronize(domain as CFString)  // re-read: Xcode may have refreshed it since
        guard
            let data = CFPreferencesCopyAppValue("\(gatewayModelsKeyPrefix)\(agentID)" as CFString, domain as CFString) as? Data
        else { return nil }
        return try? JSONDecoder().decode(GatewayModels.self, from: data)
    }

    /// A custom ACP agent added in Xcode: `~/Library/Developer/Xcode/CodingAssistant/ACP/<id>.plist`.
    struct ACPAgent: Decodable, Sendable {
        /// The plist's file name (a UUID); not in the plist.
        var id: String = ""
        var name: String
        /// The agent's executable.
        var agent: String

        private enum CodingKeys: String, CodingKey { case name, agent }
    }

    static let acpDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Developer/Xcode/CodingAssistant/ACP", directoryHint: .isDirectory)

    /// The custom ACP agents added in Xcode, by name.
    static func acpAgents() -> [ACPAgent] {
        let files =
            (try? FileManager.default.contentsOfDirectory(at: acpDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "plist" }
            .compactMap { file -> ACPAgent? in
                guard let data = try? Data(contentsOf: file),
                    var agent = try? PropertyListDecoder().decode(ACPAgent.self, from: data)
                else { return nil }
                agent.id = file.deletingPathExtension().lastPathComponent
                return agent
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
