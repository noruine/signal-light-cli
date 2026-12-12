import Foundation
@testable import SignalLightKit
import Testing

@Suite("Light model")
struct LightModelTests {
    @Test
    func `Effect commands survive an encode/decode round trip`() throws {
        let effect = SignalLightEffect(type: .breathe, colors: [.yellow, .red], intervalMs: 1200)
        let command = SignalLightCommandEncoder.encode(effect)
        #expect(command == "EFFECT:BREATHE:YR:1200")

        let decoded = try #require(SignalLightCommandEncoder.decode(command))
        #expect(decoded == effect)
    }

    @Test
    func `Malformed effect commands decode to nil, never a crash`() {
        for text in ["", "EFFECT", "EFFECT:NOPE:R:1", "EFFECT:SOLID:X:1", "EFFECT:SOLID:R"] {
            #expect(SignalLightCommandEncoder.decode(text) == nil, "\(text) must not decode")
        }
    }

    @Test
    func `Firmware versions parse and compare numerically`() throws {
        #expect(try #require(SignalLightFirmwareVersion("1.9.0")) < #require(SignalLightFirmwareVersion("1.10.0")))
        #expect(try SignalLightFirmwareVersion("1.2.3") == #require(SignalLightFirmwareVersion("1.2.3")))
        #expect(SignalLightFirmwareVersion("2.0") == nil)
        #expect(SignalLightFirmwareVersion("a.b.c") == nil)
        #expect(SignalLightFirmwareVersion("-1.2.3") == nil)
        #expect(SignalLightFirmwareVersion("1.-2.3") == nil)
        #expect(SignalLightFirmwareVersion("1.2.-3") == nil)
    }

    @Test
    func `Bucket raw values are a persisted contract`() {
        #expect(SignalLightBucket.needsApproval.rawValue == "needsApproval")
        #expect(SignalLightBucket.needsAnswer.rawValue == "needsAnswer")
        #expect(SignalLightBucket.running.rawValue == "running")
        #expect(SignalLightBucket.idle.rawValue == "idle")
    }

    @Test
    func `Settings survive a save/load round trip`() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "signal-light-test-\(UUID().uuidString)")
            .appending(path: "settings.json")
        var settings = SignalLightSettings.default
        settings.brightness = 42
        settings.enabled = false
        settings.effects[.needsApproval] = SignalLightEffect(type: .cycle, colors: [.red, .green], intervalMs: 300)

        try SignalLightSettingsStore.save(settings, to: url)
        let loaded = try SignalLightSettingsStore.load(from: url)
        #expect(loaded == settings)

        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test
    func `A missing settings file loads defaults`() throws {
        let url = URL(filePath: "/tmp/signal-light-absent-\(UUID().uuidString)/settings.json")
        let loaded = try SignalLightSettingsStore.load(from: url)
        #expect(loaded == SignalLightSettings.default)
    }

    @Test
    func `Settings reject empty colors and invalid animation intervals`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("signal-light-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("settings.json")
        let invalidSettings = SignalLightSettings(
            effects: [.running: SignalLightEffect(type: .blink, colors: [], intervalMs: 0)],
            brightness: 100,
            enabled: true,
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(invalidSettings).write(to: url)

        do {
            _ = try SignalLightSettingsStore.load(from: url)
            Issue.record("Expected invalid effect settings to be rejected.")
        } catch let error as SignalLightSettingsError {
            #expect(error == .invalidEffect(.running))
        }

        let unsavedURL = root.appendingPathComponent("missing/settings.json")
        do {
            try SignalLightSettingsStore.save(invalidSettings, to: unsavedURL)
            Issue.record("Expected invalid effect settings to be rejected before writing.")
        } catch let error as SignalLightSettingsError {
            #expect(error == .invalidEffect(.running))
        }
        #expect(!FileManager.default.fileExists(atPath: unsavedURL.deletingLastPathComponent().path))
    }

    @Test
    func `Solid effects allow a zero interval in persisted settings`() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("signal-light-test-\(UUID().uuidString)")
            .appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var settings = SignalLightSettings.default
        settings.effects[.idle] = SignalLightEffect(type: .solid, colors: [.green], intervalMs: 0)

        try SignalLightSettingsStore.save(settings, to: url)

        #expect(try SignalLightSettingsStore.load(from: url) == settings)
    }

    @Test
    func `Paired device survives a save/load round trip`() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "signal-light-test-\(UUID().uuidString)")
            .appending(path: "device.json")
        let device = SignalLightPairedDevice(name: "mylight", identifier: UUID().uuidString)

        try SignalLightDeviceStore.save(device, to: url)
        #expect(try SignalLightDeviceStore.load(from: url) == device)

        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test
    func `Daemon state survives a save/load round trip`() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "signal-light-test-\(UUID().uuidString)")
            .appending(path: "state.json")
        let state = SignalLightDaemonState(
            ble: .connected,
            deviceName: "mylight",
            currentBucket: SignalLightBucket.needsApproval.rawValue,
            sessions: [
                SessionRegistry.SessionStatus(
                    source: .codex,
                    sessionID: "s1",
                    phase: .waitingForApproval,
                    lastEventAt: Date(timeIntervalSince1970: 1_699_999_000),
                ),
            ],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            pid: 4321,
        )

        try SignalLightDaemonStateStore.save(state, to: url)
        #expect(try SignalLightDaemonStateStore.load(from: url) == state)

        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test
    func `Older daemon snapshots decode without per-session timestamps`() throws {
        let json = #"{"ble":"connected","deviceName":"mylight","currentBucket":"idle","sessions":[{"source":"codex","sessionID":"s1","phase":"idle"}],"updatedAt":"2023-11-14T22:13:20Z","pid":4321}"#
        let state = try JSONDecoder.iso8601.decode(SignalLightDaemonState.self, from: Data(json.utf8))

        #expect(state.sessions?.first?.lastEventAt == nil)
    }
}

private extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
