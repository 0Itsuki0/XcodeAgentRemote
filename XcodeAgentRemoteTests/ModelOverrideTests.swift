import Foundation
import Testing
@testable import XcodeAgentRemote

struct ModelOverrideTests {
    @Test func promptModelIDIsOptionalAndRoundTrips() throws {
        let legacy = Data(#"{"prompt":{"prompt":"pong","project":"file:///tmp/Demo.xcodeproj"}}"#.utf8)
        let decoded = try JSONDecoder().decode(MessageRequest.self, from: legacy)
        guard case .prompt(_, _, _, _, let omittedModel) = decoded else {
            Issue.record("Expected a prompt"); return
        }
        #expect(omittedModel == nil)

        let request = MessageRequest.prompt(prompt: "pong", project: URL(filePath: "/tmp/Demo.xcodeproj"), modelID: "resolved-model")
        let roundTrip = try JSONDecoder().decode(MessageRequest.self, from: JSONEncoder().encode(request))
        guard case .prompt(_, _, _, _, let modelID) = roundTrip else {
            Issue.record("Expected a prompt"); return
        }
        #expect(modelID == "resolved-model")
    }

    @Test func newConversationModelIDIsOptional() throws {
        let legacy = Data(#"{"id":"test","project":"file:///tmp/Demo.xcodeproj","agent":"codex","prompt":"pong"}"#.utf8)
        let request = try JSONDecoder().decode(CreateConversationRequest.self, from: legacy)
        #expect(request.modelID == nil)
    }
}
