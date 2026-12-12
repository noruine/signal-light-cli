import Foundation
@testable import SignalLightKit
import Testing

@Suite("Hook configuration lifecycle")
struct HookLifecycleTests {
    @Test
    func `resolve codex home`() {
        let custom = CodexHookInstallationManager.resolveDirectory(environment: ["CODEX_HOME": "/tmp/custom"])
        #expect(custom.path == "/tmp/custom")
        let empty = CodexHookInstallationManager.resolveDirectory(environment: ["CODEX_HOME": ""])
        #expect(empty == CodexHookInstallationManager.resolveDirectory(environment: [:]))
    }

    @Test
    func `preserve other commands`() throws {
        let data = Data(#"""
        {"hooks":{"Stop":[{"hooks":[{"type":"command","command":"other","statusMessage":"Managed by signal-light"}]}]}}
        """#.utf8)
        let untouched = try CodexHookInstaller.uninstallHooksJSON(existingData: data, managedCommand: "ours")
        #expect(!untouched.changed)
        let installed = try CodexHookInstaller.installHooksJSON(existingData: data, hookCommand: "ours")
        let removed = try CodexHookInstaller.uninstallHooksJSON(
            existingData: installed.contents,
            managedCommand: "ours",
        )
        let remaining = try #require(removed.contents)
        #expect(try CodexHookInstaller.installedEvents(in: remaining, command: "other") == ["Stop"])
    }

    @Test
    func `preserve metadata`() throws {
        let original = Data(#"{"$schema":"local"}"#.utf8)
        let installed = try CodexHookInstaller.installHooksJSON(existingData: original, hookCommand: "ours")
        let removed = try CodexHookInstaller.uninstallHooksJSON(
            existingData: installed.contents,
            managedCommand: "ours",
        )
        let remaining = try #require(removed.contents)
        #expect(!removed.hasRemainingHooks)
        #expect(try JSONDecoder().decode([String: String].self, from: remaining) == ["$schema": "local"])
    }

    @Test
    func `respect table boundaries`() {
        let config = "[features] # flags\n[other] # separate\nhooks = false"
        let enabled = CodexHookInstaller.enableCodexHooksFeature(in: config)
        #expect(enabled.contents == "[features] # flags\nhooks = true\n[other] # separate\nhooks = false")
        #expect(CodexHookInstaller.disableCodexHooksFeatureIfManaged(in: enabled.contents).contents == config)
    }

    @Test(arguments: [
        "[features]\nhooks = true\n[[hooks.Stop]]\nmatcher = '*'",
        "[features]\nhooks = false",
    ])
    func `preserve user changes`(config: String) {
        #expect(!CodexHookInstaller.disableCodexHooksFeatureIfManaged(in: config).changed)
    }

    @Test(arguments: [
        "", "[features]\nhooks = true", "[features] # flags\nhooks = false # user",
    ])
    func `reinstall and remove`(config: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try Data("fixture".utf8).write(to: source)
        let manager = CodexHookInstallationManager(
            codexDirectory: root,
            managedHooksBinaryURL: root.appendingPathComponent("agent-hooks"),
            featureKeyProvider: { .current },
        )
        let configURL = root.appendingPathComponent("config.toml")
        try config.write(to: configURL, atomically: true, encoding: .utf8)
        let first = try manager.install(hooksBinaryURL: source)
        #expect(first.didUpdateHooks)
        #expect(first.featureFlagEnabled)
        let second = try manager.install(hooksBinaryURL: source)
        #expect(!second.didUpdateHooks)
        #expect(!second.didEnableFeature)
        #expect(second.manifest?.enabledCodexHooksFeature == first.manifest?.enabledCodexHooksFeature)
        let command = try #require(second.manifest?.hookCommand)
        let partial = ["hooks": ["Stop": [["hooks": [["type": "command", "command": command]]]]]]
        let data = try JSONSerialization.data(withJSONObject: partial)
        try data.write(to: first.hooksURL)
        #expect(try manager.status().installedEventNames == ["Stop"])
        #expect(try ClaudeHookInstaller.inspectHooks(in: data, command: command).events == ["Stop"])
        let repaired = try manager.install(hooksBinaryURL: source)
        #expect(repaired.didUpdateHooks)
        #expect(repaired.installedEventNames == CodexHookInstaller.managedEventNames)
        try manager.uninstall()
        #expect(try String(contentsOf: configURL, encoding: .utf8) == config)
    }
}
