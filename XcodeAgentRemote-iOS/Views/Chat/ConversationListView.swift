//
//  ConversationListView.swift
//  XcodeAgentRemote
//
//  Created by Itsuki on 2026/11/26.
//

import SwiftUI
 
struct NewConversationParameter: Hashable {
    let name: String
    let provider: AgentProviderInfo
}

struct ConversationListView: View {

    let conversations: [XcodeConversation]
    let projectName: String
    let projectId: String
    let projectFile: URL
    let apiClient: APIServerClient

    let refresh: () async -> Void
    let error: NetworkError?
    let fetching: Bool

    @State private var newConversation: NewConversationParameter?
    @State private var newConversationProvider: AgentProviderInfo?
    @State private var showProviderMenu: Bool = false

    /// `nil`: fetching
    @State private var fetchProviderResult: Result<[AgentProviderInfo], Error>?

    @State private var searchQuery: String = ""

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
            if let error = error {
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
        }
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
//                Button("New") {
//                    // TODO: - replace with Menu showing provider choices
//                    // menu content if error: error message + retry; loading: loader
//                    self.newConversation = .init(
//                        name: "test",
//                        provider: .init(
//                            name: .claude,
//                            supported: true,
//                            models: [],
//                            supportsCustomModelIdentifier: true
//                        )
//                    )
//                }
                
                /// Using custom popover here because
                /// Menu don't support ProgressView (won't show up)
                /// nor text with custom color (once selectionDisabled is applied, colors are ignored. If using button, there will be a hover effect and button style override doesn't apply for menu buttons)
                Button("Options") {
                    showProviderMenu.toggle()
                }
                .popover(isPresented: $showProviderMenu, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 12) {
//                        Button("Available Action") {
//                            showProviderMenu = false
//                        }
//                        .foregroundStyle(.primary)
                        ProgressView()
                        Divider()
                        Text("error...")
                            .tint(.red)
                            .foregroundStyle(.red, .red, .red)
                        
                    }
                    .padding()
                    .frame(minWidth: 180, alignment: .leading)
                    .presentationCompactAdaptation(.popover) // Prevents sheet presentation on iPhone
                }
            }
        }
        // TODO: - show conversation name entry, binding on selected provider
//        .alert(<#T##titleKey: LocalizedStringKey##LocalizedStringKey#>, item: <#T##Binding<T?>#>, actions: <#T##(T) -> View#>, message: <#T##(T) -> View#>)
        .navigationDestination(item: $newConversation) { conversation in
            // TODO: - hook in chatview
        }
        // TODO: - fetch providers on appear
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

    @ContentBuilder
    private var centerOverlay: some View {
        if allConversation.isEmpty {
            if fetching {
                ProgressView()
                    .controlSize(.extraLarge)
            } else if error == nil {
                ContentUnavailableView(
                    label: {
                        Label(
                            "No conversations",
                            systemImage: SymbolNames.conversations
                        )
                    },
                    actions: {
                        Button("refresh", action: refreshSync)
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
