//
//  ProviderTypes.swift
//  XcodeAgentRemote
//
//  Created by Itsuki on 2026/11/25.
//

import Foundation

/// One model of a provider, as its agent reports it.
nonisolated struct AgentModel: Codable, Hashable, Sendable, Equatable {
    /// The id the agent is given, e.g. "opus", "default".
    /// This value is not guaranteed to be unique
    var id: String
    /// Its display name, e.g. "Opus 5.5".
    var name: String
    /// The model the id stands for, e.g. "claude-opus-5-5".
    var resolvedModel: String
    var isAvailable: Bool
    /// It can run in Auto permission mode.
    var supportsAutoMode: Bool

    private enum CodingKeys: String, CodingKey {
        case id, name, resolvedModel, isAvailable, supportsAutoMode
    }
}

nonisolated extension AgentModel {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        resolvedModel =
            try container.decodeIfPresent(String.self, forKey: .resolvedModel)
            ?? id
        isAvailable = try container.decode(Bool.self, forKey: .isAvailable)
        supportsAutoMode =
            try container.decodeIfPresent(Bool.self, forKey: .supportsAutoMode)
            ?? false
    }
}

/// The agents Xcode can run: `xcrun mcpbridge run-agent <agent>`
/// ("Supported agents: antigravity, claude, claude-ext, codex, copilot, mock-agent").
/// claude-ext and mock-agent are left out as they are not supported from Xcode UI
nonisolated enum AgentProviderName: String, Codable, CaseIterable, Sendable,
    Hashable, Equatable
{
    case antigravity
    case claude
    case codex
    case copilot
    
    var xcodeDisplayName: String {
        switch self {
        case .claude:
            "Claude Agent"
        default:
            self.rawValue.capitalized
        }
    }
}
