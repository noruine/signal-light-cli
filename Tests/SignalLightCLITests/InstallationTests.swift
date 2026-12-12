import Foundation
@testable import SignalLightCLICore
import SignalLightKit
import Testing

@Suite("Installation path ownership")
struct InstallationTests {
    @Test
    func `A foreign command at the PATH destination is preserved`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("signal-light-install-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = SignalLightDaemonPaths(home: root)
        try FileManager.default.createDirectory(at: paths.pathSymlinkDir, withIntermediateDirectories: true)
        let original = Data("owned by another tool".utf8)
        try original.write(to: paths.pathSymlinkURL)

        #expect(throws: CLIError.self) {
            try Installation.linkIntoPath(
                paths: paths,
                terminal: Terminal(colorMode: .never, environment: [:]),
            )
        }
        #expect(try Data(contentsOf: paths.pathSymlinkURL) == original)
    }

    @Test
    func `A dangling foreign symlink is preserved`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("signal-light-install-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = SignalLightDaemonPaths(home: root)
        try FileManager.default.createDirectory(at: paths.pathSymlinkDir, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("another-tool")
        try FileManager.default.createSymbolicLink(at: paths.pathSymlinkURL, withDestinationURL: target)

        #expect(throws: CLIError.self) {
            try Installation.validatePathDestination(paths: paths)
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: paths.pathSymlinkURL.path) == target.path)
    }

    @Test
    func `Service start rejects a paired device with an invalid UUID`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("signal-light-install-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = SignalLightDaemonPaths(home: root)
        try FileManager.default.createDirectory(at: paths.binDir, withIntermediateDirectories: true)
        try Data("binary".utf8).write(to: paths.binURL)
        try SignalLightDeviceStore.save(
            SignalLightPairedDevice(name: "light", identifier: "not-a-uuid"),
            to: paths.deviceJSONURL,
        )

        do {
            try Service.requireRunnable(paths: paths)
            Issue.record("Expected malformed pairing data to be rejected.")
        } catch let error as CLIError {
            #expect(error.exitCode == .config)
        }
    }
}
