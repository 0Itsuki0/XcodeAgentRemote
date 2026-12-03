import Foundation

nonisolated extension CodexProvider {
    static func card(for use: ChatEvent.ToolUse, result: ChatEvent.ToolResult?, record: ToolUseRecords.Record?) -> ChatCard.Card? {
        guard let result else { return nil }
        let status: ChatCard.CardStatus = !result.isError ? .completed : record?.denied == true ? .cancelled : .failed
        if use.name == "exec_command", let command = use.stringInput("command") {
            return ChatCard.terminalCard(toolID: use.id, command: command, output: result.output, status: status)
        }
        if use.name == "apply_patch", let changes = use.input["changes"]?.codexArray, changes.count == 1,
           let path = changes[0][codex: "path"].codexString {
            let kind = changes[0][codex: "kind"][codex: "type"].codexString
            let diff = changes[0][codex: "diff"].codexString ?? ""
            let added: Int
            let removed: Int
            let source: String
            if kind == "add" || kind == "delete" {
                let count = diff.split(separator: "\n").count
                added = kind == "add" ? count : 0
                removed = kind == "delete" ? count : 0
                source = kind == "add" ? diff : ""
            } else {
                let lines = diff.split(separator: "\n", omittingEmptySubsequences: false)
                let additions = lines.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }
                added = additions.count
                removed = lines.filter { $0.hasPrefix("-") && !$0.hasPrefix("---") }.count
                source = additions.map { String($0.dropFirst()) }.joined(separator: "\n")
            }
            return ChatCard.fileCard(toolID: use.id, path: path,
                kind: kind == "add" ? .added : kind == "delete" ? .deleted : .modified,
                added: added, removed: removed, source: source,
                before: record?.fileBefore, after: record?.fileAfter, status: status,
                errorDescription: status == .failed ? result.output : nil)
        }
        return ChatCard.genericCard(toolID: use.id, title: use.name,
            summary: JSONValue.object(use.input).jsonString ?? "", output: result.output, status: status)
    }
}
