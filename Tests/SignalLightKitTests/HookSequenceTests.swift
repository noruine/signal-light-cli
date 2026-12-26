import Foundation
@testable import SignalLightKit
import Testing

@Suite("Hook sequences")
struct HookSequenceTests {
    @Test
    func `automatic decisions do not flash approval and Esc clears a real prompt`() async throws {
        let registry = SessionRegistry()
        let prompt = try claude("UserPromptSubmit")
        #expect(await registry.apply(prompt) == .running)
        let json = """
        {"hook_event_name":"PermissionRequest","session_id":"s","cwd":"/","permission_mode":"auto","tool_name":"Bash"}
        """
        let auto = try JSONDecoder().decode(ClaudeHookPayload.self, from: Data(json.utf8))
        #expect(HookEventMapper.event(from: auto) == nil)
        let denied = try claude("PermissionDenied", #""tool_name":"Bash""#)
        #expect(await registry.apply(denied) == .running)
        let waiting = try claude("Notification", #""notification_type":"permission_prompt""#)
        #expect(await registry.apply(waiting) == .needsApproval)
        let interrupt = try claude("Interrupt", #""source":"user","reason":"permission_denied""#)
        #expect(await registry.apply(interrupt) == .idle)
        #expect(await registry.apply(waiting) == .idle)
        #expect(await registry.apply(denied) == .idle)
        #expect(await registry.apply(prompt) == .running)
    }

    @Test
    func `parallel tools and delayed notifications preserve questions across restarts`() async throws {
        let registry = SessionRegistry()
        let question = try claude("PreToolUse", #""tool_name":"AskUserQuestion""#)
        #expect(await registry.apply(question) == .needsAnswer)
        let data = try await JSONEncoder().encode(registry.summary().sessions)
        let statuses = try JSONDecoder().decode([SessionRegistry.SessionStatus].self, from: data)
        let restored = SessionRegistry(restoring: statuses)
        let notice = try claude("Notification", #""notification_type":"permission_prompt""#)
        #expect(await restored.apply(notice) == .needsAnswer)
        let unrelated = try claude("PostToolUse", #""tool_name":"Read""#)
        #expect(await restored.apply(unrelated) == .needsAnswer)
        let answered = try claude("PostToolUse", #""tool_name":"AskUserQuestion""#)
        #expect(await restored.apply(answered) == .running)
        let approval = try claude("PermissionRequest", #""tool_name":"Bash""#)
        #expect(await restored.apply(approval) == .needsApproval)
        #expect(await restored.apply(unrelated) == .needsApproval)
        let failed = try claude("PostToolUseFailure", #""tool_name":"Bash""#)
        #expect(await restored.apply(failed) == .running)
    }

    @Test
    func `late Codex events cannot reopen interrupted work or stop the next submission`() async throws {
        let registry = SessionRegistry()
        let first = try codex("UserPromptSubmit", "a")
        let interrupt = try codex("Interrupt", "a")
        let late = try codex("PostToolUse", "a")
        let staleStart = try codex("PreToolUse", "a")
        let next = try codex("UserPromptSubmit", "b")
        let stop = try codex("Stop", "b")
        #expect(await registry.apply(first) == .running)
        #expect(await registry.apply(interrupt) == .idle)
        #expect(await registry.apply(late) == .idle)
        #expect(await registry.apply(next) == .running)
        #expect(await registry.apply(staleStart) == .running)
        #expect(await registry.apply(interrupt) == .running)
        #expect(await registry.apply(stop) == .idle)
        #expect(await registry.apply(late) == .idle)
    }

    @Test
    func `continuous grading keeps working while another agent waits or finishes`() async throws {
        let registry = SessionRegistry()
        let start = try claude("UserPromptSubmit")
        let ask = try claude("Elicitation")
        let answer = try claude("ElicitationResult")
        let finish = try claude("Stop")
        #expect(await registry.apply(start) == .running)
        #expect(await registry.apply(ask) == .needsAnswer)
        for index in 1 ... 5 {
            for name in ["UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"] {
                let event = try codex(name, String(index))
                #expect(await registry.apply(event) == .needsAnswer)
            }
        }
        #expect(await registry.apply(answer) == .running)
        #expect(await registry.apply(finish) == .idle)
    }

    private func claude(_ name: String, _ fields: String = #""source":"user""#) throws -> HookEvent {
        let json = #"{"hook_event_name":"\#(name)","session_id":"s","cwd":"/",\#(fields)}"#
        let payload = try JSONDecoder().decode(ClaudeHookPayload.self, from: Data(json.utf8))
        return try #require(HookEventMapper.event(from: payload))
    }

    private func codex(_ name: String, _ turn: String) throws -> HookEvent {
        let json = #"{"hook_event_name":"\#(name)","session_id":"s","cwd":"/","turn_id":"\#(turn)"}"#
        let payload = try JSONDecoder().decode(CodexHookPayload.self, from: Data(json.utf8))
        return try #require(HookEventMapper.event(from: payload))
    }
}
