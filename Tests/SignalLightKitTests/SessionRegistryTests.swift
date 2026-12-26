import Foundation
@testable import SignalLightKit
import Testing

@Suite("Session registry")
struct SessionRegistryTests {
    private func event(
        _ kind: HookEvent.Kind,
        session: String = "s1",
        source: HookEvent.Source = .claude,
        question: Bool = false,
    ) -> HookEvent {
        HookEvent(source: source, kind: kind, sessionID: session, isQuestion: question)
    }

    @Test
    func `A submitted prompt turns the light running`() async {
        let registry = SessionRegistry()
        #expect(await registry.apply(event(.userPromptSubmit)) == .running)
    }

    @Test
    func `A session that starts without activity stays idle`() async {
        let registry = SessionRegistry()
        #expect(await registry.apply(event(.sessionStart)) == .idle)
    }

    @Test
    func `A permission request outranks running work`() async {
        let registry = SessionRegistry()
        _ = await registry.apply(event(.userPromptSubmit))
        #expect(await registry.apply(event(.permissionRequest)) == .needsApproval)
    }

    @Test
    func `Questions are distinct from approvals`() async {
        let registry = SessionRegistry()
        #expect(await registry.apply(event(.permissionRequest, question: true)) == .needsAnswer)
    }

    @Test
    func `An approval outranks another session's question`() async {
        let registry = SessionRegistry()
        _ = await registry.apply(event(.permissionRequest, session: "question", question: true))
        #expect(await registry.apply(event(.permissionRequest, session: "approval")) == .needsApproval)
    }

    @Test
    func `Tool completion clears a pending approval without clearing other sessions`() async {
        let registry = SessionRegistry()
        _ = await registry.apply(event(.permissionRequest, session: "approval"))
        _ = await registry.apply(event(.userPromptSubmit, session: "running"))
        #expect(await registry.bucket() == .needsApproval)

        #expect(await registry.apply(event(.postToolUse, session: "approval")) == .running)
        #expect(await registry.snapshot()["claude:running"]?.phase == .running)
    }

    @Test
    func `Tool start clears a pending Codex approval before execution completes`() async {
        let registry = SessionRegistry()
        _ = await registry.apply(event(.permissionRequest, source: .codex))

        #expect(await registry.apply(event(.preToolUse, source: .codex)) == .running)
        #expect(await registry.snapshot()["codex:s1"]?.phase == .running)
    }

    @Test
    func `A new prompt clears a pending question in its session`() async {
        let registry = SessionRegistry()
        _ = await registry.apply(event(.permissionRequest, question: true))

        #expect(await registry.apply(event(.userPromptSubmit)) == .running)
    }

    @Test
    func `Waiting attention expires after a day`() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let clock = Clock(start)
        let registry = SessionRegistry(now: { clock.now })
        _ = await registry.apply(event(.permissionRequest, question: true))
        #expect(await registry.bucket() == .needsAnswer)

        clock.advance(by: 25 * 60 * 60)
        #expect(await registry.bucket() == .idle)
    }

    @Test
    func `Concurrent updates publish their buckets in registry order`() async {
        let registry = SessionRegistry()
        let recorder = BucketRecorder()

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                _ = await registry.apply(
                    event(.permissionRequest, session: "waiting"),
                    onStateChange: recorder.append,
                )
            }
            group.addTask {
                _ = await registry.apply(
                    event(.userPromptSubmit, session: "running"),
                    onStateChange: recorder.append,
                )
            }
        }

        let currentBucket = await registry.bucket()
        #expect(recorder.values.last?.bucket == currentBucket)
        #expect(currentBucket == .needsApproval)
    }

    @Test
    func `Stop, failure and interrupt all return to idle`() async {
        for kind in [HookEvent.Kind.stop, .stopFailure, .interrupt] {
            let registry = SessionRegistry()
            _ = await registry.apply(event(.userPromptSubmit))
            #expect(await registry.apply(event(kind)) == .idle)
        }
    }

    @Test
    func `SessionEnd forgets the session`() async {
        let registry = SessionRegistry()
        _ = await registry.apply(event(.userPromptSubmit))
        #expect(await registry.apply(event(.sessionEnd)) == .idle)
        #expect(await registry.snapshot().isEmpty)
    }

    @Test
    func `Equal session ids from different agents never collide`() async {
        let registry = SessionRegistry()
        _ = await registry.apply(event(.userPromptSubmit, session: "same", source: .claude))
        _ = await registry.apply(event(.permissionRequest, session: "same", source: .codex))
        #expect(await registry.bucket() == .needsApproval)

        _ = await registry.apply(event(.stop, session: "same", source: .codex))
        #expect(await registry.bucket() == .running, "the Claude session is still running")
    }

    @Test
    func `Session summary reports each session and the winning phase`() async {
        let timestamp = Date(timeIntervalSince1970: 1_000_000)
        let registry = SessionRegistry(now: { timestamp })
        _ = await registry.apply(event(.userPromptSubmit, session: "work", source: .claude))
        _ = await registry.apply(event(.permissionRequest, session: "question", source: .codex, question: true))

        let summary = await registry.summary()
        #expect(summary.bucket == .needsAnswer)
        #expect(summary.sessions == [
            SessionRegistry.SessionStatus(
                source: .claude,
                sessionID: "work",
                phase: .running,
                lastEventAt: timestamp,
            ),
            SessionRegistry.SessionStatus(
                source: .codex,
                sessionID: "question",
                phase: .waitingForAnswer,
                lastEventAt: timestamp,
            ),
        ])
    }

    @Test
    func `Claude and Codex sessions survive a daemon restart`() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let clock = Clock(start)
        let originalRegistry = SessionRegistry(now: { clock.now })
        _ = await originalRegistry.apply(event(.userPromptSubmit, session: "active", source: .claude))
        _ = await originalRegistry.apply(event(.sessionStart, session: "idle", source: .codex))

        clock.advance(by: 3 * 60 * 60)
        let savedSessions = await originalRegistry.summary().sessions
        let restartedRegistry = SessionRegistry(restoring: savedSessions, now: { clock.now })
        let restored = await restartedRegistry.summary()

        #expect(restored.sessions.count == 2)
        #expect(restored.sessions.map(\.phase) == [.idle, .idle])
        #expect(restored.sessions.map(\.lastEventAt) == [start, start])
    }

    @Test
    func `Sessions older than the retention window are discarded on restore`() async {
        let timestamp = Date(timeIntervalSince1970: 1_000_000)
        let clock = Clock(timestamp.addingTimeInterval(25 * 60 * 60))
        let registry = SessionRegistry(restoring: [
            SessionRegistry.SessionStatus(
                source: .claude,
                sessionID: "stale",
                phase: .running,
                lastEventAt: timestamp,
            ),
        ], now: { clock.now })

        #expect(await registry.snapshot().isEmpty)
    }

    @Test
    func `Future-dated and empty sessions are discarded on restore`() async {
        let timestamp = Date(timeIntervalSince1970: 1_000_000)
        let registry = SessionRegistry(restoring: [
            SessionRegistry.SessionStatus(
                source: .claude,
                sessionID: "future",
                phase: .running,
                lastEventAt: timestamp.addingTimeInterval(60),
            ),
            SessionRegistry.SessionStatus(
                source: .codex,
                sessionID: "  \n",
                phase: .idle,
                lastEventAt: timestamp,
            ),
        ], now: { timestamp })

        #expect(await registry.snapshot().isEmpty)
    }

    @Test
    func `A persisted Codex approval request restores as idle`() async {
        let registry = SessionRegistry(restoring: [
            SessionRegistry.SessionStatus(
                source: .codex,
                sessionID: "approval",
                phase: .waitingForApproval,
                lastEventAt: .now,
            ),
        ])

        #expect(await registry.summary().bucket == .idle)
    }

    @Test
    func `A running session that never ends goes idle after its lifetime`() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let clock = Clock(start)
        let registry = SessionRegistry(now: { clock.now })
        _ = await registry.apply(event(.userPromptSubmit))
        #expect(await registry.bucket() == .running)

        clock.advance(by: 3 * 60 * 60)
        #expect(await registry.bucket() == .idle)
    }

    @Test
    func `Refresh publishes an expired running bucket`() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let clock = Clock(start)
        let registry = SessionRegistry(now: { clock.now })
        let recorder = BucketRecorder()
        _ = await registry.apply(event(.userPromptSubmit))

        clock.advance(by: 3 * 60 * 60)
        await registry.refresh(onStateChange: recorder.append)

        #expect(recorder.values.map(\.bucket) == [.idle])
    }

    @Test
    func `Refresh waits until the next session transition`() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let clock = Clock(start)
        let registry = SessionRegistry(now: { clock.now })

        #expect(await registry.nextRefreshDelay() == nil)

        _ = await registry.apply(event(.userPromptSubmit))
        #expect(await registry.nextRefreshDelay() == 2 * 60 * 60)

        clock.advance(by: 2 * 60 * 60)
        #expect(await registry.bucket() == .idle)
        #expect(await registry.nextRefreshDelay() == 22 * 60 * 60)
        clock.advance(by: 22 * 60 * 60)
        await registry.refresh { #expect($0.sessions.isEmpty) }
        #expect(await registry.nextRefreshDelay() == nil)
    }

    @Test
    func `A new event moves the scheduled session expiry`() async {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let clock = Clock(start)
        let registry = SessionRegistry(now: { clock.now })
        _ = await registry.apply(event(.userPromptSubmit))

        clock.advance(by: 60 * 60)
        _ = await registry.apply(event(.postToolUse))

        #expect(await registry.nextRefreshDelay() == 2 * 60 * 60)
    }

    @Test
    func `A payload version the daemon does not know is dropped`() async throws {
        let registry = SessionRegistry()
        let json = #"{"version":99,"source":"claude","kind":"UserPromptSubmit","sessionID":"s1","isQuestion":false}"#
        let event = try JSONDecoder().decode(HookEvent.self, from: Data(json.utf8))
        #expect(await registry.apply(event) == .idle)
    }
}

private final class BucketRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [SessionRegistry.Summary] = []

    var values: [SessionRegistry.Summary] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func append(_ summary: SessionRegistry.Summary) {
        lock.lock()
        defer { lock.unlock() }
        recorded.append(summary)
    }
}

/// A minimal movable clock for the staleness test.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ start: Date) { value = start }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        value.addTimeInterval(interval)
    }
}
