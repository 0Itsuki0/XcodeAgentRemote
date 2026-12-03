import Foundation
import Synchronization

nonisolated extension CodexProvider {
    struct RPCMessage: Codable, Sendable {
        var id: JSONValue?
        var method: String?
        var params: JSONValue?
        var result: JSONValue?
        var error: JSONValue?
    }

    /// A turn's events whose live command ids and approval decisions are absent from the rollout.
    /// Kept only for this app session. RunningTurns and PendingUserRequestHandler own answer delivery.
    struct RememberedTurn: Sendable {
        var id: String
        var events: [ChatEvent]
        var toolUses: [String: ChatEvent.ToolUse] = [:]
    }

    static let remembered = Mutex<[String: [RememberedTurn]]>([:])

    final class ProcessState: Sendable {
        struct State {
            var waitingID: String?
            var exited = false
            var error: String?
        }
        let state = Mutex(State())

        func didExit(_ error: Error?) {
            let waitingID = state.withLock {
                $0.exited = true
                $0.error = error?.localizedDescription
                return $0.waitingID
            }
            if let waitingID {
                Task { await PendingUserRequestHandler.shared.unregister(waitingID) }
            }
        }
    }
}

nonisolated extension JSONValue {
    var codexObject: [String: JSONValue] {
        if case .object(let value) = self { value } else { [:] }
    }
    var codexArray: [JSONValue] {
        if case .array(let value) = self { value } else { [] }
    }
    var codexString: String? {
        if case .string(let value) = self { value } else { nil }
    }
    subscript(codex key: String) -> JSONValue {
        codexObject[key] ?? .null
    }
}
