import Foundation

/// Maps each agent's hook vocabulary onto `HookEvent` — the only place the
/// two agents differ. Everything downstream sees one event shape.
public enum HookEventMapper {
    /// `nil` for events the light doesn't consume (and for the agent's own
    /// noise, like Claude subagent hooks, which would otherwise double every
    /// session).
    public static func event(from payload: ClaudeHookPayload) -> HookEvent? {
        guard payload.agentID == nil else { return nil }
        let isQuestion = payload.toolName == "AskUserQuestion"
        let tool = payload.toolName.map(HookEvent.Context.tool)
        func makeEvent(_ kind: HookEvent.Kind, _ context: HookEvent.Context?, question: Bool = false) -> HookEvent {
            HookEvent(source: .claude, kind: kind, sessionID: payload.sessionID, isQuestion: question, context: context)
        }

        switch payload.hookEventName {
        case .preToolUse:
            return isQuestion ? makeEvent(.permissionRequest, tool, question: true) : nil
        case .permissionRequest:
            // Auto mode may resolve the request before a person sees it.
            guard payload.permissionMode != "auto" || isQuestion else { return nil }
            return makeEvent(.permissionRequest, tool, question: isQuestion)
        case .notification:
            guard payload.notificationType == "permission_prompt" else { return nil }
            return makeEvent(.permissionRequest, .permissionPrompt)
        case .elicitation:
            return makeEvent(.permissionRequest, .elicitation, question: true)
        case .elicitationResult:
            return makeEvent(.postToolUse, .elicitation)
        case .permissionDenied, .postToolUse, .postToolUseFailure:
            return makeEvent(.postToolUse, tool)
        default:
            return lifecycleEvent(from: payload)
        }
    }

    private static func lifecycleEvent(from payload: ClaudeHookPayload) -> HookEvent? {
        let kind: HookEvent.Kind
        switch payload.hookEventName {
        case .sessionStart:
            guard payload.source != "compact" else { return nil }
            kind = .sessionStart
        case .userPromptSubmit: kind = .userPromptSubmit
        case .interrupt: kind = .interrupt
        case .stop: kind = .stop
        case .stopFailure: kind = .stopFailure
        case .sessionEnd: kind = .sessionEnd
        default: return nil
        }
        return HookEvent(source: .claude, kind: kind, sessionID: payload.sessionID)
    }

    public static func event(from payload: CodexHookPayload) -> HookEvent? {
        // Codex.app fires hooks for internal work (conversation titles) that
        // has no transcript and no user watching; those aren't sessions.
        if payload.terminalApp == "Codex.app", (payload.transcriptPath ?? "").isEmpty {
            return nil
        }

        let kind: HookEvent.Kind
        switch payload.hookEventName {
        case .sessionStart:
            guard payload.source != "compact" else { return nil }
            kind = .sessionStart
        case .userPromptSubmit: kind = .userPromptSubmit
        case .permissionRequest:
            // The hook runs before Codex's automatic review can resolve the
            // request, so it cannot establish that a user is actually waiting.
            return nil
        case .preToolUse: kind = .preToolUse
        case .postToolUse: kind = .postToolUse
        case .stop: kind = .stop
        case .sessionEnd: kind = .sessionEnd
        case .interrupt: kind = .interrupt
        }

        return HookEvent(
            source: .codex,
            kind: kind,
            sessionID: payload.sessionID,
            context: payload.turnID.map(HookEvent.Context.turn),
        )
    }
}
