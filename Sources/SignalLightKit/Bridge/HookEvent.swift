import Foundation

/// One normalized hook fact, as it crosses the socket between
/// `agent-hooks` and the daemon.
///
/// The agents' own payload shapes stop at the hook binary: what the daemon
/// sees is one event shape, one session id, one phase trigger — never Claude
/// JSON or Codex JSON.
public struct HookEvent: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable {
        case claude
        case codex
    }

    public enum Kind: String, Codable, Sendable {
        case sessionStart = "SessionStart"
        case userPromptSubmit = "UserPromptSubmit"
        case permissionRequest = "PermissionRequest"
        case preToolUse = "PreToolUse"
        case postToolUse = "PostToolUse"
        case stop = "Stop"
        case stopFailure = "StopFailure"
        case sessionEnd = "SessionEnd"
        case interrupt = "Interrupt"
    }

    public enum Context: Codable, Sendable, Equatable {
        case turn(String)
        case tool(String)
        case elicitation
        case permissionPrompt
        case interrupted
    }

    /// Bumped only when the payload shape changes incompatibly; the daemon
    /// drops versions it doesn't know rather than guessing at their meaning.
    public static let currentVersion = 1

    public let version: Int
    public let source: Source
    public let kind: Kind
    public let sessionID: String
    /// A question event uses the answer-waiting state rather than approval.
    public let isQuestion: Bool

    public let context: Context?

    public init(
        source: Source,
        kind: Kind,
        sessionID: String,
        isQuestion: Bool = false,
        context: Context? = nil,
    ) {
        self.context = context
        version = Self.currentVersion
        self.source = source
        self.kind = kind
        self.sessionID = sessionID
        self.isQuestion = isQuestion
    }
}
