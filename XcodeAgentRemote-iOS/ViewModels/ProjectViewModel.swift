//
//  ProjectViewModel.swift
//  XcodeAgentRemote
//
//  Created by Itsuki on 2026/11/24.
//

import SwiftUI

extension Array where Element == XcodeConversation {
    subscript(_ id: String) -> XcodeConversation? {
        get {
            return self.first(where: { $0.id.lowercased() == id.lowercased() })
        }
        set {
            guard
                let index = self.firstIndex(where: {
                    $0.id.lowercased() == id.lowercased()
                }), let newValue
            else {
                return
            }
            self[index] = newValue
        }
    }
}

extension Array where Element == XcodeProject {
    subscript(_ id: String) -> XcodeProject? {
        get {
            return self.first(where: { $0.id.lowercased() == id.lowercased() })
        }
        set {
            guard
                let index = self.firstIndex(where: {
                    $0.id.lowercased() == id.lowercased()
                }), let newValue
            else {
                return
            }
            self[index] = newValue
        }
    }
}

private let logger = Logger.shared
private let category = Logger.category(#fileID)

@Observable class ProjectViewModel {
    private(set) var projects: [XcodeProject] = []

    private(set) var fetchError: NetworkError? {
        didSet {
            guard let fetchError else { return }
            logger.error(category: category, error: fetchError)
        }
    }

    let apiClient: APIServerClient

    private(set) var isFetching: Bool = false

    @ObservationIgnored
    private var observationToken: NotificationCenter.ObservationToken?

    init(apiClient: APIServerClient) {
        self.apiClient = apiClient

        self.observationToken = NotificationCenter.default.addObserver(
            of: Never.self,
            for: .selectedConversationDidChange
        ) { [weak self] message in
            guard let self else { return }
            self.handleSelectedConversationDidChange(message)
        }
    }

    private func handleSelectedConversationDidChange(
        _ message: SelectedConversationDidChange
    ) {
        guard let conversation = message.conversation else {
            return
        }

        if self.projects[conversation.projectId]?.conversations[
            conversation.conversationId
        ] == nil {
            Task {
                /// a little wait for the server to reflect
                try? await Task.sleep(for: .milliseconds(200))
                await self.loadProjects()
            }
            return
        }

        self.projects[conversation.projectId]?.conversations[
            conversation.conversationId
        ]?.isUnread = false
        switch message.changeType {
        case .newMessage(let date):
            self.projects[conversation.projectId]?.conversations[
                conversation.conversationId
            ]?.lastActivityDate = date
        case .rename(let string):
            self.projects[conversation.projectId]?.conversations[
                conversation.conversationId
            ]?.name = string
        case nil:
            break
        }
    }

    private func projectForConversation(_ id: String) -> XcodeProject? {
        return self.projects.first(where: {
            $0.conversations[id] != nil
        })
    }

    func loadProjects() async {
        guard !isFetching else { return }
        self.isFetching = true
        self.fetchError = nil
        defer {
            isFetching = false
        }
        do {
            self.projects = try await apiClient.projects()
            self.projects = projects
        } catch {
            self.fetchError = error
            self.projects = []
        }
    }
}
