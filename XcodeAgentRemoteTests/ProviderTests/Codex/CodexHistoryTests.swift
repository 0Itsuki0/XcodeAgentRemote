import Foundation
import Testing
@testable import XcodeAgentRemote

struct CodexHistoryTests {
    @Test func selectedModelUsesLatestTurnContext() {
        let first = AgentModel(id: "first", name: "First", resolvedModel: "resolved-first", isAvailable: true, supportsAutoMode: false)
        let second = AgentModel(id: "second", name: "Second", resolvedModel: "resolved-second", isAvailable: true, supportsAutoMode: false)
        let models = [first, second]
        let rows = #"""
        {"type":"turn_context","payload":{"model":"resolved-first"}}
        {"type":"turn_context","payload":{"model":"resolved-second"}}
        {"type":"response_item","payload":{"model":"resolved-first"}}
        {"type":
        """#
        #expect(CodexProvider.selectedModel(in: Data(rows.utf8), models: models) == second)
        #expect(CodexProvider.selectedModel(in: Data(#"{"type":"turn_context","payload":{"model":"first"}}"#.utf8), models: models) == first)
        let unknown = rows + "\n" + #"{"type":"turn_context","payload":{"model":"unknown"}}"#
        #expect(CodexProvider.selectedModel(in: Data(unknown.utf8), models: models) == nil)
        #expect(CodexProvider.selectedModel(in: Data(rows.utf8), models: []) == nil)
        #expect(CodexProvider.selectedModel(in: Data(), models: models) == nil)
        #expect(ClaudeProvider.selectedModel(sessionID: "unused") == nil)
    }

    /// Relevant rollout rows from the bundled agent probes; injected instructions are deliberately excluded.
    @Test func readsNativeMessagesAndCodeModeTools() throws {
        let rows = #"""
        {"type":"session_meta","payload":{"id":"session","cwd":"/tmp"}}
        {"type":"event_msg","payload":{"type":"task_started","turn_id":"turn"}}
        {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>injected</environment_context>"}]}}
        {"type":"response_item","payload":{"type":"message","role":"developer","content":[{"type":"input_text","text":"instructions"}]}}
        {"type":"event_msg","payload":{"type":"user_message","message":"Run the command."}}
        {"type":"response_item","payload":{"type":"custom_tool_call","name":"exec","call_id":"call_exec","input":"const r = await tools.exec_command({cmd:'echo marker'}); text(r.output);"}}
        {"type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"call_exec","output":[{"type":"input_text","text":"Script completed"},{"type":"input_text","text":"marker"}]}}
        {"type":"event_msg","payload":{"type":"agent_message","message":"DONE"}}
        {"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"DONE"}]}}
        {"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"DONE"}}
        """#
        let turns = CodexProvider.parseHistory(Data(rows.utf8))
        #expect(turns.count == 1)
        #expect(turns[0].id == "turn")
        #expect(turns[0].events.count == 4)
        #expect(turns[0].events.first == .userMessage("Run the command."))
        #expect(turns[0].events.last == .assistantMessage("DONE"))
        guard case .toolUse(let use) = turns[0].events[1], case .toolResult(let result) = turns[0].events[2] else {
            Issue.record("native tool use/result missing"); return
        }
        #expect(use.name == "exec")
        #expect(result.toolUseID == use.id)
        #expect(result.output == "Script completed\nmarker")
        #expect(!result.isError)
    }

    @Test func questionsUseNativeIDsAndKeepAnswersSeparate() throws {
        let use = ChatEvent.ToolUse(id: "call_question", name: "request_user_input", input: [
            "questions": .array([.object([
                "id": .string("color"), "question": .string("Which colors?"), "header": .string("Colors"),
                "options": .array([.object(["label": .string("Red"), "description": .string("Red option")])]),
            ])]),
        ])
        let answer = ChatEvent.UserResponse.questions(toolUseID: use.id, answers: ["Which colors?": ["Red", "Blue, Green"]])
        let response = CodexProvider.response(to: use, answer: answer)
        let output = try #require(JSONValue.object(response).jsonString)
        #expect(CodexProvider.questionAnswer(output, to: use) == answer)
        #expect(response["answers"]?[codex: "color"][codex: "answers"] == .array([.string("Red"), .string("Blue, Green")]))
        #expect(CodexProvider.alwaysWaitsForUser(use))
        #expect(CodexProvider.questions(use).first?.options.first?.label == "Red")
    }

    @Test func permissionTimeoutDeclinesWithoutInventingAnAnswer() {
        let use = ChatEvent.ToolUse(id: "exec-native", name: "exec_command", input: ["command": .string("touch /tmp/example")])
        #expect(CodexProvider.response(to: use, answer: nil) == ["decision": .string("decline")])
        #expect(CodexProvider.response(to: use, answer: .permission(toolUseID: use.id, allow: false)) == ["decision": .string("decline")])
        #expect(CodexProvider.response(to: use, answer: .permission(toolUseID: use.id, allow: true)) == ["decision": .string("accept")])
    }

    @Test func decodesXcodesCodexModelCache() throws {
        let model = try JSONDecoder().decode(AgentModel.self, from: Data(#"{"id":"codex-model","name":"Codex model","isAvailable":true}"#.utf8))
        #expect(model.resolvedModel == model.id)
        #expect(!model.supportsAutoMode)
        #expect(AgentProviders.provider(for: CodexProvider.id)?.agent == "codex")
    }

    @Test func nativeCommandAndPatchResultsKeepTheirIDs() {
        let item = JSONValue.object([
            "id": .string("exec-native"), "type": .string("commandExecution"),
            "command": .string("echo marker"), "status": .string("completed"),
            "exitCode": .number(7), "aggregatedOutput": .string("failed"),
        ])
        #expect(CodexProvider.itemToolUse(item)?.id == "exec-native")
        #expect(CodexProvider.itemToolUse(item)?.name == "exec_command")
        #expect(CodexProvider.itemResult(item, id: "exec-native").isError)
    }
    @Test func readsXcodeUserTextWithoutLegacyUserMessageEvents() {
        let rows = #"""
        {"type":"event_msg","payload":{"type":"task_started","turn_id":"turn"}}
        {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>injected</environment_context>"}],"internal_chat_message_metadata_passthrough":{"content_item_kinds":["environments.environment_context"]}}}
        {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"reply \"hello\""}],"internal_chat_message_metadata_passthrough":{"content_item_kinds":["user.text"]}}}
        {"type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","content":[{"type":"text","text":"reply \"hello\""}]}}}
        {"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"hello"}]}}
        """#
        let history = CodexProvider.parseHistory(Data(rows.utf8)).flatMap(\.events)
        #expect(history == [.userMessage("reply \"hello\""), .assistantMessage("hello")])
        let withLegacyEvent = rows.replacingOccurrences(of: #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","content":[{"type":"text","text":"reply \"hello\""}]}}}"#,
            with: #"{"type":"event_msg","payload":{"type":"user_message","message":"reply \"hello\""}}"#)
        #expect(CodexProvider.parseHistory(Data(withLegacyEvent.utf8)).flatMap(\.events) == history)
    }

    @Test func interruptedQuestionIsPendingOnlyUntilTheSessionContinues() {
        // Native rows from the failing "Reply with only pong." scenario: no result for the killed question.
        let waiting = #"""
        {"type":"event_msg","payload":{"type":"task_started","turn_id":"question-turn"}}
        {"type":"response_item","payload":{"type":"function_call","name":"request_user_input_async","call_id":"question","arguments":"{\"questions\":[{\"title\":\"Which color do you prefer?\",\"options\":[\"Red\",\"Green\",\"Blue\"]}]}"}}
        """#
        let pending = CodexProvider.historyEvents(CodexProvider.parseHistory(Data(waiting.utf8)))
        #expect(pending.waitingForUser.count == 1)
        let resumed = waiting + #"""

        {"type":"event_msg","payload":{"type":"task_started","turn_id":"answer-turn"}}
        {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"My answers to your questions: \"Which color do you prefer?\" = \"Green\"."}],"internal_chat_message_metadata_passthrough":{"content_item_kinds":["user.text"]}}}
        {"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Green"}]}}
        """#
        let history = CodexProvider.historyEvents(CodexProvider.parseHistory(Data(resumed.utf8)))
        #expect(history.waitingForUser.isEmpty)
        #expect(history.contains { if case .toolUse(let use) = $0 { use.id == "question" } else { false } })
        #expect(history.last == .assistantMessage("Green"))
        #expect(!history.contains { if case .userResponse = $0 { true } else { false } })
        #expect(!history.contains { if case .toolResult = $0 { true } else { false } })
    }

}
