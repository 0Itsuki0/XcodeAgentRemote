//
//  ConversationListView.swift
//  XcodeAgentRemote
//
//  Created by Itsuki on 2026/11/26.
//

import SwiftUI

private struct NewConversationParameter: Hashable {
    let name: String
    let provider: AgentProviderInfo
}

struct ConversationListView: View {

    let conversations: [XcodeConversation]
    let projectName: String
    let projectId: String
    let projectFile: URL
    let projectStore: URL
    let apiClient: APIServerClient

    let refresh: () async -> Void
    //    let newConversationCreated: (_ name: String)
    let fetchError: NetworkError?
    let fetching: Bool

    @State private var newConversation: NewConversationParameter?

    @State private var searchQuery: String = ""

    @State private var deleteError: Error?

    private var allConversation: [XcodeConversation] {
        conversations.filter { !$0.isArchived }
    }

    private var filteredConversation: [XcodeConversation] {
        return self.allConversation.applySearchQuery(searchQuery)
    }

    @Environment(\.tappedConversationId) private var tappedConversationId

    private let standardSpacing = UIConstants.standardSpacing

    var body: some View {
        Group {
            if let error = fetchError {
                self.errorView(error)
            } else {
                self.conversationList
            }
        }
        .navigationTitle("Conversations")
        .navigationSubtitle(projectName)
        .toolbarTitleDisplayMode(.inline)

    }

    @ContentBuilder
    private var conversationList: some View {
        List {
            ForEach(filteredConversation) { conversation in
                NavigationLink {
                    ChatView(
                        apiClient: apiClient,
                        conversation: conversation,
                        projectName: projectName,
                        projectId: projectId,
                        projectFile: projectFile
                    )
                } label: {
                    VStack(alignment: .leading, spacing: standardSpacing / 2) {
                        HStack(spacing: standardSpacing / 2) {
                            if conversation.isUnread
                                || conversation.id == tappedConversationId
                            {
                                UnreadMark()
                            }

                            Text(conversation.displayName)
                        }

                        if let lastActivity = conversation.lastActivityDate {
                            Text(
                                lastActivity.formatted(
                                    date: .abbreviated,
                                    time: .shortened
                                )
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .font(.subheadline)
                    .fontWeight(.medium)
                }
            }
            .onDelete(perform: deleteConversation)
        }
        .alert(error: $deleteError, actions: {})
        .scrollDisabled(allConversation.isEmpty)
        .contentMargins(.top, UIConstants.standardTopMargin)
        .refreshable {
            await self.refresh()
        }
        .overlay { centerOverlay }
        .searchable(
            text: $searchQuery,
            prompt: Text("Conversation name...")
        )
        .onChange(of: tappedConversationId, initial: true) {
            handleTappedConversation(shouldTryRefetch: true)
        }
        .onChange(of: allConversation, initial: true) {
            handleTappedConversation(shouldTryRefetch: false)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NewConversationButton(
                    apiClient: apiClient,
                    newConversation: $newConversation
                )
            }
        }
        .navigationDestination(item: $newConversation) { conversation in
            ChatView(
                apiClient: apiClient,
                provider: conversation.provider,
                conversationName: conversation.name,
                projectName: projectName,
                projectId: projectId,
                projectFile: projectFile,
                projectStore: projectStore
            )
        }
    }

    private func handleTappedConversation(shouldTryRefetch: Bool) {
        guard let tappedConversationId else {
            self.searchQuery = ""
            return
        }
        if let project = allConversation.first(where: {
            $0.id == tappedConversationId
        }) {
            self.searchQuery = project.name
            return
        }

        if shouldTryRefetch { refreshSync() }
    }

    private func refreshSync() {
        Task {
            await refresh()
        }
    }

    func deleteConversation(_ indexSet: IndexSet) {
        let conversations = self.filteredConversation
        let selectedConversations = indexSet.map { conversations[$0] }
        Task {
            do {
                for conversation in selectedConversations {
                    let _ = try await apiClient.deleteConversation(
                        id: conversation.id
                    )
                }
            } catch {
                self.deleteError = error
            }
            await self.refresh()
        }
    }

    @ContentBuilder
    private var centerOverlay: some View {
        if allConversation.isEmpty {
            if fetching {
                ProgressView()
                    .controlSize(.extraLarge)
            } else if fetchError == nil {
                ContentUnavailableView(
                    label: {
                        Label(
                            "No conversations",
                            systemImage: SymbolNames.conversations
                        )
                    },
                    actions: {
                        Button("Refresh", action: refreshSync)
                    }
                )
                .frame(maxHeight: .infinity, alignment: .center)
            }
        } else if filteredConversation.isEmpty {
            ContentUnavailableView(
                "No conversations",
                systemImage: SymbolNames.search,
                description: Text(
                    "No results found for \"\(searchQuery.trimmed)\""
                )
            )
            .frame(maxHeight: .infinity, alignment: .center)
        }
    }

    @ContentBuilder
    private func errorView(_ error: NetworkError) -> some View {
        NetworkErrorView(
            error: error,
            retry: refreshSync,
            retryDisabled: fetching
        )
    }
}

struct NewConversationButton: View {
    let apiClient: APIServerClient

    @Binding fileprivate var newConversation: NewConversationParameter?

    @State private var newConversationProvider: AgentProviderInfo?
    @State private var showProviderMenu: Bool = false
    @State private var newConversationName: String = "New Conversation"

    /// `nil`: fetching
    @State private var fetchProviderResult: Result<[AgentProviderInfo], Error>?
    @State private var fetchID: Int = 0

    @GestureState private var pressingIndex: Int?

    private let optionHeight: CGFloat = 40

    var body: some View {
        /// Force the view to refresh  / body to re-runs
        /// Reason:
        /// The popover closure keeps the copy of the view from the last time body ran
        /// and will not automatically update when fetchProviderResult.
        ///
        /// Why is it a problem:
        /// If the popover is opened after the fetching complete, it will show the spinner forever.
        ///
        /// Why the popover will update fine if we open it before the fetching complete (best guess):
        /// 1. opening the popover runs the closure,
        /// 2. the closure reads fetchProviderResult.
        /// 3. SwiftUI records that read as a dependency of NewConversationButton.
        /// 4. When the fetch later sets the value, SwiftUI sees that something reads it and re-runs NewConversationButton.body.
        /// -> That creates a new popover closure with the new value, and the open popover is updated from it.
        let _ = fetchProviderResult
        Button("New") {
            showProviderMenu.toggle()
        }
        .popover(isPresented: $showProviderMenu, arrowEdge: .top) {
            self.popover
        }
        .task(id: fetchID) {
            await self.fetchProviders()
        }
        .alert("Conversation Name", item: $newConversationProvider) {
            provider in
            TextField("", text: $newConversationName)

            HStack {
                Button("Cancel", role: .cancel) {
                    newConversationProvider = nil
                }
                Button("OK", role: .confirm) {
                    newConversationProvider = nil
                    let entered = newConversationName.trimmed
                    self.newConversation = NewConversationParameter(
                        name: entered,
                        provider: provider
                    )
                }
                .disabled(newConversationName.trimmed.isEmpty)
            }
        }
    }

    @ContentBuilder
    private var popover: some View {
        Group {
            switch fetchProviderResult {
            case .success(let options):
                providerSelectionMenu(options)
            case .failure(let error):
                VStack(
                    alignment: .center,
                    spacing: UIConstants.standardSpacing / 4
                ) {
                    Text(
                        "Error fetching providers: \(error.localizedDescription)"
                    )
                    .foregroundStyle(.red)
                    .frame(maxWidth: 180)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)

                    Button("Retry") { self.fetchID += 1 }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.link)
                }
                .font(.subheadline)

            case nil:
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .padding(.all, UIConstants.standardSpacing / 2)
        .frame(minWidth: 180, minHeight: 120, alignment: .leading)
        .presentationCompactAdaptation(.popover)

    }

    private func fetchProviders() async {
        self.fetchProviderResult = nil
        do {
            let providers = try await apiClient.providers()
            self.fetchProviderResult = .success(providers)
        } catch {
            self.fetchProviderResult = .failure(error)
        }
    }

    private func selectProvider(_ provider: AgentProviderInfo) {
        /// Make sure the popover is dismissed before showing the alert
        /// as we cannot present two view controller simultaneously
        withAnimation(completionCriteria: .removed) {
            self.showProviderMenu = false
        } completion: {
            Task {
                try? await Task.sleep(for: .milliseconds(10))
                self.newConversationProvider = provider
            }
        }
    }

    @ContentBuilder
    private func providerSelectionMenu(_ options: [AgentProviderInfo])
        -> some View
    {
        let options = options.sorted(by: {
            let defaultOrder = $0.name < $1.name
            guard $0.supported != $1.supported else { return defaultOrder }
            if $0.supported { return true }
            if $1.supported { return false }
            return defaultOrder
        })
        let supportedOptions = options.filter { $0.supported }

        VStack(alignment: .leading, spacing: 0) {
            let buttonStyle = MenuButtonStyle(buttonHeight: optionHeight)
            ForEach(options.enumerated(), id: \.element.id) { index, option in
                Button(option.name) {
                    self.selectProvider(option)
                }
                .disabled(!option.supported)
                .buttonStyle(buttonStyle)
                .background {
                    if pressingIndex == index {
                        Capsule()
                            .fill(.clear)
                            .glassEffect()
                    }
                }
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .updating($pressingIndex) { current, gestureState, _ in
                    let y = current.location.y
                    let draggingOptionIndex = draggingOptionIndex(
                        y,
                        in: supportedOptions.count
                    )
                    gestureState = draggingOptionIndex
                }
                .onEnded { value in
                    let y = value.location.y
                    guard
                        let draggingOptionIndex = draggingOptionIndex(
                            y,
                            in: supportedOptions.count
                        )
                    else { return }
                    self.selectProvider(options[draggingOptionIndex])
                }
        )
    }

    private func draggingOptionIndex(_ y: CGFloat, in count: Int) -> Int? {
        let index = Int(y / optionHeight)
        if index < 0 || index >= count {
            return nil
        }
        return min(max(0, index), count - 1)
    }

    private struct MenuButtonStyle: ButtonStyle {
        let buttonHeight: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .minimumScaleFactor(0.8)
                .foregroundStyle(isEnabled ? .primary : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, UIConstants.standardSpacing)
                .frame(height: buttonHeight)
                .contentShape(Capsule())
        }
    }
}
