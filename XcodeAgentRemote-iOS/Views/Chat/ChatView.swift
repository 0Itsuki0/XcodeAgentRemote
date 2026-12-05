//
//  ChatView.swift
//  BrowserByItsuki
//
//  Created by Itsuki on 2025/10/29.
//

import SwiftUI

struct SelectedConversationDidChange: NotificationCenter.MainActorMessage {
    typealias Subject = Never

    struct Conversation: Sendable, Hashable, Equatable {
        var conversationId: String
        var projectId: String
    }
    enum ChangeType: Hashable, Equatable {
        case newMessage(Date)
        case rename(String)
    }

    let conversation: Conversation?
    let changeType: ChangeType?
}

extension NotificationCenter.MessageIdentifier
where
    Self == NotificationCenter.BaseMessageIdentifier<
        SelectedConversationDidChange
    >
{
    static var selectedConversationDidChange: Self { .init() }
}

#if DEBUG
    extension ChatView {
        static func debugUI() -> ChatView {
            let viewModel = ChatViewModel(
                debugEventJson: DebugConstants.chatEventJsonURL
            )
            return ChatView(
                chatViewModel: viewModel,
                conversationName: viewModel.conversationName
            )
        }

        static func debugServerCall(_ apiClient: APIServerClient) -> ChatView {
            let name = "Debug Conversation"
            return ChatView(
                chatViewModel: ChatViewModel(
                    apiClient: apiClient,
                    conversationId: DebugConstants.claudeConversationId,
                    conversationName: name,
                    projectName: "Debug Project",
                    projectId: DebugConstants.chatStore,
                    projectFile: DebugConstants.projectFile,
                    lastActivityDate: Date(),
                    isWatching: true
                ),
                conversationName: name
            )
        }
    }
#endif

extension ChatView {

    /// New conversation
    init(
        apiClient: APIServerClient,
        provider: AgentProviderInfo,
        conversationName: String,
        projectName: String,
        projectId: String,
        projectFile: URL,
        projectStore: URL,
    ) {
        self.chatViewModel = ChatViewModel(
            apiClient: apiClient,
            provider: provider,
            conversationName: conversationName,
            projectName: projectName,
            projectId: projectId,
            projectFile: projectFile,
            projectStore: projectStore,
        )
        self.conversationName = conversationName
    }

    /// Existing conversation
    init(
        apiClient: APIServerClient,
        conversation: XcodeConversation,
        projectName: String,
        /// store: Xcode chat store folder (`<ProjectName>-<hash>`, name or path).
        projectId: String,
        projectFile: URL,
    ) {
        self.chatViewModel = ChatViewModel(
            apiClient: apiClient,
            conversationId: conversation.id,
            conversationName: conversation.displayName,
            projectName: projectName,
            projectId: projectId,
            projectFile: projectFile,
            lastActivityDate: conversation.lastActivityDate,
            isWatching: conversation.isWatching
        )
        self.conversationName = conversation.displayName
    }
}

struct ChatView: View {
    @State private var chatViewModel: ChatViewModel

    private var history: [ChatEvent] {
        chatViewModel.history
    }

    /// user response will be cover together with
    private var nonResponseHistory: [ChatEvent] {
        return history.filter {
            $0.userResponse == nil
        }
    }
    /// id to force the entire history to refresh
    private var historyViewID: UUID {
        chatViewModel.historyViewID
    }

    @FocusState private var focused

    @State private var scrollPositionID: Int? = nil

    @State private var fetchID: Int = 0

    @State private var conversationName: String

    private let standardSpacing: CGFloat = UIConstants.standardSpacing

    private let bottomSpacer = Int.max

//    private var cardBackground: some View {
//        RoundedRectangle(cornerRadius: standardSpacing).fill(
//            .secondary.opacity(0.5)
//        )
//    }
//
//    private var cardPadding: CGFloat { standardSpacing * 2 / 3 }

    var body: some View {
        Group {
            if let error = chatViewModel.fetchError {
                self.errorView(error)
            } else {
                self.mainChatView
            }
        }
        .task(id: fetchID) {
            await chatViewModel.fetchConversationDetail()
        }
        .navigationTitle($conversationName)
        /// binding will only change after user confirm the finish
        /// it will **not** update as user types so we can perform server action by simply watching the change of this value.
        /// `renameAction` modifier will NOT be triggered in this case
        .onChange(of: conversationName) {
            guard conversationName.trimmed != chatViewModel.conversationName,
                !conversationName.trimmed.isEmpty
            else {
                conversationName = chatViewModel.conversationName
                return
            }
            self.chatViewModel.renameConversation(to: conversationName)
        }
        // TODO: - factor NotificationCenter.default.post out to a new function
        .onChange(of: chatViewModel.conversationName) {
            self.conversationName = chatViewModel.conversationName
            NotificationCenter.default.post(
                SelectedConversationDidChange(
                    conversation: .init(
                        conversationId: chatViewModel.conversationId,
                        projectId: chatViewModel.projectId,
                    ),
                    changeType: .rename(chatViewModel.conversationName)
                )
            )
        }
        .navigationSubtitle(chatViewModel.projectName)
        .navigationBarTitleDisplayMode(.inline)
        .onTapGesture {
            self.focused = false
        }
        .environment(self.chatViewModel)
    }

    @ContentBuilder
    private func errorView(_ error: Error) -> some View {
        ContentUnavailableView {
            Label(
                "Error fetching conversations",
                systemImage: "laptopcomputer.trianglebadge.exclamationmark"
            )
        } description: {
            Text(error.localizedDescription.trimmed)
                .padding(.top, UIConstants.standardSpacing)
        } actions: {
            Button("Retry") {
                fetchID += 1
            }
            .disabled(chatViewModel.isFetching)
        }
    }

    @ContentBuilder
    private var mainChatView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: standardSpacing) {
                ForEach(nonResponseHistory.enumerated(), id: \.offset) {
                    _,
                    event in
                    ChatEventView(event: event, history: self.history)
                }
                .id(historyViewID)

                EmptyView()
                    .frame(height: standardSpacing / 2)
                    .id(bottomSpacer)
            }
            .contentMargins(.top, 0)
            .scrollTargetLayout()
            .background(.background)
            .padding(.all, standardSpacing)
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: .top
            )
        }
        .scrollDisabled(history.isEmpty)
        .refreshable {
            /// Calling `fetchConversationDetail` here will cause the request getting cancelled immediately
            self.fetchID += 1
        }
        .onDisappear {
            NotificationCenter.default.post(
                SelectedConversationDidChange(
                    conversation: nil,
                    changeType: nil
                )
            )
        }
        .scrollPosition(id: $scrollPositionID, anchor: .bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: history, initial: true) {
            /// Notes:
            /// - history.count > 1 instead of empty check because
            /// a new conversation with only user message is not available on the server side yet
            /// - Not using `onAppear` to
            ///     1. only update if there is history / fetch success
            ///     2. set lastActivityDate as messages sent
            guard history.count > 1,
                let lastActivityDate = chatViewModel.lastActivityDate
            else { return }
            NotificationCenter.default.post(
                SelectedConversationDidChange(
                    conversation: .init(
                        conversationId: chatViewModel.conversationId,
                        projectId: chatViewModel.projectId,
                    ),
                    changeType: .newMessage(lastActivityDate)
                )
            )
        }
        .onChange(of: chatViewModel.turnError == nil, initial: true) {
            self.scrollToEnd()
        }
        .onChange(of: nonResponseHistory, initial: true) {
            self.scrollToEnd()
        }
        .onChange(of: chatViewModel.pendingUserRequest, initial: true) {
            self.scrollToEnd()
        }
        .overlay { centerOverlay }
        .overlay(alignment: .bottom) {
            let ids = [nonResponseHistory.count - 1] + [bottomSpacer]
            if let scrollPositionID, !ids.contains(scrollPositionID) {
                Button("", systemImage: "arrow.down") {
                    self.scrollToEnd()
                }
                .buttonBorderShape(.circle)
                .buttonStyle(.glass)
                .padding(.all, standardSpacing)
            }
        }
        .safeAreaBar(edge: .bottom) {
            EntryView(focused: $focused)
        }
        .toolbar {
            /// Disable watching for new conversation without any history
            /// because the conversation, technically speaking, does not exist on the mac yet
            if self.chatViewModel.allowNonMessageAction {
                ToolbarItem(placement: .topBarTrailing) {
                    /// try to watch a conversation without a history will fail
                    /// However, not disabling it here so that we can show the error message on why we cannot watch.
                    Button(chatViewModel.isWatching ? "Unwatch" : "Watch") {
                        chatViewModel.watchConversation(
                            shouldWatch: !chatViewModel.isWatching
                        )
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.link)
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .labelsHidden()
        .labelStyle(.iconOnly)
        .multilineTextAlignment(.leading)
        .alert(error: $chatViewModel.alertError, actions: {})
    }

    @ContentBuilder
    private var centerOverlay: some View {
        if nonResponseHistory.isEmpty {
            if chatViewModel.isFetching {
                ProgressView()
                    .controlSize(.extraLarge)
            } else if chatViewModel.fetchError == nil {
                ContentUnavailableView(
                    label: {
                        Label(
                            "No conversations",
                            systemImage: "text.bubble"
                        )
                    },
                    description: {
                        Text("Send a message to start")
                    },
                    actions: {
                        if self.chatViewModel.allowNonMessageAction {
                            Button("Refresh") { fetchID += 1 }
                        }
                    }
                )
                .frame(maxHeight: .infinity, alignment: .center)
            }
        }
    }

    private func scrollToEnd() {
        scrollPositionID = nil
        guard !nonResponseHistory.isEmpty else {
            return
        }
        Task {
            try? await Task.sleep(for: .milliseconds(10))
            withAnimation(.linear(duration: 0)) {
                scrollPositionID = bottomSpacer
            }
        }
    }
}

struct ChatEventView: View {
    let event: ChatEvent
    let history: [ChatEvent]

    private let standardSpacing: CGFloat = UIConstants.standardSpacing

    private let bottomSpacer = Int.max

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: standardSpacing).fill(
            .secondary.opacity(0.5)
        )
    }

    private var cardPadding: CGFloat { standardSpacing * 2 / 3 }

    var body: some View {
        switch event {
        case .userMessage(let text):
            self.userMessage(text)
        case .toolUse(let toolUse):
            self.toolUse(
                toolUse,
                errored: history.result(
                    for: toolUse
                )?.isError ?? false
            )
        case .toolResult(let toolResult):
            self.toolResult(toolResult)
        case .userRequest(let request):
            self.userRequest(
                request,
                response: history.response(
                    for: request
                )
            )
        case .userResponse(_):
            /// already covered under `.userRequest`
            EmptyView()
        case .assistantMessage(let text):
            self.assistantMessage(text)
        case .intermediate(let text):
            self.secondaryMessage(text)
        }
    }

    @ContentBuilder
    private func userMessage(_ text: String) -> some View {
        Text(text.trimmed)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.all, cardPadding)
            .background(cardBackground)
            .padding(.leading, standardSpacing * 3)
    }

    /// `errored`: either a tool execution error or a user denial
    @ContentBuilder
    private func toolUse(
        _ toolUse: ChatEvent.ToolUse,
        errored: Bool
    )
        -> some View
    {
        self.assistantCard(
            leadingIcon: "wrench.and.screwdriver",
            title: toolUse.name,
            description: toolUse.jsonInput,
            showExclamation: errored
        )
    }

    @ContentBuilder
    private func toolResult(_ toolResult: ChatEvent.ToolResult) -> some View {
        self.secondaryMessage(toolResult.output)
    }

    @ContentBuilder
    private func userRequest(
        _ request: ChatEvent.UserRequest,
        response: ChatEvent.UserResponse?
    ) -> some View {
        switch request {
        case .permission(let toolUse):
            /// In both the `history` and the live turn, for an allowed permission, the tool result isn't the user's response, it's the tool's output after the user
            /// 1. `.userRequest(.permission)` in place of the `.toolUse`
            /// 2. `.userResponse(.permission(allow: true))`
            /// 3. `.toolResult with the tool's output`
            self.toolUse(toolUse, errored: response?.permissionAllowed ?? false)
        case .planApproval(_, let plan):
            self.planRequest(
                plan,
                approve: response?.planResponse?.0 ?? true,
                feedback: response?.planResponse?.1
            )
        case .questions(_, let questions):
            self.questionRequest(
                questions,
                answers: response?.answers ?? [:],
                decline: response?.declineQuestion
            )
        }
    }

    @ContentBuilder
    private func planRequest(
        _ plan: String,
        approve: Bool,
        feedback: String?
    ) -> some View {
        self.assistantCard(
            leadingIcon: "pencil.and.list.clipboard",
            title: "Plan",
            description: plan,
            showExclamation: !approve
        )
        if let feedback {
            self.secondaryMessage(feedback)
        }
    }

    @ContentBuilder
    private func questionRequest(
        _ questions: [ChatEvent.UserRequest.Question],
        answers: [String: [String]],
        decline: String?
    ) -> some View {
        self.assistantCard(
            leadingIcon: "pencil.and.list.clipboard",
            title: "Questions",
            description: makeQuestionAnswerString(
                questions: questions,
                answers: answers
            ),
            showExclamation: decline != nil
        )
        if let decline {
            self.secondaryMessage(decline)
        }
    }

    private func makeQuestionAnswerString(
        questions: [ChatEvent.UserRequest.Question],
        answers: [String: [String]],
    ) -> String {
        var string = ""
        for question in questions {
            string += "Q: \(question.question) \n"
            if let answer = answers[question.question], !answer.isEmpty {
                string += "A: \(answer.joined(separator: ", "))"
            }
        }

        return string
    }

    @ContentBuilder
    private func secondaryMessage(_ text: String) -> some View {
        if !text.trimmed.isEmpty {
            Text(text.trimmed)
                .lineLimit(3)
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.secondary)
        }
    }

    @ContentBuilder
    private func assistantMessage(_ text: String) -> some View {
        if !text.trimmed.isEmpty {
            Text(text.trimmed)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ContentBuilder
    private func assistantCard(
        leadingIcon: String,
        title: String,
        description: String,
        showExclamation: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: standardSpacing / 2) {
            HStack(spacing: standardSpacing / 2) {
                Image(systemName: "wrench.and.screwdriver")
                Text(title.trimmed)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showExclamation {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.red)
                }
            }
            if !description.trimmed.isEmpty {
                Text(description.trimmed)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.all, cardPadding)
        .background(cardBackground)

    }

}
