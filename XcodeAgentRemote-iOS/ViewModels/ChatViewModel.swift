//
//  ChatViewModel.swift
//  XcodeAgentRemote
//
//  Created by Itsuki on 2026/11/23.
//

import SwiftUI

private let logger = Logger.shared
private let category = Logger.category(#fileID)

@Observable class ChatViewModel {

    /// NOT using getters from `conversationDetail` so that
    /// 1. they can be set individually as necessary
    /// 2. ensure non-nil

    let conversationId: String
    /// should be the same as the store, but here for consistency
    let projectId: String
    /// The project (`.xcodeproj` / `.xcworkspace`) the chat belongs to, sent with each message.
    let projectFile: URL

    private(set) var conversationName: String
    private(set) var projectName: String

    private(set) var history: [ChatEvent] = []

    private(set) var lastActivityDate: Date?

    private(set) var pendingUserRequest: [ChatEvent.UserRequest] = []

    var providerInfo: AgentProviderInfo? {
        return conversationDetail?.provider
    }

    var selectedModel: AgentModel? {
        return conversationDetail?.selectedModel ?? providerInfo?.defaultModel
            ?? providerInfo?.models.first
    }

    private var conversationDetail: XcodeConversationDetail?

    /// whether the mac app is watching the chat for updates
    private(set) var isWatching: Bool

    /// Networking states
    private(set) var isResponding: Bool = false

    private(set) var isFetching: Bool = false

    private(set) var isProcessingWatch: Bool = false

    private(set) var isRenaming: Bool = false

    private(set) var fetchError: Error? = nil {
        didSet {
            guard let fetchError else { return }
            logger.error(category: category, error: fetchError)
        }
    }

    /// Error to display as alert: watch/unwatch, rename
    var alertError: Error? = nil {
        didSet {
            guard let alertError else { return }
            logger.error(category: category, error: alertError)
        }
    }

    var turnError: Error? = nil {
        didSet {
            guard let turnError else { return }
            logger.error(category: category, error: turnError)
        }
    }

    private let apiClient: APIServerClient

    // TODO: - consider changing the value to a setting option
    private let permissionTimeout: TimeInterval = 5 * 60

    /// id to force the entire history to refresh
    private(set) var historyViewID = UUID()

    private let isNewConversation: Bool

    /// wether the app should perform server calls other than send messages
    /// ex: save / watch / read / fetch  / rename on the conversation
    /// actions on a a new conversation without any message will fail
    /// because the conversation is technically speaking not created yet.
    var allowNonMessageAction: Bool {
        if !isNewConversation { return true }
        return !self.history.isEmpty
    }

    /// New Conversation
    init(
        apiClient: APIServerClient,
        provider: AgentProviderInfo,
        conversationName: String,
        projectName: String,
        projectId: String,
        projectFile: URL,
        projectStore: URL,
    ) {
        self.apiClient = apiClient
        self.conversationId = UUID().uuidString
        self.conversationName = conversationName
        self.projectName = projectName
        self.projectId = projectId
        self.projectFile = projectFile
        self.isNewConversation = true
        self.isWatching = false

        self.conversationDetail = .init(
            id: conversationId,
            name: conversationName,
            provider: provider,
            isArchived: false,
            isUnread: false,
            history: [],
            project: .init(
                name: projectName,
                projectFile: projectFile,
                store: projectStore
            )
        )
    }

    /// Existing conversation
    init(
        apiClient: APIServerClient,
        conversationId: String,
        conversationName: String,
        projectName: String,
        projectId: String,
        projectFile: URL,
        lastActivityDate: Date?,
        isWatching: Bool
    ) {
        self.apiClient = apiClient
        self.conversationId = conversationId
        self.conversationName = conversationName
        self.projectName = projectName
        self.projectId = projectId
        self.projectFile = projectFile
        self.lastActivityDate = lastActivityDate
        self.isWatching = isWatching
        self.isNewConversation = false
    }

    #if DEBUG
        init(debugEventJson: URL?) {
            /// when using debugEventJson, API will not be called
            self.apiClient = APIServerClient(baseURL: URL.temporaryDirectory)
            self.conversationId = DebugConstants.claudeConversationId
            self.conversationDetail = .init(
                id: DebugConstants.claudeConversationId,
                name: "DebugConversation",
                isArchived: false,
                isUnread: false,
                history: Self.loadHistoryFromFile(debugEventJson),
                project: .init(
                    name: "DebugProject",
                    store: URL.temporaryDirectory
                )
            )
            self.conversationName = "DebugConversation"
            self.projectName = "DebugProject"
            self.projectId = "Debug-Hash"
            self.projectFile = DebugConstants.projectFile
            self.lastActivityDate = Date()
            self.isWatching = false
            self.isNewConversation = false
        }

        private static func loadHistoryFromFile(_ url: URL?) -> [ChatEvent] {
            do {
                guard let url else {
                    logger.info(
                        category: category,
                        message: "Debug sample URL not found."
                    )
                    return []
                }
                let data = try Data(contentsOf: url)
                return try JSONDecoder().decode([ChatEvent].self, from: data)
            } catch {
                logger.error(category: category, error: error)
                return []
            }
        }

    #endif

    func fetchConversationDetail() async {
        guard !self.isFetching else { return }
        guard self.allowNonMessageAction else { return }
        self.fetchError = nil
        self.isFetching = true
        defer { self.isFetching = false }
        do {
            let conversationDetail = try await apiClient.conversation(
                id: self.conversationId
            )
            self.conversationDetail = conversationDetail
            self.updateConversationParameters()
            self.markConversationAsRead()
        } catch {
            self.fetchError = error
            self.conversationDetail = nil
        }
    }

    func renameConversation(to name: String) {
        guard name.trimmed != self.conversationName.trimmed,
            !name.trimmed.isEmpty
        else { return }
        guard !self.isRenaming else { return }
        guard self.allowNonMessageAction else {
            /// this new name will be reflected on the first message
            self.conversationName = name
            return
        }

        self.alertError = nil
        self.isRenaming = true
        defer { self.isRenaming = false }

        Task {
            do {
                let _ = try await apiClient.renameConversation(
                    id: conversationId,
                    to: name
                )
                self.conversationName = name
            } catch {
                self.alertError = error
            }
        }
    }

    func watchConversation(shouldWatch: Bool) {
        guard !self.isProcessingWatch else { return }
        guard self.allowNonMessageAction else { return }

        self.alertError = nil
        self.isProcessingWatch = true
        defer { self.isProcessingWatch = false }

        Task {
            do {
                let _ = try await apiClient.watch(
                    conversationID: conversationId,
                    shouldWatch
                )
                self.isWatching = shouldWatch
            } catch {
                self.alertError = error
            }
        }
    }

    /// **Best effort** marking a conversation as read.
    /// Do it in background instead of waiting.
    /// Error: logging only
    private func markConversationAsRead() {
        Task {
            do {
                let _ = try await apiClient.markRead(
                    conversationID: conversationId
                )
            } catch {
                logger.error(category: category, error: error)
            }
        }
    }

    private func updateConversationParameters() {
        /// NOT resetting in case the failure is just a temporary network error
        guard let conversationDetail else { return }
        conversationName = conversationDetail.displayName
        projectName = conversationDetail.project.name
        let resetHistory =
            !self.history.isEmpty && self.history != conversationDetail.history
        history = conversationDetail.history
        pendingUserRequest = history.waitingForUser
        isWatching = conversationDetail.isWatching
        logger.info(
            category: category,
            message:
                "update conversation parameter Pending user request count: \(self.pendingUserRequest.count)"
        )
        if resetHistory { historyViewID = UUID() }
    }

    // TODO: -
    // 1. with for try loop, if event is a user request, start a timer count down permissionTimeout
    // 2. show a count down in the view
    // 3. on timeout, cancel the task and reload the history
    func sendMessage(
        _ prompt: String,
        permissionModeOverride: PermissionMode,
        modelID: String? = nil
    ) {
        guard !self.isResponding else { return }

        let isNew = self.isNewConversation && self.history.isEmpty

        self.appendHistory(.userMessage(prompt))
        self.isResponding = true
        self.turnError = nil
        let stream: AsyncThrowingStream<ChatEvent, Error>
        if isNew {
            stream = apiClient.startConversation(
                id: self.conversationId,
                projectFile: projectFile,
                agent: self.providerInfo?.id ?? "claude-code",
                name: conversationName,
                prompt: prompt,
                permissionModeOverride: permissionModeOverride,
                permissionTimeout: self.permissionTimeout,
                modelID: modelID
            )
        } else {
            stream = apiClient.sendMessage(
                prompt,
                conversationID: conversationId,
                projectFile: projectFile,
                permissionModeOverride: permissionModeOverride,
                permissionTimeout: self.permissionTimeout,
                modelID: modelID
            )
        }

        self.streamEvent(stream)
    }

    func answerPermission(
        toolUseID: String,
        allow: Bool,
        message: String?
    ) {
        let userResponse: ChatEvent.UserResponse = .permission(
            toolUseID: toolUseID,
            allow: allow,
            message: message
        )
        self.answer(with: userResponse)
    }

    func answerQuestions(
        toolUseID: String,
        answers: [String: [String]]
    ) {
        let userResponse: ChatEvent.UserResponse = .questions(
            toolUseID: toolUseID,
            answers: answers
        )
        self.answer(with: userResponse)
    }

    func declineQuestions(
        toolUseID: String,
        message: String?
    ) {
        let userResponse: ChatEvent.UserResponse = .declineQuestions(
            toolUseID: toolUseID,
            message: message
        )
        self.answer(with: userResponse)
    }

    func answerPlanApproval(
        toolUseID: String,
        approve: Bool,
        feedback: String?
    ) {
        let userResponse: ChatEvent.UserResponse = .planApproval(
            toolUseID: toolUseID,
            approve: approve,
            feedback: feedback
        )
        self.answer(with: userResponse)
    }

    private func answer(with userResponse: ChatEvent.UserResponse) {
        guard !self.isResponding else { return }
        self.pendingUserRequest.removeAll {
            $0.toolUseID == userResponse.toolUseID
        }
        self.appendHistory(.userResponse(userResponse))
        self.fetchError = nil
        self.isResponding = true
        let stream = apiClient.answer(
            userResponse,
            conversationID: conversationId
        )
        self.streamEvent(stream)
    }

    private func streamEvent(_ stream: AsyncThrowingStream<ChatEvent, Error>) {
        Task { [weak self] in
            guard let self else { return }
            defer { self.isResponding = false }
            do {
                self.lastActivityDate = Date()
                for try await event in stream {
                    logger.info(category: category, message: "Event: \(event)")
                    self.appendHistory(event)
                }
                self.pendingUserRequest = history.waitingForUser
                logger.info(
                    category: category,
                    message:
                        "stream event Pending user request count: \(self.pendingUserRequest.count)"
                )
                self.lastActivityDate = Date()
            } catch {
                self.turnError = error
            }
        }
    }

    private func appendHistory(_ event: ChatEvent) {
        self.history.append(event)
    }
}
