import Foundation
@testable import SignalLightKit
import Testing

@Suite("Hook event mapping")
struct HookEventMapperTests {
    @Test
    func `Claude permission requests map to approvals`() throws {
        let payload =
            try decodeClaude(
                #"{"hook_event_name":"PermissionRequest","session_id":"s1","cwd":"/tmp","tool_name":"Bash"}"#,
            )
        let event = try #require(HookEventMapper.event(from: payload))
        #expect(event.source == .claude)
        #expect(event.kind == .permissionRequest)
        #expect(event.isQuestion == false)
    }

    @Test
    func `Claude permission denials resume the session`() throws {
        let payload = try decodeClaude(
            #"{"hook_event_name":"PermissionDenied","session_id":"s1","cwd":"/tmp"}"#,
        )
        let event = try #require(HookEventMapper.event(from: payload))

        #expect(event.kind == .postToolUse)
    }

    @Test
    func `Claude questions map to answers`() throws {
        let payload =
            try decodeClaude(
                #"{"hook_event_name":"PermissionRequest","session_id":"s1","cwd":"/tmp","tool_name":"AskUserQuestion"}"#,
            )
        let event = try #require(HookEventMapper.event(from: payload))
        #expect(event.isQuestion)
    }

    @Test
    func `Claude MCP elicitation starts and ends answer waiting`() throws {
        let request = try decodeClaude(
            #"{"hook_event_name":"Elicitation","session_id":"s1","cwd":"/tmp","mcp_server_name":"tracker","message":"Choose a project"}"#,
        )
        let result = try decodeClaude(
            #"{"hook_event_name":"ElicitationResult","session_id":"s1","cwd":"/tmp","mcp_server_name":"tracker","action":"accept"}"#,
        )
        let waiting = try #require(HookEventMapper.event(from: request))
        let resumed = try #require(HookEventMapper.event(from: result))

        #expect(waiting.kind == .permissionRequest)
        #expect(waiting.isQuestion)
        #expect(resumed.kind == .postToolUse)
    }

    @Test
    func `Claude AskUserQuestion starts waiting from PreToolUse`() throws {
        let payload =
            try decodeClaude(
                #"{"hook_event_name":"PreToolUse","session_id":"s1","cwd":"/tmp","tool_name":"AskUserQuestion"}"#,
            )
        let event = try #require(HookEventMapper.event(from: payload))
        #expect(event.kind == .permissionRequest)
        #expect(event.isQuestion)
    }

    @Test
    func `Claude unrelated pre-tool hooks are ignored`() throws {
        let payload =
            try decodeClaude(#"{"hook_event_name":"PreToolUse","session_id":"s1","cwd":"/tmp","tool_name":"Bash"}"#)
        #expect(HookEventMapper.event(from: payload) == nil)
    }

    @Test
    func `Claude failed tool completion maps to running activity`() throws {
        let payload =
            try decodeClaude(
                #"{"hook_event_name":"PostToolUseFailure","session_id":"s1","cwd":"/tmp","tool_name":"Bash"}"#,
            )
        let event = try #require(HookEventMapper.event(from: payload))
        #expect(event.kind == .postToolUse)
    }

    @Test
    func `Claude subagent hooks are dropped`() throws {
        let payload =
            try decodeClaude(#"{"hook_event_name":"UserPromptSubmit","session_id":"s1","cwd":"/tmp","agent_id":"sub"}"#)
        #expect(HookEventMapper.event(from: payload) == nil)
    }

    @Test
    func `Claude events the light ignores map to nothing`() throws {
        let payload = try decodeClaude(#"{"hook_event_name":"PreCompact","session_id":"s1","cwd":"/tmp"}"#)
        #expect(HookEventMapper.event(from: payload) == nil)
    }

    @Test
    func `Claude compaction does not reset the session to idle`() throws {
        let compact = try decodeClaude(
            #"{"hook_event_name":"SessionStart","session_id":"s1","cwd":"/tmp","source":"compact"}"#,
        )
        let startup = try decodeClaude(
            #"{"hook_event_name":"SessionStart","session_id":"s1","cwd":"/tmp","source":"startup"}"#,
        )

        #expect(HookEventMapper.event(from: compact) == nil)
        #expect(HookEventMapper.event(from: startup)?.kind == .sessionStart)
    }

    @Test
    func `Codex permission requests are telemetry, not proof of user approval`() throws {
        let payload = try decodeCodex(#"{"hook_event_name":"PermissionRequest","session_id":"c1","cwd":"/tmp"}"#)
        #expect(HookEventMapper.event(from: payload) == nil)
    }

    @Test
    func `Codex tool start marks approval as resolved`() throws {
        let payload = try decodeCodex(#"{"hook_event_name":"PreToolUse","session_id":"c1","cwd":"/tmp"}"#)
        let event = try #require(HookEventMapper.event(from: payload))

        #expect(event.kind == .preToolUse)
    }

    @Test
    func `Codex compaction does not reset the session to idle`() throws {
        let compact = try decodeCodex(
            #"{"hook_event_name":"SessionStart","session_id":"c1","cwd":"/tmp","source":"compact"}"#,
        )
        let startup = try decodeCodex(
            #"{"hook_event_name":"SessionStart","session_id":"c1","cwd":"/tmp","source":"startup"}"#,
        )

        #expect(HookEventMapper.event(from: compact) == nil)
        #expect(HookEventMapper.event(from: startup)?.kind == .sessionStart)
    }

    @Test
    func `Codex.app internal hooks are dropped`() throws {
        let payload =
            try decodeCodex(
                #"{"hook_event_name":"UserPromptSubmit","session_id":"c1","cwd":"/tmp","terminal_app":"Codex.app"}"#,
            )
        #expect(HookEventMapper.event(from: payload) == nil)
    }

    @Test
    func `Codex.app hooks with a transcript are real sessions`() throws {
        let payload =
            try decodeCodex(
                #"{"hook_event_name":"UserPromptSubmit","session_id":"c1","cwd":"/tmp","terminal_app":"Codex.app","transcript_path":"/tmp/t.jsonl"}"#,
            )
        let event = try #require(HookEventMapper.event(from: payload))
        #expect(event.kind == .userPromptSubmit)
    }

    private func decodeClaude(_ json: String) throws -> ClaudeHookPayload {
        try JSONDecoder().decode(ClaudeHookPayload.self, from: Data(json.utf8))
    }

    private func decodeCodex(_ json: String) throws -> CodexHookPayload {
        try JSONDecoder().decode(CodexHookPayload.self, from: Data(json.utf8))
    }
}
