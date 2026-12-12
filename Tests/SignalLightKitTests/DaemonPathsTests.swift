import Foundation
@testable import SignalLightKit
import Testing

@Suite("Daemon paths")
struct DaemonPathsTests {
    private let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)

    @Test
    func `The bridge socket lives inside this tool's own root`() {
        let paths = SignalLightDaemonPaths(home: home)
        #expect(paths.bridgeSocketURL == paths.cliRootDir.appendingPathComponent("bridge.sock"))
        #expect(paths.ownedSockets == [paths.bridgeSocketURL])
    }

    @Test
    func `The launchd label honors its sandbox override`() {
        #expect(SignalLightDaemonPaths.launchAgentLabel(environment: [:]) == "app.signal-light.daemon")
        #expect(SignalLightDaemonPaths.launchAgentLabel(
            environment: ["SIGNAL_LIGHT_LAUNCHD_LABEL": "app.signal-light.daemon.verify"],
        ) == "app.signal-light.daemon.verify")
    }

    @Test
    func `Every inventory path stays in this tool's own namespace`() {
        let paths = SignalLightDaemonPaths(home: home)
        // The PATH symlink and the LaunchAgent plist are the two deliberate
        // outside-the-root entries (standard system locations); everything
        // else the tool owns must sit under ~/.signal-light.
        let inventory = paths.ownedFiles + paths.ownedSockets + paths.pruneDirsIfEmpty
        for url in inventory
            where url.path != paths.pathSymlinkURL.path && url.path != paths.launchAgentPlistURL.path
        {
            #expect(url.path.hasPrefix(paths.cliRootDir.path), "\(url.path) is outside the tool's own root")
        }
    }

    @Test
    func `The prune list names every directory once, signing dir included`() {
        let paths = SignalLightDaemonPaths(home: home)
        let standardized = paths.pruneDirsIfEmpty.map(\.standardizedFileURL.path)
        #expect(Set(standardized).count == standardized.count)
        #expect(paths.pruneDirsIfEmpty.contains(paths.signingDir))
    }

    @Test
    func `The signing certificate is part of the uninstall inventory`() {
        let paths = SignalLightDaemonPaths(home: home)
        #expect(paths.ownedFiles.contains(paths.signingCertURL))
    }
}
